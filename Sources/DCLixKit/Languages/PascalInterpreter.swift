import Foundation

/// VAX Pascal -- translated from `languages/pascal_interpreter.py`.
///
/// `PROGRAM` header, `CONST` / `VAR` declarations, a `BEGIN ... END.`
/// body, `WRITE` / `WRITELN` / `READLN`, `:=` assignment, `IF/THEN/ELSE`,
/// `WHILE/DO`, `FOR/TO|DOWNTO/DO`, `REPEAT/UNTIL`, `CASE/OF`, nested
/// `BEGIN/END` blocks, and `{ }` / `(* *)` comments.
///
/// Where the Python walks a line array and re-scans for block ends on
/// every iteration, this parses once into a statement tree. Same language,
/// but a `WHILE` whose body spans several lines -- or two statements on
/// one line -- behaves correctly.
public final class PascalInterpreter: LanguageInterpreter {

    public static let languageName = "PASCAL"
    public static let defaultFileType = "PAS"
    public static var summary: String {
        DCLixStrings.t("lang.sum.pascal", "VAX Pascal interpreter", "Interpréteur VAX Pascal")
    }

    // MARK: -- tokens

    private enum Token: Equatable {
        case identifier(String)
        case number(Double)
        case string(String)
        case symbol(String)      // := ; , ( ) . .. : + - * / = <> < > <= >=

        var identifierText: String? {
            if case .identifier(let text) = self { return text }
            return nil
        }
    }

    // MARK: -- statement tree

    private indirect enum Statement {
        case compound([Statement])
        case assign(target: String, index: Expression?, value: Expression)
        case write(items: [Expression], newline: Bool)
        case readln(names: [String])
        case ifThen(condition: Expression, then: Statement, `else`: Statement?)
        case whileDo(condition: Expression, body: Statement)
        case forDo(variable: String, from: Expression, to: Expression, down: Bool, body: Statement)
        case repeatUntil(body: [Statement], condition: Expression)
        case caseOf(selector: Expression, arms: [(values: [Expression], body: Statement)],
                    otherwise: Statement?)
        case empty
    }

    /// Expressions stay as source text and go through the shared safe
    /// parser -- the same arrangement the Python uses, and it keeps one
    /// evaluator behind every language.
    private struct Expression {
        let text: String
        /// A `:width[:decimals]` output format, as Pascal's WRITE takes.
        var width: Int?
        var decimals: Int?
    }

    private let context: LanguageContext
    private var variables: [String: SafeExpressionParser.Value] = [:]
    private var arrays: [String: [SafeExpressionParser.Value]] = [:]
    private var stringVariables: Set<String> = []
    private var integerVariables: Set<String> = []
    private var output: [String] = []
    private var pendingLine = ""
    private var budget: Int
    private let parser = SafeExpressionParser()

    public init(context: LanguageContext) {
        self.context = context
        self.budget = context.statementBudget
    }

    public func run(source: String) throws -> [String] {
        let stripped = Self.removeComments(source)
        var tokens = try Self.lex(stripped)
        try parseDeclarations(&tokens)
        let body = try parseBlock(&tokens)
        try execute(body)
        flushTrailing()
        return output
    }

    // MARK: -- lexing

    private static func removeComments(_ source: String) -> String {
        var result = ""
        var index = source.startIndex
        var inBrace = false
        var inParen = false
        var inString = false
        while index < source.endIndex {
            let character = source[index]
            let next = source.index(after: index)
            if inBrace {
                if character == "}" { inBrace = false }
                index = next
                continue
            }
            if inParen {
                if character == "*", next < source.endIndex, source[next] == ")" {
                    inParen = false
                    index = source.index(after: next)
                    continue
                }
                index = next
                continue
            }
            if character == "'" { inString.toggle(); result.append(character); index = next; continue }
            if !inString {
                if character == "{" { inBrace = true; index = next; continue }
                if character == "(", next < source.endIndex, source[next] == "*" {
                    inParen = true
                    index = source.index(after: next)
                    continue
                }
            }
            result.append(character)
            index = next
        }
        return result
    }

