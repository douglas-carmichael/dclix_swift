import Foundation

/// Ada -- translated from `languages/ada_interpreter.py`.
///
/// Teaching subset of Ada 83/95: `PROCEDURE ... IS ... BEGIN ... END`,
/// `Integer` / `Float` / `Boolean` / `String` declarations, `Put_Line`
/// and `Put`, `if/elsif/else/end if`, `case ... is ... when ... => ...`,
/// `loop`, `while ... loop`, `for i in [reverse] a..b loop`.
public final class AdaInterpreter: StructuredTutorInterpreter, LanguageInterpreter {

    public static let languageName = "ADA"
    public static let defaultFileType = "ADA"
    public static var summary: String {
        DCLixStrings.t("lang.sum.ada", "Ada 83/95 tutor interpreter", "Interpréteur pédagogique Ada 83/95")
    }

    public override class var dialect: StructuredDialect {
        var dialect = StructuredDialect(name: "ADA", fileType: "ADA",
                                        summary: "Ada 83/95 tutor interpreter")
        dialect.lineComments = ["--"]
        dialect.assignment = ":="
        dialect.writeLineKeywords = ["PUT_LINE", "NEW_LINE"]
        dialect.writeKeywords = ["PUT"]
        dialect.readKeywords = ["GET_LINE", "GET"]
        dialect.ifKeyword = "IF"
        dialect.thenKeyword = "THEN"
        dialect.elseIfKeywords = ["ELSIF"]
        dialect.endKeywords = ["END IF", "END CASE", "END LOOP", "END"]
        dialect.loopKeyword = "LOOP"
        dialect.endLoopKeywords = ["END LOOP", "END"]
        dialect.forStyle = .adaRange
        dialect.caseKeyword = "CASE"
        dialect.caseOfKeyword = "IS"
        dialect.whenKeyword = "WHEN"
        dialect.othersKeyword = "OTHERS"
        dialect.declarationKeywords = ["INTEGER", "FLOAT", "BOOLEAN", "STRING",
                                       "CHARACTER", "NATURAL", "POSITIVE", "CONSTANT"]
        dialect.routineKeywords = ["PROCEDURE", "FUNCTION"]
        dialect.routineBodyKeywords = ["IS", "BEGIN"]
        dialect.ignoredKeywords = ["WITH", "USE", "PACKAGE", "BEGIN", "PRAGMA",
                                   "SUBTYPE", "TYPE", "NULL", "EXCEPTION", "RAISE",
                                   "TASK", "GENERIC", "SEPARATE"]
        dialect.normalize = { line in
            // Ada's `&` string concatenation and `/=` inequality map onto
            // the shared parser's `+` and `<>`.
            line.replacingOccurrences(of: "/=", with: "<>")
        }
        return dialect
    }

    public func run(source: String) throws -> [String] {
        try run(source: source, dialect: Self.dialect)
    }
}

/// PL/I -- translated from `languages/pl1_interpreter.py`.
///
/// `name: PROCEDURE OPTIONS(MAIN);`, `DCL`/`DECLARE` with FIXED, FLOAT,
/// CHAR and BIT, `PUT SKIP LIST(...)`, `GET LIST(...)`, `IF/THEN/ELSE`,
/// `DO ... END`, `DO i = a TO b BY c`, `DO WHILE(cond)`.
public final class PL1Interpreter: StructuredTutorInterpreter, LanguageInterpreter {

    public static let languageName = "PLI"
    public static let defaultFileType = "PLI"
    public static var summary: String {
        DCLixStrings.t("lang.sum.pli", "PL/I tutor interpreter", "Interpréteur pédagogique PL/I")
    }

