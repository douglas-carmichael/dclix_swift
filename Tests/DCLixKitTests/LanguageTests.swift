import XCTest
@testable import DCLixKit

/// One program per language, each exercising the control flow the tutor
/// subset advertises, so a regression in any interpreter shows up as a
/// wrong line rather than as silence.
final class LanguageTests: XCTestCase {

    private var host: InMemoryDCLixHost!
    private var context: LanguageContext!

    override func setUp() {
        super.setUp()
        host = InMemoryDCLixHost(user: "TESTER", node: "TSTND1")
        context = LanguageContext(fileSystem: DCLixFileSystem(host: host), host: host)
    }

    private func run<Interpreter: LanguageInterpreter>(_ type: Interpreter.Type,
                                                       _ source: String) -> [String] {
        do {
            let interpreter = Interpreter(context: context)
            return try interpreter.run(source: source)
        } catch let error as LanguageError {
            XCTFail("\(Interpreter.languageName) failed: \(error.message)")
            return []
        } catch {
            XCTFail("\(Interpreter.languageName) failed: \(error)")
            return []
        }
    }

    // MARK: -- BASIC

    func testBasicControlFlow() {
        let output = run(BasicInterpreter.self, """
        10 REM sum the first five integers
        20 LET T = 0
        30 FOR I = 1 TO 5
        40   T = T + I
        50 NEXT I
        60 IF T = 15 THEN PRINT "SUM OK"
        70 GOSUB 200
        80 END
        200 PRINT "SUBROUTINE"
        210 RETURN
        """)
        XCTAssertEqual(output, ["SUM OK", "SUBROUTINE"])
    }

    func testBasicArraysAndData() {
        let output = run(BasicInterpreter.self, """
        10 DIM A(3)
        20 DATA 7, 8, 9
        30 FOR I = 1 TO 3
        40   READ A(I)
        50 NEXT I
        60 PRINT A(1) + A(2) + A(3)
        70 END
        """)
        XCTAssertEqual(output.map { $0.trimmingCharacters(in: .whitespaces) }, ["24"])
    }

    /// A loop whose bounds exclude the first iteration must not run once
    /// -- the bug this translation fixes.
    func testBasicEmptyForLoopDoesNotExecute() {
        let output = run(BasicInterpreter.self, """
        10 FOR I = 5 TO 1
        20   PRINT "SHOULD NOT APPEAR"
        30 NEXT I
        40 PRINT "DONE"
        50 END
        """)
        XCTAssertEqual(output, ["DONE"])
    }

    // MARK: -- FORTRAN

    func testFortranDoLoopAndBlockIf() {
        let output = run(FortranInterpreter.self, """
              PROGRAM T
              INTEGER I, TOTAL
              TOTAL = 0
              DO 10 I = 1, 4
                 TOTAL = TOTAL + I
        10    CONTINUE
              IF (TOTAL .EQ. 10) THEN
                 PRINT *, 'TOTAL OK'
              ELSE
                 PRINT *, 'TOTAL WRONG'
              ENDIF
              END
        """)
        XCTAssertEqual(output, ["TOTAL OK"])
    }

    /// The Python falls through an ELSE arm; this must take it.
    func testFortranElseArmIsTaken() {
        let output = run(FortranInterpreter.self, """
              PROGRAM T
              INTEGER N
              N = 1
              IF (N .GT. 5) THEN
                 PRINT *, 'BIG'
              ELSE
                 PRINT *, 'SMALL'
              ENDIF
              END
        """)
        XCTAssertEqual(output, ["SMALL"])
    }

    func testFortranArraysAreOneBased() {
        let output = run(FortranInterpreter.self, """
              PROGRAM T
              INTEGER V(3)
              V(1) = 10
              V(2) = 20
              V(3) = 30
              PRINT *, V(2)
              END
        """)
        XCTAssertEqual(output, ["20"])
    }

    // MARK: -- COBOL

    func testCobolWorkingStorageAndPerform() {
        let output = run(CobolInterpreter.self, """
               IDENTIFICATION DIVISION.
               PROGRAM-ID. T.
               DATA DIVISION.
               WORKING-STORAGE SECTION.
               01 MSG   PIC X(10) VALUE "READY".
               01 TOTAL PIC 9(3) VALUE 0.
               PROCEDURE DIVISION.
               MAIN.
                   DISPLAY MSG.
                   PERFORM 3 TIMES
                       ADD 5 TO TOTAL
                   END-PERFORM.
                   DISPLAY "TOTAL=" TOTAL.
                   STOP RUN.
        """)
        XCTAssertEqual(output, ["READY", "TOTAL=15"])
    }

    /// The Python's PERFORM breaks out of the caller; this must return.
    func testCobolPerformReturnsToTheCaller() {
        let output = run(CobolInterpreter.self, """
               IDENTIFICATION DIVISION.
               PROGRAM-ID. T.
               PROCEDURE DIVISION.
               MAIN.
                   DISPLAY "ONE".
                   PERFORM SECOND.
                   DISPLAY "THREE".
                   STOP RUN.
               SECOND.
                   DISPLAY "TWO".
        """)
        XCTAssertEqual(output, ["ONE", "TWO", "THREE"])
    }