    private static func lex(_ source: String) throws -> [Token] {
        var tokens: [Token] = []
        let characters = Array(source)
        var index = 0

        while index < characters.count {
            let character = characters[index]
            if character.isWhitespace { index += 1; continue }

            if character == "'" {
                var text = ""
                index += 1
                while index < characters.count {
                    if characters[index] == "'" {
                        // Doubled quote is an escaped apostrophe.
                        if index + 1 < characters.count && characters[index + 1] == "'" {
                            text.append("'"); index += 2; continue
                        }
                        index += 1
                        break
                    }
                    text.append(characters[index]); index += 1
                }
                tokens.append(.string(text))
                continue
            }

            if character.isNumber {
                var text = ""
                while index < characters.count,
                      characters[index].isNumber
                        || (characters[index] == "."
                            && index + 1 < characters.count
                            && characters[index + 1].isNumber) {
                    text.append(characters[index]); index += 1
                }
                tokens.append(.number(Double(text) ?? 0))
                continue
            }

            if character.isLetter || character == "_" {
                var text = ""
                while index < characters.count,
                      characters[index].isLetter || characters[index].isNumber || characters[index] == "_" {
                    text.append(characters[index]); index += 1
                }
                tokens.append(.identifier(text.uppercased()))
                continue
            }

            // Two-character symbols first.
            if index + 1 < characters.count {
                let pair = String([character, characters[index + 1]])
                if [":=", "<>", "<=", ">=", ".."].contains(pair) {
                    tokens.append(.symbol(pair)); index += 2; continue
                }
            }
            tokens.append(.symbol(String(character)))
            index += 1
        }
        return tokens
    }

    // MARK: -- parsing

    private func parseDeclarations(_ tokens: inout [Token]) throws {
        var index = 0
        // Skip PROGRAM name(...) ;
        if tokens.first?.identifierText == "PROGRAM" {
            while index < tokens.count, tokens[index] != .symbol(";") { index += 1 }
            index += 1
        }

        var section = ""
        while index < tokens.count {
            if case .identifier(let word) = tokens[index] {
                if word == "BEGIN" { break }
                if ["VAR", "CONST", "TYPE", "LABEL"].contains(word) {
                    section = word; index += 1; continue
                }
                if word == "PROCEDURE" || word == "FUNCTION" {
                    // Subprograms are outside this tutor subset (the Python
                    // omits them too); skip to the matching END;
                    var depth = 0
                    while index < tokens.count {
                        if case .identifier(let inner) = tokens[index] {
                            if inner == "BEGIN" { depth += 1 }
                            if inner == "END" {
                                depth -= 1
                                if depth <= 0 { index += 1; break }
                            }
                        }
                        index += 1
                    }
                    continue
                }
            }

            switch section {
            case "CONST":
                // NAME = value ;
                guard case .identifier(let name) = tokens[index] else { index += 1; continue }
                index += 1
                guard index < tokens.count, tokens[index] == .symbol("=") else { continue }
                index += 1
                var literal: SafeExpressionParser.Value = .number(0)
                if index < tokens.count {
                    switch tokens[index] {
                    case .number(let value): literal = .number(value)
                    case .string(let text):  literal = .text(text); stringVariables.insert(name)
                    case .symbol("-"):
                        index += 1
                        if index < tokens.count, case .number(let value) = tokens[index] {
                            literal = .number(-value)
                        }
                    default: break
                    }
                }
                variables[name] = literal
                while index < tokens.count, tokens[index] != .symbol(";") { index += 1 }
                index += 1

            case "VAR":
                // a, b : INTEGER ;    |    t : ARRAY[1..10] OF REAL ;
                var names: [String] = []
                while index < tokens.count, tokens[index] != .symbol(":") {
                    if case .identifier(let name) = tokens[index] { names.append(name) }
                    index += 1
                }
                index += 1                                   // past ':'
                var typeWords: [String] = []
                var bounds: (low: Int, high: Int)?
                while index < tokens.count, tokens[index] != .symbol(";") {
                    if case .identifier(let word) = tokens[index] { typeWords.append(word) }
                    if tokens[index] == .symbol("[") {
                        var low = 1, high = 1
                        index += 1
                        if case .number(let value) = tokens[index] { low = Int(value); index += 1 }
                        if tokens[index] == .symbol("..") { index += 1 }
                        if case .number(let value) = tokens[index] { high = Int(value) }
                        bounds = (low, high)
                    }
                    index += 1
                }
                index += 1
                let typeName = typeWords.last ?? "INTEGER"
                for name in names {
                    if let bounds {
                        let count = max(1, bounds.high - bounds.low + 1)
                        guard count <= context.maximumArrayElements else {
                            throw LanguageError.runtime("array \(name) is too large")
                        }
                        arrays[name] = Array(repeating: Self.zero(for: typeName), count: count)
                    } else {
                        variables[name] = Self.zero(for: typeName)
                    }
                    if typeName == "STRING" || typeName == "CHAR" || typeName == "VARYING" {
                        stringVariables.insert(name)
                    }
                    if typeName == "INTEGER" { integerVariables.insert(name) }
                }

            default:
                index += 1
            }
        }
        tokens = Array(tokens[min(index, tokens.count)...])
    }

