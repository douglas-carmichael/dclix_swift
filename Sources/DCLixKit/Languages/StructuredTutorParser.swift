import Foundation

/// Compiles a `StructuredDialect`'s source into the shared
/// `TutorStatement` tree. One parser for Ada, PL/I, CORAL 66 and BLISS,
/// driven entirely by the dialect's keyword table.
struct StructuredTutorParser {

    let dialect: StructuredDialect
    let runtime: TutorRuntime

    /// Logical statements, in source order.
    private var statements: [String] = []
    private var cursor = 0

    init(dialect: StructuredDialect, runtime: TutorRuntime) {
        self.dialect = dialect
        self.runtime = runtime
    }

    // MARK: -- entry point

    mutating func compile(_ source: String) throws -> TutorStatement {
        statements = Self.split(source, dialect: dialect)
        cursor = 0
        let body = try parseStatements(until: [])
        return .block(body)
    }

    // MARK: -- lexical pass

    /// Strip comments, then break the source into logical statements:
    /// terminator-separated, with block keywords standing alone.
    static func split(_ source: String, dialect: StructuredDialect) -> [String] {
        var text = source

        // Block comments first, so a line comment inside one is ignored.
        if let block = dialect.blockComment {
            while let open = text.range(of: block.open),
                  let close = text.range(of: block.close, range: open.upperBound..<text.endIndex) {
                text.removeSubrange(open.lowerBound..<close.upperBound)
            }
        }

        var cleaned: [String] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine)
            for marker in dialect.lineComments {
                if let range = Self.rangeOutsideQuotes(of: marker, in: line) {
                    line = String(line[..<range.lowerBound])
                }
            }
            line = dialect.normalize(line).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            cleaned.append(line)
        }

        // Re-split on the statement terminator so `A := 1; B := 2` works,
        // while never splitting inside a string literal or parentheses.
        var result: [String] = []
        for line in cleaned {
            var current = ""
            var quote: Character?
            var depth = 0
            for character in line {
                if let active = quote {
                    current.append(character)
                    if character == active { quote = nil }
                    continue
                }
                switch character {
                case "'", "\"":
                    quote = character; current.append(character)
                case "(", "[":
                    depth += 1; current.append(character)
                case ")", "]":
                    depth -= 1; current.append(character)
                case dialect.terminator where depth == 0:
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

    private static func rangeOutsideQuotes(of marker: String, in line: String) -> Range<String.Index>? {
        var quote: Character?
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if let active = quote {
                if character == active { quote = nil }
            } else if character == "'" || character == "\"" {
                quote = character
            } else if line[index...].hasPrefix(marker) {
                return index..<line.index(index, offsetBy: marker.count)
            }
            index = line.index(after: index)
        }
        return nil
    }

    // MARK: -- statement parsing

    private mutating func parseStatements(until terminators: [String]) throws -> [TutorStatement] {
        var result: [TutorStatement] = []
        while cursor < statements.count {
            let statement = statements[cursor]
            if Self.matchesAny(statement, terminators) { return result }
            cursor += 1
            if let compiled = try compile(statement) { result.append(compiled) }
        }
        return result
    }

    /// True when `statement` begins with any of `keywords` (whole word).
    private static func matchesAny(_ statement: String, _ keywords: [String]) -> Bool {
        let upper = statement.uppercased()
        for keyword in keywords {
            if upper == keyword { return true }
            if upper.hasPrefix(keyword + " ") { return true }
        }
        return false
    }

    private static func startsWith(_ statement: String, _ keyword: String) -> Bool {
        let upper = statement.uppercased()
        return upper == keyword || upper.hasPrefix(keyword + " ") || upper.hasPrefix(keyword + "(")
    }

    private mutating func compile(_ statement: String) throws -> TutorStatement? {
        let upper = statement.uppercased()

        if dialect.ignoredKeywords.contains(where: { Self.startsWith(statement, $0) }) {
            return nil
        }
        // A stray block terminator -- the closing END of the program unit,
        // or one whose opener was itself ignored. Not a routine call.
        if (dialect.endKeywords + dialect.endLoopKeywords + ["END", "ENDIF", "END IF"])
            .contains(where: { upper == $0 || upper.hasPrefix($0 + " ") }) {
            return nil
        }

        // Declarations.
        if let declaration = try parseDeclaration(statement) { return declaration }

        // Routine definition.
        for keyword in dialect.routineKeywords where Self.startsWith(statement, keyword) {
            try parseRoutine(statement, keyword: keyword)
            return nil
        }

        // IF ... THEN
        if Self.startsWith(statement, dialect.ifKeyword) {
            return try parseIf(statement)
        }

        // WHILE ... LOOP/DO
        if Self.startsWith(statement, dialect.whileKeyword) {
            let condition = Self.between(statement,
                                         after: dialect.whileKeyword,
                                         before: [dialect.loopKeyword, "DO"])
            let body = try parseStatements(until: dialect.endLoopKeywords)
            consumeEnd(dialect.endLoopKeywords)
            return .whileDo(condition: condition, body: .block(body))
        }

        // FOR ...
        if Self.startsWith(statement, dialect.forKeyword)
            || (dialect.forStyle == .pliDo && Self.startsWith(statement, "DO")
                && upper.contains(" TO ")) {
            return try parseFor(statement)
        }

        // CASE ... IS / OF
        if Self.startsWith(statement, dialect.caseKeyword) {
            return try parseCase(statement)
        }

        // Output.
        for keyword in dialect.writeLineKeywords where Self.startsWith(statement, keyword) {
            return .output(items: Self.argumentList(statement, after: keyword), newline: true)
        }
        for keyword in dialect.writeKeywords where Self.startsWith(statement, keyword) {
            return .output(items: Self.argumentList(statement, after: keyword), newline: false)
        }
        for keyword in dialect.readKeywords where Self.startsWith(statement, keyword) {
            return .input(names: Self.argumentList(statement, after: keyword))
        }

        // Control transfer.
        for keyword in dialect.gotoKeywords where Self.startsWith(statement, keyword) {
            let label = String(statement.dropFirst(keyword.count)).trimmingCharacters(in: .whitespaces)
            return .jump(label)
        }
        if Self.startsWith(statement, dialect.returnKeyword) { return .returnFromRoutine }
        if dialect.stopKeywords.contains(where: { Self.startsWith(statement, $0) }) { return .stop }
        if Self.startsWith(statement, dialect.callKeyword) {
            var body = String(statement.dropFirst(dialect.callKeyword.count))
                .trimmingCharacters(in: .whitespaces)
            if let open = body.firstIndex(of: "(") { body = String(body[..<open]) }
            return .call(name: body.trimmingCharacters(in: .whitespaces))
        }

        // A bare `LABEL:` line.
        if statement.hasSuffix(":"), !statement.dropLast().contains(" ") {
            return .label(String(statement.dropLast()))
        }

        // Assignment.
        if let range = statement.range(of: dialect.assignment) {
            // For dialects whose assignment is `=`, make sure this isn't a
            // comparison (`IF A = B` never reaches here, but `A == B` might).
            let target = String(statement[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let expression = String(statement[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if let open = target.firstIndex(of: "("), let close = target.lastIndex(of: ")") {
                return .assign(target: String(target[..<open]).trimmingCharacters(in: .whitespaces),
                               index: String(target[target.index(after: open)..<close]),
                               expression: expression)
            }
            if let open = target.firstIndex(of: "["), let close = target.lastIndex(of: "]") {
                return .assign(target: String(target[..<open]).trimmingCharacters(in: .whitespaces),
                               index: String(target[target.index(after: open)..<close]),
                               expression: expression)
            }
            return .assign(target: target, index: nil, expression: expression)
        }

        // An unrecognised bare word is a routine call, which is how every
        // one of these dialects spells it.
        if !statement.contains(" ") && !statement.isEmpty {
            return .call(name: statement)
        }
        return nil
    }

    // MARK: -- pieces

    private mutating func parseDeclaration(_ statement: String) throws -> TutorStatement? {
        var body = statement
        var matchedPrefix = false
        for prefix in dialect.declarationPrefixes where Self.startsWith(statement, prefix) {
            body = String(statement.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            matchedPrefix = true
            break
        }

        let upper = body.uppercased()
        // Ada / CORAL: `NAME : INTEGER;` or `NAME : ARRAY[1:10] OF REAL;`
        // PL/I:        `DCL NAME FIXED;`
        var names: [String] = []
        var typeText = ""

        if let colon = body.firstIndex(of: ":"),
           !body[body.startIndex..<colon].contains("("),
           dialect.assignment != ":" ,
           !upper.hasPrefix("WHEN ") {
            // Not an assignment (`:=` was handled earlier because the
            // caller checks declarations first only when the colon is not
            // part of `:=`).
            let afterColon = body.index(after: colon)
            if afterColon < body.endIndex, body[afterColon] == "=" { return nil }
            names = body[..<colon]
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            typeText = String(body[afterColon...]).trimmingCharacters(in: .whitespaces)
        } else if matchedPrefix {
            let tokens = body.split(separator: " ", maxSplits: 1).map(String.init)
            guard tokens.count >= 1 else { return nil }
            names = tokens[0].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            typeText = tokens.count > 1 ? tokens[1] : "FIXED"
        } else if let keyword = dialect.declarationKeywords.first(where: { Self.startsWith(statement, $0) }) {
            // CORAL / BLISS: `INTEGER A, B;`
            names = statement.dropFirst(keyword.count)
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            typeText = keyword
        } else {
            return nil
        }

        guard !names.isEmpty else { return nil }
        let typeUpper = typeText.uppercased()
        // Anything that isn't a recognised type word is not a declaration.
        let known = dialect.declarationKeywords + ["ARRAY", "FIXED", "FLOAT", "CHAR", "BIT",
                                                   "LONG", "WORD", "BYTE", "UNSIGNED", "VECTOR",
                                                   "CONSTANT", "NATURAL", "POSITIVE"]
        guard known.contains(where: { typeUpper.contains($0) }) else { return nil }

        // ARRAY [lo:hi] OF type   |   ARRAY (1..10) OF type
        var bounds: (low: Int, high: Int)?
        if typeUpper.contains("ARRAY") || typeUpper.contains("VECTOR") {
            let digits = typeText.split(whereSeparator: { !"0123456789-".contains($0) })
                .compactMap { Int($0) }
            if digits.count >= 2 { bounds = (digits[0], digits[1]) }
            else if digits.count == 1 { bounds = (1, digits[0]) }
        }

        var initialValue: SafeExpressionParser.Value?
        if let range = typeText.range(of: dialect.assignment) {
            initialValue = runtime.evaluate(String(typeText[range.upperBound...]))
        } else if let equals = typeUpper.range(of: " INIT ") ?? typeUpper.range(of: " INITIAL ") {
            initialValue = runtime.evaluate(String(typeText[equals.upperBound...])
                .trimmingCharacters(in: CharacterSet(charactersIn: "() ")))
        }

        let isInteger = typeUpper.contains("INTEGER") || typeUpper.contains("FIXED")
            || typeUpper.contains("LONG") || typeUpper.contains("WORD")
            || typeUpper.contains("BYTE") || typeUpper.contains("NATURAL")
            || typeUpper.contains("POSITIVE")
        let isString = typeUpper.contains("STRING") || typeUpper.contains("CHAR")

        for rawName in names {
            let name = rawName.split(separator: "(").first
                .map { $0.trimmingCharacters(in: .whitespaces) }?.uppercased() ?? rawName.uppercased()
            guard !name.isEmpty else { continue }
            if isInteger { runtime.integerNames.insert(name) }
            if isString { runtime.stringNames.insert(name) }
            if let bounds {
                let count = max(1, bounds.high - bounds.low + 1)
                guard count <= runtime.context.maximumArrayElements else {
                    throw LanguageError.runtime("array \(name) is too large")
                }
                runtime.arrays[name] = Array(repeating: isString ? .text("") : .number(0),
                                             count: count)
                runtime.arrayLowerBounds[name] = bounds.low
            } else {
                runtime.variables[name] = initialValue ?? (isString ? .text("") : .number(0))
            }
        }
        return nil
    }

    private mutating func parseRoutine(_ statement: String, keyword: String) throws {
        var body = String(statement.dropFirst(keyword.count)).trimmingCharacters(in: .whitespaces)
        if let open = body.firstIndex(of: "(") { body = String(body[..<open]) }
        for marker in dialect.routineBodyKeywords {
            if let range = body.uppercased().range(of: " \(marker)") {
                body = String(body[..<range.lowerBound])
            }
        }
        let name = body.trimmingCharacters(in: .whitespaces)
            .split(separator: " ").first.map(String.init)?.uppercased() ?? ""
        // Skip the `IS` / `BEGIN` line the body may start with.
        if cursor < statements.count,
           dialect.routineBodyKeywords.contains(statements[cursor].uppercased()) {
            cursor += 1
        }
        let statements = try parseStatements(until: dialect.endKeywords)
        consumeEnd(dialect.endKeywords)
        guard !name.isEmpty else { return }
        runtime.routines[name] = .block(statements)
    }

    private mutating func parseIf(_ statement: String) throws -> TutorStatement {
        let condition = Self.between(statement,
                                     after: dialect.ifKeyword,
                                     before: [dialect.thenKeyword])
        var terminators = dialect.endKeywords + [dialect.elseKeyword] + dialect.elseIfKeywords
        let thenBranch = try parseStatements(until: terminators)

        var elseBranch: TutorStatement?
        if cursor < statements.count {
            let next = statements[cursor].uppercased()
            if dialect.elseIfKeywords.contains(where: { next == $0 || next.hasPrefix($0 + " ") }) {
                // ELSIF cond THEN ... -- recurse as a nested IF.
                let elsif = statements[cursor]
                cursor += 1
                let rewritten = dialect.elseIfKeywords.reduce(elsif) { text, keyword in
                    text.uppercased().hasPrefix(keyword)
                        ? dialect.ifKeyword + String(text.dropFirst(keyword.count))
                        : text
                }
                elseBranch = try parseIf(rewritten)
                return .ifThen(condition: condition, then: .block(thenBranch), otherwise: elseBranch)
            }
            if next == dialect.elseKeyword || next.hasPrefix(dialect.elseKeyword + " ") {
                cursor += 1
                terminators = dialect.endKeywords
                elseBranch = .block(try parseStatements(until: terminators))
            }
        }
        consumeEnd(dialect.endKeywords)
        return .ifThen(condition: condition, then: .block(thenBranch), otherwise: elseBranch)
    }

    private mutating func parseFor(_ statement: String) throws -> TutorStatement {
        var name = ""
        var from = "1", to = "1", step = "1"
        var reverse = false

        switch dialect.forStyle {
        case .adaRange:
            // FOR i IN [REVERSE] low .. high LOOP
            let body = Self.between(statement, after: dialect.forKeyword,
                                    before: [dialect.loopKeyword, "DO"])
            let parts = body.split(separator: " ", maxSplits: 1).map(String.init)
            name = parts.first ?? "I"
            var range = parts.count > 1 ? parts[1] : ""
            if range.uppercased().hasPrefix("IN ") { range = String(range.dropFirst(3)) }
            if range.uppercased().hasPrefix("REVERSE ") {
                reverse = true
                range = String(range.dropFirst(8))
            }
            if let dots = range.range(of: "..") {
                from = String(range[..<dots.lowerBound])
                to = String(range[dots.upperBound...])
            }

        case .algolStep:
            // FOR i := low STEP s UNTIL high DO
            let body = Self.between(statement, after: dialect.forKeyword,
                                    before: [dialect.loopKeyword, "DO"])
            guard let assign = body.range(of: dialect.assignment) else { break }
            name = String(body[..<assign.lowerBound]).trimmingCharacters(in: .whitespaces)
            var rest = String(body[assign.upperBound...])
            if let stepRange = rest.uppercased().range(of: " STEP ") {
                from = String(rest[..<stepRange.lowerBound])
                rest = String(rest[stepRange.upperBound...])
                if let untilRange = rest.uppercased().range(of: " UNTIL ") {
                    step = String(rest[..<untilRange.lowerBound])
                    to = String(rest[untilRange.upperBound...])
                }
            } else if let untilRange = rest.uppercased().range(of: " UNTIL ") {
                from = String(rest[..<untilRange.lowerBound])
                to = String(rest[untilRange.upperBound...])
            }

        case .pliDo:
            // DO i = low TO high [BY step];
            let body = statement.uppercased().hasPrefix("DO")
                ? String(statement.dropFirst(2))
                : String(statement.dropFirst(dialect.forKeyword.count))
            guard let equals = body.firstIndex(of: "=") else { break }
            name = String(body[..<equals]).trimmingCharacters(in: .whitespaces)
            var rest = String(body[body.index(after: equals)...])
            if let byRange = rest.uppercased().range(of: " BY ") {
                step = String(rest[byRange.upperBound...])
                rest = String(rest[..<byRange.lowerBound])
            }
            if let toRange = rest.uppercased().range(of: " TO ") {
                from = String(rest[..<toRange.lowerBound])
                to = String(rest[toRange.upperBound...])
            }
        }

        let terminators = dialect.endLoopKeywords
        let body = try parseStatements(until: terminators)
        consumeEnd(terminators)
        runtime.integerNames.insert(name.uppercased())
        return .forLoop(variable: name, from: from, to: to, step: step,
                        reverse: reverse, body: .block(body))
    }

    private mutating func parseCase(_ statement: String) throws -> TutorStatement {
        let selector = Self.between(statement, after: dialect.caseKeyword,
                                    before: [dialect.caseOfKeyword, "OF"])
        var arms: [(labels: [String], body: TutorStatement)] = []
        var otherwise: TutorStatement?

        while cursor < statements.count {
            let next = statements[cursor]
            if Self.matchesAny(next, dialect.endKeywords + ["END CASE"]) { break }
            guard Self.startsWith(next, dialect.whenKeyword) else { cursor += 1; continue }
            cursor += 1

            var header = String(next.dropFirst(dialect.whenKeyword.count))
                .trimmingCharacters(in: .whitespaces)
            if let arrow = header.range(of: "=>") { header = String(header[..<arrow.lowerBound]) }
            if header.hasSuffix(":") { header = String(header.dropLast()) }
            let labels = header.split(separator: "|")
                .flatMap { $0.split(separator: ",") }
                .map { $0.trimmingCharacters(in: .whitespaces) }

            let body = try parseStatements(until: [dialect.whenKeyword] + dialect.endKeywords + ["END CASE"])
            if labels.contains(where: { $0.uppercased() == dialect.othersKeyword }) {
                otherwise = .block(body)
            } else {
                arms.append((labels, .block(body)))
            }
        }
        consumeEnd(dialect.endKeywords + ["END CASE"])
        return .caseOf(selector: selector, arms: arms, otherwise: otherwise)
    }

    private mutating func consumeEnd(_ keywords: [String]) {
        guard cursor < statements.count else { return }
        if Self.matchesAny(statements[cursor], keywords) { cursor += 1 }
    }

    // MARK: -- text helpers

    /// The text between `keyword` and whichever of `stops` appears first.
    static func between(_ statement: String, after keyword: String, before stops: [String]) -> String {
        var body = statement
        if body.uppercased().hasPrefix(keyword.uppercased()) {
            body = String(body.dropFirst(keyword.count))
        }
        let upper = body.uppercased()
        var cut = body.endIndex
        for stop in stops {
            if let range = upper.range(of: " \(stop.uppercased())") ?? upper.range(of: stop.uppercased()),
               range.lowerBound < cut {
                cut = range.lowerBound
            }
        }
        return String(body[..<cut]).trimmingCharacters(in: .whitespaces)
    }

    /// `PUT_LINE("a", b)` / `WRITE 'a', b` -> the argument expressions.
    static func argumentList(_ statement: String, after keyword: String) -> [String] {
        var body = statement
        if body.uppercased().hasPrefix(keyword.uppercased()) {
            body = String(body.dropFirst(keyword.count))
        }
        body = body.trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("("), body.hasSuffix(")") {
            body = String(body.dropFirst().dropLast())
        }
        guard !body.isEmpty else { return [] }

        var items: [String] = []
        var current = ""
        var quote: Character?
        var depth = 0
        for character in body {
            if let active = quote {
                current.append(character)
                if character == active { quote = nil }
                continue
            }
            switch character {
            case "'", "\"":
                quote = character; current.append(character)
            case "(", "[":
                depth += 1; current.append(character)
            case ")", "]":
                depth -= 1; current.append(character)
            case "," where depth == 0, "&" where depth == 0:
                items.append(current.trimmingCharacters(in: .whitespaces)); current = ""
            default:
                current.append(character)
            }
        }
        let last = current.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty { items.append(last) }
        return items
    }
}

/// Base class for the four Algol-family tutors: they differ only in their
/// dialect table.
public class StructuredTutorInterpreter {

    class var dialect: StructuredDialect {
        fatalError("subclass must supply a dialect")
    }

    let context: LanguageContext

    public required init(context: LanguageContext) {
        self.context = context
    }

    func execute() throws -> [String] {
        fatalError("unused")
    }

    func run(source: String, dialect: StructuredDialect) throws -> [String] {
        let runtime = TutorRuntime(context: context, dialectName: dialect.name)
        var parser = StructuredTutorParser(dialect: dialect, runtime: runtime)
        let program = try parser.compile(source)
        return try runtime.run(program)
    }
}
