import DCLixKit
import Foundation

/// A minimal DCL prompt over DCLixKit, so the package can be exercised
/// without either app: `swift run dclix-repl`.
///
/// It is deliberately not a DCL engine -- it implements nothing itself.
/// Every line goes to `DCLix.handle`, and anything DCLix doesn't own gets
/// the same `%DCL-W-IVVERB` a real CLI would print. That makes it a
/// useful check that the package really is self-contained.
@MainActor
func runREPL() {
    let host = InMemoryDCLixHost(user: ProcessInfo.processInfo.environment["USER"]?.uppercased()
                                    ?? "SYSTEM",
                                 node: "DCLIX1")
    // `dclix-repl --fr` starts in French; `SET LANGUAGE` flips it live.
    if CommandLine.arguments.contains("--fr") { host.dclixLanguage = .fr }
    seedSamplePrograms(into: host)

    let dclix = DCLix(host: host)
    dclix.commandRunner = { line in
        if case .output(let text) = dclix.handle(line) { return text }
        return "%DCL-W-IVVERB, unrecognized command verb - check validity and spelling\n"
    }

    print("DCLix Swift shell -- \(host.dclixOperatingSystemTitle) "
          + "\(host.dclixOperatingSystemVersion) on node \(host.dclixNodeName)")
    print("Type HELP for what this package adds, EXIT to leave.")
    print("")

    var prompt = "$ "
    while true {
        FileHandle.standardOutput.write(Data(prompt.utf8))
        guard let line = readLine(strippingNewline: true) else { break }

        if dclix.isSubshellActive {
            let text = dclix.handleSubshellLine(line)
            if !text.isEmpty { print(text, terminator: text.hasSuffix("\n") ? "" : "\n") }
            prompt = dclix.prompt ?? "$ "
            continue
        }

        let trimmed = line.trimmingCharacters(in: .whitespaces).uppercased()
        if trimmed == "EXIT" || trimmed == "LOGOUT" || trimmed == "QUIT" { break }
        if trimmed.isEmpty { continue }
        if trimmed == "HELP" || trimmed == "HELP DCLIX" {
            print(DCLix.helpText())
            continue
        }
        if trimmed.hasPrefix("SET LANGUAGE") {
            host.dclixLanguage = trimmed.contains("FR") ? .fr : .en
            print("%SET-I-LANGUAGE, \(host.dclixLanguage.displayName)")
            continue
        }
        if trimmed.hasPrefix("SHOW ") {
            let command = DCLixCommand.parse(line)
            if let text = dclix.handleShow(command) {
                print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
                continue
            }
        }
        if trimmed.hasPrefix("SET ") {
            let command = DCLixCommand.parse(line)
            if let text = dclix.handleSet(command) {
                print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
                continue
            }
        }
        if trimmed.hasPrefix("DIRECTORY") || trimmed == "DIR" {
            for entry in host.dclixListFiles() {
                print("  \(entry.name);\(entry.version)   \(entry.bytes) bytes")
            }
            continue
        }
        if trimmed.hasPrefix("TYPE ") {
            let name = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            print(host.dclixReadFile(named: name) ?? "%TYPE-E-OPENIN, file not found")
            continue
        }

        switch dclix.handle(line) {
        case .output(let text):
            print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
        case .enteredSubshell(let banner, let newPrompt):
            print(banner, terminator: banner.hasSuffix("\n") ? "" : "\n")
            prompt = newPrompt
        case .enteredFullScreen(let raw):
            // A terminal-less REPL can't drive a DECforms panel; report
            // what would have happened and close it again.
            _ = raw
            let closing = dclix.abort()
            print("%SYSMGR-I-NOTERM, DECforms panels need a VT terminal "
                  + "-- use AUTHORIZE/INTERFACE=CHARACTER or SYSMAN here")
            if !closing.message.isEmpty { print(closing.message, terminator: "") }
        case .notHandled:
            print("%DCL-W-IVVERB, unrecognized command verb - check validity and spelling")
            print("   \\\(trimmed.split(separator: " ").first.map(String.init) ?? "")\\")
        }
        prompt = dclix.prompt ?? "$ "
    }
    print("\n  \(host.dclixUserName)       logged out at \(VMSTime.stamp(Date()))")
}

/// A short sample in several languages, so `swift run dclix-repl` has
/// something to compile the moment it starts.
@MainActor
func seedSamplePrograms(into host: InMemoryDCLixHost) {
    host.dclixWriteFile(named: "HELLO.FOR", body: """
          PROGRAM HELLO
          INTEGER I
          PRINT *, 'Hello from VAX FORTRAN'
          DO 10 I = 1, 3
             PRINT *, 'Iteration', I
    10    CONTINUE
          END
    """)
    host.dclixWriteFile(named: "HELLO.BAS", body: """
    10 PRINT "Hello from VAX BASIC"
    20 FOR I = 1 TO 3
    30 PRINT "  Iteration"; I
    40 NEXT I
    50 END
    """)
    host.dclixWriteFile(named: "HELLO.C", body: """
    #include <stdio.h>
    int main(void) {
        printf("Hello from VAX C\\n");
        for (int i = 1; i <= 3; i++) {
            printf("  Iteration %d\\n", i);
        }
        return 0;
    }
    """)
    host.dclixWriteFile(named: "HELLO.COB", body: """
           IDENTIFICATION DIVISION.
           PROGRAM-ID. HELLO.
           DATA DIVISION.
           WORKING-STORAGE SECTION.
           01 GREETING PIC X(24) VALUE "Hello from VAX COBOL".
           01 COUNTER  PIC 9(2) VALUE 0.
           PROCEDURE DIVISION.
           MAIN.
               DISPLAY GREETING.
               PERFORM 3 TIMES
                   ADD 1 TO COUNTER
                   DISPLAY "  Iteration " COUNTER
               END-PERFORM.
               STOP RUN.
    """)
    host.dclixWriteFile(named: "HELLO.PAS", body: """
    PROGRAM Hello;
    VAR i : INTEGER;
    BEGIN
      WRITELN('Hello from VAX Pascal');
      FOR i := 1 TO 3 DO
        WRITELN('  Iteration ', i);
    END.
    """)
}

// Top-level code in main.swift runs on the main thread but isn't
// implicitly main-actor isolated, so state the fact rather than hop.
MainActor.assumeIsolated { runREPL() }