    private static func zero(for typeName: String) -> SafeExpressionParser.Value {
        switch typeName {
        case "STRING", "CHAR", "VARYING": return .text("")
        case "BOOLEAN": return .number(0)
        default: return .number(0)
        }
    }

    /// Parse `BEGIN ... END` and everything in between.
    private func parseBlock(_ tokens: inout [Token]) throws -> Statement {
        var cursor = 0
        guard tokens.first?.identifierText == "BEGIN" else {
            throw LanguageError.syntax("BEGIN expected", fr: "BEGIN attendu")
        }
        cursor = 1
        let body = try parseStatements(tokens, cursor: &cursor, terminators: ["END"])
        return .compound(body)
    }

    private func parseStatements(_ tokens: [Token], cursor: inout Int,
                                 terminators: Set<String>) throws -> [Statement] {
        var statements: [Statement] = []
        while cursor < tokens.count {
            if case .identifier(let word) = tokens[cursor], terminators.contains(word) {
                cursor += 1                                   // consume terminator
                return statements
            }
            if tokens[cursor] == .symbol(";") { cursor += 1; continue }
            if tokens[cursor] == .symbol(".") { cursor += 1; continue }
            statements.append(try parseStatement(tokens, cursor: &cursor))
        }
        return statements
    }

    private func parseStatement(_ tokens: [Token], cursor: inout Int) throws -> Statement {
        guard cursor < tokens.count else { return .empty }

        guard case .identifier(let word) = tokens[cursor] else {
            cursor += 1
            return .empty
        }

        switch word {
        case "BEGIN":
            cursor += 1
            return .compound(try parseStatements(tokens, cursor: &cursor, terminators: ["END"]))

        case "WRITE", "WRITELN":
            cursor += 1
            let items = try parseArgumentList(tokens, cursor: &cursor)
            return .write(items: items, newline: word == "WRITELN")

        case "READ", "READLN":
            cursor += 1
            let items = try parseArgumentList(tokens, cursor: &cursor)
            return .readln(names: items.map { $0.text.uppercased() })

        case "IF":
            cursor += 1
            let condition = parseExpression(tokens, cursor: &cursor, stopWords: ["THEN"])
            let thenBranch = try parseStatement(tokens, cursor: &cursor)
            var elseBranch: Statement?
            // An ELSE may follow, possibly after the `;` Pascal forbids
            // but real programs contain.
            var lookahead = cursor
            while lookahead < tokens.count, tokens[lookahead] == .symbol(";") { lookahead += 1 }
            if lookahead < tokens.count, tokens[lookahead].identifierText == "ELSE" {
                cursor = lookahead + 1
                elseBranch = try parseStatement(tokens, cursor: &cursor)
            }
            return .ifThen(condition: condition, then: thenBranch, else: elseBranch)

        case "WHILE":
            cursor += 1
            let condition = parseExpression(tokens, cursor: &cursor, stopWords: ["DO"])
            let body = try parseStatement(tokens, cursor: &cursor)
            return .whileDo(condition: condition, body: body)

        case "FOR":
            cursor += 1
            guard case .identifier(let name) = tokens[cursor] else {
                throw LanguageError.syntax("FOR needs a control variable")
            }
            cursor += 1
            guard tokens[cursor] == .symbol(":=") else {
                throw LanguageError.syntax("FOR needs :=")
            }
            cursor += 1
            let from = parseExpression(tokens, cursor: &cursor, stopWords: ["TO", "DOWNTO"])
            let down = tokens[max(0, cursor - 1)].identifierText == "DOWNTO"
            let to = parseExpression(tokens, cursor: &cursor, stopWords: ["DO"])
            let body = try parseStatement(tokens, cursor: &cursor)
            return .forDo(variable: name, from: from, to: to, down: down, body: body)

        case "REPEAT":
            cursor += 1
            let body = try parseStatements(tokens, cursor: &cursor, terminators: ["UNTIL"])
            let condition = parseExpression(tokens, cursor: &cursor,
                                            stopWords: ["END", "ELSE", "UNTIL"],
                                            stopAtSemicolon: true)
            return .repeatUntil(body: body, condition: condition)

        case "CASE":
            cursor += 1
            let selector = parseExpression(tokens, cursor: &cursor, stopWords: ["OF"])
            var arms: [(values: [Expression], body: Statement)] = []
            var otherwise: Statement?
            while cursor < tokens.count {
                if case .identifier(let inner) = tokens[cursor] {
                    if inner == "END" { cursor += 1; break }
                    if inner == "ELSE" || inner == "OTHERWISE" {
                        cursor += 1
                        otherwise = try parseStatement(tokens, cursor: &cursor)
                        continue
                    }
                }
                if tokens[cursor] == .symbol(";") { cursor += 1; continue }
                // label[, label] : statement
                var labels: [Expression] = []
                var current = ""
                while cursor < tokens.count, tokens[cursor] != .symbol(":") {
                    if tokens[cursor] == .symbol(",") {
                        labels.append(Expression(text: current)); current = ""
                    } else {
                        current += Self.text(of: tokens[cursor])
                    }
                    cursor += 1
                }
                if !current.isEmpty { labels.append(Expression(text: current)) }
                cursor += 1                                    // past ':'
                let body = try parseStatement(tokens, cursor: &cursor)
                arms.append((labels, body))
            }
            return .caseOf(selector: selector, arms: arms, otherwise: otherwise)

        case "END", "ELSE", "UNTIL":
            cursor += 1
            return .empty

        default:
            // Assignment: NAME := expr   or   NAME[i] := expr
            let target = word
            cursor += 1
            var indexExpression: Expression?
            if cursor < tokens.count, tokens[cursor] == .symbol("[") {
                cursor += 1
                indexExpression = parseExpression(tokens, cursor: &cursor,
                                                  stopWords: [], stopAtBracket: true)
            }
            guard cursor < tokens.count, tokens[cursor] == .symbol(":=") else {
                // A bare identifier: a procedure call this subset ignores.
                while cursor < tokens.count, tokens[cursor] != .symbol(";") { cursor += 1 }
                return .empty
            }
            cursor += 1
            let value = parseExpression(tokens, cursor: &cursor, stopWords: ["END", "ELSE", "UNTIL"],
                                        stopAtSemicolon: true)
            return .assign(target: target, index: indexExpression, value: value)
        }
    }

