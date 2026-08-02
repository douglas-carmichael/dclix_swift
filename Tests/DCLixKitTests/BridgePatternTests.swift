import XCTest
@testable import DCLixKit

/// A host `DCLEngine` is typically a `@MainActor final class ... :
/// ObservableObject`. This stands in for one, so the conformance pattern
/// a bridge file uses is compiled and exercised here rather than
/// discovered at integration time.
@MainActor
final class StandInEngine: @preconcurrency DCLixHost, @preconcurrency DCLixLocalizing {

    // The stored state a real DCLEngine already has.
    var username = "OPERATOR"
    var nodeName = "VMSSIM"
    var pid = "00000420"
    var terminalName = "VTA3:"
    var osTitle = "VSI OpenVMS"
    var osVersion = "V9.2-3"
    var defaultDevice = "APP$ROOT:"
    var defaultDirectory = "[OPERATOR]"
    var terminalWidth = 132
    var terminalPage = 24
    var dryRun = false
    var symbols: [String: String] = ["APPCP": "$SYS$SYSTEM:APPCP.EXE"]
    var processLogicals: [String: String] = ["APP$ROOT": "DISK$SYSDEVICE:[APP]"]
    var files: [String: String] = ["STARTUP.COM": "$ SET NOON\n$ EXIT\n"]
    /// The two properties the bridge asks a host to add.
    var dclixStorage: DCLix?
    var dclixPreviousPrompt: String?
    /// Stands in for AppLanguage: FR entries win, anything else falls back.
    var translations: [String: String] = ["form.find": "Chercher :"]

    private let state: URL

    init(stateDirectory: URL) {
        self.state = stateDirectory
    }

    // MARK: -- DCLixHost

    var dclixUserName: String { username }
    var dclixNodeName: String { nodeName }
    var dclixProcessID: String { pid }
    var dclixTerminalName: String { terminalName }
    var dclixOperatingSystemTitle: String { osTitle }
    var dclixOperatingSystemVersion: String { osVersion }
    var dclixDefaultDevice: String { defaultDevice }
    var dclixDefaultDirectory: String { defaultDirectory }
    var dclixTerminalWidth: Int { terminalWidth }
    var dclixTerminalPageLength: Int { terminalPage }
    var dclixBootTime: Date { Date().addingTimeInterval(-3_600) }
    var dclixIsDryRun: Bool { dryRun }
    var dclixStateDirectory: URL { state }

    func dclixSymbol(named name: String) -> String? { symbols[name.uppercased()] }
    func dclixSetSymbol(named name: String, to value: String) { symbols[name.uppercased()] = value }
    func dclixAllSymbols() -> [String: String] { symbols }
    func dclixLogical(named name: String) -> String? { processLogicals[name.uppercased()] }
    func dclixAllLogicals() -> [String: String] { processLogicals }

    func dclixReadFile(named name: String) -> String? {
        files[VMSFileSpec.storeKey(name)]
    }

    @discardableResult
    func dclixWriteFile(named name: String, body: String) -> Bool {
        files[VMSFileSpec.storeKey(name)] = body
        return true
    }

    @discardableResult
    func dclixDeleteFile(named name: String) -> Bool {
        files.removeValue(forKey: VMSFileSpec.storeKey(name)) != nil
    }

    func dclixFileExists(named name: String) -> Bool {
        files[VMSFileSpec.storeKey(name)] != nil
    }

    func dclixListFiles() -> [DCLixFileEntry] {
        files.map { DCLixFileEntry(name: $0.key, bytes: $0.value.utf8.count, modified: Date()) }
            .sorted { $0.name < $1.name }
    }

    // MARK: -- DCLixLocalizing

    func dclixLocalized(_ key: String, default fallback: String) -> String {
        translations[key] ?? fallback
    }
}

/// The bridge helpers, as a host bridge writes them, so the shape a
/// host pastes in is compiled and tested.
@MainActor
extension StandInEngine {

    var dclix: DCLix {
        if let existing = dclixStorage { return existing }
        let created = DCLix(host: self)
        created.formWidth = 78
        dclixStorage = created
        return created
    }

