import Foundation

/// Atomic, lock-guarded JSON persistence -- the Swift equivalent of the
/// `_transaction()` / `tmp_file.replace()` dance every persistent DCLix
/// manager (`uaf.py`, `queue_manager.py`, `cluster_manager.py`,
/// `accounting.py`) performs.
///
/// Reads never throw: a missing or corrupt file yields the caller's
/// default, exactly as the Python `except (IOError, JSONDecodeError)`
/// branches do, so a bad SYSUAF can't wedge the shell.
public final class JSONStore<Payload: Codable> {

    private let url: URL
    private let lock = NSLock()
    private let makeDefault: () -> Payload

    public init(url: URL, default makeDefault: @escaping () -> Payload) {
        self.url = url
        self.makeDefault = makeDefault
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
    }

    public var fileURL: URL { url }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    /// Load the payload, falling back to the default on any failure.
    public func load() -> Payload {
        lock.lock(); defer { lock.unlock() }
        return loadUnlocked()
    }

    private func loadUnlocked() -> Payload {
        guard let data = try? Data(contentsOf: url),
              let payload = try? Self.decoder.decode(Payload.self, from: data) else {
            return makeDefault()
        }
        return payload
    }

    /// Write atomically. Returns false when the write failed (a read-only
    /// state directory), which the cluster manager surfaces as
    /// `%CLUSTER-W-NOSAVE`.
    @discardableResult
    public func save(_ payload: Payload) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return saveUnlocked(payload)
    }

    private func saveUnlocked(_ payload: Payload) -> Bool {
        guard let data = try? Self.encoder.encode(payload) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            // SYSUAF holds password hashes: keep it owner-only, matching
            // the Python `chmod(0o600)`.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                   ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    /// Read-modify-write under one lock -- the `_locked_update` pattern.
    /// The mutation sees the freshest on-disk copy, so two DCL sessions
    /// editing SYSUAF don't clobber each other.
    @discardableResult
    public func update<T>(_ mutate: (inout Payload) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        var payload = loadUnlocked()
        let result = mutate(&payload)
        _ = saveUnlocked(payload)
        return result
    }
}
