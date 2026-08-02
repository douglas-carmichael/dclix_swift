import Foundation

/// VAX COBOL -- translated from `languages/cobol_interpreter.py`.
///
/// IDENTIFICATION / DATA / PROCEDURE divisions, WORKING-STORAGE `PIC`
/// items with `VALUE` clauses, and the verb set DISPLAY, ACCEPT, MOVE,
/// ADD, SUBTRACT, MULTIPLY, DIVIDE, COMPUTE, IF/ELSE/END-IF, PERFORM
/// (including THRU, n TIMES, UNTIL and VARYING), GO TO and STOP RUN.
///
/// PERFORM is a genuine call-and-return here. The Python breaks out of
/// the calling paragraph instead of resuming after the PERFORM, which
/// means a program with a mainline that performs three paragraphs only
/// ever runs the first.
public final class CobolInterpreter: LanguageInterpreter {

    public static let languageName = "COBOL"
    public static let defaultFileType = "COB"
    public static var summary: String {
        DCLixStrings.t("lang.sum.cobol", "VAX COBOL interpreter (WORKING-STORAGE + PROCEDURE)",
                       "Interpréteur VAX COBOL (WORKING-STORAGE + PROCEDURE)")
    }

    final class Variable {
        let name: String
        let picture: String
        let isNumeric: Bool
        let length: Int
        let decimals: Int
        var value: SafeExpressionParser.Value

        init(name: String, picture: String, initial: SafeExpressionParser.Value?) {
            self.name = name.uppercased()
            let pic = picture.uppercased()
            self.picture = pic
            self.isNumeric = pic.contains("9")
            self.length = Self.length(of: pic)
            self.decimals = Self.decimals(of: pic)
            let defaultValue: SafeExpressionParser.Value = self.isNumeric ? .number(0) : .text("")
            self.value = defaultValue
            if let initial { set(initial) }
        }

        /// `PIC 9(5)` / `PIC X(20)` / `PIC 999` / `PIC XXX`.
        private static func length(of picture: String) -> Int {
            var total = 0
            var index = picture.startIndex
            while index < picture.endIndex {
                let character = picture[index]
                if "9XAZ".contains(character) {
                    // A following (n) is a repeat count.
                    let next = picture.index(after: index)
                    if next < picture.endIndex, picture[next] == "(" ,
                       let close = picture[next...].firstIndex(of: ")") {
                        let digits = picture[picture.index(after: next)..<close]
                        total += Int(digits) ?? 1
                        index = picture.index(after: close)
                        continue
                    }
                    total += 1
                }
                index = picture.index(after: index)
            }
            return max(1, total)
        }

        /// Digits after the `V` (implied decimal point).
        private static func decimals(of picture: String) -> Int {
            guard let v = picture.firstIndex(of: "V") else { return 0 }
            let tail = String(picture[picture.index(after: v)...])
            return length(of: tail.isEmpty ? "0" : tail) * (tail.isEmpty ? 0 : 1)
        }

        func set(_ newValue: SafeExpressionParser.Value) {
            if isNumeric {
                value = .number(newValue.doubleValue)
            } else {
                // Alphanumerics are fixed-length, space-filled on the right.
                let text = String(newValue.stringValue.prefix(length))
                value = .text(text + String(repeating: " ", count: max(0, length - text.count)))
            }
        }

        /// What DISPLAY prints: numerics unpadded, alphanumerics trimmed.
        var displayText: String {
            switch value {
            case .number(let number):
                if decimals > 0 {
                    return String(format: "%.\(decimals)f", number)
                }
                return number == number.rounded()
                    ? String(Int(number))
                    : SafeExpressionParser.format(number)
            case .text(let text):
                return text.trimmingCharacters(in: .whitespaces)
            }
        }
    }

    private let context: LanguageContext
    private var variables: [String: Variable] = [:]
    /// Paragraph name -> its statements, plus the declaration order so
    /// PERFORM THRU and fall-through work.
    private var paragraphs: [String: [String]] = [:]
    private var paragraphOrder: [String] = []
    private var output: [String] = []
    private var budget: Int
    private let parser = SafeExpressionParser()

    public init(context: LanguageContext) {
        self.context = context
        self.budget = context.statementBudget
    }

