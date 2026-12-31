import Foundation

/// Reads and writes the saved decisions.
public struct ProgressFile: Sendable {
    /// The object around the decisions leaves room for more keys later.
    private struct Contents: Codable {
        var decisions: [String: Decision]
    }

    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `[:]` if there's no file yet. A damaged file is renamed, never deleted, and gives nil.
    ///
    /// Throws, and leaves the file where it is, if it can't be read right now (iOS locks it between a restart and the first
    /// unlock) or can't be renamed. Don't save then, or the progress in it is lost. A later try may work.
    public func load() throws -> [String: Decision]? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        }
        do {
            return try JSONDecoder().decode(Contents.self, from: data).decisions
        } catch {
            let name = "progress-unreadable-\(Int(Date().timeIntervalSince1970)).json"
            try FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent(name))
            return nil
        }
    }

    /// Blocking and atomic: call it off the main thread.
    public func save(_ decisions: [String: Decision]) throws {
        // iOS doesn't create Application Support for an app.
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Contents(decisions: decisions)).write(to: url, options: .atomic)
    }
}
