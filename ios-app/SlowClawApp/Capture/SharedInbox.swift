import Foundation

/// The folder the share sheet and the app have in common (an App Group). "Share → SlowClaw" copies
/// recordings here; the app makes entries of them when it opens. Compiled into both targets.
///
/// Each file gets a folder of its own, so two recordings with the same name can wait side by side
/// and each keeps its name.
enum SharedInbox {
    static let group = "group.com.slowclaw.app"

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("Shared", isDirectory: true)
    }

    /// Copies a file in and returns the copy. It is prepared under a hidden name first, so the app
    /// never finds half a file.
    @discardableResult
    static func add(_ url: URL, to folder: URL) throws -> URL {
        let fm = FileManager.default
        let id = UUID().uuidString
        let draft = folder.appendingPathComponent("." + id, isDirectory: true)
        let ready = folder.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: draft, withIntermediateDirectories: true)
        do {
            try fm.copyItem(at: url, to: draft.appendingPathComponent(url.lastPathComponent))
            try fm.moveItem(at: draft, to: ready)
        } catch {
            try? fm.removeItem(at: draft)
            throw error
        }
        return ready.appendingPathComponent(url.lastPathComponent)
    }

    static func waiting(in folder: URL) -> [URL] {
        func list(_ url: URL) -> [URL] {
            (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                          options: .skipsHiddenFiles)) ?? []
        }
        return list(folder).flatMap(list)
    }

    /// Removes a file and the folder made for it.
    static func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
}