    func testCobolIfElse() {
        let output = run(CobolInterpreter.self, """
               IDENTIFICATION DIVISION.
               PROGRAM-ID. T.
               DATA DIVISION.
               WORKING-STORAGE SECTION.
               01 N PIC 9(2) VALUE 3.
               PROCEDURE DIVISION.
               MAIN.
                   IF N IS GREATER THAN 5
                       DISPLAY "BIG"
                   ELSE
                       DISPLAY "SMALL"
                   END-IF.
                   STOP RUN.
        """)
        XCTAssertEqual(output, ["SMALL"])
    }

    // MARK: -- Pascal

    func testPascalLoopsAndCase() {
        let output = run(PascalInterpreter.self, """
        PROGRAM T;
        VAR i, total : INTEGER;
        BEGIN
          total := 0;
          FOR i := 1 TO 4 DO
            total := total + i;
          WRITELN('TOTAL ', total);
          CASE total OF
            10 : WRITELN('TEN');
            20 : WRITELN('TWENTY')
          END;
          i := 0;
          WHILE i < 2 DO
          BEGIN
            WRITELN('LOOP ', i);
            i := i + 1
          END
        END.
        """)
        XCTAssertEqual(output, ["TOTAL 10", "TEN", "LOOP 0", "LOOP 1"])
    }

    func testPascalRepeatUntil() {
        let output = run(PascalInterpreter.self, """
        PROGRAM T;
        VAR n : INTEGER;
        BEGIN
          n := 0;
          REPEAT
            n := n + 1;
            WRITELN('N=', n)
          UNTIL n >= 3
        END.
        """)
        XCTAssertEqual(output, ["N=1", "N=2", "N=3"])
    }

    // MARK: -- C and C++

    func testCFunctionsAndRecursion() {
        let output = run(CInterpreter.self, """
        int factorial(int n) {
            if (n <= 1) return 1;
            return n * factorial(n - 1);
        }
        int main(void) {
            printf("5! = %d\\n", factorial(5));
            int total = 0;
            for (int i = 1; i <= 4; i++) total += i;
            printf("total=%d\\n", total);
            return 0;
        }
        """)
        XCTAssertEqual(output, ["5! = 120", "total=10"])
    }

    func testCPrintfFormatting() {
        let output = run(CInterpreter.self, """
        int main(void) {
            printf("[%5d][%-5d][%05.1f][%s]\\n", 42, 42, 3.14159, "abc");
            return 0;
        }
        """)
        XCTAssertEqual(output, ["[   42][42   ][003.1][abc]"])
    }

    func testCPlusPlusStreamOutput() {
        let output = run(CPlusPlusInterpreter.self, """
        #include <iostream>
        using namespace std;
        int main() {
            int n = 7;
            cout << "value is " << n << endl;
            return 0;
        }
        """)
        XCTAssertEqual(output, ["value is 7"])
    }

    // MARK: -- Ada, PL/I, CORAL, BLISS

    func testAdaLoopAndIf() {
        let output = run(AdaInterpreter.self, """
        procedure Demo is
           Total : Integer := 0;
        begin
           for I in 1 .. 4 loop
              Total := Total + I;
           end loop;
           Put_Line("Total");
           if Total = 10 then
              Put_Line("TEN");
           else
              Put_Line("OTHER");
           end if;
        end Demo;
        """)
        XCTAssertEqual(output, ["Total", "TEN"])
    }

    func testPL1Assignment() {
        let output = run(PL1Interpreter.self, """
        DEMO: PROCEDURE OPTIONS(MAIN);
           DCL TOTAL FIXED;
           TOTAL = 0;
           DO I = 1 TO 4;
              TOTAL = TOTAL + I;
           END;
           PUT SKIP LIST('TOTAL');
        END DEMO;
        """)
        XCTAssertEqual(output, ["TOTAL"])
    }

    func testCoral66ForLoop() {
        let output = run(Coral66Interpreter.self, """
        PROGRAM DEMO;
        BEGIN
          INTEGER I;
          FOR I := 1 STEP 1 UNTIL 3 DO
            WRITE('TICK');
          END;
        END;
        """)
        XCTAssertEqual(output, ["TICK", "TICK", "TICK"])
    }

    func testBlissRuns() {
        let output = run(BlissInterpreter.self, """
        MODULE DEMO =
        BEGIN
        ROUTINE MAIN =
        BEGIN
            LOCAL N;
            N = 5;
            PRINT('BLISS OK');
        END;
        END
        ELUDOM
        """)
        XCTAssertFalse(output.isEmpty)
    }

    // MARK: -- MUMPS

    func testMumpsSetAndWrite() {
        let output = run(MUMPSInterpreter.self, """
        START
         SET X="HELLO"
         WRITE X,!
         SET Y=$LENGTH(X)
         WRITE Y,!
         SET Z=$PIECE("a,b,c",",",2)
         WRITE Z,!
         QUIT
        """)
        XCTAssertEqual(output, ["HELLO", "5", "b"])
    }

