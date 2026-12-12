import Foundation
import JiseiShared

/// Focus profile (#24): entries + mode + options, a plain JSON file on the client. Never sent as a path.
public struct Profile: Codable, Equatable {
    public var entries: [String], mode: Mode, options: Options
    public init(entries: [String], mode: Mode, options: Options) { self.entries = entries; self.mode = mode; self.options = options }
}

public struct CLIError: Error { public let message: String; public init(_ m: String) { message = m } }

public struct ProfileStore {
    public let dir: URL
    public init(dir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Jisei/profiles")) { self.dir = dir }

    private func file(_ name: String) throws -> URL {
        guard isValidName(name) else { throw CLIError("profile name: 1-64 letters, digits, space, _ or -") }
        return dir.appendingPathComponent(name + ".json")
    }
    public func save(_ name: String, _ p: Profile) throws {
        let f = try file(name)
        // APFS is case-insensitive: 'work' would silently overwrite 'Work'
        if let other = list().first(where: { $0 != name && $0.lowercased() == name.lowercased() }) { throw CLIError("a profile named \(other) already exists; names that differ only in case are the same file") }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(p).write(to: f, options: .atomic)
    }
    public func load(_ name: String) throws -> Profile {
        guard let d = try? Data(contentsOf: file(name)) else { throw CLIError("no profile named \(name)") }
        do { return try JSONDecoder().decode(Profile.self, from: d) } catch { throw CLIError("profile \(name) is damaged: \(error)") }
    }
    public func list() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }
    public func delete(_ name: String) throws {
        let f = try file(name)
        guard FileManager.default.fileExists(atPath: f.path) else { throw CLIError("no profile named \(name)") }
        try FileManager.default.removeItem(at: f)
    }
}
