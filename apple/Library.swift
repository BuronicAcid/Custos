import Foundation

struct Game: Codable, Identifiable {
    let id: String
    let version: String
}
struct Package: Codable {
    let id, name, version, digest: String
}
struct Selection: Codable {
    let package: Package
    let enabled: Bool
}
struct Instance: Codable, Identifiable {
    let id, name, game: String
    let haptics: Bool?
    let mods: [String: Selection]
}
struct Catalog: Codable {
    var games: [Game] = []
    var instances: [Instance] = []
}
struct Launch: Codable {
    let instance: Instance
    let game, save, mods, log: String
}
private struct Failure: Decodable { let error: String }
enum Library {
    static var catalogTest: Bool {
        #if targetEnvironment(simulator)
        ProcessInfo.processInfo.arguments.contains("-CustosModTests")
        #else
        false
        #endif
    }
    static var runtimeTest: Bool {
        #if targetEnvironment(simulator)
        ProcessInfo.processInfo.arguments.contains("-CustosRuntimeTests")
        #else
        false
        #endif
    }
    static var isolated: Bool { catalogTest || runtimeTest }
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(catalogTest ? "Custos-ModTests" : runtimeTest ? "Custos-RuntimeTests" : "Custos")
    }
    static func request<T: Decodable>(_ command: [String: Any], as: T.Type) throws -> T {
        let body = try JSONSerialization.data(withJSONObject: command)
        guard let result = custos_request(root.path, String(decoding: body, as: UTF8.self)) else {
            throw CocoaError(.fileReadUnknown)
        }
        defer { custos_free(result) }
        let reply = Data(String(cString: result).utf8)
        if let failure = try? JSONDecoder().decode(Failure.self, from: reply) {
            throw NSError(domain: "Custos", code: 1, userInfo: [NSLocalizedDescriptionKey: failure.error])
        }
        return try JSONDecoder().decode([String: T].self, from: reply)["value"].unwrap()
    }
    static var presets: URL { Bundle.main.resourceURL!.appendingPathComponent("Presets") }
}
private extension Optional {
    func unwrap() throws -> Wrapped {
        guard let value = self else { throw CocoaError(.coderValueNotFound) }
        return value
    }
}

extension Library {
    static func validatePack(_ url: URL) throws {
        _ = try request(["op":"validate_pack","path":url.path],as:Bool.self)
    }
    static func presetPaths() throws -> [String] {
        try FileManager.default.contentsOfDirectory(at:presets, includingPropertiesForKeys:nil,
            options:.skipsHiddenFiles).map(\.path)
    }
}