    func dclixFallback(_ line: String) -> String? {
        switch dclix.handle(line) {
        case .notHandled:                        return nil
        case .output(let text):                  return text
        case .enteredSubshell(let banner, _):    return banner
        case .enteredFullScreen(let raw):        return raw
        }
    }
}

@MainActor
final class BridgePatternTests: XCTestCase {

    private var stateDirectory: URL!
    private var engine: StandInEngine!

    override func setUp() {
        super.setUp()
        PasswordHash.defaultIterations = 1_000
        stateDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("dclixkit-bridge-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        engine = StandInEngine(stateDirectory: stateDirectory)
    }

    override func tearDown() {
        PasswordHash.defaultIterations = 60_000
        try? FileManager.default.removeItem(at: stateDirectory)
        super.tearDown()
    }

    /// A `@MainActor` class can satisfy DCLixHost -- the pattern the two
    /// bridge files rely on.
    func testMainActorHostConformanceCompilesAndWorks() {
        XCTAssertEqual(engine.dclix.host.dclixNodeName, "VMSSIM")
        XCTAssertNotNil(engine.dclix.services.uaf.user("OPERATOR"),
                        "the session's account is created in SYSUAF on first use")
    }

    func testLanguageSourcesShareTheCOMStore() {
        engine.dclixWriteFile(named: "SUM.FOR", body: """
              PROGRAM SUM
              INTEGER I, T
              T = 0
              DO 10 I = 1, 3
                 T = T + I
        10    CONTINUE
              PRINT *, 'T IS', T
              END
        """)
        // The engine's own DIRECTORY would list it beside STARTUP.COM.
        XCTAssertTrue(engine.dclixListFiles().contains { $0.name == "SUM.FOR" })

        guard let text = engine.dclixFallback("FORTRAN SUM.FOR") else {
            return XCTFail("FORTRAN must be handled")
        }
        XCTAssertTrue(text.contains("T IS 6"), text)
    }

    func testEngineVerbsStillFallThrough() {
        for line in ["APPCP SHOW UNIT 101", "SHOW UNITS", "SET LINE /SERVICE=ON",
                     "MONITOR DYNAMICS", "DIAGNOSE", "RUN FREIN_TEST"] {
            XCTAssertNil(engine.dclixFallback(line),
                         "\(line) must stay with the engine")
        }
    }

    func testLocalizedPanelStringsComeFromTheHost() {
        let form = AuthorizeForm(host: engine, uaf: engine.dclix.services.uaf)
        XCTAssertTrue(form.render(width: 78).contains("Chercher :"),
                      "the host's translation must win")
    }

    func testDryRunKeepsSelfTestOnThePrompt() {
        engine.dryRun = true
        for verb in ["SYSMAN", "AUTHORIZE", "SYSMGR"] {
            let text = engine.dclixFallback(verb)
            XCTAssertTrue(text?.contains("DRYRUN") == true, "\(verb) must be a no-op in SELFTEST")
        }
        XCTAssertFalse(engine.dclix.isCapturingInput)
    }

    func testSelfTestSweepCoversEveryAddedVerb() {
        // What a host's SELFTEST does: drive each verb once in dry-run and
        // require a non-empty, non-IVVERB response.
        engine.dryRun = true
        for verb in DCLix.addedVerbs {
            let line = LanguageCatalog.entry(forVerb: verb) != nil ? "\(verb) NOSUCH.SRC" : verb
            guard let text = engine.dclixFallback(line) else {
                return XCTFail("\(verb) must be handled by DCLix")
            }
            XCTAssertFalse(text.isEmpty, "\(verb) produced no output")
            XCTAssertFalse(text.contains("IVVERB"), "\(verb) reported an unrecognized verb")
        }
    }

    func testAccountingRecordsASession() {
        engine.dclix.services.beginSession()
        engine.dclix.services.endSession(loginTime: Date().addingTimeInterval(-120))
        let records = engine.dclix.services.accounting.records()
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.last?.type, .logout)
        XCTAssertEqual(records.last?.username, "OPERATOR")
    }
}
