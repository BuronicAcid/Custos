import Foundation
import CryptoKit

struct ModListing: Decodable, Identifiable {
    let pathname, name: String
    let version, owner, description, download_url: String?
    var id: String { pathname }
}

struct GameListing: Codable, Identifiable {
    let name, version, file, sha256: String
    var id: String { sha256 }
}

enum Transfers {
    static let index = URL(string: "https://media.githubusercontent.com/media/frostice482/balatro-mod-index-tiny/master/out.json.gz")!
    static var repository: URL {
        URL(string: Bundle.main.object(forInfoDictionaryKey: "CustosGameIndex") as! String)!
    }
    static func download(_ url: URL) async throws -> URL {
        guard url.scheme?.lowercased() == "https" else { throw URLError(.unsupportedURL) }
        let (local,response) = try await URLSession.shared.download(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.url?.scheme == "https" else { throw URLError(.badServerResponse) }
        return local
    }
    static func mods() async throws -> [ModListing] {
        let local = try await download(index)
        defer { try? FileManager.default.removeItem(at: local) }
        return try Library.request(["op":"read_index","path":local.path],as:[ModListing].self)
    }
    static func games() async throws -> [GameListing] {
        let local = try await download(repository)
        defer { try? FileManager.default.removeItem(at: local) }
        return try JSONDecoder().decode([GameListing].self, from: Data(contentsOf:local))
    }
    static func importGame(_ entry: GameListing) async throws -> Game {
        guard entry.file == (entry.file as NSString).lastPathComponent, entry.file.hasSuffix(".love") else { throw URLError(.badURL) }
        let local = try await download(repository.deletingLastPathComponent().appendingPathComponent(entry.file))
        defer { try? FileManager.default.removeItem(at: local) }
        let handle = try FileHandle(forReadingFrom:local)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount:1<<20), !chunk.isEmpty { hash.update(data:chunk) }
        guard hash.finalize().map({String(format:"%02x",$0)}).joined() == entry.sha256 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try Library.request(["op":"import_game","path":local.path],as:Game.self)
    }
}

// The picker grants access to an iCloud Drive folder. Each immutable file is a
// complete revision, so two offline devices cannot overwrite each other's saves.
enum Exchange {
    static let bookmark = "CustosSyncFolder"
    static var packs: URL { Library.root.appendingPathComponent("packs", isDirectory:true) }

    static func remember(_ folder: URL) throws {
        #if os(macOS)
        let options: URL.BookmarkCreationOptions = .withSecurityScope
        #else
        let options: URL.BookmarkCreationOptions = .minimalBookmark
        #endif
        let data = try folder.bookmarkData(options: options, includingResourceValuesForKeys:nil, relativeTo:nil)
        UserDefaults.standard.set(data,forKey:bookmark)
    }
    static func withFolder<T>(_ work: (URL) throws -> T) throws -> T {
        guard let data = UserDefaults.standard.data(forKey:bookmark) else {
            throw NSError(domain:"Custos",code:1,userInfo:[NSLocalizedDescriptionKey:"请先选取两台设备共用的 iCloud 云盘文件夹。"])
        }
        var stale = false
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope,.withoutUI]
        #else
        let options: URL.BookmarkResolutionOptions = [.withoutUI]
        #endif
        let url = try URL(resolvingBookmarkData:data,options:options,relativeTo:nil,bookmarkDataIsStale:&stale)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        if stale { try remember(url) }
        return try work(url)
    }
    static func list(_ folder: URL, ext: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
            .compactMap { url in
                if url.pathExtension == ext { return url }
                let name = url.lastPathComponent
                guard name.hasPrefix("."), name.hasSuffix(".\(ext).icloud") else { return nil }
                return folder.appendingPathComponent(String(name.dropFirst().dropLast(7)))
            }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    struct Snapshot: Identifiable {
        let url: URL
        let status: String
        var id: URL { url }
    }
    static func snapshots(in folder: URL) throws -> [Snapshot] {
        try list(folder,ext:"custossave").map { url in
            let v = try? url.resourceValues(forKeys:[.isUbiquitousItemKey,.ubiquitousItemIsUploadedKey,
                .ubiquitousItemIsUploadingKey,.ubiquitousItemUploadingErrorKey,.ubiquitousItemDownloadingStatusKey])
            let status: String
            if let error=v?.ubiquitousItemUploadingError { status=error.localizedDescription }
            else if v?.ubiquitousItemDownloadingStatus == .notDownloaded { status="在云端，恢复时下载" }
            else if v?.ubiquitousItemIsUploaded == true { status="已上传 iCloud" }
            else if v?.ubiquitousItemIsUploading == true { status="正在上传" }
            else if v?.isUbiquitousItem == true { status="等待 iCloud 同步" }
            else { status="已写入所选文件夹" }
            return Snapshot(url:url,status:status)
        }
    }
    static func export(_ instance: Instance, kind: String, to folder: URL, name: String) throws {
        let fm = FileManager.default
        let suffix = kind == "snapshot" ? "custossave" : "custospack"
        let date = ISO8601DateFormatter().string(from:Date()).replacingOccurrences(of:":",with:"-")
        let label = String(name.prefix(50)).components(separatedBy: CharacterSet(charactersIn:"/:").union(.controlCharacters)).joined(separator:"-")
        let filename = "\(date) \(label) \(UUID().uuidString.prefix(8)).\(suffix)"
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:temp) }
        _ = try Library.request(["op":"export_bundle","kind":kind,"instance":instance.id,"path":temp.path],as:Bool.self)
        var issue: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt:folder.appendingPathComponent(filename), options:[],error:&issue) { url in
            do { try fm.copyItem(at:temp,to:url) } catch { failure = error }
        }
        if let error = issue ?? failure as NSError? { throw error }
    }
    static func restore(_ url: URL, into instance: String? = nil) throws -> Instance {
        let fm = FileManager.default
        if let values = try? url.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey]),
           values.ubiquitousItemDownloadingStatus == .notDownloaded {
            try fm.startDownloadingUbiquitousItem(at:url)
        }
        var issue: NSError?
        var result: Result<Instance,Error>?
        NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&issue) { path in
            result = Result {
                var command: [String:Any] = ["op":"import_bundle","presets":try Library.presetPaths(),"path":path.path]
                if let instance { command["op"]="apply_pack"; command["instance"]=instance }
                return try Library.request(command,as:Instance.self)
            }
        }
        if let issue { throw issue }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }
}
