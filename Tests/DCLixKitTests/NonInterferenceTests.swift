import XCTest
@testable import DCLixKit

/// The load-bearing guarantee: **the host's OpenVMS shell is not touched.**
///
/// Everything DCLixKit adds is reachable only where a host engine has
/// nothing -- the `default:` arm that would otherwise print
/// `%DCL-W-IVVERB`, and keywords its `SHOW` / `SET` switches don't
/// recognise.
///
/// The tables below are the real dispatch surface of the reference host,
/// elevatorSystem (github.com/douglas-carmichael/elevatorSystem),
/// transcribed from its `DCLEngine.execute`, `DCLShow.showCmd` and
/// `DCLSet.setCmd`. A second, differently-shaped table stands in for any
/// other host, so the guarantee is exercised against two unrelated verb
/// sets rather than one.
///
/// Each host's own table also lives in its bridge file, next to the
/// engine it mirrors, and its `SELFTEST` sweep is the end-to-end check.
@MainActor
final class NonInterferenceTests: XCTestCase {

    /// A host that declares what its own shell owns, as both bridges do.
    final class GuardedHost: DCLixHost {
        let inner: InMemoryDCLixHost
        var reservedShow: Set<String> = []
        var reservedSet: Set<String> = []

        init(inner: InMemoryDCLixHost) { self.inner = inner }

        var dclixUserName: String { inner.dclixUserName }
        var dclixNodeName: String { inner.dclixNodeName }
        var dclixStateDirectory: URL { inner.dclixStateDirectory }
        func dclixReadFile(named name: String) -> String? { inner.dclixReadFile(named: name) }
        @discardableResult
        func dclixWriteFile(named name: String, body: String) -> Bool {
            inner.dclixWriteFile(named: name, body: body)
        }
        @discardableResult
        func dclixDeleteFile(named name: String) -> Bool { inner.dclixDeleteFile(named: name) }
        func dclixListFiles() -> [DCLixFileEntry] { inner.dclixListFiles() }
        func dclixReservedKeywords(for verb: String) -> Set<String> {
            verb.uppercased() == "SHOW" ? reservedShow : reservedSet
        }
    }

    private var host: GuardedHost!
    private var dclix: DCLix!
    private var stateDirectory: URL!

