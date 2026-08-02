import Foundation

/// VAX BASIC -- translated from `languages/basic_interpreter.py`.
///
/// Classic line-numbered BASIC: PRINT, LET, IF/THEN, FOR/NEXT,
/// GOSUB/RETURN, GOTO, DIM, DATA/READ/RESTORE, REM, END, and the
/// built-in function set. Expressions go through `SafeExpressionParser`,
/// never anything eval-shaped.
public final class BasicInterpreter: LanguageInterpreter {

    public static let languageName = "BASIC"
    public static let defaultFileType = "BAS"
    public static var summary: String {
        DCLixStrings.t("lang.sum.basic", "VAX BASIC interpreter (line-numbered)",
                       "Interpréteur VAX BASIC (numéroté)")
    }

    /// A scalar or array variable. `$`-suffixed names are strings, as in
    /// every BASIC since Dartmouth.
    final class Variable {
        let name: String
        let isString: Bool
        var scalar: SafeExpressionParser.Value
        var dimensions: [Int]
        var elements: [SafeExpressionParser.Value]

        init(name: String, value: SafeExpressionParser.Value? = nil) {
            self.name = name.uppercased()
            self.isString = name.uppercased().hasSuffix("$")
            self.dimensions = []
            self.elements = []
            self.scalar = value ?? (self.isString ? .text("") : .number(0))
        }

        init(name: String, dimensions: [Int]) {
            self.name = name.uppercased()
            self.isString = name.uppercased().hasSuffix("$")
            self.dimensions = dimensions
            // BASIC arrays are 0..n inclusive, so DIM A(10) has 11 slots.
            let count = dimensions.reduce(1) { $0 * ($1 + 1) }
            self.elements = Array(repeating: self.isString ? .text("") : .number(0),
                                  count: max(1, count))
            self.scalar = self.isString ? .text("") : .number(0)
        }

        var isArray: Bool { !dimensions.isEmpty }

        private func offset(_ indices: [Int]) -> Int? {
            guard indices.count == dimensions.count else { return nil }
            var index = 0
            for (position, value) in indices.enumerated() {
                guard value >= 0, value <= dimensions[position] else { return nil }
                index = index * (dimensions[position] + 1) + value
            }
            return index < elements.count ? index : nil
        }

        func get(_ indices: [Int]?) -> SafeExpressionParser.Value {
            guard isArray, let indices, let index = offset(indices) else { return scalar }
            return elements[index]
        }

        func set(_ value: SafeExpressionParser.Value, indices: [Int]?) {
            let coerced = coerce(value)
            guard isArray, let indices, let index = offset(indices) else {
                scalar = coerced
                return
            }
            elements[index] = coerced
        }

        private func coerce(_ value: SafeExpressionParser.Value) -> SafeExpressionParser.Value {
            isString ? .text(value.stringValue) : .number(value.doubleValue)
        }
    }

    private struct ForFrame {
        let variable: String
        let limit: Double
        let step: Double
        let bodyIndex: Int      // index into sortedLines of the line AFTER the FOR
    }

    private let context: LanguageContext
    private var variables: [String: Variable] = [:]
    private var programLines: [Int: String] = [:]
    private var sortedLines: [Int] = []
    private var currentIndex = 0
    private var gosubStack: [Int] = []
    private var forStack: [ForFrame] = []
    private var output: [String] = []
    private var dataValues: [SafeExpressionParser.Value] = []
    private var dataPointer = 0
    private var budget: Int
    private var parser = SafeExpressionParser()

    public init(context: LanguageContext) {
        self.context = context
        self.budget = context.statementBudget
    }

    // MARK: -- entry point

    public func run(source: String) throws -> [String] {
        try parse(source)
        guard !sortedLines.isEmpty else {
            throw LanguageError.syntax("no executable statements found",
                                       fr: "aucune instruction exécutable trouvée")
        }
        try execute()
        return output
    }

    // MARK: -- parsing

