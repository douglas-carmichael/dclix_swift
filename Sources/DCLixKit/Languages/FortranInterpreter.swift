import Foundation

/// VAX FORTRAN -- translated from `languages/fortran_interpreter.py`.
///
/// FORTRAN 77 shape: fixed-form comments in column 1, statement labels in
/// columns 1-5, type declarations, assignments, `WRITE(*,*)` / `PRINT *`,
/// arithmetic and block `IF`, `DO` loops, `GOTO`, `CALL`, `STOP` / `END`.
///
/// Two things the Python gets wrong are fixed here, because the sample
/// programs depend on them: a `DO` loop with a non-unit step now honours
/// the step when deciding whether to run at all, and block `IF ... ELSE
/// ... ENDIF` executes the ELSE arm instead of falling through it.
public final class FortranInterpreter: LanguageInterpreter {

    public static let languageName = "FORTRAN"
    public static let defaultFileType = "FOR"
    public static var summary: String {
        DCLixStrings.t("lang.sum.fortran", "VAX FORTRAN 77 interpreter",
                       "Interpréteur VAX FORTRAN 77")
    }

    enum DataType: String {
        case integer = "INTEGER"
        case real = "REAL"
        case double = "DOUBLE PRECISION"
        case logical = "LOGICAL"
        case character = "CHARACTER"

        /// FORTRAN's implicit typing: I-N are integers, everything else real.
        static func implicit(for name: String) -> DataType {
            guard let first = name.uppercased().first else { return .real }
            return ("IJKLMN".contains(first)) ? .integer : .real
        }
    }

    final class Variable {
        let name: String
        let type: DataType
        let dimensions: [Int]
        var scalar: SafeExpressionParser.Value
        var elements: [SafeExpressionParser.Value]

        init(name: String, type: DataType, dimensions: [Int] = []) {
            self.name = name.uppercased()
            self.type = type
            self.dimensions = dimensions
            let initial: SafeExpressionParser.Value = type == .character ? .text("") : .number(0)
            self.scalar = initial
            self.elements = dimensions.isEmpty
                ? []
                : Array(repeating: initial, count: max(1, dimensions.reduce(1, *)))
        }

        var isArray: Bool { !dimensions.isEmpty }

        /// FORTRAN subscripts are 1-based and column-major; the caller
        /// passes them already zero-based.
        private func offset(_ indices: [Int]) -> Int? {
            guard indices.count == dimensions.count else { return nil }
            var index = 0
            for position in stride(from: dimensions.count - 1, through: 0, by: -1) {
                guard indices[position] >= 0, indices[position] < dimensions[position] else { return nil }
                index = index * dimensions[position] + indices[position]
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
            switch type {
            case .integer: return .number(value.doubleValue.rounded(.towardZero))
            case .real, .double: return .number(value.doubleValue)
            case .logical: return .number(value.boolValue ? 1 : 0)
            case .character: return .text(value.stringValue)
            }
        }
    }

    private let context: LanguageContext
    private var variables: [String: Variable] = [:]
    private var lines: [String] = []
    private var labels: [Int: Int] = [:]
    private var subroutines: [String: (start: Int, end: Int)] = [:]
    private var output: [String] = []
    private var budget: Int
    private let parser = SafeExpressionParser()

    public init(context: LanguageContext) {
        self.context = context
        self.budget = context.statementBudget
    }

    // MARK: -- entry point

    public func run(source: String) throws -> [String] {
        parse(source)
        guard !lines.isEmpty else { throw LanguageError.syntax("empty program unit", fr: "unité de programme vide") }
        try execute(from: 0, to: lines.count)
        return output
    }

    // MARK: -- parsing

    private func parse(_ source: String) {
        var cleaned: [String] = []
        for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine)
            // Fixed-form comment: C, c, * or ! in column 1.
            if let first = line.first, "Cc*!".contains(first) {
                cleaned.append("")
                continue
            }
            line = Self.stripTrailingComment(line)
            cleaned.append(line)
        }
        lines = cleaned

