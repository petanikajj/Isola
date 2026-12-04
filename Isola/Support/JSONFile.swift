import Foundation
import os

enum JSONFile {
    /// Decodes `url`. If the file exists but can't be read or decoded (partial write, older format), it is moved
    /// aside to "<name>.corrupt-<timestamp>.json" first, so the next save can't silently destroy the user's data.
    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(type, from: data) { return value }
        let stamp = Int(Date().timeIntervalSince1970)
        let backup = url.deletingPathExtension().appendingPathExtension("corrupt-\(stamp).json")
        try? FileManager.default.moveItem(at: url, to: backup)
        return nil
    }

    /// Creates the parent directory and writes `value` atomically, readable by this user only; failures are logged, not dropped.
    static func save<T: Encodable>(_ value: T, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Logger(subsystem: "app.isola", category: "JSONFile").error("save \(url.lastPathComponent): \(error)")
        }
    }
}