    /// `(a, b:8:2)` -- WRITE's argument list with its field widths.
    private func parseArgumentList(_ tokens: [Token], cursor: inout Int) throws -> [Expression] {
        guard cursor < tokens.count, tokens[cursor] == .symbol("(") else { return [] }
        cursor += 1
        var items: [Expression] = []
        var current = ""
        var formats: [Int] = []
        var depth = 1

        func flush() {
            let text = current.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty {
                var expression = Expression(text: text)
                if formats.count >= 1 { expression.width = formats[0] }
                if formats.count >= 2 { expression.decimals = formats[1] }
                items.append(expression)
            }
            current = ""
            formats = []
        }

        while cursor < tokens.count {
            let token = tokens[cursor]
            if token == .symbol("(") { depth += 1 }
            if token == .symbol(")") {
                depth -= 1
                if depth == 0 { cursor += 1; break }
            }
            if depth == 1 && token == .symbol(",") { flush(); cursor += 1; continue }
            if depth == 1 && token == .symbol(":") {
                cursor += 1
                if cursor < tokens.count, case .number(let value) = tokens[cursor] {
                    formats.append(Int(value)); cursor += 1
                }
                continue
            }
            current += Self.text(of: token)
            cursor += 1
        }
        flush()
        return items
    }

    private func parseExpression(_ tokens: [Token], cursor: inout Int,
                                 stopWords: Set<String>,
                                 stopAtSemicolon: Bool = false,
                                 stopAtBracket: Bool = false) -> Expression {
        var text = ""
        var depth = 0
        while cursor < tokens.count {
            let token = tokens[cursor]
            if case .identifier(let word) = token, depth == 0, stopWords.contains(word) {
                cursor += 1
                break
            }
            if case .identifier(let word) = token, depth == 0,
               ["THEN", "DO", "OF", "END", "ELSE", "UNTIL"].contains(word), !stopWords.isEmpty == false {
                break
            }
            if token == .symbol("(") { depth += 1 }
            if token == .symbol(")") {
                if depth == 0 { break }
                depth -= 1
            }
            if stopAtBracket, token == .symbol("]"), depth == 0 { cursor += 1; break }
            if stopAtSemicolon, token == .symbol(";"), depth == 0 { break }
            if depth == 0, token == .symbol(":") { break }
            text += Self.text(of: token)
            cursor += 1
        }
        return Expression(text: text)
    }

