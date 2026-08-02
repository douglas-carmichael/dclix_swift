import XCTest
@testable import DCLixKit

/// The command surface, the DECforms panels, the file system and the
/// lexical functions -- everything a host engine touches.
@MainActor
final class FacadeTests: XCTestCase {

    private var host: InMemoryDCLixHost!
    private var dclix: DCLix!
    private var stateDirectory: URL!

    override func setUp() {
        super.setUp()
        PasswordHash.defaultIterations = 1_000
        stateDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("dclixkit-facade-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        host = InMemoryDCLixHost(user: "TESTER", node: "TSTND1", stateDirectory: stateDirectory)
        dclix = DCLix(host: host)
    }

    override func tearDown() {
        PasswordHash.defaultIterations = 60_000
        try? FileManager.default.removeItem(at: stateDirectory)
        super.tearDown()
    }

    // MARK: -- dispatch

    /// The load-bearing rule: DCLix must not shadow anything the host's
    /// own engine implements.
    func testHostVerbsAreNotIntercepted() {
        for verb in ["SHOW", "SET", "DIRECTORY", "TYPE", "COPY", "DELETE", "MONITOR",
                     "MAIL", "EDIT", "SUBMIT", "RUN", "APPCP", "LPDCP", "DIAGNOSE",
                     "START", "STOP", "OPEN", "CLOSE", "HELP", "LOGOUT", "SPAWN"] {
            XCTAssertEqual(dclix.handle("\(verb) SOMETHING"), .notHandled,
                           "\(verb) belongs to the host engine")
        }
    }

    func testLanguageVerbsAreHandled() {
        host.dclixWriteFile(named: "T.BAS", body: "10 PRINT \"OK\"\n20 END\n")
        guard case .output(let text) = dclix.handle("BASIC T.BAS") else {
            return XCTFail("BASIC must be handled")
        }
        XCTAssertTrue(text.contains("OK"))
    }

    func testLanguageVerbWithoutAFileReportsMissingParameter() {
        guard case .output(let text) = dclix.handle("FORTRAN") else {
            return XCTFail("FORTRAN must be handled")
        }
        XCTAssertTrue(text.contains("%FORTRAN-E-MISSINGPARAM"))
    }

    func testDryRunNeverTakesOverTheTerminal() {
        host.dclixIsDryRun = true
        guard case .output(let sysman) = dclix.handle("SYSMAN") else {
            return XCTFail("SYSMAN must be handled")
        }
        XCTAssertTrue(sysman.contains("DRYRUN"))
        XCTAssertFalse(dclix.isCapturingInput)

        guard case .output(let authorize) = dclix.handle("AUTHORIZE") else {
            return XCTFail("AUTHORIZE must be handled")
        }
        XCTAssertTrue(authorize.contains("DRYRUN"))
        XCTAssertFalse(dclix.isCapturingInput)
    }

    func testSysmanSubshellRouting() {
        guard case .enteredSubshell(let banner, let prompt) = dclix.handle("SYSMAN") else {
            return XCTFail("SYSMAN must open a subshell")
        }
        XCTAssertTrue(banner.contains("SYSMAN"))
        XCTAssertEqual(prompt, "SYSMAN> ")
        XCTAssertTrue(dclix.isSubshellActive)
        XCTAssertEqual(dclix.prompt, "SYSMAN> ")

        XCTAssertTrue(dclix.handleSubshellLine("SHOW PARAMETER GBLPAGES").contains("GBLPAGES"))
        XCTAssertTrue(dclix.handleSubshellLine("EXIT").contains("%SYSMAN-I-NORMAL"))
        XCTAssertFalse(dclix.isSubshellActive)
        XCTAssertNil(dclix.prompt)
    }

    func testAuthorizeOneShotFormRunsWithoutASubshell() {
        guard case .output(let text) = dclix.handle("UAF ADD BROWN /PASSWORD=Corridor7") else {
            return XCTFail("UAF with a command must run inline")
        }
        XCTAssertTrue(text.contains("%UAF-I-ADDMSG"))
        XCTAssertFalse(dclix.isCapturingInput)
        XCTAssertNotNil(dclix.services.uaf.user("BROWN"))
    }

    func testAuthorizeCharacterInterfaceOpensTheSubshell() {
        guard case .enteredSubshell(_, let prompt) =
                dclix.handle("AUTHORIZE/INTERFACE=CHARACTER") else {
            return XCTFail("AUTHORIZE/INTERFACE=CHARACTER must open a subshell")
        }
        XCTAssertEqual(prompt, "UAF> ")
        _ = dclix.handleSubshellLine("EXIT")
    }

    func testAuthorizeOpensADECFormsPanelByDefault() {
        guard case .enteredFullScreen(let raw) = dclix.handle("AUTHORIZE") else {
            return XCTFail("AUTHORIZE must open the DECforms panel")
        }
        XCTAssertTrue(dclix.isFullScreenActive)
        XCTAssertTrue(raw.hasPrefix(DECFormsPanel.enterAlternateScreen))
        XCTAssertTrue(raw.contains("AUTHORIZE"))
        _ = dclix.abort()
        XCTAssertFalse(dclix.isFullScreenActive)
    }

    // MARK: -- SHOW / SET supplements

    func testShowSupplements() {
        func show(_ line: String) -> String? {
            dclix.handleShow(DCLixCommand.parse(line))
        }
        // The VSI SHOW CLUSTER display: SYSTEMS + MEMBERS class blocks.
        XCTAssertTrue(show("SHOW CLUSTER")?.contains("View of Cluster") == true)
        XCTAssertTrue(show("SHOW CLUSTER")?.contains("SYSTEMS") == true)
        XCTAssertTrue(show("SHOW QUEUE")?.contains("SYS$BATCH") == true)
        // The VSI SHOW USERS layout.
        XCTAssertTrue(show("SHOW USERS")?.contains("OpenVMS User Processes") == true)
        XCTAssertTrue(show("SHOW SECURITY LOGIN.COM")?.contains("Protection") == true)
        XCTAssertTrue(show("SHOW PRIVILEGES")?.contains("Process privileges") == true)
        // Keywords the host owns must fall through.
        XCTAssertNil(show("SHOW UNITS"))
        XCTAssertNil(show("SHOW TIME"))
        XCTAssertNil(show("SHOW SYSTEM"))
    }

    func testSetSupplements() {
        func set(_ line: String) -> String? {
            dclix.handleSet(DCLixCommand.parse(line))
        }
        XCTAssertTrue(set("SET SECURITY/PROTECTION=(S:RWED,O:RWED,G:RE,W:) T.COM")?
                        .contains("%SET-I-PROTECTION") == true)
        XCTAssertTrue(set("SET QUEUE SYS$BATCH/STOP")?.contains("stopped") == true)
        XCTAssertTrue(set("SET QUEUE SYS$BATCH/START")?.contains("started") == true)
        XCTAssertNil(set("SET LINE /SERVICE=ON"))
        XCTAssertNil(set("SET TERMINAL/WIDTH=132"))
    }

    func testSetProcessPrivilegeRefusesUnauthorised() {
        dclix.services.privileges = PrivilegeMask(authorized: [.tmpmbx], enabled: [.tmpmbx])
        let refused = dclix.handleSet(DCLixCommand.parse("SET PROCESS/PRIVILEGE=CMKRNL"))
        XCTAssertTrue(refused?.contains("%SYSTEM-F-NOPRIV") == true)
        let granted = dclix.handleSet(DCLixCommand.parse("SET PROCESS/PRIVILEGE=TMPMBX"))
        XCTAssertTrue(granted?.contains("%SET-I-PRVENA") == true)
    }

    // MARK: -- DECforms

    func testDECFormsPanelGeometry() {
        var panel = DECFormsPanel(width: 78)
        panel.title("TEST FORM", subtitle: "subtitle")
        panel.line("body")
        panel.bottom()
        let rendered = panel.render()

        XCTAssertTrue(rendered.hasPrefix("\u{1B}[0m"), "must reset SGR first")
        XCTAssertTrue(rendered.contains("\u{1B}[1;1H"), "rows are positioned with CUP")
        XCTAssertTrue(rendered.contains("\u{1B}[7m"), "the title bar is reverse video")
        XCTAssertTrue(rendered.hasSuffix("\u{1B}[J"), "must erase below the last row")
        XCTAssertFalse(rendered.contains("\n"), "no newline may scroll the viewport")

        // Every painted row is exactly `width` display columns wide.
        // Rows are separated by their CUP prefix, so split on that and
        // strip the SGR pairs before counting.
        // Strip the SGR pairs first -- they sit *inside* a row, so
        // splitting before removing them would fragment it.
        let plain = rendered
            .replacingOccurrences(of: "\u{1B}[7m", with: "")
            .replacingOccurrences(of: "\u{1B}[27m", with: "")
            .replacingOccurrences(of: "\u{1B}[0m", with: "")
        let rows = plain
            .components(separatedBy: "\u{1B}[")
            .compactMap { chunk -> String? in
                guard let cup = chunk.firstIndex(of: "H") else { return nil }
                let body = String(chunk[chunk.index(after: cup)...])
                return body.isEmpty ? nil : body
            }
            .filter { $0.contains("│") || $0.contains("─") }
        XCTAssertFalse(rows.isEmpty)
        for row in rows {
            XCTAssertEqual(row.count, 78, "row is not 78 columns: \(row)")
        }
    }

    func testDECFormsKeyDecoding() {
        XCTAssertEqual(DECFormsKey.decode([0x1B, 0x5B, 0x41]), [.up])
        XCTAssertEqual(DECFormsKey.decode([0x1B, 0x5B, 0x42]), [.down])
        XCTAssertEqual(DECFormsKey.decode([0x1B, 0x1B]), [.exit])
        XCTAssertEqual(DECFormsKey.decode([0x19]), [.exit])          // Ctrl/Y
        XCTAssertEqual(DECFormsKey.decode([0x1A]), [.exit])          // Ctrl/Z
        XCTAssertEqual(DECFormsKey.decode([0x0D]), [.enter])
        XCTAssertEqual(DECFormsKey.decode([0x7F]), [.backspace])
        XCTAssertEqual(DECFormsKey.decode([0x15]), [.clearField])
        XCTAssertEqual(DECFormsKey.decode([0x1B, 0x4F, 0x51]), [.function(2)])
        XCTAssertEqual(DECFormsKey.decode(Array("AB".utf8)), [.character("A"), .character("B")])
        // A batched run of arrows (a held key over telnet) must all arrive.
        XCTAssertEqual(DECFormsKey.decode([0x1B, 0x5B, 0x42, 0x1B, 0x5B, 0x42]), [.down, .down])
    }

    func testSystemManagementMenuNavigates() {
        let menu = SystemManagementMenu(host: host, services: dclix.services)
        let session = DECFormsSession(root: menu, width: 78)
        XCTAssertTrue(session.start().contains("SYSTEM MANAGEMENT UTILITIES"))

        // Down, then RETURN, opens the second entry (SYSGEN).
        _ = session.handle(bytes: [0x1B, 0x5B, 0x42])
        let opened = session.handle(bytes: [0x0D])
        XCTAssertTrue(opened.output.contains("SYSGEN"))
        XCTAssertFalse(opened.finished)

        // Ctrl/Z pops back to the menu, a second one leaves.
        let popped = session.handle(bytes: [0x1A])
        XCTAssertFalse(popped.finished)
        XCTAssertTrue(popped.output.contains("SYSTEM MANAGEMENT UTILITIES"))
        let closed = session.handle(bytes: [0x1A])
        XCTAssertTrue(closed.finished)
        XCTAssertEqual(closed.output, DECFormsPanel.exitAlternateScreen)
    }

    func testAuthorizeFormFiltersAndActs() {
        _ = dclix.services.uaf.createUser("BROWN", password: "Corridor7")
        let form = AuthorizeForm(host: host, uaf: dclix.services.uaf)
        XCTAssertTrue(form.render(width: 78).contains("BROWN"))

        // Type-to-find narrows the list.
        _ = form.handle(keys: [.character("B"), .character("R")])
        XCTAssertEqual(form.filteredItems().count, 1)
        XCTAssertEqual(form.selectedItem?.key, "BROWN")

        // PF2 toggles DISUSER on the selected account.
        _ = form.handle(keys: [.function(2)])
        XCTAssertTrue(dclix.services.uaf.user("BROWN")?.flags.contains("DISUSER") == true)
        _ = form.handle(keys: [.function(2)])
        XCTAssertFalse(dclix.services.uaf.user("BROWN")?.flags.contains("DISUSER") == true)

        // Ctrl/U clears the find field.
        _ = form.handle(keys: [.clearField])
        XCTAssertTrue(form.filteredItems().count > 1)
    }

    func testSysgenFormEditsAValue() {
        let form = SysgenForm(host: host, sysgen: dclix.services.sysgen)
        // Find GBLPAGES, open its value field, type a new value, commit.
        _ = form.handle(keys: Array("GBLPAGES").map { DECFormsKey.character($0) })
        XCTAssertEqual(form.selectedItem?.key, "GBLPAGES")
        _ = form.handle(keys: [.enter])
        _ = form.handle(keys: [.clearField])
        _ = form.handle(keys: Array("40000").map { DECFormsKey.character($0) })
        _ = form.handle(keys: [.enter])
        XCTAssertEqual(dclix.services.sysgen.parameter("GBLPAGES")?.current, 40_000)
    }

    // MARK: -- file system

    func testVMSFileSpecParsing() {
        let spec = VMSFileSpec("VMSSIM::APP$ROOT:[CONTROL.ZC]STARTUP.COM;3")
        XCTAssertEqual(spec.node, "VMSSIM")
        XCTAssertEqual(spec.device, "APP$ROOT")
        XCTAssertEqual(spec.directory, "CONTROL.ZC")
        XCTAssertEqual(spec.name, "STARTUP")
        XCTAssertEqual(spec.type, "COM")
        XCTAssertEqual(spec.version, 3)
        XCTAssertEqual(spec.fileName, "STARTUP.COM")
        XCTAssertEqual(spec.fullSpecification, "VMSSIM::APP$ROOT:[CONTROL.ZC]STARTUP.COM;3")

        XCTAssertEqual(VMSFileSpec.canonicalName("startup"), "STARTUP")
        XCTAssertEqual(VMSFileSpec.canonicalName("startup", defaultType: "COM"), "STARTUP.COM")
        XCTAssertEqual(VMSFileSpec.canonicalName("[DIR]FOO.BAR;2"), "FOO.BAR")
    }

    func testWildcardMatching() {
        XCTAssertTrue(VMSFileSpec.matches(name: "STARTUP", pattern: "*"))
        XCTAssertTrue(VMSFileSpec.matches(name: "STARTUP", pattern: "START*"))
        XCTAssertTrue(VMSFileSpec.matches(name: "TP1", pattern: "TP%"))
        XCTAssertFalse(VMSFileSpec.matches(name: "TP10", pattern: "TP%"))
        XCTAssertFalse(VMSFileSpec.matches(name: "STARTUP", pattern: "LOGIN"))
    }

    func testFileVersionsAndPurge() {
        let files = DCLixFileSystem(host: host)
        XCTAssertEqual(files.createNewVersion("T.COM", body: "one"), 1)
        XCTAssertEqual(files.createNewVersion("T.COM", body: "two"), 2)
        XCTAssertEqual(files.createNewVersion("T.COM", body: "three"), 3)

        XCTAssertEqual(files.read("T.COM"), "three", "a bare name means the latest version")
        XCTAssertEqual(files.read("T.COM;1"), "one")
        XCTAssertEqual(files.existingVersions(of: "T.COM").count, 3)

        XCTAssertEqual(files.purge("T.COM"), 2)
        XCTAssertEqual(files.existingVersions(of: "T.COM").count, 1)
        XCTAssertEqual(files.read("T.COM"), "three")
    }

    // MARK: -- lexical functions

    func testLexicalFunctions() {
        let lexicals = dclix.lexicals

        XCTAssertEqual(lexicals.evaluate(name: "F$ELEMENT", arguments: ["1", "\",\"", "\"a,b,c\""]), "b")
        XCTAssertEqual(lexicals.evaluate(name: "F$ELEMENT", arguments: ["9", "\",\"", "\"a,b,c\""]), ",")
        XCTAssertEqual(lexicals.evaluate(name: "F$DIRECTORY", arguments: []), "[TESTER]")
        XCTAssertEqual(lexicals.evaluate(name: "F$GETSYI", arguments: ["\"NODENAME\""]), "TSTND1")
        XCTAssertEqual(lexicals.evaluate(name: "F$GETJPI", arguments: ["\"\"", "\"TERMINAL\""]), "VTA1:")
        XCTAssertEqual(lexicals.evaluate(name: "F$PARSE",
                                         arguments: ["\"FOO\"", "\".COM\"", "\"\"", "\"TYPE\""]), ".COM")
        XCTAssertEqual(lexicals.evaluate(name: "F$EXIST", arguments: ["\"NOSUCH.COM\""]), "0")
        XCTAssertEqual(lexicals.evaluate(name: "F$FAO",
                                         arguments: ["\"entry !SL of !SL\"", "3", "9"]),
                       "entry 3 of 9")
        // Names the host already owns must be declined.
        XCTAssertNil(lexicals.evaluate(name: "F$TIME", arguments: []))
        XCTAssertNil(lexicals.evaluate(name: "F$EXTRACT", arguments: ["0", "3", "\"abc\""]))
    }

    func testLexicalExpansionInAString() {
        host.dclixWriteFile(named: "T.COM", body: "$ EXIT\n")
        let expanded = dclix.lexicals.expand(in: "node is F$GETSYI(\"NODENAME\") today")
        XCTAssertEqual(expanded, "node is TSTND1 today")
        // An unsupported name is left for the host to resolve.
        XCTAssertEqual(dclix.lexicals.expand(in: "at F$TIME()"), "at F$TIME()")
    }

    // MARK: -- command parsing

    func testCommandParsing() {
        let command = DCLixCommand.parse("SET SECURITY/PROTECTION=(S:RWED,O:RWED)/OWNER=[1,4] FOO.COM")
        XCTAssertEqual(command.verb, "SET")
        XCTAssertEqual(command.parameters, ["SECURITY", "FOO.COM"])
        XCTAssertEqual(command.qualifierValue("PROTECTION", min: 4), "(S:RWED,O:RWED)")
        XCTAssertEqual(command.qualifierValue("OWNER", min: 3), "[1,4]")
        // Lookups pass the canonical name; the abbreviation is what the
        // operator typed, so `/PROT=...` also resolves here.
        XCTAssertTrue(command.hasQualifier("PROTECTION", min: 4))
        XCTAssertFalse(command.hasQualifier("PROMPT", min: 4))
        let abbreviated = DCLixCommand.parse("SET SECURITY/PROT=(S:RWED) FOO.COM")
        XCTAssertTrue(abbreviated.hasQualifier("PROTECTION", min: 4))
    }

    func testPasswordQualifiersKeepTheirCase() {
        let command = DCLixCommand.parse("ADD SMITH /PASSWORD=CorridorSeven")
        XCTAssertEqual(command.qualifierValue("PASSWORD", min: 3), "CorridorSeven")
    }

    func testQuotedParametersAreNotMinedForQualifiers() {
        let command = DCLixCommand.parse("WRITE SYS$OUTPUT \"speed /TIRE=3 now\"")
        XCTAssertEqual(command.parameters.last, "speed /TIRE=3 now")
        XCTAssertFalse(command.hasQualifier("TIRE", min: 3))
    }

    // MARK: -- status values

    func testStatusRendering() {
        let status = DCLixStatus.error("UAF", "NOSUCHNAM", "no such user - SMITH")
        XCTAssertEqual(status.message, "%UAF-E-NOSUCHNAM, no such user - SMITH\n")
        XCTAssertFalse(status.isSuccess)
        XCTAssertTrue(DCLixStatus.info("UAF", "MDFYMSG", "updated").isSuccess)
        XCTAssertTrue(DCLixStatus.noPrivilege("INITIALIZE").message.contains("%SYSTEM-F-NOPRIV"))
        // The condition value is stable for a given facility/identifier.
        XCTAssertEqual(status.conditionValue,
                       DCLixStatus.error("UAF", "NOSUCHNAM", "different text").conditionValue)
    }

    // MARK: -- VMS time

    func testVMSTimeFormatting() {
        let date = Date(timeIntervalSince1970: 1_752_744_843)
        XCTAssertTrue(VMSTime.stamp(date).contains("-JUL-2025"))
        XCTAssertEqual(VMSTime.delta(3_723), "  0 01:02:03")
        XCTAssertEqual(VMSTime.parseDelta("0 01:02:03"), nil)
        XCTAssertEqual(VMSTime.parseDelta("01:02:03"), 3_723)
        XCTAssertEqual(VMSTime.parseDelta("2-00:00:00"), 172_800)
        XCTAssertNil(VMSTime.parseDelta("not a time"))
    }

    // MARK: -- expressions

    func testSafeExpressionParser() {
        let parser = SafeExpressionParser()
        XCTAssertEqual(parser.evaluateNumber("2 + 3 * 4"), 14)
        XCTAssertEqual(parser.evaluateNumber("(2 + 3) * 4"), 20)
        XCTAssertEqual(parser.evaluateNumber("2 ** 10"), 1_024)
        XCTAssertEqual(parser.evaluateNumber("7 / 0"), 0, "divide by zero yields 0, as DCLix does")
        XCTAssertEqual(parser.evaluateNumber("2 ** 1000"), 0, "the exponent is capped")
        XCTAssertEqual(parser.evaluateNumber("X + 1", variables: ["X": .number(41)]), 42)
        XCTAssertEqual(parser.evaluateNumber("UNKNOWN + 1"), 1, "undefined names are zero")
        XCTAssertTrue(parser.evaluateCondition("3 .GT. 2"))
        XCTAssertTrue(parser.evaluateCondition("\"abc\" .EQS. \"abc\""))
        XCTAssertFalse(parser.evaluateCondition("1 .AND. 0"))
        XCTAssertEqual(parser.evaluate("ABS(-5)").doubleValue, 5)
        XCTAssertEqual(parser.evaluate("MOD(7, 3)").doubleValue, 1)
    }

    // MARK: -- HELP

    func testHelpMentionsEveryAddedVerb() {
        let help = DCLix.helpText()
        for verb in LanguageCatalog.entries.map(\.verb) {
            XCTAssertTrue(help.contains(verb), "HELP must list \(verb)")
        }
        XCTAssertTrue(DCLix.addedVerbs.contains("SYSMAN"))
        XCTAssertTrue(DCLix.addedVerbs.contains("AUTHORIZE"))
        XCTAssertEqual(Set(DCLix.addedVerbs).count, DCLix.addedVerbs.count, "no duplicates")
    }
}
