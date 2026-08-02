import Foundation

/// One file in the host's DCL file store, as `DIRECTORY` sees it.
public struct DCLixFileEntry: Sendable, Equatable {
    public let name: String        // "HELLO.COM"
    public let version: Int
    public let bytes: Int
    public let modified: Date

    public init(name: String, version: Int = 1, bytes: Int, modified: Date) {
        self.name = name.uppercased()
        self.version = version
        self.bytes = bytes
        self.modified = modified
    }
}

/// Everything DCLixKit needs to know about the DCL session it is bolted
/// onto. A host engine conforms in a
/// ~40-line bridge file; nothing in this package reaches back into their
/// world models, so the domain simulations stay untouched.
///
/// Almost every member has a default, so a host only has to supply the
/// four or five facts it actually knows differently.
public protocol DCLixHost: AnyObject {

    // MARK: -- identity

    var dclixUserName: String { get }
    var dclixNodeName: String { get }
    var dclixProcessID: String { get }
    var dclixTerminalName: String { get }

    /// e.g. "VSI OpenVMS" / "V9.2-3" -- used in utility banners so
    /// SYSMAN and AUTHORIZE agree with the host's login banner.
    var dclixOperatingSystemTitle: String { get }
    var dclixOperatingSystemVersion: String { get }

    // MARK: -- session state

    var dclixDefaultDevice: String { get }      // "SYS$SYSDEVICE:"
    var dclixDefaultDirectory: String { get }   // "[OPERATOR]"
    var dclixTerminalWidth: Int { get }
    var dclixTerminalPageLength: Int { get }
    var dclixBootTime: Date { get }

    /// True while the host is running its SELFTEST sweep: utilities that
    /// would take over the terminal report what they *would* do instead
    /// of entering a subshell.
    var dclixIsDryRun: Bool { get }

    // MARK: -- symbols and logical names
    //
    // DCLixKit never owns the symbol table: the host's `@` procedure
    // interpreter does. These let lexical functions and SYSMAN SHOW
    // ENVIRONMENT read (and, for a few verbs, write) it.

    func dclixSymbol(named name: String) -> String?
    func dclixSetSymbol(named name: String, to value: String)
    func dclixAllSymbols() -> [String: String]

    func dclixLogical(named name: String) -> String?
    func dclixAllLogicals() -> [String: String]

    // MARK: -- the file store
    //
    // A host app persists .COM files through its own script store;
    // the language interpreters read their source through these hooks so
    // `FORTRAN HELLO.FOR` finds the same file `TYPE HELLO.FOR` shows.

    func dclixReadFile(named name: String) -> String?
    @discardableResult
    func dclixWriteFile(named name: String, body: String) -> Bool
    @discardableResult
    func dclixDeleteFile(named name: String) -> Bool
    func dclixFileExists(named name: String) -> Bool
    func dclixListFiles() -> [DCLixFileEntry]

    /// Where this package may keep its own JSON state (SYSUAF, queues,
    /// accounting, cluster). Hosts normally point it at the same
    /// Application Support directory their COM store lives in.
    var dclixStateDirectory: URL { get }

    /// CPU / memory / disk facts for SYSMAN and SHOW CLUSTER. Declared
    /// here (not only in an extension) so a host that already samples the
    /// machine -- a host app usually does -- is actually
    /// dispatched to. The portable default lives in DCLixMachineStats.swift.
    var dclixMachineStats: DCLixMachineStats { get }

    /// The interface language. A host maps this from its own
    /// language setting, so everything DCLixKit prints follows the
    /// same EN/FR switch as the rest of the UI. Defaults to English.
    var dclixLanguage: DCLixLanguage { get }

    /// The `SHOW` / `SET` keywords -- and top-level verbs -- the host's
    /// own DCL engine already implements.
    ///
    /// DCLixKit declines every one of them outright. `handleShow` and
    /// `handleSet` are meant to be called only from the host's `default:`
    /// arm, where the engine has already had its say; this makes the
    /// guarantee structural instead of positional, so a supplement wired
    /// in the wrong place still cannot replace an app display. A host
    /// have their own accurate VSI `SHOW CLUSTER`, `SHOW USERS`,
    /// `SHOW CONNECTIONS` and `SHOW PROTECTION`, and those must win.
    func dclixReservedKeywords(for verb: String) -> Set<String>

    /// The peers the host's own transport currently sees -- the app's
    /// `PeerNetwork`, which discovers both other app instances and
    /// headless ClusterDaemon nodes. `SHOW CLUSTER` and the DECforms
    /// cluster panel reconcile against this, so they show the cluster that
    /// is really running. Declared here (not only in an extension) so the
    /// host's implementation is actually dispatched to.
    func dclixClusterPeers() -> [DCLixClusterPeer]
}

// MARK: -- sensible defaults

public extension DCLixHost {

