import XCTest
@testable import DCLixKit

/// The system-management layer: SYSUAF, queues, cluster, ACLs, sessions,
/// SYSGEN, and the DCL surface that reaches them.
final class SystemTests: XCTestCase {

    private var host: InMemoryDCLixHost!
    private var stateDirectory: URL!

    override func setUp() {
        super.setUp()
        // PBKDF2 is deliberately slow; a low work factor keeps the suite
        // quick without changing the algorithm under test.
        PasswordHash.defaultIterations = 1_000
        stateDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("dclixkit-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        host = InMemoryDCLixHost(user: "TESTER", node: "TSTND1", stateDirectory: stateDirectory)
    }

    override func tearDown() {
        PasswordHash.defaultIterations = 60_000
        try? FileManager.default.removeItem(at: stateDirectory)
        super.tearDown()
    }

    // MARK: -- UAF

    func testDefaultAccountsAreSeeded() {
        let uaf = UAFManager(stateDirectory: stateDirectory)
        XCTAssertNotNil(uaf.user("SYSTEM"))
        XCTAssertNotNil(uaf.user("FIELD"))
        XCTAssertNotNil(uaf.user("OPERATOR"))
        // SYSTEM starts LOCKED with no password, exactly as DCLix does.
        XCTAssertTrue(uaf.user("SYSTEM")?.isLocked == true)
        XCTAssertNil(uaf.user("SYSTEM")?.passwordHash)
    }

    func testCreateModifyAndDeleteUser() {
        let uaf = UAFManager(stateDirectory: stateDirectory)
        XCTAssertTrue(uaf.createUser("SMITH", password: "Corridor7").isSuccess)
        XCTAssertNotNil(uaf.user("SMITH"))

        // A duplicate is refused.
        XCTAssertFalse(uaf.createUser("SMITH").isSuccess)

        XCTAssertTrue(uaf.modify("SMITH", field: "DEFPRIV", value: "TMPMBX,NETMBX,OPER").isSuccess)
        XCTAssertEqual(uaf.user("SMITH")?.defaultPrivileges, [.tmpmbx, .netmbx, .oper])

        XCTAssertTrue(uaf.modify("SMITH", field: "DISK", value: "250").isSuccess)
        XCTAssertEqual(uaf.user("SMITH")?.diskQuotaMB, 250)

        XCTAssertTrue(uaf.modify("SMITH", field: "UIC", value: "[200,17]").isSuccess)
        XCTAssertEqual(uaf.user("SMITH")?.uic, UAFRecord.UIC(group: 128, member: 15))

        XCTAssertTrue(uaf.deleteUser("SMITH").isSuccess)
        XCTAssertNil(uaf.user("SMITH"))
    }

    func testSystemAccountCannotBeRemoved() {
        let uaf = UAFManager(stateDirectory: stateDirectory)
        XCTAssertFalse(uaf.deleteUser("SYSTEM").isSuccess)
        XCTAssertNotNil(uaf.user("SYSTEM"))
    }

    func testAuthentication() {
        let uaf = UAFManager(stateDirectory: stateDirectory)
        _ = uaf.createUser("JONES", password: "Corridor7")

        XCTAssertEqual(uaf.authenticate(username: "JONES", password: "Corridor7"), .success)
        XCTAssertEqual(uaf.authenticate(username: "JONES", password: "wrong"), .invalidCredentials)
        XCTAssertEqual(uaf.authenticate(username: "NOBODY", password: "x"), .invalidCredentials)

        _ = uaf.modify("JONES", field: "FLAGS", value: "DISUSER")
        XCTAssertEqual(uaf.authenticate(username: "JONES", password: "Corridor7"), .accountLocked)
    }

    func testWeakPasswordsAreRefused() {
        XCTAssertNotNil(UAFManager.passwordComplaint("short"))
        XCTAssertNotNil(UAFManager.passwordComplaint("password"))
        XCTAssertNil(UAFManager.passwordComplaint("Corridor7"))
    }

    func testPasswordHashRoundTrip() {
        // A low work factor keeps the test quick; the algorithm is the same.
        let hash = PasswordHash.pbkdf2(password: Array("secret".utf8),
                                       salt: Array("saltsalt".utf8),
                                       iterations: 1_000, length: 32)
        XCTAssertEqual(hash.count, 32)

        let stored = PasswordHash.make("Corridor7", iterations: 1_000)
        XCTAssertTrue(PasswordHash.verify("Corridor7", against: stored))
        XCTAssertFalse(PasswordHash.verify("corridor7", against: stored))
        XCTAssertFalse(PasswordHash.needsUpgrade(stored))

        // The legacy plain-SHA-256 form the Python shell wrote still verifies.
        let legacy = SHA256.hexDigest("Corridor7")
        XCTAssertTrue(PasswordHash.verify("Corridor7", against: legacy))
        XCTAssertTrue(PasswordHash.needsUpgrade(legacy))
    }

    func testSHA256MatchesKnownVectors() {
        XCTAssertEqual(SHA256.hexDigest(""),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.hexDigest("abc"),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testIdentifiersGrantAndRevoke() {
        let uaf = UAFManager(stateDirectory: stateDirectory)
        _ = uaf.createUser("SMITH", password: "Corridor7")
        XCTAssertTrue(uaf.addIdentifier("PCC_OPERATOR", description: "Dispatcher").isSuccess)
        XCTAssertTrue(uaf.grantIdentifier("PCC_OPERATOR", to: "SMITH").isSuccess)
        XCTAssertEqual(uaf.user("SMITH")?.rightsIdentifiers, ["PCC_OPERATOR"])
        // Held identifiers block removal.
        XCTAssertFalse(uaf.removeIdentifier("PCC_OPERATOR").isSuccess)
        XCTAssertTrue(uaf.revokeIdentifier("PCC_OPERATOR", from: "SMITH").isSuccess)
        XCTAssertTrue(uaf.removeIdentifier("PCC_OPERATOR").isSuccess)
    }

    func testIdentifierValueIsStableAcrossRuns() {
        // The Python derives this from `hash()`, which is salted per
        // interpreter run; ours must not move.
        XCTAssertEqual(UAFManager.identifierValue("PCC_OPERATOR"),
                       UAFManager.identifierValue("pcc_operator"))
    }

    // MARK: -- AUTHORIZE

    func testAuthorizeSubshell() {
        let uaf = UAFManager(stateDirectory: stateDirectory)
        let utility = AuthorizeUtility(uaf: uaf, host: host)

        XCTAssertTrue(utility.enter().contains("AUTHORIZE"))
        XCTAssertTrue(utility.handle(line: "ADD BROWN /PASSWORD=Corridor7 /UIC=[200,21]")
                        .contains("%UAF-I-ADDMSG"))
        XCTAssertNotNil(uaf.user("BROWN"))

        let shown = utility.handle(line: "SHOW BROWN")
        XCTAssertTrue(shown.contains("Username: BROWN"))

        XCTAssertTrue(utility.handle(line: "MODIFY BROWN /DISKQUOTA=500").contains("%UAF-I-MDFYMSG"))
        XCTAssertEqual(uaf.user("BROWN")?.diskQuotaMB, 500)

        XCTAssertTrue(utility.handle(line: "LIST").contains("BROWN"))
        XCTAssertTrue(utility.handle(line: "BOGUS").contains("%UAF-E-INVVERB"))

        let closing = utility.handle(line: "EXIT")
        XCTAssertTrue(closing.contains("%UAF-I-NORMAL"))
        XCTAssertFalse(utility.isActive)
    }

    // MARK: -- queues

    func testQueueLifecycle() {
        let queues = QueueManager(stateDirectory: stateDirectory, node: "TSTND1")
        XCTAssertEqual(queues.queues().count, 3)

        let submitted = queues.submit(jobName: "NIGHTLY", file: "NIGHTLY.COM", username: "TESTER")
        XCTAssertTrue(submitted.status.isSuccess)
        XCTAssertEqual(queues.entry(submitted.entry)?.status, .pending)

        XCTAssertTrue(queues.holdEntry(submitted.entry).isSuccess)
        XCTAssertEqual(queues.entry(submitted.entry)?.status, .holding)
        XCTAssertTrue(queues.releaseEntry(submitted.entry).isSuccess)
        XCTAssertEqual(queues.entry(submitted.entry)?.status, .pending)

        let claimed = queues.claimNextPendingJob()
        XCTAssertEqual(claimed?.number, submitted.entry)
        XCTAssertEqual(queues.entry(submitted.entry)?.status, .executing)
        // A running job can't be deleted.
        XCTAssertFalse(queues.deleteEntry(submitted.entry).isSuccess)

        XCTAssertTrue(queues.completeJob(submitted.entry, log: "done"))
        XCTAssertEqual(queues.entry(submitted.entry)?.status, .completed)

        let report = queues.formatShowQueue(includeCompleted: true)
        XCTAssertTrue(report.contains("NIGHTLY"))
        XCTAssertTrue(report.contains("SYS$BATCH"))
    }

    func testStoppedQueueHoldsNewJobsAndBlocksClaims() {
        let queues = QueueManager(stateDirectory: stateDirectory, node: "TSTND1")
        XCTAssertTrue(queues.stopQueue("SYS$BATCH").isSuccess)
        let submitted = queues.submit(jobName: "LATER", file: "LATER.COM", username: "TESTER")
        XCTAssertEqual(queues.entry(submitted.entry)?.status, .holding)
        XCTAssertNil(queues.claimNextPendingJob())
        XCTAssertTrue(queues.startQueue("SYS$BATCH").isSuccess)
    }

    func testSystemQueuesAreProtected() {
        let queues = QueueManager(stateDirectory: stateDirectory, node: "TSTND1")
        XCTAssertFalse(queues.deleteQueue("SYS$BATCH").isSuccess)
        XCTAssertTrue(queues.initializeQueue("DEPOT$BATCH", kind: .batch, started: true).isSuccess)
        XCTAssertTrue(queues.deleteQueue("DEPOT$BATCH").isSuccess)
    }

    // MARK: -- cluster

    func testClusterQuorum() {
        let cluster = ClusterManager(host: host)
        XCTAssertFalse(cluster.nodes().isEmpty)
        XCTAssertTrue(cluster.hasQuorum)
        XCTAssertEqual(cluster.quorum, cluster.expectedVotes / 2 + 1)
        XCTAssertNotNil(cluster.node(named: "TSTND1"))
        XCTAssertFalse(cluster.removeNode("TSTND1").isSuccess, "the local node stays")

        XCTAssertTrue(cluster.addNode("DEPOT1", votes: 1).isSuccess)
        XCTAssertNotNil(cluster.node(named: "DEPOT1"))
        XCTAssertTrue(cluster.removeNode("DEPOT1").isSuccess)
    }

    /// The Python re-randomises remote-node figures on every call; ours
    /// must be stable so two consecutive SHOWs agree.
    func testClusterReportsAreStable() {
        let cluster = ClusterManager(host: host)
        let first = cluster.formatSummary()
            .split(separator: "\n").filter { $0.contains("MEMBER") }
        let second = cluster.formatSummary()
            .split(separator: "\n").filter { $0.contains("MEMBER") }
        // Uptime moves, CPU and memory must not.
        XCTAssertEqual(first.map { $0.prefix(48) }, second.map { $0.prefix(48) })
    }

    // MARK: -- ACLs

    func testProtectionMaskRoundTrip() {
        let mask = ProtectionMask.parse("(S:RWED,O:RWED,G:RE,W:)")
        XCTAssertEqual(mask.system, .all)
        XCTAssertEqual(mask.group, [.read, .execute])
        XCTAssertEqual(mask.world, [])
        XCTAssertEqual(mask.description, "S:RWED,O:RWED,G:RE,W:")
    }

    func testACLGrantsAndDenies() {
        let acl = ACLManager(stateDirectory: stateDirectory)
        let uaf = UAFManager(stateDirectory: stateDirectory)
        _ = uaf.addIdentifier("PCC_OPERATOR", description: "Dispatcher")

        _ = acl.setProtection(ProtectionMask.parse("(S:RWED,O:RWED,G:,W:)"), on: "SECRET.COM")
        _ = acl.setOwner("[1,4]", on: "SECRET.COM")

        let ordinary = PrivilegeMask(authorized: [], enabled: [])
        XCTAssertFalse(acl.hasAccess(.read, to: "SECRET.COM",
                                     userUIC: UAFRecord.UIC(group: 200, member: 7),
                                     identifiers: [], username: "SMITH", privileges: ordinary))

        // An ACE grants what the UIC mask denies.
        XCTAssertTrue(acl.addACE(ACLEntry(identifier: "PCC_OPERATOR", access: [.read]),
                                 to: "SECRET.COM").isSuccess)
        XCTAssertTrue(acl.hasAccess(.read, to: "SECRET.COM",
                                    userUIC: UAFRecord.UIC(group: 200, member: 7),
                                    identifiers: ["PCC_OPERATOR"], username: "SMITH",
                                    privileges: ordinary))
        // ...but only what it grants.
        XCTAssertFalse(acl.hasAccess(.write, to: "SECRET.COM",
                                     userUIC: UAFRecord.UIC(group: 200, member: 7),
                                     identifiers: ["PCC_OPERATOR"], username: "SMITH",
                                     privileges: ordinary))
        // BYPASS overrides everything.
        XCTAssertTrue(acl.hasAccess(.write, to: "SECRET.COM",
                                    userUIC: UAFRecord.UIC(group: 200, member: 7),
                                    identifiers: [], username: "SMITH",
                                    privileges: PrivilegeMask(authorized: [.bypass],
                                                              enabled: [.bypass])))

        XCTAssertTrue(acl.formatSecurity("SECRET.COM", ownerName: "SYSTEM")
                        .contains("IDENTIFIER=PCC_OPERATOR"))
    }

    func testACEParsing() {
        let entry = ACLEntry.parse("(IDENTIFIER=PCC_OPERATOR,ACCESS=READ+WRITE)")
        XCTAssertEqual(entry?.identifier, "PCC_OPERATOR")
        XCTAssertEqual(entry?.access, [.read, .write])
        XCTAssertEqual(entry?.description, "(IDENTIFIER=PCC_OPERATOR,ACCESS=READ+WRITE)")
    }

    // MARK: -- SYSGEN

    func testSysgenParameterRangeChecking() {
        let sysgen = SysgenParameters(stateDirectory: stateDirectory)
        XCTAssertNotNil(sysgen.parameter("GBLPAGES"))
        XCTAssertTrue(sysgen.set("GBLPAGES", to: 40_000).isSuccess)
        XCTAssertEqual(sysgen.parameter("GBLPAGES")?.current, 40_000)
        XCTAssertFalse(sysgen.set("GBLPAGES", to: 1).isSuccess, "below the minimum")
        XCTAssertTrue(sysgen.useDefaults().isSuccess)
        XCTAssertEqual(sysgen.parameter("GBLPAGES")?.current, 32_768)
    }

    func testSysmanSubshell() {
        let sysgen = SysgenParameters(stateDirectory: stateDirectory)
        let queues = QueueManager(stateDirectory: stateDirectory, node: "TSTND1")
        let cluster = ClusterManager(host: host)
        let sysman = SysmanUtility(host: host, sysgen: sysgen, queues: queues, cluster: cluster)

        XCTAssertTrue(sysman.enter().contains("SYSMAN"))
        XCTAssertTrue(sysman.handle(line: "SHOW PARAMETER GBLPAGES").contains("GBLPAGES"))
        XCTAssertTrue(sysman.handle(line: "SET PARAMETER GBLPAGES=40000").contains("%SYSMAN-I-PARSET"))
        XCTAssertEqual(sysgen.parameter("GBLPAGES")?.current, 40_000)
        XCTAssertTrue(sysman.handle(line: "SHOW CONFIGURATION").contains("Node name"))
        XCTAssertTrue(sysman.handle(line: "SET QUEUE SYS$BATCH/STOP").contains("stopped"))
        XCTAssertTrue(sysman.handle(line: "BOGUS").contains("%SYSMAN-E-INVVERB"))

        sysman.commandRunner = { "ran: \($0)\n" }
        XCTAssertTrue(sysman.handle(line: "DO SHOW TIME").contains("ran: SHOW TIME"))

        XCTAssertTrue(sysman.handle(line: "EXIT").contains("%SYSMAN-I-NORMAL"))
        XCTAssertFalse(sysman.isActive)
    }

    // MARK: -- sessions and accounting

    func testSessionTracking() {
        let sessions = SessionTracker(stateDirectory: stateDirectory)
        let id = sessions.register(username: "TESTER", processID: "00000420",
                                   terminal: "VTA1:", node: "TSTND1")
        XCTAssertEqual(sessions.sessions().count, 1)
        XCTAssertTrue(sessions.formatShowUsers(node: "TSTND1").contains("TESTER"))
        sessions.unregister(id)
        XCTAssertTrue(sessions.sessions().isEmpty)
    }

    func testAccountingJournal() {
        let accounting = AccountingManager(stateDirectory: stateDirectory)
        accounting.append(AccountingManager.Record(type: .login,
                                                   username: "TESTER",
                                                   processID: "00000420",
                                                   terminal: "VTA1:",
                                                   node: "TSTND1",
                                                   startTime: Date().addingTimeInterval(-60)))
        XCTAssertEqual(accounting.records().count, 1)
        XCTAssertEqual(accounting.records(username: "NOBODY").count, 0)
        XCTAssertTrue(accounting.formatReport(node: "TSTND1").contains("TESTER"))
        XCTAssertTrue(accounting.formatSummaryByUser(node: "TSTND1").contains("TESTER"))
    }

    // MARK: -- persistence

    func testStateSurvivesANewManagerInstance() {
        let first = UAFManager(stateDirectory: stateDirectory)
        _ = first.createUser("PERSIST", password: "Corridor7")
        let second = UAFManager(stateDirectory: stateDirectory)
        XCTAssertNotNil(second.user("PERSIST"))
    }
}