    public func run(source: String) throws -> [String] {
        try parse(source)
        guard !paragraphOrder.isEmpty else {
            throw LanguageError.syntax("no PROCEDURE DIVISION paragraphs found",
                                       fr: "aucun paragraphe dans PROCEDURE DIVISION")
        }
        let entry = paragraphOrder.contains("MAIN") ? "MAIN" : paragraphOrder[0]
        _ = try perform(entry, through: nil, fallThrough: true)
        return output
    }

    // MARK: -- parsing

    private func parse(_ source: String) throws {
        var lines: [String] = []
        for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            // Column-7 comment indicator, or a line that just starts with '*'.
            if line.count > 6 {
                let index = line.index(line.startIndex, offsetBy: 6)
                if line[index] == "*" { continue }
            }
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("*") { continue }
            lines.append(line)
        }

        var dataStart = -1
        var procedureStart = -1
        for (index, line) in lines.enumerated() {
            let upper = line.uppercased()
            if upper.contains("DATA DIVISION") { dataStart = index }
            if upper.contains("PROCEDURE DIVISION") { procedureStart = index }
        }

        if dataStart >= 0 {
            let end = procedureStart >= 0 ? procedureStart : lines.count
            parseDataDivision(Array(lines[dataStart..<end]))
        }
        guard procedureStart >= 0 else {
            throw LanguageError.syntax("PROCEDURE DIVISION not found", fr: "PROCEDURE DIVISION introuvable")
        }
        parseProcedureDivision(Array(lines[procedureStart...]))
    }

    private func parseDataDivision(_ lines: [String]) {
        var inWorkingStorage = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let upper = trimmed.uppercased()
            if upper.contains("WORKING-STORAGE SECTION") { inWorkingStorage = true; continue }
            if upper.contains("LINKAGE SECTION") || upper.contains("FILE SECTION") {
                inWorkingStorage = false
                continue
            }
            guard inWorkingStorage, !trimmed.isEmpty else { continue }

            // 01 ITEM-NAME PIC X(20) VALUE "text".
            var body = trimmed
            while body.hasSuffix(".") { body.removeLast() }
            let tokens = Self.tokenize(body)
            guard tokens.count >= 4,
                  tokens[0].count <= 2, Int(tokens[0]) != nil,
                  tokens[2].uppercased() == "PIC" || tokens[2].uppercased() == "PICTURE" else {
                continue
            }
            let name = tokens[1].uppercased()
            let picture = tokens[3]
            var initial: SafeExpressionParser.Value?
            if let valueIndex = tokens.firstIndex(where: { $0.uppercased() == "VALUE" }),
               valueIndex + 1 < tokens.count {
                let literal = tokens[(valueIndex + 1)...].joined(separator: " ")
                initial = Self.literal(literal)
            }
            variables[name] = Variable(name: name, picture: picture, initial: initial)
        }
    }

    private func parseProcedureDivision(_ lines: [String]) {
        var current = "MAIN"
        var body: [String] = []

        func flush() {
            if !body.isEmpty || paragraphs[current] == nil {
                paragraphs[current] = body
                if !paragraphOrder.contains(current) { paragraphOrder.append(current) }
            }
            body = []
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if trimmed.uppercased().contains("PROCEDURE DIVISION") { continue }

            // A paragraph name starts in area A and is a lone word ending
            // in a period.
            let startsInAreaA = !(line.first?.isWhitespace ?? false)
                || line.prefix(7).trimmingCharacters(in: .whitespaces).isEmpty == false
            if trimmed.hasSuffix("."), !trimmed.dropLast().contains(" "),
               startsInAreaA || Self.looksLikeParagraphName(trimmed) {
                flush()
                current = String(trimmed.dropLast()).uppercased()
                continue
            }
            body.append(trimmed)
        }
        flush()
    }

    private static func looksLikeParagraphName(_ text: String) -> Bool {
        let name = text.dropLast()
        guard !name.isEmpty else { return false }
        let upper = name.uppercased()
        // Not a statement -- statements all start with a verb.
        let verbs = ["DISPLAY", "MOVE", "ADD", "SUBTRACT", "MULTIPLY", "DIVIDE",
                     "COMPUTE", "IF", "PERFORM", "GO", "STOP", "ACCEPT", "CALL",
                     "EXIT", "CONTINUE", "END-IF", "END-PERFORM", "ELSE"]
        return !verbs.contains(where: { upper == $0 || upper.hasPrefix($0 + "-") == false && upper == $0 })
            && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    // MARK: -- execution

    private enum Flow {
        case next
        case stop
        case goTo(String)
    }

    private func spend() throws {
        budget -= 1
        if budget <= 0 {
            throw LanguageError.budgetExhausted()
        }
    }

    /// Run a paragraph (optionally THRU another), then optionally keep
    /// falling into the paragraphs that follow it -- which is what the
    /// mainline of a COBOL program does.
    @discardableResult
    private func perform(_ name: String, through: String?, fallThrough: Bool) throws -> Flow {
        var index = paragraphOrder.firstIndex(of: name.uppercased()) ?? 0
        guard paragraphs[name.uppercased()] != nil else {
            emit("%COBOL-W-NOPARA, paragraph \(name.uppercased()) not found")
            return .next
        }
        let lastIndex = through.flatMap { paragraphOrder.firstIndex(of: $0.uppercased()) }
            ?? (fallThrough ? paragraphOrder.count - 1 : index)

        while index <= lastIndex && index < paragraphOrder.count {
            let paragraph = paragraphOrder[index]
            let flow = try run(statements: paragraphs[paragraph] ?? [])
            switch flow {
            case .stop:
                return .stop
            case .goTo(let target):
                guard let jump = paragraphOrder.firstIndex(of: target.uppercased()) else {
                    emit("%COBOL-W-NOPARA, paragraph \(target.uppercased()) not found")
                    return .next
                }
                index = jump
                continue
            case .next:
                index += 1
            }
        }
        return .next
    }

    private func run(statements: [String]) throws -> Flow {
        var index = 0
        while index < statements.count {
            try spend()
            let (flow, consumed) = try execute(statements, at: index)
            switch flow {
            case .next: index += max(1, consumed)
            case .stop: return .stop
            case .goTo(let target): return .goTo(target)
            }
        }
        return .next
    }

    /// Execute the statement at `index`; returns how many statements it
    /// consumed (an IF block swallows its arms).
    private func execute(_ statements: [String], at index: Int) throws -> (Flow, Int) {
        var line = statements[index]
        while line.hasSuffix(".") { line.removeLast() }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return (.next, 1) }
        let upper = trimmed.uppercased()

        if upper.hasPrefix("DISPLAY ") {
            emit(displayStatement(String(trimmed.dropFirst(8))))
            return (.next, 1)
        }
        if upper.hasPrefix("ACCEPT ") {
            let name = trimmed.dropFirst(7).trimmingCharacters(in: .whitespaces).uppercased()
            emit("%COBOL-I-ACCEPT, ACCEPT \(name) is not available in batch mode")
            return (.next, 1)
        }
        if upper.hasPrefix("MOVE ") {
            moveStatement(String(trimmed.dropFirst(5)))
            return (.next, 1)
        }
        if upper.hasPrefix("ADD ") || upper.hasPrefix("SUBTRACT ")
            || upper.hasPrefix("MULTIPLY ") || upper.hasPrefix("DIVIDE ") {
            arithmeticStatement(trimmed)
            return (.next, 1)
        }
        if upper.hasPrefix("COMPUTE ") {
            computeStatement(String(trimmed.dropFirst(8)))
            return (.next, 1)
        }
        if upper.hasPrefix("IF ") {
            return try ifStatement(statements, at: index)
        }
        if upper.hasPrefix("PERFORM ") {
            return try performStatement(statements, at: index)
        }
        if upper.hasPrefix("GO TO ") || upper.hasPrefix("GOTO ") {
            let name = trimmed
                .dropFirst(upper.hasPrefix("GO TO ") ? 6 : 5)
                .trimmingCharacters(in: .whitespaces)
                .uppercased()
            return (.goTo(name), 1)
        }
        if upper.hasPrefix("STOP RUN") { return (.stop, 1) }
        if upper == "EXIT" || upper == "CONTINUE" || upper == "EXIT PROGRAM" { return (.next, 1) }
        if upper.hasPrefix("CALL ") {
            throw LanguageError.security("CALL is not available in the restricted environment")
        }
        return (.next, 1)
    }

    // MARK: -- individual verbs

    private func displayStatement(_ body: String) -> String {
        var text = ""
        for token in Self.tokenize(body) {
            if token.hasPrefix("\"") || token.hasPrefix("'") {
                text += String(token.dropFirst().dropLast())
            } else if let variable = variables[token.uppercased()] {
                text += variable.displayText
            } else if token.uppercased() == "SPACE" || token.uppercased() == "SPACES" {
                text += " "
            } else {
                text += token
            }
        }
        return text
    }

    private func moveStatement(_ body: String) {
        let upper = body.uppercased()
        guard let toRange = upper.range(of: " TO ") else { return }
        let sourceText = String(body[body.startIndex..<toRange.lowerBound])
            .trimmingCharacters(in: .whitespaces)
        let value = operandValue(sourceText)
        for target in body[toRange.upperBound...].split(separator: ",") {
            let name = target.trimmingCharacters(in: .whitespaces).uppercased()
            variables[name]?.set(value)
        }
    }

    private func arithmeticStatement(_ statement: String) {
        let upper = statement.uppercased()

        /// `ADD a TO b GIVING c` -- the GIVING form writes a third name.
        func giving(_ separator: String, _ combine: (Double, Double) -> Double) -> Bool {
            guard let separatorRange = upper.range(of: " \(separator) "),
                  let givingRange = upper.range(of: " GIVING ") else { return false }
            let verbEnd = statement.index(statement.startIndex,
                                          offsetBy: upper.prefix(while: { $0 != " " }).count + 1)
            let left = String(statement[verbEnd..<separatorRange.lowerBound])
            let right = String(statement[separatorRange.upperBound..<givingRange.lowerBound])
            let target = String(statement[givingRange.upperBound...])
                .trimmingCharacters(in: .whitespaces).uppercased()
            let result = combine(numeric(left), numeric(right))
            variables[target]?.set(.number(result))
            return true
        }

        /// `ADD a TO b` -- accumulate into the second name.
        func accumulate(_ separator: String, _ combine: (Double, Double) -> Double) -> Bool {
            guard let separatorRange = upper.range(of: " \(separator) ") else { return false }
            let verbEnd = statement.index(statement.startIndex,
                                          offsetBy: upper.prefix(while: { $0 != " " }).count + 1)
            let operandText = String(statement[verbEnd..<separatorRange.lowerBound])
            let targetName = String(statement[separatorRange.upperBound...])
                .trimmingCharacters(in: .whitespaces).uppercased()
            guard let variable = variables[targetName] else { return true }
            variable.set(.number(combine(variable.value.doubleValue, numeric(operandText))))
            return true
        }

        if upper.hasPrefix("ADD ") {
            if giving("TO", { $0 + $1 }) { return }
            _ = accumulate("TO", { $0 + $1 })
        } else if upper.hasPrefix("SUBTRACT ") {
            if giving("FROM", { $1 - $0 }) { return }
            _ = accumulate("FROM", { $0 - $1 })
        } else if upper.hasPrefix("MULTIPLY ") {
            if giving("BY", { $0 * $1 }) { return }
            _ = accumulate("BY", { $0 * $1 })
        } else if upper.hasPrefix("DIVIDE ") {
            if giving("INTO", { $1 == 0 ? 0 : $1 / $0 }) { return }
            if giving("BY", { $1 == 0 ? 0 : $0 / $1 }) { return }
            _ = accumulate("INTO", { $1 == 0 ? 0 : $0 / $1 })
        }
    }

    private func computeStatement(_ body: String) {
        guard let equals = body.firstIndex(of: "=") else { return }
        let target = String(body[..<equals]).trimmingCharacters(in: .whitespaces).uppercased()
        let expression = String(body[body.index(after: equals)...])
        let result = parser.evaluate(expression, variables: environment())
        variables[target]?.set(result)
    }

    private func ifStatement(_ statements: [String], at index: Int) throws -> (Flow, Int) {
        var header = statements[index]
        while header.hasSuffix(".") { header.removeLast() }
        var conditionText = String(header.dropFirst(3))
        var inlineStatement: String?

        // `IF cond THEN stmt` or `IF cond stmt` -- an inline consequence.
        let upperHeader = conditionText.uppercased()
        if let thenRange = upperHeader.range(of: " THEN ") {
            inlineStatement = String(conditionText[thenRange.upperBound...])
                .trimmingCharacters(in: .whitespaces)
            conditionText = String(conditionText[..<thenRange.lowerBound])
        } else if upperHeader.hasSuffix(" THEN") {
            conditionText = String(conditionText.dropLast(5))
        }

        let holds = condition(conditionText)

        if let inlineStatement, !inlineStatement.isEmpty {
            guard holds else { return (.next, 1) }
            return try execute([inlineStatement], at: 0)
        }

        // Block form: run to ELSE / END-IF.
        var depth = 1
        var elseIndex: Int?
        var endIndex = statements.count
        var cursor = index + 1
        while cursor < statements.count {
            let body = statements[cursor].trimmingCharacters(in: .whitespaces).uppercased()
            if body.hasPrefix("IF ") { depth += 1 }
            if body == "END-IF" || body == "END-IF." {
                depth -= 1
                if depth == 0 { endIndex = cursor; break }
            }
            if depth == 1 && (body == "ELSE" || body == "ELSE.") { elseIndex = cursor }
            cursor += 1
        }

        let range: Range<Int>
        if holds {
            range = (index + 1)..<(elseIndex ?? endIndex)
        } else if let elseIndex {
            range = (elseIndex + 1)..<endIndex
        } else {
            return (.next, endIndex - index + 1)
        }
        let flow = try run(statements: Array(statements[range]))
        return (flow, endIndex - index + 1)
    }

    private func performStatement(_ statements: [String], at index: Int) throws -> (Flow, Int) {
        var header = statements[index]
        while header.hasSuffix(".") { header.removeLast() }
        let body = String(header.dropFirst(8)).trimmingCharacters(in: .whitespaces)
        let upper = body.uppercased()

        // PERFORM VARYING i FROM a BY b UNTIL cond ... END-PERFORM
        if upper.hasPrefix("VARYING ") {
            let endIndex = Self.endOfPerform(statements, from: index)
            let bodyStatements = Array(statements[(index + 1)..<min(endIndex, statements.count)])
            let tokens = Self.tokenize(String(body.dropFirst(8)))
            guard tokens.count >= 7 else { return (.next, endIndex - index + 1) }
            let name = tokens[0].uppercased()
            let from = numeric(tokens[2])
            let by = numeric(tokens[4])
            let untilIndex = tokens.firstIndex { $0.uppercased() == "UNTIL" } ?? 5
            let conditionText = tokens[(untilIndex + 1)...].joined(separator: " ")

            let variable = variables[name] ?? {
                let created = Variable(name: name, picture: "9(9)", initial: nil)
                variables[name] = created
                return created
            }()
            variable.set(.number(from))
            while !condition(conditionText) {
                try spend()
                let flow = try run(statements: bodyStatements)
                if case .stop = flow { return (.stop, endIndex - index + 1) }
                variable.set(.number(variable.value.doubleValue + by))
            }
            return (.next, endIndex - index + 1)
        }

        // PERFORM UNTIL cond ... END-PERFORM
        if upper.hasPrefix("UNTIL ") {
            let endIndex = Self.endOfPerform(statements, from: index)
            let bodyStatements = Array(statements[(index + 1)..<min(endIndex, statements.count)])
            let conditionText = String(body.dropFirst(6))
            while !condition(conditionText) {
                try spend()
                let flow = try run(statements: bodyStatements)
                if case .stop = flow { return (.stop, endIndex - index + 1) }
            }
            return (.next, endIndex - index + 1)
        }

        // PERFORM n TIMES ... END-PERFORM
        if let timesRange = upper.range(of: " TIMES") {
            let countText = String(body[..<timesRange.lowerBound])
            let endIndex = Self.endOfPerform(statements, from: index)
            let bodyStatements = Array(statements[(index + 1)..<min(endIndex, statements.count)])
            let repeats = max(0, Int(numeric(countText)))
            for _ in 0..<repeats {
                try spend()
                let flow = try run(statements: bodyStatements)
                if case .stop = flow { return (.stop, endIndex - index + 1) }
            }
            return (.next, endIndex - index + 1)
        }

        // PERFORM paragraph [THRU paragraph]
        let tokens = Self.tokenize(body)
        guard let first = tokens.first else { return (.next, 1) }
        var through: String?
        if tokens.count >= 3,
           ["THRU", "THROUGH"].contains(tokens[1].uppercased()) {
            through = tokens[2]
        }
        let flow = try perform(first, through: through, fallThrough: false)
        return (flow, 1)
    }

    private static func endOfPerform(_ statements: [String], from index: Int) -> Int {
        var depth = 1
        var cursor = index + 1
        while cursor < statements.count {
            let body = statements[cursor].trimmingCharacters(in: .whitespaces).uppercased()
            if body.hasPrefix("PERFORM ") && !body.contains(" THRU ") { depth += 1 }
            if body == "END-PERFORM" || body == "END-PERFORM." {
                depth -= 1
                if depth == 0 { return cursor }
            }
            cursor += 1
        }
        return statements.count
    }

    // MARK: -- conditions and values

    private func condition(_ text: String) -> Bool {
        var body = text.trimmingCharacters(in: .whitespaces)
        while body.hasSuffix(".") { body.removeLast() }
        let upper = body.uppercased()

        // COBOL spells its relations out; normalise to the shared parser's
        // operators, longest phrase first so GREATER THAN OR EQUAL wins.
        let replacements: [(String, String)] = [
            ("IS NOT GREATER THAN OR EQUAL TO", "<"),
            ("IS GREATER THAN OR EQUAL TO", ">="),
            ("IS LESS THAN OR EQUAL TO", "<="),
            ("IS NOT GREATER THAN", "<="),
            ("IS NOT LESS THAN", ">="),
            ("IS NOT EQUAL TO", "<>"),
            ("IS GREATER THAN", ">"),
            ("IS LESS THAN", "<"),
            ("IS EQUAL TO", "="),
            ("NOT GREATER THAN", "<="),
            ("NOT LESS THAN", ">="),
            ("NOT EQUAL TO", "<>"),
            ("GREATER THAN", ">"),
            ("LESS THAN", "<"),
            ("EQUAL TO", "="),
            ("NOT =", "<>"),
            (" IS ", " = "),
        ]
        var normalized = upper
        for (phrase, operatorText) in replacements {
            normalized = normalized.replacingOccurrences(of: phrase, with: operatorText)
        }
        // Figurative constants.
        normalized = normalized
            .replacingOccurrences(of: "ZEROES", with: "0")
            .replacingOccurrences(of: "ZEROS", with: "0")
            .replacingOccurrences(of: "ZERO", with: "0")
            .replacingOccurrences(of: "SPACES", with: "\"\"")
            .replacingOccurrences(of: "SPACE", with: "\"\"")
        return parser.evaluate(normalized, variables: environment()).boolValue
    }

    private func operandValue(_ text: String) -> SafeExpressionParser.Value {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let literal = Self.literal(trimmed) { return literal }
        if let variable = variables[trimmed.uppercased()] { return variable.value }
        switch trimmed.uppercased() {
        case "ZERO", "ZEROS", "ZEROES": return .number(0)
        case "SPACE", "SPACES":         return .text(" ")
        default:                        return .text(trimmed)
        }
    }

    private func numeric(_ text: String) -> Double {
        operandValue(text).doubleValue
    }

    private static func literal(_ text: String) -> SafeExpressionParser.Value? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.count >= 2,
           (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
            || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
            return .text(String(trimmed.dropFirst().dropLast()))
        }
        if let number = Double(trimmed) { return .number(number) }
        return nil
    }

    private func environment() -> SafeExpressionParser.Environment {
        var table: SafeExpressionParser.Environment = [:]
        for (name, variable) in variables { table[name] = variable.value }
        return table
    }

    private func emit(_ line: String) {
        guard output.count < context.maximumOutputLines else { return }
        output.append(line)
    }

    /// Split on whitespace, keeping quoted strings whole (COBOL literals
    /// often contain spaces).
    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        for character in text {
            if let active = quote {
                current.append(character)
                if character == active {
                    quote = nil
                    tokens.append(current)
                    current = ""
                }
                continue
            }
            if character == "\"" || character == "'" {
                if !current.trimmingCharacters(in: .whitespaces).isEmpty {
                    tokens.append(current.trimmingCharacters(in: .whitespaces))
                }
                current = String(character)
                quote = character
                continue
            }
            if character.isWhitespace {
                if !current.isEmpty { tokens.append(current); current = "" }
                continue
            }
            current.append(character)
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}