    private static func text(of token: Token) -> String {
        switch token {
        case .identifier(let word):
            // Pascal's word operators map onto the shared parser's.
            switch word {
            case "DIV": return " DIV "
            case "MOD": return " MOD "
            case "AND": return " AND "
            case "OR":  return " OR "
            case "NOT": return " NOT "
            default:    return word
            }
        case .number(let value): return SafeExpressionParser.format(value)
        case .string(let text):  return "\"\(text)\""
        case .symbol(let text):  return text == "=" ? "==" : text
        }
    }

    // MARK: -- execution

    private func spend() throws {
        budget -= 1
        if budget <= 0 {
            throw LanguageError.budgetExhausted()
        }
    }

    private func execute(_ statement: Statement) throws {
        try spend()
        switch statement {
        case .empty:
            return

        case .compound(let statements):
            for inner in statements { try execute(inner) }

        case .assign(let target, let indexExpression, let valueExpression):
            let value = evaluate(valueExpression)
            if let indexExpression, var array = arrays[target] {
                let index = Int(evaluate(indexExpression).doubleValue) - 1
                if array.indices.contains(index) {
                    array[index] = value
                    arrays[target] = array
                }
            } else if integerVariables.contains(target) {
                variables[target] = .number(value.doubleValue.rounded(.towardZero))
            } else if stringVariables.contains(target) {
                variables[target] = .text(value.stringValue)
            } else {
                variables[target] = value
            }

        case .write(let items, let newline):
            for item in items { pendingLine += format(item) }
            if newline { flushPending() }

        case .readln(let names):
            let list = names.isEmpty ? "" : " " + names.joined(separator: ", ")
            emit("%PASCAL-I-READLN, READLN\(list) is not available in batch mode")

        case .ifThen(let condition, let thenBranch, let elseBranch):
            if evaluate(condition).boolValue {
                try execute(thenBranch)
            } else if let elseBranch {
                try execute(elseBranch)
            }

        case .whileDo(let condition, let body):
            while evaluate(condition).boolValue {
                try spend()
                try execute(body)
            }

        case .forDo(let name, let fromExpression, let toExpression, let down, let body):
            var counter = Int(evaluate(fromExpression).doubleValue)
            let limit = Int(evaluate(toExpression).doubleValue)
            while down ? counter >= limit : counter <= limit {
                try spend()
                variables[name] = .number(Double(counter))
                try execute(body)
                counter += down ? -1 : 1
            }

        case .repeatUntil(let body, let condition):
            repeat {
                try spend()
                for inner in body { try execute(inner) }
            } while !evaluate(condition).boolValue

        case .caseOf(let selector, let arms, let otherwise):
            let value = evaluate(selector)
            for arm in arms {
                let matched = arm.values.contains { label in
                    let labelValue = evaluate(label)
                    if labelValue.isText || value.isText {
                        return labelValue.stringValue == value.stringValue
                    }
                    return labelValue.doubleValue == value.doubleValue
                }
                if matched {
                    try execute(arm.body)
                    return
                }
            }
            if let otherwise { try execute(otherwise) }
        }
    }

    private func format(_ expression: Expression) -> String {
        let value = evaluate(expression)
        var text: String
        switch value {
        case .text(let string):
            text = string
        case .number(let number):
            if let decimals = expression.decimals {
                text = String(format: "%.\(decimals)f", number)
            } else if number == number.rounded() {
                text = String(Int(number))
            } else {
                // Pascal's default real format is exponential; the tutor
                // subset prints a readable fixed form instead, as the
                // Python does.
                text = String(format: "%.6f", number)
            }
        }
        if let width = expression.width, text.count < width {
            text = String(repeating: " ", count: width - text.count) + text
        }
        return text
    }

    private func evaluate(_ expression: Expression) -> SafeExpressionParser.Value {
        parser.evaluate(expression.text, variables: environment())
    }

    private func environment() -> SafeExpressionParser.Environment {
        var table = variables
        for (name, elements) in arrays {
            for (offset, value) in elements.enumerated() {
                table[SafeExpressionParser.arrayKey(name, [offset + 1])] = value
            }
        }
        table["TRUE"] = .number(1)
        table["FALSE"] = .number(0)
        return table
    }

    /// Emit the accumulated `WRITE` text as one line. Called at the end of
    /// the program too, so a trailing `WRITE` without a `WRITELN` still
    /// reaches the terminal -- but an already-flushed buffer mustn't add a
    /// spurious blank line.
    private func flushPending(force: Bool = true) {
        guard force || !pendingLine.isEmpty else { return }
        emit(pendingLine)
        pendingLine = ""
    }

    private func flushTrailing() {
        flushPending(force: false)
    }

    private func emit(_ line: String) {
        guard output.count < context.maximumOutputLines else { return }
        output.append(line)
    }
}