    public override class var dialect: StructuredDialect {
        var dialect = StructuredDialect(name: "PLI", fileType: "PLI",
                                        summary: "PL/I tutor interpreter")
        dialect.lineComments = []
        dialect.blockComment = (open: "/*", close: "*/")
        dialect.assignment = "="
        dialect.writeLineKeywords = ["PUT SKIP LIST", "PUT SKIP EDIT", "PUT SKIP"]
        dialect.writeKeywords = ["PUT LIST", "PUT EDIT", "PUT"]
        dialect.readKeywords = ["GET LIST", "GET EDIT", "GET"]
        dialect.ifKeyword = "IF"
        dialect.thenKeyword = "THEN"
        dialect.elseIfKeywords = ["ELSE IF"]
        dialect.endKeywords = ["END"]
        dialect.loopKeyword = "DO"
        dialect.endLoopKeywords = ["END"]
        dialect.forKeyword = "DO"
        dialect.forStyle = .pliDo
        dialect.whileKeyword = "DO WHILE"
        dialect.declarationKeywords = ["FIXED", "FLOAT", "CHAR", "BIT", "BINARY", "DECIMAL"]
        dialect.declarationPrefixes = ["DECLARE", "DCL"]
        dialect.routineKeywords = ["PROCEDURE", "PROC"]
        dialect.routineBodyKeywords = ["OPTIONS"]
        dialect.ignoredKeywords = ["OPTIONS", "ON", "REVERT", "SIGNAL", "%INCLUDE",
                                   "DEFAULT", "FORMAT", "ENTRY"]
        dialect.stopKeywords = ["STOP", "EXIT", "RETURN TO"]
        dialect.normalize = { line in
            // PL/I's `¬=` and `^=` inequalities, and `||` concatenation.
            line.replacingOccurrences(of: "¬=", with: "<>")
                .replacingOccurrences(of: "^=", with: "<>")
                .replacingOccurrences(of: "||", with: "+")
        }
        return dialect
    }

    public func run(source: String) throws -> [String] {
        // A PL/I main program is `NAME: PROCEDURE OPTIONS(MAIN);` -- strip
        // the label so the parser sees the PROCEDURE keyword first, and
        // drop the outer PROCEDURE/END wrapper so its body is the program.
        var lines: [String] = []
        for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine)
            let upper = line.uppercased()
            if upper.contains("PROCEDURE") || upper.contains(" PROC") {
                if upper.contains("OPTIONS") || upper.contains("MAIN") {
                    continue                      // the main wrapper
                }
                if let colon = line.firstIndex(of: ":"),
                   !line[..<colon].contains(" ") {
                    line = String(line[line.index(after: colon)...])
                }
            }
            lines.append(line)
        }
        // Remove one trailing `END name;` -- the wrapper's closer.
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        if let last = lines.last, last.uppercased().trimmingCharacters(in: .whitespaces).hasPrefix("END") {
            lines.removeLast()
        }
        return try run(source: lines.joined(separator: "\n"), dialect: Self.dialect)
    }
}

/// CORAL 66 -- translated from `languages/coral66_interpreter.py`.
///
/// `PROGRAM/BEGIN/END`, `INTEGER` / `REAL` / `BOOLEAN` /
/// `ARRAY [lo:hi] OF type`, `:=`, `IF ... THEN ... [ELSE ...] END`,
/// `FOR i := a STEP s UNTIL b DO ... END`, `WHILE ... DO ... END`,
/// `WRITE` / `READ`, `COMMENT ... ;`.
public final class Coral66Interpreter: StructuredTutorInterpreter, LanguageInterpreter {

    public static let languageName = "CORAL"
    public static let defaultFileType = "COR"
    public static var summary: String {
        DCLixStrings.t("lang.sum.coral", "CORAL 66 tutor interpreter", "Interpréteur pédagogique CORAL 66")
    }

    public override class var dialect: StructuredDialect {
        var dialect = StructuredDialect(name: "CORAL", fileType: "COR",
                                        summary: "CORAL 66 tutor interpreter")
        dialect.lineComments = []
        dialect.assignment = ":="
        dialect.writeLineKeywords = ["WRITE"]
        dialect.writeKeywords = ["PRINT"]
        dialect.readKeywords = ["READ"]
        dialect.ifKeyword = "IF"
        dialect.thenKeyword = "THEN"
        dialect.elseIfKeywords = ["ELSE IF"]
        dialect.endKeywords = ["END"]
        dialect.loopKeyword = "DO"
        dialect.endLoopKeywords = ["END"]
        dialect.forStyle = .algolStep
        dialect.declarationKeywords = ["INTEGER", "REAL", "BOOLEAN", "ARRAY", "BYTE"]
        dialect.routineKeywords = ["PROCEDURE"]
        dialect.routineBodyKeywords = ["BEGIN"]
        dialect.ignoredKeywords = ["PROGRAM", "BEGIN", "SEGMENT", "LIBRARY",
                                   "COMMON", "OVERLAY", "ABSOLUTE", "COMMENT"]
        dialect.normalize = { line in
            // CORAL spells its relations with words in places; also drop
            // `COMMENT ... ;` bodies, which the split pass then discards.
            let upper = line.uppercased()
            if upper.trimmingCharacters(in: .whitespaces).hasPrefix("COMMENT") { return "" }
            return line
        }
        return dialect
    }

