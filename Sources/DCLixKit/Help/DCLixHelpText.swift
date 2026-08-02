import Foundation

// HELP library source for everything DCLixKit adds, in OpenVMS `.HLP`
// format: a line beginning with a single digit N in column one names a key
// at level N, and the indented lines after it are that key's text. Both
// apps already carry a library in exactly this form and parse it with
// their `HelpLibrary`; the bridge concatenates this onto theirs, so the
// new commands appear in HELP alongside COPY, MOUNT and the host's
// own verbs with no
// change to the reader.
//
// Substitution tokens are resolved by the host's parser:
//   $OSTITLE$    e.g. "VSI OpenVMS"
//   $OSVERSION$  e.g. "V9.2-3"
//   $NODE$       this node's DECnet-style name
//   $USER$       the logged-in user name
//
// LANGUAGE: English only, deliberately. OpenVMS system documentation
// stayed English on French sites, and a host's own help library
// normally follows that. The *interactive* surface
// DCLixKit adds (reports, DECforms panels, messages) is fully bilingual;
// the reference manual is not.

/// The HELP library DCLixKit contributes.
///
/// A separate namespace from `DCLix` because this is pure text with no
/// session state -- a host can read it without touching the main actor,
/// and a build step could emit it to a `.HLP` file for LIBRARIAN.
public enum DCLixHelp {

    /// Merge into the host's own `.HLP` source before parsing:
    ///
    ///     HelpLibrary.parse(
    ///         source: DCLixHelp.source(mergedWith: HelpLibrary.source),
    ///         substitutions: subs)
    ///
    /// Plain concatenation would not do: a host library typically carries level-1
    /// `SHOW`, `SET` and `ACCOUNTING` topics, and a second key of the same
    /// name would appear as a duplicate sibling rather than adding to the
    /// topic that is already there. `mergedWith` folds this library's
    /// subtopics into the host's matching topic and appends the rest, so
    /// `HELP SHOW` lists the host's own subtopics and the new ones
    /// together, in one topic, the way LIBRARIAN would have built it.
    public static func source(mergedWith hostSource: String) -> String {
        /// Split a `.HLP` source into its level-1 sections, preserving
        /// order. A line beginning `1 ` in column one starts a section;
        /// anything before the first such line is a preamble.
        func sections(_ source: String) -> (preamble: [String], keys: [String],
                                            bodies: [String: [String]]) {
            var preamble: [String] = []
            var keys: [String] = []
            var bodies: [String: [String]] = [:]
            var current: String?
            for line in source.components(separatedBy: "\n") {
                if line.hasPrefix("1 ") {
                    let key = String(line.dropFirst(2))
                        .trimmingCharacters(in: .whitespaces).uppercased()
                    current = key
                    if bodies[key] == nil { keys.append(key); bodies[key] = [line] }
                    else { bodies[key]?.append(contentsOf: [] ) }   // keep the first header
                    continue
                }
                if let current { bodies[current]?.append(line) } else { preamble.append(line) }
            }
            return (preamble, keys, bodies)
        }

        let host = sections(hostSource)
        let mine = sections(source)

        var merged = host.preamble
        for key in host.keys {
            var body = host.bodies[key] ?? []
            if let addition = mine.bodies[key] {
                // Drop my `1 KEY` header and any prose before the first
                // subtopic: the host's own description stays authoritative.
                let subtopics = Array(addition.drop { !$0.hasPrefix("2 ") })
                if !subtopics.isEmpty {
                    if body.last?.trimmingCharacters(in: .whitespaces).isEmpty == false {
                        body.append("")
                    }
                    body.append(contentsOf: subtopics)
                }
            }
            merged.append(contentsOf: body)
        }
        for key in mine.keys where host.bodies[key] == nil {
            merged.append(contentsOf: mine.bodies[key] ?? [])
        }
        return merged.joined(separator: "\n")
    }

