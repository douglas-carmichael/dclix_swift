import Foundation

/// VMS file semantics on top of whatever flat store the host provides.
///
/// The Python DCLix VFS sits on a real Linux directory tree; both Swift
/// apps instead persist `.COM` files through a `DCLScriptStore` keyed by
/// canonical `NAME.TYPE`. This class supplies the OpenVMS behaviour that
/// sits above either backing store -- version resolution, wildcards,
/// `SET DEFAULT`-relative naming and RMS-shaped errors -- so the language
/// interpreters and file-touching utilities behave the same in both.
///
/// Versions are encoded in the flat key: version 1 is the bare
/// `NAME.TYPE`, versions above 1 are `NAME.TYPE;n`. That matches the
/// Python `_get_version_filename` scheme closely enough that a directory
/// written by one can be read by the other.
public final class DCLixFileSystem {

    private unowned let host: DCLixHost

    public init(host: DCLixHost) {
        self.host = host
    }

    // MARK: -- reading

    /// Resolve a filespec to the highest existing version and return its
    /// content, or nil when no version exists.
    public func read(_ filespec: String, defaultType: String = "") -> String? {
        guard let resolved = resolve(filespec, defaultType: defaultType) else { return nil }
        return host.dclixReadFile(named: resolved.key)
    }

    public struct Resolved: Equatable {
        public let spec: VMSFileSpec
        public let key: String     // the flat store key, e.g. "HELLO.FOR;3"
        public let version: Int
    }

    /// Find the version a bare filespec refers to. With an explicit
    /// `;n` the exact version is looked up; without one, the highest
    /// existing version wins (VMS "latest version" defaulting).
    public func resolve(_ filespec: String, defaultType: String = "") -> Resolved? {
        var spec = VMSFileSpec(filespec)
        if spec.type.isEmpty && !defaultType.isEmpty { spec.type = defaultType.uppercased() }
        let base = spec.fileName
        guard !base.isEmpty else { return nil }

        if let wanted = spec.version {
            let key = wanted <= 1 ? base : "\(base);\(wanted)"
            guard host.dclixFileExists(named: key) else { return nil }
            return Resolved(spec: spec, key: key, version: wanted)
        }

        let versions = existingVersions(of: base)
        guard let top = versions.last else { return nil }
        return Resolved(spec: spec, key: top.key, version: top.version)
    }

    /// Every version of `NAME.TYPE` present in the store, ascending.
    public func existingVersions(of fileName: String) -> [(key: String, version: Int)] {
        var found: [(String, Int)] = []
        if host.dclixFileExists(named: fileName) { found.append((fileName, 1)) }
        let prefix = fileName + ";"
        for entry in host.dclixListFiles() where entry.name.hasPrefix(prefix) {
            let tail = String(entry.name.dropFirst(prefix.count))
            if let version = Int(tail), version > 1 { found.append((entry.name, version)) }
        }
        return found.sorted { $0.1 < $1.1 }
    }

    /// The version number a new write would create.
    public func nextVersion(of fileName: String) -> Int {
        (existingVersions(of: fileName).last?.version ?? 0) + 1
    }

    // MARK: -- writing

    /// Write, creating a NEW version (VMS never overwrites in place).
    /// Returns the version created.
    @discardableResult
    public func createNewVersion(_ filespec: String, body: String, defaultType: String = "") -> Int {
        var spec = VMSFileSpec(filespec)
        if spec.type.isEmpty && !defaultType.isEmpty { spec.type = defaultType.uppercased() }
        let base = spec.fileName
        let version = nextVersion(of: base)
        let key = version <= 1 ? base : "\(base);\(version)"
        host.dclixWriteFile(named: key, body: body)
        return version
    }

    /// Overwrite the highest existing version in place (what EDIT does on
    /// EXIT when the host store has no version support of its own).
    @discardableResult
    public func overwrite(_ filespec: String, body: String, defaultType: String = "") -> Bool {
        let key = resolve(filespec, defaultType: defaultType)?.key
            ?? VMSFileSpec.canonicalName(filespec, defaultType: defaultType)
        return host.dclixWriteFile(named: key, body: body)
    }

    /// Delete one version. VMS requires an explicit version on DELETE;
    /// with none given we delete the highest, which is what DCLix does.
    @discardableResult
    public func delete(_ filespec: String, defaultType: String = "") -> Bool {
        guard let resolved = resolve(filespec, defaultType: defaultType) else { return false }
        return host.dclixDeleteFile(named: resolved.key)
    }

    /// PURGE: keep the highest `keep` versions, delete the rest. Returns
    /// the number of files deleted.
    @discardableResult
    public func purge(_ fileName: String, keep: Int = 1) -> Int {
        let versions = existingVersions(of: VMSFileSpec.canonicalName(fileName))
        guard versions.count > keep else { return 0 }
        var deleted = 0
        for entry in versions.dropLast(max(0, keep)) {
            if host.dclixDeleteFile(named: entry.key) { deleted += 1 }
        }
        return deleted
    }

    public func exists(_ filespec: String, defaultType: String = "") -> Bool {
        resolve(filespec, defaultType: defaultType) != nil
    }

    // MARK: -- listing

    /// Files matching a (possibly wildcarded) spec, newest version first
    /// within each name, sorted by name.
    public func list(matching filespec: String = "*.*") -> [DCLixFileEntry] {
        let spec = VMSFileSpec(filespec)
        let namePattern = spec.name.isEmpty ? "*" : spec.name
        let typePattern = spec.type.isEmpty ? "*" : spec.type
        return host.dclixListFiles().filter { entry in
            // Split the stored key back into NAME.TYPE (dropping ";n").
            let bare = entry.name.split(separator: ";").first.map(String.init) ?? entry.name
            let parsed = VMSFileSpec(bare)
            return VMSFileSpec.matches(name: parsed.name, pattern: namePattern)
                && VMSFileSpec.matches(name: parsed.type, pattern: typePattern)
        }
        .sorted { $0.name < $1.name }
    }

    // MARK: -- errors

    /// The RMS pair every DCLix utility emits when a source file is
    /// missing: a facility-specific line plus `-RMS-E-FNF`.
    public func fileNotFound(facility: String, filespec: String) -> String {
        let spec = VMSFileSpec(filespec)
        let full = spec.device == nil
            ? "\(host.dclixDefaultDevice)\(host.dclixDefaultDirectory)\(spec.fileName)"
            : spec.fullSpecification
        return DCLixStatus.error(facility, "OPENIN",
                                 "error opening \(full) as input",
                                 fr: "erreur à l'ouverture de \(full) en lecture").message
             + DCLixStatus.error("RMS", "FNF",
                                 "file not found", fr: "fichier introuvable").message
    }
}