    override func setUp() {
        super.setUp()
        PasswordHash.defaultIterations = 1_000
        stateDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("dclixkit-guard-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        host = GuardedHost(inner: InMemoryDCLixHost(user: "OPERATOR", node: "VMSSIM",
                                                    stateDirectory: stateDirectory))
        dclix = DCLix(host: host)
    }

    override func tearDown() {
        PasswordHash.defaultIterations = 60_000
        DCLixStrings.reset()
        try? FileManager.default.removeItem(at: stateDirectory)
        super.tearDown()
    }

    // MARK: -- the engines' real verb tables

    /// Every verb in the reference host's dispatch switch.
    static let hostVerbs = [
        "ACCOUNTING", "ACKNOWLEDGE", "ALLOCATE", "ANALYZE", "APPEND", "ASSIGN",
        "ATTACH", "BACKUP", "CALL", "CLEAR", "CLOSE", "CONTINUE", "COPY",
        "CREATE", "DEALLOCATE", "DEASSIGN", "DEFINE", "DELETE", "DEPOSIT",
        "DIAGNOSE", "DIFFERENCES", "DIRECTORY", "DISMOUNT", "EDIT", "EXAMINE",
        "EXIT", "FINGER", "HELP", "INITIALIZE", "INSTALL", "LOGOUT", "LPDCP",
        "MAIL", "MONITOR", "MOUNT", "OPEN", "PATCH", "PHONE", "PRINT",
        "PRODUCT", "PURGE", "RECALL", "RENAME", "REPLY", "REQUEST", "RUN",
        "SEARCH", "SELFTEST", "SET", "SHELVE", "SHOW", "SPAWN", "STOP",
        "SUBMIT", "TYPE", "UNSHELVE", "WAIT", "WRITE",
    ]

    /// A second host, shaped differently on purpose: it owns QUEUE
    /// (so DCLix must decline it there) and a set of domain verbs the
    /// reference host does not have.
    static let otherHostVerbs = [
        "APPCP", "LPDCP", "START", "CALL", "SHOW", "SET", "MONITOR",
        "DIAGNOSE", "RUN", "MAIL", "EDIT", "SUBMIT", "HELP", "LOGOUT",
    ]
    static let otherHostShowKeywords: Set<String> = [
        "ALARMS", "CLUSTER", "CONNECTIONS", "DEVICES", "PROCESS",
        "PROTECTION", "STATUS", "SYSTEM", "TERMINAL", "TIME", "USERS",
    ]
    static let otherHostSetKeywords: Set<String> = [
        "DEFAULT", "NOON", "ON", "PASSWORD", "PROCESS", "PROMPT",
        "TERMINAL", "VERIFY",
    ]

    /// The reference host's own `DCLShow.swift` / `DCLSet.swift`.
    static let elevatorShowKeywords: Set<String> = [
        "ALARMS", "AUDIT", "CLUSTER", "CONNECTIONS", "CPU", "DEFAULT", "DEVICES",
        "DIAGNOSTICS", "ERROR", "INTRUSION", "LICENSE", "LOGICAL", "MEMORY",
        "MODBUS", "NETWORK", "PROCESS", "PROTECTION", "QUEUE", "QUOTA", "STATUS",
        "SYMBOL", "SYSTEM", "TERMINAL", "TIME", "USERS", "VERSION",
    ]
    static let elevatorSetKeywords: Set<String> = [
        "DEFAULT", "NOON", "NOVERIFY", "ON", "PASSWORD", "PROCESS", "PROMPT",
        "STANDARD", "TERMINAL", "VERIFY",
    ]

    // MARK: -- verbs

    func testNoEngineVerbIsIntercepted() {
        for verb in Set(Self.hostVerbs + Self.otherHostVerbs) {
            XCTAssertEqual(dclix.handle("\(verb) SOMETHING"), .notHandled,
                           "\(verb) belongs to the app's engine and must fall through")
            // Abbreviated too -- DCL lets the operator type SHO, DIR, MON.
            let abbreviated = String(verb.prefix(max(3, verb.count - 2)))
            XCTAssertEqual(dclix.handle("\(abbreviated) SOMETHING"), .notHandled,
                           "\(abbreviated) (short for \(verb)) must fall through")
        }
    }

    /// DCLix's own verbs must not collide with either engine's table --
    /// otherwise adding the package would change what an existing command
    /// does.
    func testAddedVerbsDoNotCollideWithEitherEngine() {
        let engineVerbs = Set(Self.hostVerbs + Self.otherHostVerbs)
        for verb in DCLix.addedVerbs {
            XCTAssertFalse(engineVerbs.contains(verb),
                           "\(verb) would shadow an engine verb")
        }
    }

    // MARK: -- SHOW / SET keywords

    func testReservedShowKeywordsAreDeclined() {
        for (app, reserved) in [("reference host", Self.elevatorShowKeywords),
                                ("other host", Self.otherHostShowKeywords)] {
            host.reservedShow = reserved
            for keyword in reserved {
                XCTAssertNil(dclix.handleShow(DCLixCommand.parse("SHOW \(keyword)")),
                             "\(app): SHOW \(keyword) is the app's own display")
            }
        }
    }

    func testReservedSetKeywordsAreDeclined() {
        for (app, reserved) in [("reference host", Self.elevatorSetKeywords),
                                ("other host", Self.otherHostSetKeywords)] {
            host.reservedSet = reserved
            for keyword in reserved {
                XCTAssertNil(dclix.handleSet(DCLixCommand.parse("SET \(keyword) X")),
                             "\(app): SET \(keyword) is the app's own")
            }
        }
    }

    /// The guard has to honour DCL abbreviation, or `SHOW CLUS` would slip
    /// past a reservation of `CLUSTER` and reach a DCLix report.
    func testAbbreviatedReservedKeywordsAreAlsoDeclined() {
        host.reservedShow = ["CLUSTER", "USERS", "PROTECTION"]
        for keyword in ["CLUS", "CLUST", "CLUSTE", "USER", "PROT"] {
            XCTAssertNil(dclix.handleShow(DCLixCommand.parse("SHOW \(keyword)")),
                         "SHOW \(keyword) abbreviates a reserved keyword")
        }
    }

    /// With nothing reserved -- a host that has no such display -- the
    /// supplement answers, so the package is still useful.
    func testUnreservedKeywordsStillAnswer() {
        host.reservedShow = []
        XCTAssertNotNil(dclix.handleShow(DCLixCommand.parse("SHOW CLUSTER")))
        XCTAssertNotNil(dclix.handleShow(DCLixCommand.parse("SHOW QUEUE")))
        XCTAssertNotNil(dclix.handleSet(DCLixCommand.parse("SET QUEUE SYS$BATCH/STOP")))
    }

    /// What each app actually gains, given what it already owns.
    func testAdvertisedKeywordsMatchWhatIsReachable() {
        host.reservedShow = Self.otherHostShowKeywords
        host.reservedSet = Self.otherHostSetKeywords
        let otherShow = dclix.availableShowKeywords()
        XCTAssertFalse(otherShow.contains("CLUSTER"), "a host with SHOW CLUSTER keeps it")
        XCTAssertFalse(otherShow.contains("USERS"), "and its own SHOW USERS")
        XCTAssertTrue(otherShow.contains("QUEUE"), "it has no SHOW QUEUE, so DCLix adds it")
        XCTAssertTrue(otherShow.contains("SECURITY"))
        XCTAssertTrue(dclix.availableSetKeywords().contains("SECURITY"))
        XCTAssertTrue(dclix.availableSetKeywords().contains("QUEUE"))

        host.reservedShow = Self.elevatorShowKeywords
        host.reservedSet = Self.elevatorSetKeywords
        let elevatorShow = dclix.availableShowKeywords()
        XCTAssertFalse(elevatorShow.contains("QUEUE"), "the reference host already has SHOW QUEUE")
        XCTAssertFalse(elevatorShow.contains("CLUSTER"))
        XCTAssertTrue(elevatorShow.contains("SECURITY"))
        XCTAssertTrue(elevatorShow.contains("ENTRY"))
    }

    // MARK: -- the DECforms panels remain reachable regardless

    /// Reserving `SHOW CLUSTER` must not cost the operator the cluster
    /// panel -- it is reached by its own verb, which no engine defines.
    func testClusterPanelIsReachableEvenWhenSHOWCLUSTERIsReserved() {
        host.reservedShow = Self.elevatorShowKeywords
        XCTAssertNil(dclix.handleShow(DCLixCommand.parse("SHOW CLUSTER")))
        guard case .enteredFullScreen = dclix.handle("CLUSTERUI") else {
            return XCTFail("CLUSTERUI must open the DECforms cluster panel")
        }
        _ = dclix.abort()
        guard case .enteredFullScreen = dclix.handle("SYSMGR") else {
            return XCTFail("SYSMGR must open the system-management menu")
        }
        _ = dclix.abort()
    }

    // MARK: -- DCLix's own displays follow the VSI layouts

    func testClusterSummaryUsesTheVSIBoxDisplay() {
        let report = dclix.services.cluster.formatSummary()
        XCTAssertTrue(report.contains("View of Cluster from system ID"))
        XCTAssertTrue(report.contains("SYSTEMS"), "the SYSTEMS class block")
        XCTAssertTrue(report.contains("MEMBERS"), "the MEMBERS class block")
        XCTAssertTrue(report.contains("NODE"))
        XCTAssertTrue(report.contains("SOFTWARE"))
        XCTAssertTrue(report.contains("STATUS"))
        XCTAssertTrue(report.contains("VOTES"))
        XCTAssertTrue(report.contains("VMS V9.2-3"), "the SOFTWARE column names the OS version")
        XCTAssertTrue(report.contains("┌") && report.contains("┼") && report.contains("┘"),
                      "the same box glyphs a host's own SHOW CLUSTER draws")
    }

    func testShowUsersUsesTheVSILayout() {
        dclix.services.sessions.register(username: "OPERATOR", processID: "00000420",
                                         terminal: "VTA3:", node: "VMSSIM")
        let report = dclix.services.sessions.formatShowUsers(node: "VMSSIM")
        XCTAssertTrue(report.contains("OpenVMS User Processes at"))
        XCTAssertTrue(report.contains("Total number of users ="))
        XCTAssertTrue(report.contains("number of processes ="))
        XCTAssertTrue(report.contains("Username"))
        XCTAssertTrue(report.contains("Process Name"))
        XCTAssertTrue(report.contains("PID"))
        XCTAssertTrue(report.contains("Terminal"))
    }
}