    public func run(source: String) throws -> [String] {
        try run(source: source, dialect: Self.dialect)
    }
}

/// BLISS -- translated from `languages/bliss_interpreter.py`.
///
/// `MODULE ... BEGIN ... END ELUDOM`, `ROUTINE name = BEGIN ... END`,
/// `LOCAL` / `OWN` / `GLOBAL` declarations (`WORD`, `LONG`, `UNSIGNED`),
/// `X = expr`, `PRINT`, `IF ... THEN ... ELSE ...`, `WHILE ... DO ...`,
/// `RETURN`.
///
/// BLISS's defining oddity is that a name means its *address* and `.name`
/// means its value; the normalizer strips the dot so the shared evaluator
/// sees ordinary variables, which is exactly what the Python does.
public final class BlissInterpreter: StructuredTutorInterpreter, LanguageInterpreter {

    public static let languageName = "BLISS"
    public static let defaultFileType = "B32"
    public static var summary: String {
        DCLixStrings.t("lang.sum.bliss", "BLISS-32 tutor interpreter", "Interpréteur pédagogique BLISS-32")
    }

    public override class var dialect: StructuredDialect {
        var dialect = StructuredDialect(name: "BLISS", fileType: "B32",
                                        summary: "BLISS-32 tutor interpreter")
        dialect.lineComments = ["!"]
        dialect.blockComment = (open: "%(", close: ")%")
        dialect.assignment = "="
        dialect.writeLineKeywords = ["PRINT"]
        dialect.writeKeywords = ["PUT"]
        dialect.readKeywords = ["READ"]
        dialect.ifKeyword = "IF"
        dialect.thenKeyword = "THEN"
        dialect.elseIfKeywords = []
        dialect.endKeywords = ["END IF", "END", "ELUDOM"]
        dialect.loopKeyword = "DO"
        dialect.endLoopKeywords = ["END WHILE", "END", "ELUDOM"]
        dialect.forStyle = .algolStep
        dialect.forKeyword = "INCR"
        dialect.declarationKeywords = ["LOCAL", "OWN", "GLOBAL", "REGISTER",
                                       "LONG", "WORD", "BYTE", "UNSIGNED", "VECTOR"]
        dialect.declarationPrefixes = ["LOCAL", "OWN", "GLOBAL", "REGISTER", "STACKLOCAL"]
        dialect.routineKeywords = ["ROUTINE"]
        dialect.routineBodyKeywords = ["=", "BEGIN"]
        dialect.ignoredKeywords = ["MODULE", "BEGIN", "REQUIRE", "LIBRARY",
                                   "LINKAGE", "PSECT", "FORWARD", "EXTERNAL",
                                   "BUILTIN", "MACRO", "STRUCTURE", "ELUDOM"]
        dialect.normalize = { line in
            var text = line
            // `.X` -- fetch the contents of X.
            var result = ""
            var previous: Character = " "
            for character in text {
                if character == "." && !previous.isNumber
                    && !(previous.isLetter || previous == "_") {
                    // A leading dot before an identifier is a fetch; drop it.
                    previous = character
                    continue
                }
                result.append(character)
                previous = character
            }
            text = result
            // BLISS relational operators.
            for (bliss, canonical) in [("EQLU", "=="), ("NEQU", "<>"), ("LSSU", "<"),
                                       ("GTRU", ">"), ("LEQU", "<="), ("GEQU", ">="),
                                       ("EQL", "=="), ("NEQ", "<>"), ("LSS", "<"),
                                       ("GTR", ">"), ("LEQ", "<="), ("GEQ", ">=")] {
                text = text.replacingOccurrences(of: " \(bliss) ", with: " \(canonical) ",
                                                 options: .caseInsensitive)
            }
            return text
        }
        return dialect
    }

    public func run(source: String) throws -> [String] {
        var output = try run(source: source, dialect: Self.dialect)
        if output.isEmpty {
            output = ["%BLISS-I-NOOUTPUT, module compiled and executed with no output"]
        }
        return output
    }
}
