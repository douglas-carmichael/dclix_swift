import Foundation

/// RATFOR -- translated from `languages/ratfor_interpreter.py`.
///
/// RATFOR ("Rational FORTRAN") is a preprocessor, not a language: it
/// gives FORTRAN 66/77 braces, `if/else`, `while`, `for`, `repeat/until`
/// and `#` comments, and emits ordinary FORTRAN. This does the same --
/// translate, then hand the result to `FortranInterpreter` -- so a
/// RATFOR program and its FORTRAN translation behave identically, which
/// is the whole point of the tool.
public final class RatforInterpreter: LanguageInterpreter {

    public static let languageName = "RATFOR"
    public static let defaultFileType = "RAT"
    public static var summary: String {
        DCLixStrings.t("lang.sum.ratfor", "RATFOR preprocessor (translates to FORTRAN)",
                       "Préprocesseur RATFOR (traduit en FORTRAN)")
    }

    private let context: LanguageContext

    public init(context: LanguageContext) {
        self.context = context
    }

    public func run(source: String) throws -> [String] {
        var translator = Translator()
        let fortran = try translator.translate(source)
        let interpreter = FortranInterpreter(context: context)
        var output = try interpreter.run(source: fortran)
        if output.isEmpty {
            output = ["%RATFOR-I-NOOUTPUT, translated program produced no output"]
        }
        return output
    }

    /// Exposed so `RATFOR/TRANSLATE` (and the tests) can see the FORTRAN
    /// a program becomes.
    public func translate(_ source: String) throws -> String {
        var translator = Translator()
        return try translator.translate(source)
    }

    // MARK: -- the translator

    struct Translator {

        private var nextLabel = 100
        private var lines: [String] = []

        mutating func translate(_ source: String) throws -> String {
            lines = []
            var tokens = Self.tokenize(source)
            var cursor = 0
            try emitBlock(&tokens, cursor: &cursor, terminator: nil)
            return lines.joined(separator: "\n") + "\n      END\n"
        }

        /// Split into logical statements: `{`, `}` and each line stand
        /// alone; a trailing `;` also separates.
        static func tokenize(_ source: String) -> [String] {
            var result: [String] = []
            for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
                var line = String(rawLine)
                // `#` comment, outside quotes.
                if let hash = line.firstIndex(of: "#") {
                    var quote: Character?
                    var cut: String.Index?
                    var index = line.startIndex
                    while index < line.endIndex {
                        let character = line[index]
                        if let active = quote {
                            if character == active { quote = nil }
                        } else if character == "'" || character == "\"" {
                            quote = character
                        } else if character == "#" {
                            cut = index; break
                        }
                        index = line.index(after: index)
                    }
                    if let cut { line = String(line[..<cut]) }
                    _ = hash
                }
                var current = ""
                var quote: Character?
                for character in line {
                    if let active = quote {
                        current.append(character)
                        if character == active { quote = nil }
                        continue
                    }
                    switch character {
                    case "'", "\"":
                        quote = character; current.append(character)
                    case "{", "}":
                        let piece = current.trimmingCharacters(in: .whitespaces)
                        if !piece.isEmpty { result.append(piece) }
                        result.append(String(character))
                        current = ""
                    case ";":
                        let piece = current.trimmingCharacters(in: .whitespaces)
                        if !piece.isEmpty { result.append(piece) }
                        current = ""
                    default:
                        current.append(character)
                    }
                }
                let piece = current.trimmingCharacters(in: .whitespaces)
                if !piece.isEmpty { result.append(piece) }
            }
            return result
        }

        private mutating func allocateLabel() -> Int {
            defer { nextLabel += 10 }
            return nextLabel
        }

        private mutating func emit(_ statement: String, label: Int? = nil) {
            let labelField = label.map { String($0) } ?? ""
            let padded = labelField + String(repeating: " ", count: max(0, 6 - labelField.count))
            lines.append(padded + statement)
        }

        /// Translate statements until `terminator` (or the end).
        private mutating func emitBlock(_ tokens: inout [String], cursor: inout Int,
                                        terminator: String?) throws {
            while cursor < tokens.count {
                let statement = tokens[cursor]
                if let terminator, statement == terminator { cursor += 1; return }
                cursor += 1
                try emitStatement(statement, &tokens, cursor: &cursor)
            }
        }