    var dclixProcessID: String { String(format: "%08X", 0x0000_0420) }
    var dclixTerminalName: String { "VTA1:" }
    var dclixOperatingSystemTitle: String { "VSI OpenVMS" }
    var dclixOperatingSystemVersion: String { "V9.2-3" }
    var dclixDefaultDevice: String { "SYS$SYSDEVICE:" }
    var dclixDefaultDirectory: String { "[\(dclixUserName)]" }
    var dclixTerminalWidth: Int { 132 }
    var dclixTerminalPageLength: Int { 24 }
    var dclixBootTime: Date { Date() }
    var dclixIsDryRun: Bool { false }

    func dclixReservedKeywords(for verb: String) -> Set<String> { [] }

    func dclixSymbol(named name: String) -> String? { nil }
    func dclixSetSymbol(named name: String, to value: String) {}
    func dclixAllSymbols() -> [String: String] { [:] }
    func dclixLogical(named name: String) -> String? { nil }
    func dclixAllLogicals() -> [String: String] { [:] }

    func dclixFileExists(named name: String) -> Bool {
        dclixReadFile(named: name) != nil
    }

    var dclixStateDirectory: URL {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory,
                                in: .userDomainMask,
                                appropriateFor: nil,
                                create: true))
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("DCLix", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Convenience used all over the utilities: `NODE::` prefixed name.
    var dclixQualifiedNode: String { "\(dclixNodeName)::" }
}

/// Optional localization bridge. A bilingual host translates its DECforms
/// panels through an `AppLanguage`; a host that conforms lets the DCLix
/// forms pick up the same EN/FR switch. The default returns the English
/// fallback, so the package still reads correctly standalone.
public protocol DCLixLocalizing: AnyObject {
    func dclixLocalized(_ key: String, default fallback: String) -> String
}

public extension DCLixHost {
    /// Translate a DCLix form string, if the host offers a translator.
    func dclixText(_ key: String, _ fallback: String) -> String {
        (self as? DCLixLocalizing)?.dclixLocalized(key, default: fallback) ?? fallback
    }
}

/// A ready-made host backed by an in-memory file store. Used by the test
/// suite and the `dclix-repl` executable, and handy as a starting point
/// when adding DCLixKit to a third app.
public final class InMemoryDCLixHost: DCLixHost {

    public var dclixUserName: String
    public var dclixNodeName: String
    public var dclixIsDryRun: Bool = false
    /// Settable so a test or a REPL can flip EN/FR at runtime, the way an
    /// app's `AppLanguage` does.
    public var dclixLanguage: DCLixLanguage = .en
    public var dclixDefaultDirectory: String
    public var dclixDefaultDevice: String = "SYS$SYSDEVICE:"

    private var files: [String: (body: String, modified: Date)] = [:]
    private var symbols: [String: String] = [:]
    private var logicals: [String: String] = [
        "SYS$LOGIN": "SYS$SYSDEVICE:[USER]",
        "SYS$SCRATCH": "SYS$SYSDEVICE:[USER]",
        "SYS$SYSTEM": "SYS$SYSROOT:[SYSEXE]",
    ]
    private let stateDirectory: URL

    public init(user: String = "SYSTEM",
                node: String = "DCLIX1",
                stateDirectory: URL? = nil) {
        self.dclixUserName = user.uppercased()
        self.dclixNodeName = node.uppercased()
        self.dclixDefaultDirectory = "[\(user.uppercased())]"
        if let stateDirectory {
            self.stateDirectory = stateDirectory
        } else {
            let dir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("dclixkit-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.stateDirectory = dir
        }
    }

    public var dclixStateDirectory: URL { stateDirectory }
    public var dclixBootTime: Date { Date().addingTimeInterval(-86_400) }

    public func dclixSymbol(named name: String) -> String? { symbols[name.uppercased()] }
    public func dclixSetSymbol(named name: String, to value: String) { symbols[name.uppercased()] = value }
    public func dclixAllSymbols() -> [String: String] { symbols }
    public func dclixLogical(named name: String) -> String? { logicals[name.uppercased()] }
    public func dclixAllLogicals() -> [String: String] { logicals }

    public func dclixReadFile(named name: String) -> String? {
        files[VMSFileSpec.storeKey(name)]?.body
    }

    @discardableResult
    public func dclixWriteFile(named name: String, body: String) -> Bool {
        files[VMSFileSpec.storeKey(name)] = (body, Date())
        return true
    }

    @discardableResult
    public func dclixDeleteFile(named name: String) -> Bool {
        files.removeValue(forKey: VMSFileSpec.storeKey(name)) != nil
    }

    public func dclixFileExists(named name: String) -> Bool {
        files[VMSFileSpec.storeKey(name)] != nil
    }

    public func dclixListFiles() -> [DCLixFileEntry] {
        files.map { name, entry in
            DCLixFileEntry(name: name, bytes: entry.body.utf8.count, modified: entry.modified)
        }
        .sorted { $0.name < $1.name }
    }
}
