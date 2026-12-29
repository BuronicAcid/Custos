import Foundation

enum Exchange {
    static var packs: URL { Library.root.appendingPathComponent("packs", isDirectory:true) }

    static func list(_ folder: URL, ext: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
            .filter { $0.pathExtension == ext }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    static func export(_ instance: Instance, to folder: URL, name: String) throws {
        let fm = FileManager.default
        let date = ISO8601DateFormatter().string(from:Date()).replacingOccurrences(of:":",with:"-")
        let label = String(name.prefix(50)).components(separatedBy: CharacterSet(charactersIn:"/:").union(.controlCharacters)).joined(separator:"-")
        let filename = "\(date) \(label) \(UUID().uuidString.prefix(8)).custospack"
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:temp) }
        _ = try Library.request(["op":"export_bundle","kind":"pack","instance":instance.id,"path":temp.path],as:Bool.self)
        var issue: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt:folder.appendingPathComponent(filename), options:[],error:&issue) { url in
            do { try fm.copyItem(at:temp,to:url) } catch { failure = error }
        }
        if let error = issue ?? failure as NSError? { throw error }
    }
    static func restore(_ url: URL, into instance: String? = nil) throws -> Instance {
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