        /// One statement, which may open a braced body.
        private mutating func emitStatement(_ statement: String, _ tokens: inout [String],
                                            cursor: inout Int) throws {
            let upper = statement.uppercased()

            if statement == "{" {
                try emitBlock(&tokens, cursor: &cursor, terminator: "}")
                return
            }
            if statement == "}" { return }

            if upper.hasPrefix("IF") {
                let condition = Self.parenthesised(statement, after: "IF")
                let elseLabel = allocateLabel()
                let endLabel = allocateLabel()
                emit("IF (.NOT.(\(condition))) GOTO \(elseLabel)")
                try emitBody(&tokens, cursor: &cursor)
                // An ELSE may follow.
                if cursor < tokens.count, tokens[cursor].uppercased() == "ELSE" {
                    cursor += 1
                    emit("GOTO \(endLabel)")
                    emit("CONTINUE", label: elseLabel)
                    try emitBody(&tokens, cursor: &cursor)
                    emit("CONTINUE", label: endLabel)
                } else {
                    emit("CONTINUE", label: elseLabel)
                }
                return
            }

            if upper.hasPrefix("WHILE") {
                let condition = Self.parenthesised(statement, after: "WHILE")
                let topLabel = allocateLabel()
                let exitLabel = allocateLabel()
                emit("CONTINUE", label: topLabel)
                emit("IF (.NOT.(\(condition))) GOTO \(exitLabel)")
                try emitBody(&tokens, cursor: &cursor)
                emit("GOTO \(topLabel)")
                emit("CONTINUE", label: exitLabel)
                return
            }

            if upper.hasPrefix("FOR") {
                // for (init; condition; step)
                let clauses = Self.parenthesised(statement, after: "FOR")
                    .components(separatedBy: ";")
                let initializer = clauses.count > 0 ? clauses[0].trimmingCharacters(in: .whitespaces) : ""
                let condition = clauses.count > 1 ? clauses[1].trimmingCharacters(in: .whitespaces) : ".TRUE."
                let step = clauses.count > 2 ? clauses[2].trimmingCharacters(in: .whitespaces) : ""
                let topLabel = allocateLabel()
                let exitLabel = allocateLabel()
                if !initializer.isEmpty { emit(initializer) }
                emit("CONTINUE", label: topLabel)
                if !condition.isEmpty { emit("IF (.NOT.(\(condition))) GOTO \(exitLabel)") }
                try emitBody(&tokens, cursor: &cursor)
                if !step.isEmpty { emit(step) }
                emit("GOTO \(topLabel)")
                emit("CONTINUE", label: exitLabel)
                return
            }

            if upper.hasPrefix("DO ") {
                // RATFOR's `do i = 1, 10 { ... }` becomes a labelled DO.
                let endLabel = allocateLabel()
                emit("DO \(endLabel) " + statement.dropFirst(3).trimmingCharacters(in: .whitespaces))
                try emitBody(&tokens, cursor: &cursor)
                emit("CONTINUE", label: endLabel)
                return
            }

            if upper.hasPrefix("REPEAT") {
                let topLabel = allocateLabel()
                emit("CONTINUE", label: topLabel)
                try emitBody(&tokens, cursor: &cursor)
                if cursor < tokens.count, tokens[cursor].uppercased().hasPrefix("UNTIL") {
                    let condition = Self.parenthesised(tokens[cursor], after: "UNTIL")
                    cursor += 1
                    emit("IF (.NOT.(\(condition))) GOTO \(topLabel)")
                } else {
                    emit("GOTO \(topLabel)")
                }
                return
            }

            if upper == "NEXT" || upper == "BREAK" {
                // Without a loop-label stack these degrade to CONTINUE,
                // which is what the Python translator does too.
                emit("CONTINUE")
                return
            }

            // A plain FORTRAN statement passes straight through, with
            // RATFOR's C-style relations rewritten.
            emit(Self.rewriteRelations(statement))
        }

        /// A body is either a braced block or a single statement.
        private mutating func emitBody(_ tokens: inout [String], cursor: inout Int) throws {
            guard cursor < tokens.count else { return }
            if tokens[cursor] == "{" {
                cursor += 1
                try emitBlock(&tokens, cursor: &cursor, terminator: "}")
                return
            }
            let statement = tokens[cursor]
            cursor += 1
            try emitStatement(statement, &tokens, cursor: &cursor)
        }

        /// `IF (a > b)` -> the text inside the parentheses.
        static func parenthesised(_ statement: String, after keyword: String) -> String {
            var body = statement
            if body.uppercased().hasPrefix(keyword.uppercased()) {
                body = String(body.dropFirst(keyword.count))
            }
            body = body.trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("(") else { return rewriteRelations(body) }
            var depth = 0
            var result = ""
            for character in body {
                if character == "(" {
                    depth += 1
                    if depth == 1 { continue }
                }
                if character == ")" {
                    depth -= 1
                    if depth == 0 { break }
                }
                result.append(character)
            }
            return rewriteRelations(result)
        }

        /// RATFOR accepts `==`, `!=`, `<`, `>`, `<=`, `>=`, `&`, `|`, `!`;
        /// FORTRAN 77 wants `.EQ.` and friends.
        static func rewriteRelations(_ text: String) -> String {
            var result = ""
            var index = text.startIndex
            var quote: Character?
            while index < text.endIndex {
                let character = text[index]
                if let active = quote {
                    result.append(character)
                    if character == active { quote = nil }
                    index = text.index(after: index)
                    continue
                }
                if character == "'" || character == "\"" {
                    quote = character; result.append(character)
                    index = text.index(after: index)
                    continue
                }
                let remainder = text[index...]
                var matched = false
                for (source, replacement) in [("==", ".EQ."), ("!=", ".NE."), ("<=", ".LE."),
                                              (">=", ".GE."), ("&&", ".AND."), ("||", ".OR."),
                                              ("&", ".AND."), ("|", ".OR."), ("!", ".NOT."),
                                              ("<", ".LT."), (">", ".GT.")] {
                    if remainder.hasPrefix(source) {
                        result += replacement
                        index = text.index(index, offsetBy: source.count)
                        matched = true
                        break
                    }
                }
                if matched { continue }
                result.append(character)
                index = text.index(after: index)
            }
            return result
        }
    }
}