    func testMumpsGlobalsAndOrder() {
        let output = run(MUMPSInterpreter.self, """
        START
         SET ^DATA(1)="one"
         SET ^DATA(2)="two"
         WRITE $GET(^DATA(2)),!
         WRITE $DATA(^DATA(1)),!
         QUIT
        """)
        XCTAssertEqual(output, ["two", "1"])
    }

    // MARK: -- RATFOR

    func testRatforTranslatesAndRuns() {
        let interpreter = RatforInterpreter(context: context)
        let fortran = try? interpreter.translate("""
        # count to three
        i = 1
        while (i <= 3) {
            print *, 'TICK'
            i = i + 1
        }
        """)
        XCTAssertNotNil(fortran)
        XCTAssertTrue(fortran?.contains(".LE.") == true,
                      "relations must be rewritten into FORTRAN form")
        let output = run(RatforInterpreter.self, """
        i = 1
        while (i <= 3) {
            print *, 'TICK'
            i = i + 1
        }
        """)
        XCTAssertEqual(output, ["TICK", "TICK", "TICK"])
    }

    // MARK: -- DIBOL

    func testDibolRecordAndDisplay() {
        let output = run(DibolInterpreter.self, """
        RECORD
          NAME,    A10, "PCC"
          COUNT,   D3,  7
        PROC
          DISPLAY "NAME=", NAME
          DISPLAY "COUNT=", COUNT
          INCR COUNT
          DISPLAY "NEXT=", COUNT
          STOP
        """)
        XCTAssertEqual(output, ["NAME=PCC", "COUNT=7", "NEXT=8"])
    }

    // MARK: -- MACRO

    func testMacro32ArithmeticAndBranch() {
        let output = run(Macro32Interpreter.self, """
        MSG:    .ASCII /MACRO OK/
        START:  MOVL    #3, R0
                ADDL2   #4, R0
                CMPL    R0, #7
                BNEQ    BAD
                $PUTMSG MSG
                $EXIT_S
        BAD:    $EXIT_S
        """)
        XCTAssertEqual(output, ["MACRO OK"])
    }

    func testAlphaMacroThreeOperandForm() {
        let output = run(AlphaMacroInterpreter.self, """
        MSG:    .ASCII /ALPHA OK/
        START:  LDA     R1, #6
                LDA     R2, #7
                ADDQ    R1, R2, R3
                $PUTMSG MSG
                RET
        """)
        XCTAssertEqual(output, ["ALPHA OK"])
    }

    // MARK: -- the catalogue and the sandbox

    func testCatalogueResolvesEveryVerb() {
        XCTAssertEqual(LanguageCatalog.entries.count, 15)
        for entry in LanguageCatalog.entries {
            XCTAssertNotNil(LanguageCatalog.entry(forVerb: entry.verb),
                            "\(entry.verb) must resolve")
        }
        // `C` must not be swallowed by COBOL or CORAL.
        XCTAssertEqual(LanguageCatalog.entry(forVerb: "C")?.verb, "C")
        XCTAssertEqual(LanguageCatalog.entry(forVerb: "COB")?.verb, "COBOL")
        XCTAssertEqual(LanguageCatalog.entry(forVerb: "COR")?.verb, "CORAL")
        XCTAssertNil(LanguageCatalog.entry(forVerb: "ZZZ"))
    }

    func testSecurityScreenBlocksShellEscapes() {
        XCTAssertThrowsError(try CInterpreter.securityCheck("""
        int main(void) { system("rm -rf /"); }
        """))
        XCTAssertThrowsError(try FortranInterpreter.securityCheck("""
              CALL SYSTEM('ls')
        """))
        XCTAssertNoThrow(try CInterpreter.securityCheck("int main(void){return 0;}"))
    }

    func testRunawayLoopHitsTheStatementBudget() {
        context.statementBudget = 5_000
        let interpreter = BasicInterpreter(context: context)
        XCTAssertThrowsError(try interpreter.run(source: """
        10 GOTO 10
        """)) { error in
            guard let languageError = error as? LanguageError else {
                return XCTFail("expected a LanguageError")
            }
            XCTAssertEqual(languageError.kind, .budget)
        }
    }

    func testRunnerFramesOutputWithVMSMessages() {
        host.dclixWriteFile(named: "T.BAS", body: "10 PRINT \"HI\"\n20 END\n")
        let text = LanguageRunner(context: context).run(BasicInterpreter.self, filespec: "T.BAS")
        XCTAssertTrue(text.contains("%BASIC-S-COMPILING, compiling T.BAS"))
        XCTAssertTrue(text.contains("%BASIC-S-EXECUTING"))
        XCTAssertTrue(text.contains("HI"))
        XCTAssertTrue(text.contains("%BASIC-S-COMPLETED"))
    }

    func testMissingSourceReportsFileNotFound() {
        let text = LanguageRunner(context: context).run(FortranInterpreter.self,
                                                        filespec: "NOSUCH.FOR")
        XCTAssertTrue(text.contains("%FORTRAN-E-FILENOTFOUND"))
    }
}