    /// The raw `.HLP` fragment. Use `source(mergedWith:)` when the host
    /// already has a library of its own.
    public static let source: String = """

1 ADA
  Compiles and executes an Ada program. The Ada compiler on this node is
  a teaching implementation of the Ada 83/95 subset used for control
  software coursework; it interprets the source directly rather than
  producing an object module, so there is no separate LINK step.

  Format:

    ADA file-spec[.ADA]

  Accepted: PROCEDURE/FUNCTION units with IS ... BEGIN ... END, Integer,
  Float, Boolean, String and Character declarations with := initializers,
  Put_Line and Put, IF/ELSIF/ELSE/END IF, CASE ... IS with WHEN and WHEN
  OTHERS, LOOP, WHILE ... LOOP, and FOR i IN [REVERSE] a..b LOOP.

  Tasks, generics, unchecked conversion and any interface to foreign code
  are rejected: this compiler produces no object module and cannot reach
  outside the shell.

  Example:

    $ ADA SIGNAL.ADA

2 Parameters
 file-spec
  The Ada source file. The default file type is ADA. The file is read
  from your command-procedure store, so DIRECTORY lists it and EDIT
  opens it.

2 Examples
    $ EDIT COUNT.ADA
    $ ADA COUNT.ADA
    %ADA-S-COMPILING, compiling COUNT.ADA
    %ADA-S-EXECUTING, executing COUNT.ADA

    Total
    TEN

    %ADA-S-COMPLETED, program completed

1 AMACRO
  Assembles and executes an Alpha MACRO (AMACRO) source module. AMACRO is
  the assembler $OSTITLE$ shipped so that VAX MACRO sources could be
  rebuilt on Alpha; this implementation executes the RISC instruction set
  directly on a simulated register file.

  Format:

    AMACRO file-spec[.MAR]

  Registers R0 through R31 are provided, with R31 reading as zero as the
  architecture requires. Three-operand arithmetic (ADDQ, SUBQ, MULQ,
  DIVQ), LDA/LDQ/STQ, the CMPEQ/CMPLT/CMPLE comparisons, AND/XOR/SLL/SRL,
  the register branches BEQ/BNE/BLT/BLE/BGT/BGE, BR, BSR and RET are
  understood, together with the $PUTMSG and $FAO service stubs.

  Example:

    $ AMACRO TOTAL.MAR

2 Examples
    START:  LDA     R1, #6
            LDA     R2, #7
            ADDQ    R1, R2, R3
            $PUTMSG MSG
            RET

1 AUTHORIZE
  Invokes the Authorize utility, which maintains the system user
  authorization file SYS$SYSTEM:SYSUAF.DAT. Use AUTHORIZE to add, modify
  and remove user records, to set privileges, quotas and account flags,
  and to maintain the rights database.

  Format:

    AUTHORIZE
    AUTHORIZE command
    UAF command

  With no command AUTHORIZE presents its DECforms panel: accounts on the
  left, the selected record on the right, and a type-to-find field. PF2
  locks and unlocks an account, PF3 forces a password change, and Ctrl/Z
  returns to DCL.

  With a command on the line, that one command is executed and control
  returns to DCL immediately -- the form used inside command procedures.

  AUTHORIZE/INTERFACE=CHARACTER starts the character-cell utility with
  its UAF> prompt, for operators who prefer it and for procedures that
  pipe a script of UAF commands.

  You need SYSPRV to modify a record other than your own.

2 Parameters
 command
  Any Authorize command: ADD, MODIFY, REMOVE, RENAME, SHOW, LIST, GRANT
  or REVOKE, with its qualifiers. See the subtopics below.

2 Qualifiers
 /INTERFACE=CHARACTER
  Starts the character-cell utility at the UAF> prompt instead of the
  DECforms panel. Equivalent to the way real Authorize behaves on a
  hardcopy terminal.

2 ADD
  Creates a user record.

    UAF> ADD username /PASSWORD=password /UIC=[group,member]
                      /OWNER="full name" /ACCOUNT=name /CLI=DCL
                      /DIRECTORY=[dir] /PRIVILEGES=priv[,...]

  A record created without /PASSWORD is marked LOCKED and cannot log in
  until a password is set with MODIFY. UICs are octal, as on VMS.

    UAF> ADD SMITH /PASSWORD=Corridor7 /UIC=[200,17] /OWNER="J Smith"
    %UAF-I-ADDMSG, user record successfully added

2 MODIFY
  Changes one or more fields of an existing record.

    UAF> MODIFY username /qualifier[=value] [...]

  Common qualifiers:

    /PASSWORD=   /PASSWORD2=   /EXPIRE   /DISUSER   /NODISUSER
    /PRIVILEGES=      /AUTHPRIVILEGES=   /BASEPRIVILEGES=
    /FORCEDPRIVILEGES=  /FLAGS=  /NOFLAGS=  /UIC=  /ACCOUNT=
    /CLI=  /DIRECTORY=  /OWNER=  /DISKQUOTA=  /MAX_FILES=
    /INACTIVITY_DAYS=

  Process quotas: /WSDEF= /WSQUO= /WSEXTENT= /BIOLM= /DIOLM= /BYTLM=
  /ASTLM= /ENQLM= /FILLM= /PGFLQUO= /TQELM= /PRCLM= /CPU=

  Audit flags: /AUDIT_LOGIN= /AUDIT_LOGOUT= /AUDIT_LOGIN_FAILURE=
  /AUDIT_FILE_ACCESS= /AUDIT_PRIVILEGE= /AUDIT_UAF_MODIFY=
  /AUDIT_DELETE= /AUDIT_SECURITY=

    UAF> MODIFY SMITH /PRIVILEGES=TMPMBX,NETMBX,OPER /DISKQUOTA=250
    %UAF-I-MDFYMSG, user record(s) updated

2 SHOW
  Displays a record in full, or every record matching a wildcard.

    UAF> SHOW SMITH
    UAF> SHOW *

  LIST produces the one-line-per-record summary instead.

2 Identifiers
  Rights identifiers are named holdings an account can carry; ACLs then
  test for them.

    UAF> ADD/IDENTIFIER PCC_OPERATOR Dispatcher console access
    UAF> GRANT/IDENTIFIER PCC_OPERATOR SMITH
    UAF> SHOW/IDENTIFIER PCC_OPERATOR
    UAF> REVOKE/IDENTIFIER PCC_OPERATOR SMITH
    UAF> REMOVE/IDENTIFIER PCC_OPERATOR

  An identifier held by any account cannot be removed until it is
  revoked. See also HELP SET SECURITY.

2 Groups
  Groups are a site convenience layered over the rights database.

    UAF> ADD/GROUP MAINTENANCE Depot maintenance staff
    UAF> SHOW/GROUP MAINTENANCE
    UAF> LIST/GROUP
    UAF> REMOVE/GROUP MAINTENANCE

  A group with members cannot be removed, and the SYSTEM, USERS and
  ADMIN groups are protected.

1 BASIC
  Compiles and executes a VAX BASIC program. The interpreter accepts the
  line-numbered dialect: statements are stored by line number and
  executed in ascending order.

  Format:

    BASIC file-spec[.BAS]

  Accepted: PRINT, LET and bare assignment, IF ... THEN [ELSE], GOTO,
  GOSUB/RETURN, FOR/NEXT with STEP, DIM with multiple subscripts,
  DATA/READ/RESTORE, REM, INPUT (reported unavailable in batch), END and
  STOP. Several statements may share a line, separated by colons.

  String variables carry a trailing dollar sign. Numeric values print in
  a signed field, as VAX BASIC does: PRINT "N ="; N produces N = 3 with
  the sign position and a trailing space.

  Built-in functions: ABS INT SQR SGN SIN COS TAN ATN EXP LOG LEN CHR$
  ASC STR$ VAL LEFT$ RIGHT$ MID$ MAX MIN MOD.

  Example:

    $ BASIC HELLO.BAS

2 Examples
    10 REM sum the first five integers
    20 LET T = 0
    30 FOR I = 1 TO 5
    40   T = T + I
    50 NEXT I
    60 IF T = 15 THEN PRINT "SUM OK"
    70 END

1 BLISS
  Compiles and executes a BLISS-32 module. BLISS was the systems
  implementation language of the VAX; this is a teaching subset that
  interprets the source directly.

  Format:

    BLISS file-spec[.B32]

  Accepted: MODULE ... BEGIN ... END ELUDOM, ROUTINE definitions, LOCAL
  and OWN declarations (WORD, LONG, BYTE, UNSIGNED, VECTOR), assignment,
  PRINT, IF/THEN/ELSE, WHILE ... DO, and RETURN.

  BLISS's defining property is that a name denotes an address and .name
  denotes its contents. The compiler accepts the dot and reads it as the
  fetch it is, so ordinary expressions behave as written.

  Relational operators EQL NEQ LSS GTR LEQ GEQ and their unsigned forms
  are recognised.

  Example:

    $ BLISS SCAN.B32

1 C
  Compiles and executes a VAX C program. The compiler reads the source,
  parses it to a syntax tree and interprets it; there is no object module
  and no LINK step.

  Format:

    C file-spec[.C]

  Accepted: functions with parameters, return values and recursion; int,
  float, double, char and char arrays; assignment including += -= *= /=
  %= and ++ --; if/else, while, do/while, for, break, continue, return;
  and printf with the %d %i %u %f %e %g %s %c %x %o %% conversions,
  field widths, left justification, zero fill and precision.

  #include lines are accepted and ignored -- there is no host library to
  include. #define introduces a textual constant.

  A program calling system(), popen(), fork() or any member of the exec
  family is rejected before it runs.

  Example:

    $ C FACTORIAL.C

2 Examples
    int factorial(int n) {
        if (n <= 1) return 1;
        return n * factorial(n - 1);
    }
    int main(void) {
        printf("5! = %d\\n", factorial(5));
        return 0;
    }

1 CLUSTERUI
  Presents the cluster-management panel: members on the left, the
  selected node's record on the right, and the distributed lock manager
  below the node list.

  Format:

    CLUSTERUI

  Membership comes from this node's own peer transport, so the panel
  shows the cluster that is actually running -- other instances of this
  application and any headless cluster daemon nodes on the LAN. Each
  member's record carries the figures that node broadcasts: processor
  load, memory in use, buffered and direct I/O rates, lock rate, process
  count, and the objects it owns.

  PF2 re-reads the peer list immediately rather than waiting for the next
  repaint. PF4 drops a node that has failed; a node that is still a
  member cannot be dropped. Ctrl/Z returns to DCL.

  A member that stops answering is marked FAILED rather than removed, and
  rejoins with the same identity when it returns. Quorum is recalculated
  each time membership changes.

  See also HELP SYSMGR.

1 COBOL
  Compiles and executes a VAX COBOL program.

  Format:

    COBOL file-spec[.COB]

  The IDENTIFICATION, DATA and PROCEDURE divisions are read.
  WORKING-STORAGE items are declared with a level number, a name, a PIC
  clause and an optional VALUE clause; PIC 9 items are numeric and PIC X
  and PIC A items alphanumeric, fixed-length and space-filled.

  Verbs: DISPLAY, ACCEPT, MOVE, ADD, SUBTRACT, MULTIPLY, DIVIDE (with the
  GIVING forms), COMPUTE, IF/ELSE/END-IF, PERFORM (paragraph, THRU, n
  TIMES, UNTIL, VARYING), GO TO, STOP RUN, EXIT and CONTINUE.

  Conditions may be written in full: IS GREATER THAN, IS NOT EQUAL TO,
  IS LESS THAN OR EQUAL TO, and the figurative constants ZERO and SPACE
  are understood.

  Example:

    $ COBOL PAYROLL.COB

2 Examples
           IDENTIFICATION DIVISION.
           PROGRAM-ID. TOTAL.
           DATA DIVISION.
           WORKING-STORAGE SECTION.
           01 COUNTER PIC 9(3) VALUE 0.
           PROCEDURE DIVISION.
           MAIN.
               PERFORM 3 TIMES
                   ADD 5 TO COUNTER
               END-PERFORM.
               DISPLAY "TOTAL=" COUNTER.
               STOP RUN.

1 CORAL
  Compiles and executes a CORAL 66 program. CORAL 66 was the British
  defence real-time language; this is a teaching subset.

  Format:

    CORAL file-spec[.COR]

  Accepted: PROGRAM/BEGIN/END framing, INTEGER, REAL, BOOLEAN and
  ARRAY [lo:hi] OF type declarations, assignment with :=, IF ... THEN
  [ELSE] END, FOR i := a STEP s UNTIL b DO ... END, WHILE ... DO ...
  END, WRITE and READ, and COMMENT.

  Array bounds are honoured: ARRAY [5:10] indexes from five.

  Example:

    $ CORAL TRACK.COR

1 CXX
  Compiles and executes a VAX C++ program. The compiler shares the C
  front end and adds the parts of the tutor subset that differ.

  Format:

    CXX file-spec[.CXX]

  In addition to everything HELP C describes: // comments, bool with
  true and false, using namespace std, and stream output --
  cout << expression << ... << endl, and cerr. Classes, templates and
  the standard library are outside the subset.

  Example:

    $ CXX GREET.CXX

2 Examples
    #include <iostream>
    using namespace std;
    int main() {
        int n = 7;
        cout << "value is " << n << endl;
        return 0;
    }

1 DIBOL
  Compiles and executes a DIBOL program. DIBOL was DIGITAL's commercial
  language; this implementation includes a small Datacom file handler.

  Format:

    DIBOL file-spec[.DBL]

  The RECORD division declares fixed-width fields: A for alphanumeric, D
  for decimal, L for label, each with a width and an optional initial
  value. The PROC division carries the statements.

  Verbs: DISPLAY, assignment, INCR, CLEAR, IF with the .GT. .LT. .EQ.
  .NE. .GE. .LE. operators, GOTO to a comma-terminated label, STOP and
  END, and the channel verbs OPEN, CLOSE, READS, READ, WRITES and WRITE.

  Data files are pipe-separated, one record per line, and live in the
  same store as your command procedures, so TYPE and EDIT reach them.

  Example:

    $ DIBOL DEPOT.DBL

2 Examples
    RECORD
      NAME,    A10, "PCC"
      COUNT,   D3,  7
    PROC
      DISPLAY "NAME=", NAME
      INCR COUNT
      DISPLAY "NEXT=", COUNT
      STOP

1 FORTRAN
  Compiles and executes a VAX FORTRAN program. The compiler accepts the
  FORTRAN 77 language in fixed source form and interprets it directly;
  no object module is produced and no LINK step is required.

  Format:

    FORTRAN file-spec[.FOR]

  Source form: a C, c, asterisk or exclamation mark in column one marks a
  comment line; a statement label occupies columns one to five and the
  statement itself begins in column seven. Free-form source is also
  accepted.

  Accepted: INTEGER, REAL, DOUBLE PRECISION, LOGICAL and CHARACTER
  declarations, DIMENSION, assignment with implicit typing (I through N
  integer), PRINT and WRITE, READ (reported unavailable in batch),
  labelled and F90 DO loops with STEP, logical, block and arithmetic IF
  with ELSE and ELSE IF, GOTO, CALL, CONTINUE, STOP, RETURN and END.

  Arrays are one-based and stored column-major, as the standard
  requires.

  CALL SYSTEM and any other route to a host command is rejected before
  the program runs.

  Example:

    $ FORTRAN HELLO.FOR

2 Parameters
 file-spec
  The FORTRAN source file. The default file type is FOR. The file is
  read from your command-procedure store; use DIRECTORY to list what is
  present and EDIT to author a program.

2 Examples
          PROGRAM TOTAL
          INTEGER I, T
          T = 0
          DO 10 I = 1, 4
             T = T + I
    10    CONTINUE
          IF (T .EQ. 10) THEN
             PRINT *, 'TOTAL OK'
          ELSE
             PRINT *, 'TOTAL WRONG'
          ENDIF
          END

1 LANGUAGES
  The layered-product compilers installed on this node. Each reads a
  source file from your command-procedure store, compiles it and runs it
  in one step; there is no object module and no LINK.

    Command   Type   Language
    -------   ----   --------
    ADA       .ADA   Ada 83/95
    AMACRO    .MAR   Alpha MACRO assembler
    BASIC     .BAS   VAX BASIC, line-numbered
    BLISS     .B32   BLISS-32
    C         .C     VAX C
    COBOL     .COB   VAX COBOL
    CORAL     .COR   CORAL 66
    CXX       .CXX   VAX C++
    DIBOL     .DBL   DIBOL with Datacom files
    FORTRAN   .FOR   VAX FORTRAN 77
    MACRO     .MAR   VAX MACRO-32 assembler
    MUMPS     .MPS   MUMPS (M)
    PASCAL    .PAS   VAX Pascal
    PLI       .PLI   PL/I
    RATFOR    .RAT   RATFOR, translated to FORTRAN

  The default file type is supplied when the command line omits one, so
  COBOL PAYROLL compiles PAYROLL.COB.

  Every compiler runs sandboxed. Calls that would reach a host command
  interpreter -- system(), popen(), the exec family, CALL SYSTEM,
  LIB$SPAWN, MUMPS XECUTE and the Z commands -- are refused before the
  program starts, expressions are evaluated by a parser with no eval
  facility, and a statement budget stops a runaway loop rather than
  letting it hold the terminal.

  See HELP followed by the command name for each language.

1 MACRO
  Assembles and executes a VAX MACRO-32 source module. The assembler
  executes the instruction stream directly on a simulated register file
  and does not produce an object module.

  Format:

    MACRO file-spec[.MAR]

  Directives: .TITLE, .PSECT, .ENTRY, .LONG, .WORD, .BYTE, .QUAD,
  .ASCII, .ASCIZ, .ASCIC, .BLKB, .BLKL and .BLKW. A label preceding a
  storage directive names that storage.

  Instructions: MOVL/MOVW/MOVB and the address forms, CLRx, PUSHL, POPL,
  ADDL2/3, SUBL2/3, MULL2/3, DIVL2/3, INCL, DECL, MNEGL, BICL, BISL,
  XORL, ASHL, CMPL and TSTL, the conditional branches BEQL BNEQ BLSS
  BGTR BLEQ BGEQ with their unsigned forms, BRB, BRW, JMP, SOBGTR,
  AOBLSS, and the subroutine forms JSB, BSBB, BSBW, CALLS, RSB and RET.

  System services: $PUTMSG, $FAO and $FAOL write to the terminal, and
  $EXIT_S ends the program.

  Registers R0 through R11 plus AP, FP, SP and PC are provided.
  Execution begins at the label START, or at MAIN, or at the first
  instruction.

  Example:

    $ MACRO BRAKE.MAR

2 Examples
    MSG:    .ASCII /MACRO OK/
    START:  MOVL    #3, R0
            ADDL2   #4, R0
            CMPL    R0, #7
            BNEQ    BAD
            $PUTMSG MSG
            $EXIT_S
    BAD:    $EXIT_S

1 MCR
  Runs a utility by name, in the manner of the RSX-11 monitor console
  routine. Command procedures carried over from older systems often
  invoke Authorize and Sysman this way.

  Format:

    MCR utility [command]

  Recognised utilities: AUTHORIZE, UAF, SYSMAN and SYSGEN.

  Example:

    $ MCR AUTHORIZE SHOW SMITH
    $ MCR SYSMAN SHOW PARAMETER GBLPAGES

1 MUMPS
  Compiles and executes a MUMPS (M) routine.

  Format:

    MUMPS file-spec[.MPS]

  A routine is a sequence of lines, each optionally beginning with a
  label in column one, then commands. Commands may be abbreviated to
  their first letter, as the language requires, and may carry a
  postconditional after a colon.

  Commands: SET, WRITE, READ, KILL, NEW, IF, ELSE, FOR, DO, GOTO, QUIT
  and HALT. A DO with no argument runs the dotted block that follows.

  Local variables and ^GLOBAL trees share one namespace; subscripts are
  written in parentheses.

  Intrinsics: $PIECE, $EXTRACT, $LENGTH, $GET, $DATA, $ORDER, $CHAR,
  $ASCII, $JUSTIFY, $SELECT, $HOROLOG and $TEST.

  Expressions evaluate strictly left to right with no operator
  precedence, as the standard specifies. In WRITE, an exclamation mark
  starts a new line and a question mark tabs to a column.

  XECUTE, OPEN, USE, CLOSE, JOB, VIEW and the Z commands are refused.

  Example:

    $ MUMPS REGISTER.MPS

2 Examples
    START
     SET X="HELLO"
     WRITE X,!
     WRITE $LENGTH(X),!
     WRITE $PIECE("a,b,c",",",2),!
     QUIT

1 PASCAL
  Compiles and executes a VAX Pascal program.

  Format:

    PASCAL file-spec[.PAS]

  Accepted: the PROGRAM header, CONST and VAR declarations including
  ARRAY[lo..hi] OF type, a BEGIN ... END. body, WRITE and WRITELN with
  the :width and :width:decimals field specifiers, READLN (reported
  unavailable in batch), assignment with :=, IF/THEN/ELSE, WHILE ... DO,
  FOR ... TO or DOWNTO ... DO, REPEAT ... UNTIL, CASE ... OF with an
  ELSE arm, nested BEGIN/END blocks, and both { } and (* *) comments.

  DIV, MOD, AND, OR and NOT are recognised as operators.

  Example:

    $ PASCAL DWELL.PAS

2 Examples
    PROGRAM Total;
    VAR i, total : INTEGER;
    BEGIN
      total := 0;
      FOR i := 1 TO 4 DO
        total := total + i;
      WRITELN('TOTAL ', total);
      CASE total OF
        10 : WRITELN('TEN');
        20 : WRITELN('TWENTY')
      END
    END.

1 PLI
  Compiles and executes a PL/I program.

  Format:

    PLI file-spec[.PLI]

  A main program is written name: PROCEDURE OPTIONS(MAIN); ... END name;
  Declarations use DCL or DECLARE with FIXED, FLOAT, CHAR or BIT.

  Accepted: assignment, IF/THEN/ELSE, DO ... END, DO i = a TO b BY c,
  DO WHILE(condition), PUT SKIP LIST and PUT LIST, and GET LIST
  (reported unavailable in batch). Comments are written /* ... */.

  The concatenation operator || and the inequality forms ^= and the
  not-sign are recognised.

  Example:

    $ PLI LEDGER.PLI

2 Examples
    DEMO: PROCEDURE OPTIONS(MAIN);
       DCL TOTAL FIXED;
       TOTAL = 0;
       DO I = 1 TO 4;
          TOTAL = TOTAL + I;
       END;
       PUT SKIP LIST('TOTAL');
    END DEMO;

1 RATFOR
  Translates a RATFOR program to FORTRAN and executes the result. RATFOR
  is a preprocessor, not a language in its own right: it gives FORTRAN
  braces and structured statements and emits ordinary FORTRAN, which
  this node then compiles as though you had typed it.

  Format:

    RATFOR file-spec[.RAT]

  Accepted: braced blocks, if/else, while, for(init; condition; step),
  repeat ... until, do, and # comments. The C-style relations == != <=
  >= < > && || and ! are rewritten to .EQ., .NE., .LE., .GE., .LT.,
  .GT., .AND., .OR. and .NOT.

  Anything the translator does not recognise is passed through
  unchanged, so ordinary FORTRAN statements may be mixed in freely.

  See also HELP FORTRAN.

  Example:

    $ RATFOR SWEEP.RAT

2 Examples
    # count to three
    i = 1
    while (i <= 3) {
        print *, 'TICK'
        i = i + 1
    }

1 SYSGEN
  Displays the system parameters. SYSGEN is reached through MCR or from
  within Sysman; there is no separate SYSGEN verb.

  Format:

    MCR SYSGEN
    SYSMAN> SHOW PARAMETER [name]

  Each parameter is listed with its current, default, minimum and
  maximum values, its unit, and whether it is dynamic. A dynamic
  parameter takes effect as soon as it is set; a static one reports that
  a reboot is required.

  See also HELP SYSMAN.

1 SYSMAN
  Invokes the System Management utility. Sysman displays and adjusts the
  parameters, startup configuration and queues of this node, and can run
  a DCL command on every member of the cluster.

  Format:

    SYSMAN
    SYSMAN command

  With no command Sysman presents its SYSMAN> prompt. With a command on
  the line, that one command runs and control returns to DCL.

  Display commands:

    SHOW PARAMETER [name] [/FULL]   system parameters
    SHOW DISK                       mounted volumes
    SHOW MEMORY                     physical and paging memory
    SHOW CPU                        processor configuration
    SHOW CONFIGURATION              node summary
    SHOW QUEUE [name]               batch and print queues
    SHOW STARTUP                    startup file configuration
    SHOW ENVIRONMENT                environment, logical names, symbols
    SHOW CLUSTER                    membership and quorum

  Configuration commands:

    SET PARAMETER name=value        change a parameter
    SET PARAMETER/DEFAULT           restore every parameter
    SET TIMEZONE zone
    SET QUEUE queue/START | /STOP
    SET STARTUP file/ENABLE | /DISABLE
    SET ENVIRONMENT/NODE=name       target one node
    SET ENVIRONMENT/CLUSTER         target every member

  The grouped forms real Sysman uses are also accepted: PARAMETERS SHOW,
  PARAMETERS SET, PARAMETERS USE, PARAMETERS WRITE, PARAMETERS DEFAULT,
  STARTUP SHOW, STARTUP ENABLE, STARTUP DISABLE, IO SHOW and IO
  AUTOCONFIGURE.

  Parameter changes affect this node only.

2 DO
  Runs a DCL command on every node in the current environment.

    SYSMAN> SET ENVIRONMENT/CLUSTER
    SYSMAN> DO SHOW TIME

  The local node runs the command; remote members acknowledge it, as
  they would over the system communication services.

2 Environment
  The environment names the nodes a DO applies to. It defaults to this
  node alone.

    SYSMAN> SET ENVIRONMENT/NODE=$NODE$
    SYSMAN> SET ENVIRONMENT/CLUSTER
    SYSMAN> SHOW ENVIRONMENT

2 Examples
    $ SYSMAN
    SYSMAN> SHOW PARAMETER GBLPAGES
    SYSMAN> SET PARAMETER GBLPAGES=40000
    %SYSMAN-I-PARSET, parameter GBLPAGES set to 40000 -- reboot required
    SYSMAN> SHOW MEMORY
    SYSMAN> EXIT

1 SYSMGR
  Presents the system-management menu: a DECforms selector listing the
  management images installed on this node.

  Format:

    SYSMGR

  Arrow keys move the cursor, RETURN runs the selected image and Ctrl/Z
  returns to DCL. Each image opens its own panel, and Ctrl/Z steps back
  to the menu.

    AUTHORIZE       accounts, privileges, quotas
    SYSGEN          system parameters and startup files
    JBC$QUEUE       batch and print queues
    SHOW_CLUSTER    cluster membership, votes, quorum, lock manager
    ACCOUNTING      the system accounting journal
    SET_SECURITY    object protection and access control lists
    SHOW_USERS      interactive sessions on every terminal

  Every panel carries a type-to-find field: typing narrows the list, DEL
  erases a character and Ctrl/U clears the field.

  See also HELP AUTHORIZE, HELP SYSMAN and HELP CLUSTERUI.

1 UAF
  A synonym for AUTHORIZE. See HELP AUTHORIZE.

  Format:

    UAF [command]

1 SET
2 SECURITY
  Sets the protection, ownership or access control list of an object.

  Format:

    SET SECURITY file-spec /qualifier[=value] [...]

  Qualifiers:

    /PROTECTION=(S:access,O:access,G:access,W:access)
        The four UIC categories -- system, owner, group and world -- each
        given some combination of R, W, E and D. A category listed with
        no access letters is denied.

    /OWNER=[group,member]
        The owning UIC.

    /ACL=(IDENTIFIER=name,ACCESS=access[+access...])
        Adds an access control entry at the front of the list.

    /DELETE/ACL
        Removes the entire access control list.

  An access control list is examined before the UIC categories: the
  first entry naming an identifier the process holds decides the
  outcome, granting or denying outright. BYPASS overrides everything,
  READALL grants read, and SYSPRV grants the system category.

  Example:

    $ SET SECURITY/PROTECTION=(S:RWED,O:RWED,G:RE,W:) STARTUP.COM
    $ SET SECURITY/ACL=(IDENTIFIER=PCC_OPERATOR,ACCESS=READ+WRITE) -
      STARTUP.COM

  See also HELP SHOW SECURITY and HELP AUTHORIZE Identifiers.

2 ACL
  A shorter form of SET SECURITY/ACL. See HELP SET SECURITY.

2 QUEUE
  Starts or stops a batch or print queue.

  Format:

    SET QUEUE queue-name /START
    SET QUEUE queue-name /STOP

  A stopped queue accepts new jobs but holds them; they become pending
  again when the queue is started.

2 ENTRY
  Holds or releases a queued job.

  Format:

    SET ENTRY entry-number /HOLD
    SET ENTRY entry-number /RELEASE

  A job that is executing cannot be held.

1 SHOW
2 QUEUE
  Displays the batch and print queues and the jobs on them.

  Format:

    SHOW QUEUE [queue-name] [/FULL] [/ALL]

  Qualifiers:

    /FULL   Adds the submission time, priority, file, log file and
            completion status of each job.
    /ALL    Includes completed and aborted jobs as well as active ones.

  With no queue name every queue is shown. The standard queues are
  SYS$BATCH, SYS$PRINT and SYS$GENERIC.

2 ENTRY
  Displays one queued job in detail.

  Format:

    SHOW ENTRY entry-number

2 SECURITY
  Displays the protection, owner and access control list of an object.

  Format:

    SHOW SECURITY file-spec

  See also HELP SET SECURITY.

2 IDENTIFIER
  Lists the rights identifiers held in the rights database, with their
  values.

  Format:

    SHOW IDENTIFIER

  See also HELP AUTHORIZE Identifiers.

2 PRIVILEGES
  Displays the privileges currently enabled for this process and the
  rights identifiers it holds.

  Format:

    SHOW PRIVILEGES

  See also HELP SET PROCESS.

2 ACCOUNTING
  Reports the system accounting journal: one record per login, logout
  and batch job, with elapsed and processor time and the I/O counts.

  Format:

    SHOW ACCOUNTING [/FULL]

1 ACCOUNTING
2 Journal
  Records are written when a session begins and ends and when a batch
  job completes. Each carries the user name, UIC, account, process
  identification, terminal and node, the start and finish times, the
  processor time consumed, the buffered and direct I/O counts, page
  faults, peak working set and the final status.

  The journal is trimmed to its most recent records, in the way a real
  system rotates SYS$MANAGER:ACCOUNTNG.DAT.

"""
}
