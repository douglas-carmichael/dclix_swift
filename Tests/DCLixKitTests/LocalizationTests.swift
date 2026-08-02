import XCTest
@testable import DCLixKit

/// EN/FR coverage.
///
/// The rule these tests enforce is the one a bilingual host states in its own
/// string table: in FR mode no English prose appears, and in EN mode no
/// French does -- but *identifiers* are language-neutral and identical in
/// both. So `%UAF-I-ADDMSG,` , `GBLPAGES`, `SYS$BATCH`, `TMPMBX`,
/// `SHOW CLUSTER` and a VMS date stamp must be byte-identical between the
/// two renderings, while everything a human reads must differ.
@MainActor
final class LocalizationTests: XCTestCase {

    private var host: InMemoryDCLixHost!
    private var dclix: DCLix!
    private var stateDirectory: URL!

    override func setUp() {
        super.setUp()
        PasswordHash.defaultIterations = 1_000
        stateDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("dclixkit-l10n-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        host = InMemoryDCLixHost(user: "TESTER", node: "TSTND1", stateDirectory: stateDirectory)
        dclix = DCLix(host: host)
    }

    override func tearDown() {
        PasswordHash.defaultIterations = 60_000
        DCLixStrings.reset()
        try? FileManager.default.removeItem(at: stateDirectory)
        super.tearDown()
    }

    /// Render `body` once per language.
    private func bothLanguages(_ body: () -> String) -> (en: String, fr: String) {
        host.dclixLanguage = .en
        DCLixStrings.current = .en
        let english = body()
        host.dclixLanguage = .fr
        DCLixStrings.current = .fr
        let french = body()
        host.dclixLanguage = .en
        DCLixStrings.current = .en
        return (english, french)
    }

    // MARK: -- the switch itself

    func testLanguageFollowsTheHostAtEveryEntryPoint() {
        host.dclixLanguage = .fr
        _ = dclix.handleShow(DCLixCommand.parse("SHOW CLUSTER"))
        XCTAssertEqual(DCLixStrings.current, .fr, "handleShow must resync")

        host.dclixLanguage = .en
        _ = dclix.handle("SYSMAN")
        XCTAssertEqual(DCLixStrings.current, .en, "handle must resync")
        _ = dclix.abort()
    }

    // MARK: -- reports

    func testReportsAreFullyTranslated() {
        let cases: [(name: String, render: () -> String)] = [
            ("SHOW CLUSTER",  { self.dclix.handleShow(DCLixCommand.parse("SHOW CLUSTER")) ?? "" }),
            ("SHOW QUEUE",    { self.dclix.handleShow(DCLixCommand.parse("SHOW QUEUE")) ?? "" }),
            ("SHOW USERS",    { self.dclix.handleShow(DCLixCommand.parse("SHOW USERS")) ?? "" }),
            ("SHOW SECURITY", { self.dclix.handleShow(DCLixCommand.parse("SHOW SECURITY T.COM")) ?? "" }),
            ("SHOW PRIVILEGES", { self.dclix.handleShow(DCLixCommand.parse("SHOW PRIVILEGES")) ?? "" }),
            ("UAF record",    { self.dclix.services.uaf.formatUser("TESTER") }),
            ("UAF list",      { self.dclix.services.uaf.formatUserList() }),
            ("HELP",          { DCLix.helpText() }),
            ("LANGUAGES",     { LanguageCatalog.helpText() }),
        ]

        for testCase in cases {
            let (english, french) = bothLanguages(testCase.render)
            XCTAssertFalse(english.isEmpty, "\(testCase.name) produced nothing")
            XCTAssertNotEqual(english, french,
                              "\(testCase.name) is identical in both languages -- untranslated")
            assertNoEnglishProse(in: french, context: testCase.name)
        }
    }

    func testUtilityBannersAndHelpAreTranslated() {
        let (englishBanner, frenchBanner) = bothLanguages {
            SysmanUtility(host: self.host, sysgen: self.dclix.services.sysgen,
                          queues: self.dclix.services.queues,
                          cluster: self.dclix.services.cluster).enter()
        }
        XCTAssertNotEqual(englishBanner, frenchBanner)
        assertNoEnglishProse(in: frenchBanner, context: "SYSMAN banner")

        let (englishHelp, frenchHelp) = bothLanguages {
            SysmanUtility(host: self.host, sysgen: self.dclix.services.sysgen,
                          queues: self.dclix.services.queues,
                          cluster: self.dclix.services.cluster).handle(line: "HELP")
        }
        XCTAssertNotEqual(englishHelp, frenchHelp)
        XCTAssertTrue(frenchHelp.contains("Affichage"), "the SYSMAN help must be in French")

        let (englishUAF, frenchUAF) = bothLanguages {
            AuthorizeUtility(uaf: self.dclix.services.uaf, host: self.host).handle(line: "HELP")
        }
        XCTAssertNotEqual(englishUAF, frenchUAF)
        XCTAssertTrue(frenchUAF.contains("Enregistrements utilisateur"),
                      "the AUTHORIZE help must be in French")
    }

    // MARK: -- DECforms panels

    func testEveryPanelIsTranslated() {
        let panels: [(name: String, make: () -> DECFormsScreen)] = [
            ("menu",       { SystemManagementMenu(host: self.host, services: self.dclix.services) }),
            ("AUTHORIZE",  { AuthorizeForm(host: self.host, uaf: self.dclix.services.uaf) }),
            ("SYSGEN",     { SysgenForm(host: self.host, sysgen: self.dclix.services.sysgen) }),
            ("queues",     { QueueForm(host: self.host, queues: self.dclix.services.queues) }),
            ("cluster",    { ClusterForm(host: self.host, cluster: self.dclix.services.cluster) }),
            ("accounting", { AccountingForm(host: self.host, accounting: self.dclix.services.accounting) }),
            ("security",   { SecurityForm(host: self.host, acl: self.dclix.services.acl,
                                          uaf: self.dclix.services.uaf) }),
            ("users",      { SessionForm(host: self.host, sessions: self.dclix.services.sessions) }),
        ]

        for panel in panels {
            let (english, french) = bothLanguages { panel.make().render(width: 78) }
            XCTAssertNotEqual(english, french, "the \(panel.name) panel is not translated")
            assertNoEnglishProse(in: french, context: "\(panel.name) panel")
            // The frame must stay exactly 78 columns in both languages --
            // a long French label must clip, not overrun the border.
            for text in [english, french] {
                for row in Self.rows(of: text) {
                    XCTAssertEqual(row.count, 78,
                                   "\(panel.name) row is \(row.count) columns: \(row)")
                }
            }
        }
    }

    // MARK: -- interpreters

    func testInterpreterFramingIsTranslated() {
        host.dclixWriteFile(named: "T.BAS", body: "10 PRINT \"HI\"\n20 END\n")
        let context = LanguageContext(fileSystem: DCLixFileSystem(host: host), host: host)
        let (english, french) = bothLanguages {
            LanguageRunner(context: context).run(BasicInterpreter.self, filespec: "T.BAS")
        }
        XCTAssertTrue(english.contains("compiling T.BAS"))
        XCTAssertTrue(french.contains("compilation de T.BAS"))
        XCTAssertTrue(french.contains("exécution de T.BAS"))
        XCTAssertTrue(french.contains("programme terminé"))
        // The facility / identifier prefix is an identifier: unchanged.
        XCTAssertTrue(english.contains("%BASIC-S-COMPILING,"))
        XCTAssertTrue(french.contains("%BASIC-S-COMPILING,"))
        // And the program's own output is the program's, not ours.
        XCTAssertTrue(french.contains("HI"))
    }

    func testInterpreterErrorsAreTranslated() {
        let context = LanguageContext(fileSystem: DCLixFileSystem(host: host), host: host)
        let (english, french) = bothLanguages {
            LanguageRunner(context: context).runSource(CInterpreter.self,
                                                       source: "int notmain(void) { return 0; }",
                                                       displayName: "T.C")
        }
        XCTAssertTrue(english.contains("no main() function found"))
        XCTAssertTrue(french.contains("aucune fonction main() trouvée"))
        XCTAssertTrue(french.contains("%C-E-SYNTAX,"), "the message prefix is an identifier")
    }

    // MARK: -- messages

    func testStatusMessagesKeepTheirPrefixAndTranslateTheirText() {
        let (english, french) = bothLanguages {
            self.dclix.services.uaf.createUser("").message
                + self.dclix.services.queues.stopQueue("NOSUCH$QUEUE").message
                + DCLixStatus.noPrivilege("INITIALIZE").message
                + DCLixStatus.missingParameter("UAF", DCLixStatus.Element.username).message
        }
        for prefix in ["%UAF-E-INVUSER,", "%JBC-W-NOSUCHQUE,",
                       "%SYSTEM-F-NOPRIV,", "%UAF-E-MISSINGPARAM,"] {
            XCTAssertTrue(english.contains(prefix), "missing \(prefix) in EN")
            XCTAssertTrue(french.contains(prefix), "\(prefix) must be language-neutral")
        }
        XCTAssertTrue(french.contains("nom d'utilisateur"))
        XCTAssertTrue(french.contains("privilège insuffisant"))
        XCTAssertFalse(french.contains("insufficient privilege"))
    }

    // MARK: -- identifiers must NOT move

    func testIdentifiersAreLanguageNeutral() {
        // A SYSGEN report: parameter names, numbers and the ACTIVE keyword
        // are identical; only the headings change.
        let (english, french) = bothLanguages {
            SysmanUtility(host: self.host, sysgen: self.dclix.services.sysgen,
                          queues: self.dclix.services.queues,
                          cluster: self.dclix.services.cluster)
                .handle(line: "SHOW PARAMETER GBLPAGES")
        }
        for identifier in ["GBLPAGES", "ACTIVE", "TSTND1", "32768"] {
            XCTAssertTrue(english.contains(identifier), "EN lost \(identifier)")
            XCTAssertTrue(french.contains(identifier), "FR must keep \(identifier)")
        }

        // Privilege names and queue names are identifiers too.
        let (enPriv, frPriv) = bothLanguages {
            Privilege.format([.tmpmbx, .netmbx, .cmkrnl]).joined(separator: "\n")
        }
        XCTAssertEqual(enPriv, frPriv, "privilege names must not translate")

        let (enQueue, frQueue) = bothLanguages {
            self.dclix.services.queues.queues().map(\.name).joined(separator: " ")
        }
        XCTAssertEqual(enQueue, frQueue, "queue names must not translate")

        // A VMS date stamp is a fixed OpenVMS format, not a locale one.
        let stamp = VMSTime.stamp(Date(timeIntervalSince1970: 1_752_744_843))
        XCTAssertTrue(stamp.contains("-JUL-"), "VMS months stay English three-letter codes")
    }

    /// DCL verbs and qualifiers must parse identically in either language.
    func testCommandsParseTheSameInBothLanguages() {
        host.dclixLanguage = .fr
        DCLixStrings.current = .fr
        host.dclixWriteFile(named: "T.BAS", body: "10 PRINT \"OK\"\n20 END\n")
        guard case .output(let french) = dclix.handle("BASIC T.BAS") else {
            return XCTFail("BASIC must be handled in FR mode too")
        }
        XCTAssertTrue(french.contains("OK"))
        XCTAssertNotNil(dclix.handleShow(DCLixCommand.parse("SHOW CLUSTER")),
                        "SHOW CLUSTER must resolve in FR mode")
        XCTAssertNotNil(dclix.handleSet(DCLixCommand.parse("SET QUEUE SYS$BATCH/STOP")),
                        "SET QUEUE must resolve in FR mode")
    }

    // MARK: -- host override

    func testHostTranslationWinsOverThePackage() {
        final class OverridingHost: DCLixHost, DCLixLocalizing {
            let inner: InMemoryDCLixHost
            init(inner: InMemoryDCLixHost) { self.inner = inner }
            var dclixUserName: String { inner.dclixUserName }
            var dclixNodeName: String { inner.dclixNodeName }
            var dclixStateDirectory: URL { inner.dclixStateDirectory }
            var dclixLanguage: DCLixLanguage { inner.dclixLanguage }
            func dclixReadFile(named name: String) -> String? { inner.dclixReadFile(named: name) }
            @discardableResult
            func dclixWriteFile(named name: String, body: String) -> Bool {
                inner.dclixWriteFile(named: name, body: body)
            }
            @discardableResult
            func dclixDeleteFile(named name: String) -> Bool { inner.dclixDeleteFile(named: name) }
            func dclixListFiles() -> [DCLixFileEntry] { inner.dclixListFiles() }
            func dclixLocalized(_ key: String, default fallback: String) -> String {
                key == "form.find" ? "TROUVER :" : fallback
            }
        }
        let overriding = OverridingHost(inner: host)
        let subsystem = DCLix(host: overriding)
        let form = AuthorizeForm(host: overriding, uaf: subsystem.services.uaf)
        XCTAssertTrue(form.render(width: 78).contains("TROUVER :"),
                      "the host's own wording must win")
    }

    // MARK: -- helpers

    /// English words that should never survive into French output. Chosen
    /// to be unambiguous: none is also a French word, a DCL keyword, or an
    /// OpenVMS identifier.
    private static let englishGiveaways = [
        "Username", "Owner", "Node", "Votes", "Uptime", "Status", "Memory",
        "Quorum:", "Healthy", "Interactive Users", "no such", "not found",
        "already exists", "records", "Arrows select", "type to find",
        "System Management", "Select an image", "Parameter Name",
        "Startup File", "Access Control List:", "Total:", "queue ",
        "insufficient", "missing ",
    ]

    private func assertNoEnglishProse(in text: String, context: String,
                                      file: StaticString = #filePath, line: UInt = #line) {
        for word in Self.englishGiveaways where text.contains(word) {
            XCTFail("\(context): untranslated English -- \"\(word)\"", file: file, line: line)
        }
    }

    /// The painted rows of a DECforms frame, with SGR stripped.
    private static func rows(of rendered: String) -> [String] {
        rendered
            .replacingOccurrences(of: "\u{1B}[7m", with: "")
            .replacingOccurrences(of: "\u{1B}[27m", with: "")
            .replacingOccurrences(of: "\u{1B}[0m", with: "")
            .components(separatedBy: "\u{1B}[")
            .compactMap { chunk in
                guard let cup = chunk.firstIndex(of: "H") else { return nil }
                let body = String(chunk[chunk.index(after: cup)...])
                return body.isEmpty ? nil : body
            }
            .filter { $0.contains("│") || $0.contains("─") }
    }
}
