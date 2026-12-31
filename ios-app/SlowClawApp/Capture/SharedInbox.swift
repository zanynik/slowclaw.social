import Foundation
import Security

/// Where "Share → SlowClaw" leaves recordings until the app opens. Compiled into both targets.
///
/// An app and its extension normally share a folder (an App Group), but only the holder of the
/// Apple developer account can set one up. A shared keychain group needs no setup, so each
/// recording waits there in parts, encrypted on this iPhone, and is removed once it is an entry.
///
/// No call names the group: the extension only has the shared one (SlowClawShare.entitlements), and
/// the app looks in all of its groups.
enum SharedInbox {
    struct Recording: Codable, Equatable, Sendable {
        var id: String
        var name: String
        var recordedAt: Date
        var size: Int
        var parts: Int
    }

    struct Failure: Error { var status: OSStatus }

    /// One keychain item holds this much, so neither side has to hold a whole recording in memory.
    static let partSize = 512 * 1024

    private static let finished = "com.slowclaw.shared"
    private static let partsPrefix = "com.slowclaw.shared.parts."

    /// Stores a file. Its description comes last, so the app never finds half a recording.
    static func add(_ file: URL, name: String, recordedAt: Date) throws {
        let id = UUID().uuidString
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var size = 0, parts = 0
            while try autoreleasepool(invoking: {
                guard let data = try handle.read(upToCount: partSize), !data.isEmpty else { return false }
                try put(data, service: partsPrefix + id, account: String(parts))
                size += data.count
                parts += 1
                return true
            }) {}
            guard size > 0 else { throw Failure(status: errSecParam) }
            let recording = Recording(id: id, name: name, recordedAt: recordedAt, size: size, parts: parts)
            try put(JSONEncoder().encode(recording), service: finished, account: id)
        } catch {
            remove(id)
            throw error
        }
    }

    static func waiting() -> [Recording] {
        all([kSecAttrService: finished]).compactMap { $0[kSecAttrAccount as String] as? String }
            .compactMap { id in
                (try? get(service: finished, account: id)).flatMap { try? JSONDecoder().decode(Recording.self, from: $0) }
            }
    }

    /// Puts a recording back together as a file.
    static func write(_ recording: Recording, to file: URL) throws {
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var size = 0
        for part in 0..<recording.parts {
            try autoreleasepool {
                let data = try get(service: partsPrefix + recording.id, account: String(part))
                try handle.write(contentsOf: data)
                size += data.count
            }
        }
        guard size == recording.size else { throw Failure(status: errSecDecode) }
    }

    static func remove(_ id: String) {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: finished, kSecAttrAccount: id] as CFDictionary)
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: partsPrefix + id] as CFDictionary)
    }

    /// Clears parts of a share that was cut off. A recent one may still be on its way.
    static func removeUnfinished(olderThan age: TimeInterval = 3600) {
        let done = Set(waiting().map(\.id))
        var newest: [String: Date] = [:]
        for item in all([:]) {
            guard let service = item[kSecAttrService as String] as? String, service.hasPrefix(partsPrefix),
                  let made = item[kSecAttrCreationDate as String] as? Date else { continue }
            let id = String(service.dropFirst(partsPrefix.count))
            newest[id] = max(newest[id] ?? made, made)
        }
        for (id, made) in newest where !done.contains(id) && Date().timeIntervalSince(made) > age { remove(id) }
    }

    // MARK: - Keychain

    private static func put(_ data: Data, service: String, account: String) throws {
        let status = SecItemAdd([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData: data,
        ] as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    private static func get(service: String, account: String) throws -> Data {
        var item: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
        ] as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { throw Failure(status: status) }
        return data
    }

    /// What is there, without the contents.
    private static func all(_ filter: [CFString: Any]) -> [[String: Any]] {
        var query = filter
        query[kSecClass] = kSecClassGenericPassword
        query[kSecMatchLimit] = kSecMatchLimitAll
        query[kSecReturnAttributes] = true
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess else { return [] }
        return items as? [[String: Any]] ?? []
    }
}