    private func parse(_ source: String) throws {
        for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            // "100 PRINT ..." -- a line number then the statement.
            let digits = line.prefix { $0.isNumber }
            guard !digits.isEmpty, let number = Int(digits) else {
                // Un-numbered lines are tolerated (BASIC-PLUS style); they
                // get synthetic numbers after the highest so far.
                let synthetic = (programLines.keys.max() ?? 0) + 1
                programLines[synthetic] = line
                continue
            }
            let statement = line.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)
            guard !statement.isEmpty else { continue }
            if statement.uppercased().hasPrefix("DATA ") {
                parseData(statement)
            }
            programLines[number] = statement
        }
        sortedLines = programLines.keys.sorted()
    }

    private func parseData(_ statement: String) {
        let body = statement.dropFirst(5).trimmingCharacters(in: .whitespaces)
        for token in Self.splitTopLevel(String(body), separator: ",") {
            let value = token.trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                dataValues.append(.text(String(value.dropFirst().dropLast())))
            } else if let number = Double(value) {
                dataValues.append(.number(number))
            } else {
                dataValues.append(.text(value))
            }
        }
    }

    // MARK: -- execution

    private func execute() throws {
        currentIndex = 0
        while currentIndex < sortedLines.count {
            try spend()
            let lineNumber = sortedLines[currentIndex]
            guard let statement = programLines[lineNumber] else { currentIndex += 1; continue }

            let outcome = try step(statement, lineNumber: lineNumber)
            switch outcome {
            case .next:
                currentIndex += 1
            case .stop:
                return
            case .jump(let target):
                guard let index = sortedLines.firstIndex(of: target) else {
                    throw LanguageError.runtime("undefined line number \(target)",
                                                fr: "numéro de ligne indéfini \(target)", line: lineNumber)
                }
                currentIndex = index
            case .jumpToIndex(let index):
                currentIndex = index
            }
        }
    }

    private enum Outcome {
        case next
        case stop
        case jump(Int)
        case jumpToIndex(Int)
    }

    private func spend() throws {
        budget -= 1
        if budget <= 0 {
            throw LanguageError.budgetExhausted()
        }
    }

    private func step(_ rawStatement: String, lineNumber: Int) throws -> Outcome {
        // BASIC allows several statements per line separated by ':'.
        let parts = Self.splitTopLevel(rawStatement, separator: ":")
        var result: Outcome = .next
        for part in parts {
            let statement = part.trimmingCharacters(in: .whitespaces)
            guard !statement.isEmpty else { continue }
            result = try executeOne(statement, lineNumber: lineNumber)
            if case .next = result { continue }
            return result
        }
        return result
    }

    private func executeOne(_ statement: String, lineNumber: Int) throws -> Outcome {
        let upper = statement.uppercased()

        if upper == "REM" || upper.hasPrefix("REM ") || statement.hasPrefix("!") { return .next }
        if upper.hasPrefix("DATA ") || upper == "DATA" { return .next }

        if upper == "PRINT" { emit(""); return .next }
        if upper.hasPrefix("PRINT ") || upper.hasPrefix("PRINT\t") {
            emit(try printStatement(String(statement.dropFirst(5))))
            return .next
        }

        if upper.hasPrefix("INPUT ") {
            let variables = statement.dropFirst(6).trimmingCharacters(in: .whitespaces)
            emit("%BASIC-I-INPUT, INPUT \(variables) is not available in batch mode")
            return .next
        }

        if upper.hasPrefix("FOR ") {
            try forStatement(String(statement.dropFirst(4)), lineNumber: lineNumber)
            return .next
        }

        if upper.hasPrefix("NEXT") {
            return try nextStatement()
        }

        if upper.hasPrefix("IF ") {
            return try ifStatement(statement, lineNumber: lineNumber)
        }

        if upper.hasPrefix("GOTO ") || upper.hasPrefix("GO TO ") {
            let target = statement.drop { !$0.isNumber }
            guard let number = Int(target.prefix { $0.isNumber }) else {
                throw LanguageError.syntax("GOTO needs a line number", line: lineNumber)
            }
            return .jump(number)
        }

        if upper.hasPrefix("GOSUB ") {
            guard let number = Int(statement.dropFirst(6).trimmingCharacters(in: .whitespaces)) else {
                throw LanguageError.syntax("GOSUB needs a line number", line: lineNumber)
            }
            gosubStack.append(currentIndex)
            return .jump(number)
        }

        if upper == "RETURN" {
            guard let caller = gosubStack.popLast() else {
                throw LanguageError.runtime("RETURN without GOSUB", fr: "RETURN sans GOSUB", line: lineNumber)
            }
            return .jumpToIndex(caller + 1)
        }

        if upper.hasPrefix("DIM ") {
            try dimStatement(String(statement.dropFirst(4)))
            return .next
        }

        if upper.hasPrefix("READ ") {
            try readStatement(String(statement.dropFirst(5)))
            return .next
        }

        if upper == "RESTORE" { dataPointer = 0; return .next }

        if upper == "END" || upper == "STOP" { return .stop }

        if upper.hasPrefix("LET ") {
            try assignment(String(statement.dropFirst(4)))
            return .next
        }

        // Bare assignment: `A = 3`. Guarded so an unrecognised keyword
        // isn't silently treated as one.
        if statement.contains("=") {
            try assignment(statement)
            return .next
        }

        throw LanguageError.syntax("unrecognized statement '\(statement)'",
                                   fr: "instruction non reconnue '\(statement)'", line: lineNumber)
    }

    // MARK: -- statements

    private func printStatement(_ body: String) throws -> String {
        let content = body.trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return "" }

        // Items separated by ';' (join) or ',' (tab to the next column).
        var text = ""
        var current = ""
        var inQuote = false
        var depth = 0

        func flush(_ separator: Character?) throws {
            let item = current.trimmingCharacters(in: .whitespaces)
            current = ""
            if !item.isEmpty {
                text += render(evaluate(item))
            }
            if separator == "," { text += "\t" }
        }

        for character in content {
            switch character {
            case "\"":
                inQuote.toggle(); current.append(character)
            case "(" where !inQuote:
                depth += 1; current.append(character)
            case ")" where !inQuote:
                depth -= 1; current.append(character)
            case ";" where !inQuote && depth == 0:
                try flush(";")
            case "," where !inQuote && depth == 0:
                try flush(",")
            default:
                current.append(character)
            }
        }
        try flush(nil)
        return text
    }

    /// BASIC prints numbers in a signed field: a leading space where the
    /// minus sign would go, and a trailing space separating the next item.
    /// (The Python drops both, which runs `"Iteration"; I` together as
    /// `Iteration1`; VAX BASIC prints `Iteration 1 `.)
    private func render(_ value: SafeExpressionParser.Value) -> String {
        switch value {
        case .text(let text):
            return text
        case .number(let number):
            let digits = SafeExpressionParser.format(number)
            return (number < 0 ? digits : " " + digits) + " "
        }
    }

    private func assignment(_ body: String) throws {
        guard let equals = Self.topLevelIndex(of: "=", in: body) else { return }
        let target = String(body[..<equals]).trimmingCharacters(in: .whitespaces)
        let expression = String(body[body.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
        let value = evaluate(expression)

        let (name, indices) = try reference(target)
        if let variable = variables[name] {
            variable.set(value, indices: indices)
        } else {
            let variable = Variable(name: name, value: value)
            variables[name] = variable
            variable.set(value, indices: nil)
        }
    }

    private func ifStatement(_ statement: String, lineNumber: Int) throws -> Outcome {
        // NOTE: every keyword search below runs case-insensitively on the
        // ORIGINAL string. Searching an `uppercased()` copy and then
        // subscripting the original with the resulting index is a bug --
        // the two are different String instances and their indices are not
        // interchangeable.
        let body = String(statement.dropFirst(3))     // past "IF "

        // IF cond THEN ...  |  IF cond GOTO n
        var conditionText = ""
        var tail = ""
        var tailIsGoto = false
        if let range = body.range(of: " THEN ", options: .caseInsensitive)
            ?? body.range(of: " THEN", options: [.caseInsensitive, .backwards]) {
            conditionText = String(body[body.startIndex..<range.lowerBound])
            tail = String(body[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        } else if let range = body.range(of: " GOTO ", options: .caseInsensitive) {
            conditionText = String(body[body.startIndex..<range.lowerBound])
            tail = String(body[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            tailIsGoto = true
        } else {
            throw LanguageError.syntax("IF without THEN", fr: "IF sans THEN", line: lineNumber)
        }

        guard evaluate(conditionText).boolValue else {
            // ELSE on the same line, as VAX BASIC allows.
            if let elseRange = body.range(of: " ELSE ", options: .caseInsensitive) {
                let elseBody = String(body[elseRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                if let target = Int(elseBody) { return .jump(target) }
                return try executeOne(elseBody, lineNumber: lineNumber)
            }
            return .next
        }

        // Trim a trailing ELSE clause from the taken branch.
        if let elseRange = tail.range(of: " ELSE ", options: .caseInsensitive) {
            tail = String(tail[..<elseRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        if tailIsGoto || Int(tail) != nil {
            guard let target = Int(tail.prefix { $0.isNumber }) else {
                throw LanguageError.syntax("THEN needs a line number or statement", line: lineNumber)
            }
            return .jump(target)
        }
        return try executeOne(tail, lineNumber: lineNumber)
    }

    private func forStatement(_ body: String, lineNumber: Int) throws {
        // var = start TO limit [STEP step]
        guard let equals = Self.topLevelIndex(of: "=", in: body) else {
            throw LanguageError.syntax("malformed FOR", line: lineNumber)
        }
        let variableName = String(body[..<equals]).trimmingCharacters(in: .whitespaces).uppercased()
        let rest = String(body[body.index(after: equals)...])
        guard let toRange = rest.range(of: " TO ", options: .caseInsensitive) else {
            throw LanguageError.syntax("FOR without TO", line: lineNumber)
        }
        let startText = String(rest[..<toRange.lowerBound])
        var limitText = String(rest[toRange.upperBound...])
        var stepText = "1"
        if let stepRange = limitText.range(of: " STEP ", options: .caseInsensitive) {
            stepText = String(limitText[stepRange.upperBound...])
            limitText = String(limitText[..<stepRange.lowerBound])
        }

        let start = evaluate(startText).doubleValue
        let limit = evaluate(limitText).doubleValue
        let step = evaluate(stepText).doubleValue

        let variable = variables[variableName] ?? {
            let created = Variable(name: variableName)
            variables[variableName] = created
            return created
        }()
        variable.set(.number(start), indices: nil)

        forStack.append(ForFrame(variable: variableName, limit: limit, step: step,
                                 bodyIndex: currentIndex + 1))

        // A loop whose bounds exclude the first iteration must skip the
        // body entirely, which the Python version gets wrong.
        if (step > 0 && start > limit) || (step < 0 && start < limit) {
            forStack.removeLast()
            currentIndex = try indexOfMatchingNext(from: currentIndex + 1, variable: variableName)
        }
    }

    private func nextStatement() throws -> Outcome {
        guard let frame = forStack.last else {
            throw LanguageError.runtime("NEXT without FOR", fr: "NEXT sans FOR")
        }
        guard let variable = variables[frame.variable] else {
            forStack.removeLast()
            return .next
        }
        let updated = variable.get(nil).doubleValue + frame.step
        variable.set(.number(updated), indices: nil)

        let continues = frame.step > 0 ? updated <= frame.limit : updated >= frame.limit
        if continues { return .jumpToIndex(frame.bodyIndex) }
        forStack.removeLast()
        return .next
    }

    /// Find the NEXT that closes a FOR starting at `start`, honouring
    /// nesting so an inner loop's NEXT isn't mistaken for the outer's.
    private func indexOfMatchingNext(from start: Int, variable: String) throws -> Int {
        var depth = 1
        var index = start
        while index < sortedLines.count {
            let statement = (programLines[sortedLines[index]] ?? "").uppercased()
                .trimmingCharacters(in: .whitespaces)
            if statement.hasPrefix("FOR ") { depth += 1 }
            if statement.hasPrefix("NEXT") {
                depth -= 1
                if depth == 0 { return index }
            }
            index += 1
        }
        throw LanguageError.syntax("FOR \(variable) without NEXT")
    }

    private func dimStatement(_ body: String) throws {
        for declaration in Self.splitTopLevel(body, separator: ",") {
            let text = declaration.trimmingCharacters(in: .whitespaces)
            guard let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")") else {
                variables[text.uppercased()] = Variable(name: text)
                continue
            }
            let name = String(text[..<open]).trimmingCharacters(in: .whitespaces).uppercased()
            let bounds = String(text[text.index(after: open)..<close])
                .split(separator: ",")
                .map { Int(evaluate(String($0)).doubleValue) }
            let total = bounds.reduce(1) { $0 * ($1 + 1) }
            guard total > 0, total <= context.maximumArrayElements else {
                throw LanguageError.runtime("array \(name) is too large (\(total) elements)")
            }
            variables[name] = Variable(name: name, dimensions: bounds)
        }
    }

    private func readStatement(_ body: String) throws {
        for target in Self.splitTopLevel(body, separator: ",") {
            guard dataPointer < dataValues.count else {
                throw LanguageError.runtime("out of DATA", fr: "plus de données DATA")
            }
            let value = dataValues[dataPointer]
            dataPointer += 1
            let (name, indices) = try reference(target.trimmingCharacters(in: .whitespaces))
            if let variable = variables[name] {
                variable.set(value, indices: indices)
            } else {
                let variable = Variable(name: name, value: value)
                variables[name] = variable
            }
        }
    }

    // MARK: -- helpers

    /// Split `NAME` or `NAME(i,j)` into a name and evaluated indices.
    private func reference(_ text: String) throws -> (name: String, indices: [Int]?) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let open = trimmed.firstIndex(of: "("), let close = trimmed.lastIndex(of: ")") else {
            return (trimmed.uppercased(), nil)
        }
        let name = String(trimmed[..<open]).trimmingCharacters(in: .whitespaces).uppercased()
        let indices = Self.splitTopLevel(String(trimmed[trimmed.index(after: open)..<close]),
                                         separator: ",")
            .map { Int(evaluate($0).doubleValue) }
        return (name, indices)
    }

    private func evaluate(_ expression: String) -> SafeExpressionParser.Value {
        parser.evaluate(expression, variables: environment())
    }

    /// Flatten the variable table into the parser's environment, adding
    /// `NAME(i,j)` keys for array elements so `A(3)` resolves inside a
    /// larger expression.
    private func environment() -> SafeExpressionParser.Environment {
        var table: SafeExpressionParser.Environment = [:]
        for (name, variable) in variables {
            if variable.isArray {
                for (offset, value) in variable.elements.enumerated() {
                    table[SafeExpressionParser.arrayKey(name, Self.indices(for: offset,
                                                                          dimensions: variable.dimensions))] = value
                }
            } else {
                table[name] = variable.scalar
            }
        }
        return table
    }

    private static func indices(for offset: Int, dimensions: [Int]) -> [Int] {
        var remaining = offset
        var result = [Int](repeating: 0, count: dimensions.count)
        for position in stride(from: dimensions.count - 1, through: 0, by: -1) {
            let span = dimensions[position] + 1
            result[position] = remaining % span
            remaining /= span
        }
        return result
    }

    private func emit(_ line: String) {
        guard output.count < context.maximumOutputLines else { return }
        output.append(line)
    }

    /// Split on `separator` ignoring anything inside quotes or parens.
    static func splitTopLevel(_ text: String, separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuote = false
        var depth = 0
        for character in text {
            switch character {
            case "\"":
                inQuote.toggle(); current.append(character)
            case "(" where !inQuote:
                depth += 1; current.append(character)
            case ")" where !inQuote:
                depth -= 1; current.append(character)
            case separator where !inQuote && depth == 0:
                parts.append(current)
                current = ""
            default:
                current.append(character)
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty || !parts.isEmpty {
            parts.append(current)
        }
        return parts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Index of the first top-level occurrence of `character`.
    static func topLevelIndex(of character: Character, in text: String) -> String.Index? {
        var inQuote = false
        var depth = 0
        var index = text.startIndex
        while index < text.endIndex {
            let value = text[index]
            if value == "\"" { inQuote.toggle() }
            else if !inQuote && value == "(" { depth += 1 }
            else if !inQuote && value == ")" { depth -= 1 }
            else if !inQuote && depth == 0 && value == character {
                // Not part of <=, >=, <> or ==.
                let previous = index > text.startIndex ? text[text.index(before: index)] : " "
                let nextIndex = text.index(after: index)
                let next = nextIndex < text.endIndex ? text[nextIndex] : " "
                if character == "=" && (previous == "<" || previous == ">" || previous == "="
                                        || next == "=") {
                    index = nextIndex
                    continue
                }
                return index
            }
            index = text.index(after: index)
        }
        return nil
    }
}
