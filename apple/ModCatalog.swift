import Foundation
import ImageIO
import SwiftUI

struct ModItem: Decodable, Identifiable, Sendable {
    let key, source, modId, name, author, version, description, icon, localIcon, color, digest: String
    let link, repo, updated, installedVersion: String
    let categories, dependencies: [String]
    let enabled: Bool?
    let bytes, downloads: Int64?
    var id: String { key }
    var sourceLabel: String {
        switch source {
        case "bmi": "BMI"
        case "thunderstore": "Thunderstore"
        case "ledger": "Mod Ledger"
        default: "本机"
        }
    }
    var release: String { version == "HEAD" ? "默认分支" : version }
    var initials: String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return (words.count > 1 ? words.prefix(2).compactMap(\.first).map(String.init).joined() : String(name.prefix(2))).uppercased()
    }
    var website: URL? {
        guard let url = URL(string: link), url.scheme == "https",
              ["github.com", "thunderstore.io"].contains(url.host ?? "") else { return nil }
        return url
    }
}

struct ModSource: Decodable, Identifiable, Sendable {
    let id, name: String
    let count: Int
    let stale: Bool
}

struct ModResults: Decodable, Sendable {
    let items: [ModItem]
    let total, page, pages, installedCount, enabledCount: Int
    let sources: [ModSource]
    static let empty = ModResults(items: [], total: 0, page: 1, pages: 1, installedCount: 0, enabledCount: 0, sources: [])
}

struct ModRequest: Hashable, Sendable {
    let instance: String
    let online: Bool
    let query, source, filter: String
    let page, revision: Int

    func load() throws -> ModResults {
        try Library.request(["op": "catalog_page", "instance": instance, "online": online,
                             "query": query, "source": source, "filter": filter,
                             "page": page, "perPage": 20], as: ModResults.self)
    }
}

@MainActor @Observable
final class ModBrowser {
    var online = false
    var source = "all"
    var filter = "all"
    var search = ""
    var page = 1
    var revision = 0
    var results = ModResults.empty
    var refreshing = false
    var reading = false
    var failedSources = [String]()
    var failure: String?
    var selected: ModItem?
    @ObservationIgnored private var last: ModRequest?
    @ObservationIgnored private var attempted = Set<String>()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    func request(_ id: String) -> ModRequest {
        ModRequest(instance: id, online: online, query: search, source: online ? source : "all",
                   filter: online ? "all" : filter, page: page, revision: revision)
    }

    func load(_ request: ModRequest) async {
        reading = true
        defer { if !Task.isCancelled { reading = false } }
        do {
            if last?.query != request.query && !request.query.isEmpty {
                try await Task.sleep(for: .milliseconds(180))
            }
            try Task.checkCancellation()
            let result = try await Task.detached(priority: .userInitiated) { try request.load() }.value
            try Task.checkCancellation()
            last = request
            results = result
            page = result.page
            if request.online && !refreshing {
                let stale = result.sources.filter { $0.stale && !attempted.contains($0.id) }
                if !stale.isEmpty { refresh(stale) }
            }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    @discardableResult
    func refresh(_ sources: [ModSource]) -> Task<Void, Never>? {
        guard !refreshing && !sources.isEmpty else { return refreshTask }
        attempted.formUnion(sources.map(\.id))
        failedSources = []
        refreshing = true
        let task = Task {
            await withTaskGroup(of: String?.self) { tasks in
                for item in sources {
                    tasks.addTask {
                        do {
                            _ = try Library.request(["op": "catalog_refresh", "source": item.id], as: Int.self)
                            return nil
                        } catch { return item.name }
                    }
                }
                for await failure in tasks {
                    if let failure { failedSources.append(failure) }
                    else { revision += 1 }
                }
            }
            refreshing = false
            refreshTask = nil
            revision += 1
        }
        refreshTask = task
        return task
    }

    func reset() {
        page = 1
        search = ""
        filter = "all"
    }
}

private final class ModThumbnailLoader: @unchecked Sendable {
    static let shared = ModThumbnailLoader()
    private let queue = OperationQueue()
    private let cache = NSCache<NSString, CGImage>()
    private init() {
        queue.name = "Custos.ModThumbnails"
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .utility
        cache.totalCostLimit = 16 * 1024 * 1024
    }

    func image(local: String, remote: String) async -> CGImage? {
        let key = local + "\n" + remote
        if let hit = cache.object(forKey: key as NSString) { return hit }
        let op = BlockOperation()
        // Always resume callers, even if an off-screen request never ran.
        let output = ImageBox()
        op.addExecutionBlock { [weak op] in
            if !local.isEmpty { output.image = Self.decode(local) }
            if output.image == nil, !remote.isEmpty, op?.isCancelled == false,
               let file = try? Library.request(["op": "catalog_icon", "url": remote], as: String.self) {
                output.image = Self.decode(file)
            }
            if let cg = output.image {
                self.cache.setObject(cg, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
            }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                op.completionBlock = { continuation.resume(returning: output.image) }
                queue.addOperation(op)
            }
        } onCancel: { op.cancel() }
    }

    private final class ImageBox: @unchecked Sendable { var image: CGImage? }
    private static func decode(_ path: String) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              (1...16384).contains(width), (1...16384).contains(height) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary)
    }
}

struct ModThumbnail: View {
    let item: ModItem
    let size: CGFloat
    @State private var bitmap: CGImage?
    private var tint: Color {
        let hex = String(item.color.trimmingCharacters(in: CharacterSet(charactersIn: "#")).prefix(6))
        if hex.count == 6, let c = Int(hex, radix: 16) {
            return Color(red: Double(c >> 16)/255, green: Double(c >> 8 & 255)/255, blue: Double(c & 255)/255)
        }
        let hues: [Double] = [0.61, 0.73, 0.02, 0.48, 0.56, 0.86]
        let index = item.name.utf8.reduce(0) { ($0 + Int($1)) % hues.count }
        return Color(hue: hues[index], saturation: 0.68, brightness: 0.78)
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [tint, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let bitmap {
                Color.black.opacity(0.6)
                let isWide = bitmap.width * 4 > bitmap.height * 5
                Image(decorative: bitmap, scale: 1).resizable()
                    .aspectRatio(contentMode: isWide ? .fit : .fill)
            } else {
                Color.black.opacity(0.18)
                Text(item.initials).font(.system(size: size * 0.36, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white).minimumScaleFactor(0.6)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.21, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.21).stroke(.primary.opacity(0.08), lineWidth: 0.6))
        .accessibilityHidden(true)
        .task(id: item.localIcon + "\n" + item.icon) {
            bitmap = nil
            let local = item.modId == "CustosPlatform" && item.localIcon.isEmpty
                ? Bundle.main.path(forResource: "CustosBadge", ofType: "png") ?? "" : item.localIcon
            guard !local.isEmpty || !item.icon.isEmpty else { return }
            let loaded = await ModThumbnailLoader.shared.image(local: local, remote: item.icon)
            if !Task.isCancelled { bitmap = loaded }
        }
    }
}