        for (index, line) in lines.enumerated() {
            // A label lives in columns 1-5.
            let labelField = String(line.prefix(5)).trimmingCharacters(in: .whitespaces)
            if !labelField.isEmpty, let label = Int(labelField) {
                labels[label] = index
            }
            let statement = Self.statementBody(line).uppercased()
            if statement.hasPrefix("SUBROUTINE ") || statement.contains("FUNCTION ") {
                let name = statement
                    .replacingOccurrences(of: "SUBROUTINE ", with: "")
                    .split(whereSeparator: { $0 == " " || $0 == "(" })
                    .first.map(String.init) ?? ""
                if !name.isEmpty, subroutines[name] == nil {
                    let end = Self.findEnd(in: lines, from: index)
                    subroutines[name] = (index + 1, end)
                }
            }
        }
    }

    /// Everything after the 6-character label/continuation field. Lines
    /// written free-form (no leading spaces) are taken whole.
    private static func statementBody(_ line: String) -> String {
        guard line.count >= 6 else { return line.trimmingCharacters(in: .whitespaces) }
        let labelField = String(line.prefix(5))
        // Free-form source: no numeric label and text starting in column 1.
        if labelField.trimmingCharacters(in: .whitespaces).isEmpty == false,
           Int(labelField.trimmingCharacters(in: .whitespaces)) == nil {
            return line.trimmingCharacters(in: .whitespaces)
        }
        return String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
    }

    private static func stripTrailingComment(_ line: String) -> String {
        var inQuote = false
        var quote: Character = "'"
        for (offset, character) in line.enumerated() {
            if character == "'" || character == "\"" {
                if !inQuote { inQuote = true; quote = character }
                else if character == quote { inQuote = false }
            } else if character == "!" && !inQuote {
                return String(line.prefix(offset))
            }
        }
        return line
    }

    private static func findEnd(in lines: [String], from start: Int) -> Int {
        var index = start + 1
        while index < lines.count {
            let statement = statementBody(lines[index]).uppercased()
            if statement == "END" || statement.hasPrefix("END ") { return index }
            index += 1
        }
        return lines.count
    }

    // MARK: -- execution

    private enum Flow {
        case next
        case stop
        case jump(Int)          // line index
    }

    private func spend() throws {
        budget -= 1
        if budget <= 0 {
            throw LanguageError.budgetExhausted()
        }
    }

    @discardableResult
    private func execute(from start: Int, to end: Int) throws -> Flow {
        var index = start
        while index < end && index < lines.count {
            try spend()
            let flow = try step(at: index, limit: end)
            switch flow {
            case .next:
                index += 1
            case .stop:
                return .stop
            case .jump(let target):
                index = target
            }
        }
        return .next
    }

    private func step(at index: Int, limit: Int) throws -> Flow {
        let statement = Self.statementBody(lines[index])
        guard !statement.isEmpty else { return .next }
        let upper = statement.uppercased()

        // Declarations.
        for type in [DataType.double, .integer, .real, .logical, .character] {
            if upper.hasPrefix(type.rawValue) {
                let rest = String(statement.dropFirst(type.rawValue.count))
                // CHARACTER*20 NAME -- ignore the length specifier.
                let body = rest.hasPrefix("*")
                    ? String(rest.drop { $0 == "*" || $0.isNumber })
                    : rest
                declare(body, type: type)
                return .next
            }
        }
        if upper.hasPrefix("DIMENSION ") {
            declare(String(statement.dropFirst(10)), type: nil)
            return .next
        }
        if upper.hasPrefix("PARAMETER") || upper.hasPrefix("IMPLICIT")
            || upper.hasPrefix("COMMON") || upper.hasPrefix("DATA ")
            || upper.hasPrefix("PROGRAM ") || upper.hasPrefix("SUBROUTINE ")
            || upper.hasPrefix("EXTERNAL") || upper.hasPrefix("INTRINSIC")
            || upper.hasPrefix("SAVE") || upper.hasPrefix("FORMAT") {
            return .next
        }

        if upper.hasPrefix("WRITE") || upper.hasPrefix("PRINT") {
            emit(try writeStatement(statement))
            return .next
        }
        if upper.hasPrefix("READ") {
            emit("%FORTRAN-I-READ, READ is not available in batch mode")
            return .next
        }
        if upper.hasPrefix("DO ") {
            return try doLoop(statement, at: index, limit: limit)
        }
        if upper.hasPrefix("IF") {
            return try ifStatement(statement, at: index, limit: limit)
        }
        if upper == "ELSE" || upper.hasPrefix("ELSE IF") || upper.hasPrefix("ELSEIF") {
            // Reached by falling out of a taken THEN arm: skip to ENDIF.
            return .jump(try endOfIf(from: index, limit: limit))
        }
        if upper == "ENDIF" || upper == "END IF" || upper == "CONTINUE" { return .next }
        if upper.hasPrefix("GOTO") || upper.hasPrefix("GO TO") {
            let digits = upper.drop { !$0.isNumber }.prefix { $0.isNumber }
            guard let label = Int(digits), let target = labels[label] else {
                throw LanguageError.runtime("undefined statement label", line: index + 1)
            }
            return .jump(target)
        }
        if upper.hasPrefix("CALL ") {
            return try callStatement(statement, at: index)
        }
        if upper == "END" || upper == "STOP" || upper.hasPrefix("STOP ")
            || upper == "RETURN" || upper.hasPrefix("END ") {
            return .stop
        }
        if statement.contains("=") {
            try assignment(statement)
            return .next
        }
        return .next
    }

    // MARK: -- statements

    private func declare(_ body: String, type: DataType?) {
        for declaration in Self.splitTopLevel(body, separator: ",") {
            let text = declaration.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            if let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")") {
                let name = String(text[..<open]).trimmingCharacters(in: .whitespaces).uppercased()
                let bounds = String(text[text.index(after: open)..<close])
                    .split(separator: ",")
                    .map { bound -> Int in
                        // `A(3)` or `A(0:9)`; take the extent either way.
                        let parts = bound.split(separator: ":")
                        if parts.count == 2 {
                            let low = Int(evaluate(String(parts[0])).doubleValue)
                            let high = Int(evaluate(String(parts[1])).doubleValue)
                            return max(1, high - low + 1)
                        }
                        return max(1, Int(evaluate(String(bound)).doubleValue))
                    }
                let total = bounds.reduce(1, *)
                guard total <= context.maximumArrayElements else { continue }
                variables[name] = Variable(name: name,
                                           type: type ?? DataType.implicit(for: name),
                                           dimensions: bounds)
            } else {
                let name = text.uppercased()
                // DIMENSION on an already-typed name keeps its type.
                let resolved = type ?? variables[name]?.type ?? DataType.implicit(for: name)
                variables[name] = Variable(name: name, type: resolved)
            }
        }
    }

    private func assignment(_ statement: String) throws {
        guard let equals = Self.topLevelEquals(statement) else { return }
        let target = String(statement[..<equals]).trimmingCharacters(in: .whitespaces)
        let expression = String(statement[statement.index(after: equals)...])
        let value = evaluate(expression)
        let (name, indices) = reference(target)

        if let variable = variables[name] {
            variable.set(value, indices: indices)
        } else {
            let variable = Variable(name: name, type: DataType.implicit(for: name))
            variables[name] = variable
            variable.set(value, indices: nil)
        }
    }

    private func writeStatement(_ statement: String) throws -> String {
        var listText = ""
        let upper = statement.uppercased()

        if upper.hasPrefix("PRINT") {
            // PRINT *, a, b   |   PRINT *
            var rest = statement.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("*") { rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces) }
            if rest.hasPrefix(",") { rest = String(rest.dropFirst()) }
            listText = rest
        } else {
            // WRITE(unit, format) a, b
            guard let close = statement.firstIndex(of: ")") else { return "" }
            listText = String(statement[statement.index(after: close)...])
        }

        var parts: [String] = []
        for item in Self.splitTopLevel(listText, separator: ",") {
            let text = item.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            if (text.hasPrefix("'") && text.hasSuffix("'"))
                || (text.hasPrefix("\"") && text.hasSuffix("\"")), text.count >= 2 {
                parts.append(String(text.dropFirst().dropLast()))
                continue
            }
            let value = evaluate(text)
            switch value {
            case .text(let string):
                parts.append(string)
            case .number(let number):
                // FORTRAN list-directed output prints integers bare and
                // reals with six decimals.
                let (name, _) = reference(text)
                let isInteger = variables[name]?.type == .integer
                    || (number == number.rounded() && text.allSatisfy { $0.isNumber || $0 == "-" })
                parts.append(isInteger ? String(Int(number)) : String(format: "%.6f", number))
            }
        }
        return parts.joined(separator: " ")
    }

    private func doLoop(_ statement: String, at index: Int, limit: Int) throws -> Flow {
        // DO label var = start, end[, step]     (labelled form)
        // DO var = start, end[, step] ... ENDDO (F90 form)
        var rest = statement.dropFirst(3).trimmingCharacters(in: .whitespaces)
        var endLabel: Int?
        let leadingDigits = rest.prefix { $0.isNumber }
        if !leadingDigits.isEmpty, let label = Int(leadingDigits) {
            endLabel = label
            rest = rest.dropFirst(leadingDigits.count).trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix(",") { rest = rest.dropFirst().trimmingCharacters(in: .whitespaces) }
        }

        guard let equals = Self.topLevelEquals(String(rest)) else {
            throw LanguageError.syntax("malformed DO statement", line: index + 1)
        }
        let variableName = String(rest[..<equals]).trimmingCharacters(in: .whitespaces).uppercased()
        let bounds = Self.splitTopLevel(String(rest[rest.index(after: equals)...]), separator: ",")
        guard bounds.count >= 2 else {
            throw LanguageError.syntax("DO needs a start and a limit", line: index + 1)
        }
        let start = evaluate(bounds[0]).doubleValue
        let final = evaluate(bounds[1]).doubleValue
        let step = bounds.count > 2 ? evaluate(bounds[2]).doubleValue : 1

        let bodyStart = index + 1
        let bodyEnd: Int
        if let endLabel, let target = labels[endLabel] {
            bodyEnd = target + 1          // the labelled statement is IN the body
        } else {
            bodyEnd = try endOfDo(from: index, limit: limit)
        }

        let variable = variables[variableName] ?? {
            let created = Variable(name: variableName, type: .integer)
            variables[variableName] = created
            return created
        }()

        guard step != 0 else {
            throw LanguageError.runtime("DO step is zero", line: index + 1)
        }

        var counter = start
        while step > 0 ? counter <= final : counter >= final {
            try spend()
            variable.set(.number(counter), indices: nil)
            let flow = try execute(from: bodyStart, to: bodyEnd)
            if case .stop = flow { return .stop }
            counter += step
        }
        // Land past the loop: after the labelled statement, or past ENDDO.
        return .jump(endLabel != nil ? bodyEnd : bodyEnd + 1)
    }

    private func endOfDo(from index: Int, limit: Int) throws -> Int {
        var depth = 1
        var cursor = index + 1
        while cursor < limit && cursor < lines.count {
            let statement = Self.statementBody(lines[cursor]).uppercased()
            if statement.hasPrefix("DO ") { depth += 1 }
            if statement == "ENDDO" || statement == "END DO" {
                depth -= 1
                if depth == 0 { return cursor }
            }
            cursor += 1
        }
        throw LanguageError.syntax("DO without ENDDO", fr: "DO sans ENDDO")
    }

    private func ifStatement(_ statement: String, at index: Int, limit: Int) throws -> Flow {
        // IF (cond) THEN            -- block form
        // IF (cond) statement       -- logical form
        // IF (expr) l1, l2, l3      -- arithmetic form
        guard let open = statement.firstIndex(of: "("),
              let close = Self.matchingParenthesis(in: statement, from: open) else {
            throw LanguageError.syntax("malformed IF", line: index + 1)
        }
        let condition = String(statement[statement.index(after: open)..<close])
        let tail = String(statement[statement.index(after: close)...])
            .trimmingCharacters(in: .whitespaces)

        // Arithmetic IF: three labels.
        let tailParts = tail.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if tailParts.count == 3, tailParts.allSatisfy({ Int($0) != nil }) {
            let value = evaluate(condition).doubleValue
            let label = value < 0 ? Int(tailParts[0])! : (value == 0 ? Int(tailParts[1])! : Int(tailParts[2])!)
            guard let target = labels[label] else {
                throw LanguageError.runtime("undefined statement label \(label)", line: index + 1)
            }
            return .jump(target)
        }

        let holds = evaluate(condition).boolValue

        guard tail.uppercased() == "THEN" else {
            // Logical IF: run the trailing statement in place.
            guard holds, !tail.isEmpty else { return .next }
            return try runInline(tail, at: index, limit: limit)
        }

        if holds { return .next }               // fall into the THEN arm

        // Skip to ELSE / ELSE IF / ENDIF.
        var depth = 1
        var cursor = index + 1
        while cursor < limit && cursor < lines.count {
            let body = Self.statementBody(lines[cursor]).uppercased()
            if body.hasPrefix("IF") && body.hasSuffix("THEN") { depth += 1 }
            if body == "ENDIF" || body == "END IF" {
                depth -= 1
                if depth == 0 { return .jump(cursor + 1) }
            }
            if depth == 1 {
                if body == "ELSE" { return .jump(cursor + 1) }
                if body.hasPrefix("ELSE IF") || body.hasPrefix("ELSEIF") {
                    // Re-enter as a fresh IF at this line.
                    let rewritten = body.replacingOccurrences(of: "ELSE IF", with: "IF")
                        .replacingOccurrences(of: "ELSEIF", with: "IF")
                    return try ifStatement(rewritten, at: cursor, limit: limit)
                }
            }
            cursor += 1
        }
        throw LanguageError.syntax("IF without ENDIF", fr: "IF sans ENDIF", line: index + 1)
    }

    private func endOfIf(from index: Int, limit: Int) throws -> Int {
        var depth = 1
        var cursor = index + 1
        while cursor < limit && cursor < lines.count {
            let body = Self.statementBody(lines[cursor]).uppercased()
            if body.hasPrefix("IF") && body.hasSuffix("THEN") { depth += 1 }
            if body == "ENDIF" || body == "END IF" {
                depth -= 1
                if depth == 0 { return cursor + 1 }
            }
            cursor += 1
        }
        return limit
    }

    /// Execute a statement that appeared after a logical IF, without
    /// moving the program counter.
    private func runInline(_ statement: String, at index: Int, limit: Int) throws -> Flow {
        let upper = statement.uppercased()
        if upper.hasPrefix("GOTO") || upper.hasPrefix("GO TO") {
            let digits = upper.drop { !$0.isNumber }.prefix { $0.isNumber }
            guard let label = Int(digits), let target = labels[label] else {
                throw LanguageError.runtime("undefined statement label", line: index + 1)
            }
            return .jump(target)
        }
        if upper == "STOP" || upper.hasPrefix("STOP ") || upper == "RETURN" { return .stop }
        if upper.hasPrefix("WRITE") || upper.hasPrefix("PRINT") {
            emit(try writeStatement(statement))
            return .next
        }
        if upper.hasPrefix("CALL ") { return try callStatement(statement, at: index) }
        if statement.contains("=") {
            try assignment(statement)
            return .next
        }
        return .next
    }

    private func callStatement(_ statement: String, at index: Int) throws -> Flow {
        let body = statement.dropFirst(5).trimmingCharacters(in: .whitespaces)
        let name = body.prefix { $0.isLetter || $0.isNumber || $0 == "_" }.uppercased()
        if ["SYSTEM", "EXIT", "EXEC", "SHELL", "SPAWN", "LIB$SPAWN"].contains(name) {
            throw LanguageError.security("CALL \(name) is not available in the restricted environment")
        }
        guard let range = subroutines[name] else {
            emit("%FORTRAN-W-NOSUB, subroutine \(name) not found")
            return .next
        }
        // Subroutines share the caller's variables (FORTRAN COMMON-ish);
        // full argument binding is beyond this tutor subset, which the
        // Python doesn't attempt either.
        let flow = try execute(from: range.start, to: range.end)
        if case .stop = flow { return .next }      // RETURN ends the sub, not the program
        return .next
    }

    // MARK: -- expressions

    private func reference(_ text: String) -> (name: String, indices: [Int]?) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let open = trimmed.firstIndex(of: "("),
              let close = Self.matchingParenthesis(in: trimmed, from: open) else {
            return (trimmed.uppercased(), nil)
        }
        let name = String(trimmed[..<open]).trimmingCharacters(in: .whitespaces).uppercased()
        let indices = Self.splitTopLevel(String(trimmed[trimmed.index(after: open)..<close]),
                                         separator: ",")
            .map { Int(evaluate($0).doubleValue) - 1 }      // FORTRAN is 1-based
        return (name, indices)
    }

    private func evaluate(_ expression: String) -> SafeExpressionParser.Value {
        let text = expression.trimmingCharacters(in: .whitespaces)
        // FORTRAN string literals use single quotes; the shared parser
        // understands both.
        if text.hasPrefix("'") && text.hasSuffix("'") && text.count >= 2 {
            return .text(String(text.dropFirst().dropLast()))
        }
        // `1.5D0` is a double literal in FORTRAN.
        let normalized = text.replacingOccurrences(of: "D0", with: "E0")
        return parser.evaluate(normalized, variables: environment())
    }

    private func environment() -> SafeExpressionParser.Environment {
        var table: SafeExpressionParser.Environment = [:]
        for (name, variable) in variables {
            if variable.isArray {
                for (offset, value) in variable.elements.enumerated() {
                    table[SafeExpressionParser.arrayKey(name,
                                                        Self.indices(for: offset,
                                                                     dimensions: variable.dimensions)
                                                            .map { $0 + 1 })] = value
                }
            } else {
                table[name] = variable.scalar
            }
        }
        table["TRUE"] = .number(1)
        table["FALSE"] = .number(0)
        return table
    }

    private static func indices(for offset: Int, dimensions: [Int]) -> [Int] {
        var remaining = offset
        var result = [Int](repeating: 0, count: dimensions.count)
        for position in 0..<dimensions.count {
            result[position] = remaining % dimensions[position]
            remaining /= dimensions[position]
        }
        return result
    }

    private func emit(_ line: String) {
        guard output.count < context.maximumOutputLines else { return }
        output.append(line)
    }

    // MARK: -- small parsing helpers

    static func splitTopLevel(_ text: String, separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        var depth = 0
        for character in text {
            if let active = quote {
                current.append(character)
                if character == active { quote = nil }
                continue
            }
            switch character {
            case "'", "\"":
                quote = character; current.append(character)
            case "(":
                depth += 1; current.append(character)
            case ")":
                depth -= 1; current.append(character)
            case separator where depth == 0:
                parts.append(current); current = ""
            default:
                current.append(character)
            }
        }
        parts.append(current)
        return parts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// The `=` that separates an assignment, skipping `.EQ.`-style
    /// operators, comparison digraphs and anything inside parentheses.
    static func topLevelEquals(_ text: String) -> String.Index? {
        var depth = 0
        var quote: Character?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if let active = quote {
                if character == active { quote = nil }
            } else if character == "'" || character == "\"" {
                quote = character
            } else if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
            } else if character == "=" && depth == 0 {
                let previous = index > text.startIndex ? text[text.index(before: index)] : " "
                let nextIndex = text.index(after: index)
                let next = nextIndex < text.endIndex ? text[nextIndex] : " "
                if previous != "<" && previous != ">" && previous != "=" && next != "=" {
                    return index
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    static func matchingParenthesis(in text: String, from open: String.Index) -> String.Index? {
        var depth = 0
        var index = open
        while index < text.endIndex {
            if text[index] == "(" { depth += 1 }
            if text[index] == ")" {
                depth -= 1
                if depth == 0 { return index }
            }
            index = text.index(after: index)
        }
        return nil
    }
}
