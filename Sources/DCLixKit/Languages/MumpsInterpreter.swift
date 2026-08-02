import Foundation

/// MUMPS (M) -- translated from `languages/mumps_interpreter.py`.
///
/// Line-oriented routines with labels, the command set SET / WRITE /
/// READ / KILL / IF / ELSE / FOR / DO / GOTO / NEW / QUIT / HALT (each
/// abbreviable to its first letter, as MUMPS requires), local variables
/// and `^GLOBAL(subscript)` trees, dotted block lines, and the intrinsics
/// `$PIECE`, `$GET`, `$LENGTH`, `$ORDER`, `$DATA`, `$EXTRACT`, `$JUSTIFY`,
/// `$CHAR`, `$ASCII`, `$SELECT`, `$HOROLOG`.
///
/// `XECUTE`, `OPEN`, `USE`, `CLOSE` and the `Z*` commands are refused --
/// they are the routes out of the sandbox.
public final class MUMPSInterpreter: LanguageInterpreter {

    public static let languageName = "MUMPS"
    public static let defaultFileType = "MPS"
    public static var summary: String {
        DCLixStrings.t("lang.sum.mumps", "MUMPS (M) tutor interpreter", "Interpréteur pédagogique MUMPS (M)")
    }

    private struct Line {
        let label: String?
        let depth: Int          // number of leading dots
        let commands: String
    }

    private let context: LanguageContext
    /// Locals and globals share one table; globals keep their `^`.
    private var variables: [String: String] = [:]
    private var lines: [Line] = []
    private var labels: [String: Int] = [:]
    private var output: [String] = []
    private var pending = ""
    private var budget: Int
    /// `NEW`ed names to restore when the current DO block returns.
    private var newStack: [[String: String?]] = []

    public init(context: LanguageContext) {
        self.context = context
        self.budget = context.statementBudget
    }

    public func run(source: String) throws -> [String] {
        parse(source)
        guard !lines.isEmpty else { throw LanguageError.syntax("empty routine", fr: "routine vide") }
        try executeBlock(from: 0, depth: 0)
        // A trailing `!` already flushed; don't add a blank line for the
        // empty buffer it left behind.
        if !pending.isEmpty { flush() }
        return output
    }

    // MARK: -- parsing

    private func parse(_ source: String) {
        for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            // A comment line is `;` in the command field.
            var label: String?
            var body = line
            if let first = line.first, !first.isWhitespace {
                // Label in column 1, then whitespace, then commands.
                let labelText = line.prefix { !$0.isWhitespace }
                label = String(labelText).uppercased()
                body = String(line.dropFirst(labelText.count))
            }
            body = body.trimmingCharacters(in: .whitespaces)
            var depth = 0
            while body.hasPrefix(".") {
                depth += 1
                body = String(body.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            if body.hasPrefix(";") { body = "" }
            if let label { labels[label] = lines.count }
            lines.append(Line(label: label, depth: depth, commands: body))
        }
    }

    // MARK: -- execution

    private enum Signal: Error {
        case quit
        case halt
        case jump(String)
    }

    private func spend() throws {
        budget -= 1
        if budget <= 0 {
            throw LanguageError.budgetExhausted("command")
        }
    }

    /// Run consecutive lines at `depth`, descending into dotted blocks.
    private func executeBlock(from start: Int, depth: Int) throws {
        var index = start
        while index < lines.count {
            let line = lines[index]
            if line.depth < depth { return }
            if line.depth > depth { index += 1; continue }
            do {
                try execute(commands: line.commands, at: index, depth: depth)
            } catch Signal.quit {
                return
            } catch Signal.halt {
                throw Signal.halt
            } catch let Signal.jump(label) {
                guard let target = labels[label.uppercased()] else {
                    throw LanguageError.runtime("undefined label \(label)")
                }
                index = target
                continue
            }
            index += 1
        }
    }

    /// The block of dotted lines that follows line `index`.
    private func blockRange(after index: Int, depth: Int) -> Range<Int>? {
        var cursor = index + 1
        guard cursor < lines.count, lines[cursor].depth == depth + 1 else { return nil }
        while cursor < lines.count, lines[cursor].depth > depth { cursor += 1 }
        return (index + 1)..<cursor
    }

    private func execute(commands: String, at index: Int, depth: Int) throws {
        var remaining = commands.trimmingCharacters(in: .whitespaces)
        while !remaining.isEmpty {
            try spend()
            if remaining.hasPrefix(";") { return }

            // command[:postcondition] arguments
            let commandWord = remaining.prefix { !$0.isWhitespace && $0 != ":" }
            var rest = String(remaining.dropFirst(commandWord.count))
            var postcondition: String?
            if rest.hasPrefix(":") {
                rest = String(rest.dropFirst())
                let expression = Self.takeArgument(&rest)
                postcondition = expression
            }
            rest = rest.trimmingCharacters(in: .whitespaces)

            // Arguments run to the next command boundary (two spaces or
            // end of line); MUMPS separates commands with a single space
            // after the argument list, which we approximate by taking the
            // rest of the line for the commands that need it.
            let name = Self.canonical(String(commandWord))
            let skip = postcondition.map { !evaluate($0).boolValue } ?? false

            switch name {
            case "WRITE":
                if !skip { try write(rest) }
                remaining = ""
            case "SET":
                if !skip { try set(rest) }
                remaining = ""
            case "KILL":
                if !skip { kill(rest) }
                remaining = ""
            case "NEW":
                if !skip { newVariables(rest) }
                remaining = ""
            case "READ":
                if !skip {
                    emit(DCLixStatus.info("MUMPS", "READ",
                                          "READ \(rest) is not available in batch mode",
                                          fr: "READ \(rest) indisponible en mode différé").line)
                }
                remaining = ""
            case "IF":
                let holds = rest.isEmpty ? true : evaluate(Self.takeArgument(&rest)).boolValue
                variables["$TEST"] = holds ? "1" : "0"
                if !holds { return }
                remaining = rest.trimmingCharacters(in: .whitespaces)
            case "ELSE":
                guard variables["$TEST"] != "1" else { return }
                remaining = rest.trimmingCharacters(in: .whitespaces)
            case "FOR":
                if !skip { try forLoop(rest, at: index, depth: depth) }
                remaining = ""
            case "DO":
                if !skip { try doCommand(rest, at: index, depth: depth) }
                remaining = ""
            case "GOTO":
                if !skip {
                    let target = rest.split(separator: " ").first.map(String.init) ?? rest
                    throw Signal.jump(target.replacingOccurrences(of: "^", with: ""))
                }
                remaining = ""
            case "QUIT":
                if !skip { throw Signal.quit }
                remaining = ""
            case "HALT":
                if !skip { throw Signal.halt }
                remaining = ""
            case "XECUTE", "OPEN", "USE", "CLOSE", "JOB", "BREAK", "VIEW":
                throw LanguageError.security("\(name) is not available in the restricted environment")
            default:
                if name.hasPrefix("Z") {
                    throw LanguageError.security("Z-commands are not available in the restricted environment")
                }
                remaining = ""
            }
        }
    }

    /// Expand a one-letter command abbreviation.
    private static func canonical(_ word: String) -> String {
        let upper = word.uppercased()
        let table = ["W": "WRITE", "S": "SET", "K": "KILL", "N": "NEW", "R": "READ",
                     "I": "IF", "E": "ELSE", "F": "FOR", "D": "DO", "G": "GOTO",
                     "Q": "QUIT", "H": "HALT", "X": "XECUTE", "O": "OPEN",
                     "U": "USE", "C": "CLOSE", "J": "JOB", "B": "BREAK", "V": "VIEW"]
        if let full = table[upper] { return full }
        let full = ["WRITE", "SET", "KILL", "NEW", "READ", "IF", "ELSE", "FOR", "DO",
                    "GOTO", "QUIT", "HALT", "XECUTE", "OPEN", "USE", "CLOSE",
                    "JOB", "BREAK", "VIEW"]
        return full.first { $0.hasPrefix(upper) } ?? upper
    }

    // MARK: -- commands

    private func write(_ arguments: String) throws {
        for item in Self.splitArguments(arguments) {
            let text = item.trimmingCharacters(in: .whitespaces)
            if text == "!" { flush(); continue }
            if text == "#" { flush(); continue }
            if text.hasPrefix("!") {
                flush()
                pending += evaluate(String(text.dropFirst())).stringValue
                continue
            }
            if text.hasPrefix("?") {
                // Column tab.
                let column = Int(evaluate(String(text.dropFirst())).doubleValue)
                while pending.count < column { pending.append(" ") }
                continue
            }
            pending += evaluate(text).stringValue
        }
    }

    private func set(_ arguments: String) throws {
        for assignment in Self.splitArguments(arguments) {
            guard let equals = Self.topLevelEquals(assignment) else { continue }
            let target = String(assignment[..<equals]).trimmingCharacters(in: .whitespaces)
            let expression = String(assignment[assignment.index(after: equals)...])
            let value = evaluate(expression).stringValue

            // `SET $PIECE(X,",",2)="new"` -- the one settable intrinsic
            // the tutor subset needs.
            if target.uppercased().hasPrefix("$P") {
                setPiece(target, to: value)
                continue
            }
            variables[normalize(target)] = value
        }
    }

    private func setPiece(_ target: String, to value: String) {
        guard let open = target.firstIndex(of: "("), let close = target.lastIndex(of: ")") else { return }
        let parts = Self.splitArguments(String(target[target.index(after: open)..<close]))
        guard parts.count >= 3 else { return }
        let name = normalize(parts[0])
        let separator = evaluate(parts[1]).stringValue
        let position = Int(evaluate(parts[2]).doubleValue)
        var pieces = (variables[name] ?? "").components(separatedBy: separator)
        while pieces.count < position { pieces.append("") }
        if position >= 1 { pieces[position - 1] = value }
        variables[name] = pieces.joined(separator: separator)
    }

    private func kill(_ arguments: String) {
        let names = Self.splitArguments(arguments)
        guard !names.isEmpty else {
            variables.removeAll()
            return
        }
        for name in names {
            let key = normalize(name)
            variables.removeValue(forKey: key)
            // Killing a node kills its descendants.
            let prefix = key.hasSuffix(")") ? String(key.dropLast()) + "," : key + "("
            for existing in variables.keys where existing.hasPrefix(prefix) {
                variables.removeValue(forKey: existing)
            }
        }
    }

    private func newVariables(_ arguments: String) {
        var saved: [String: String?] = [:]
        for name in Self.splitArguments(arguments) {
            let key = normalize(name)
            saved[key] = variables[key]
            variables.removeValue(forKey: key)
        }
        newStack.append(saved)
    }

    private func forLoop(_ arguments: String, at index: Int, depth: Int) throws {
        // FOR i=start:step[:limit]  <body on the same line or dotted>
        var rest = arguments
        let specification = Self.takeArgument(&rest)
        let body = rest.trimmingCharacters(in: .whitespaces)

        guard let equals = Self.topLevelEquals(specification) else {
            // `FOR ` with no control -- an infinite loop the body QUITs out of.
            while true {
                try spend()
                do {
                    if !body.isEmpty { try execute(commands: body, at: index, depth: depth) }
                    if let range = blockRange(after: index, depth: depth) {
                        try executeBlock(from: range.lowerBound, depth: depth + 1)
                    }
                } catch Signal.quit { return }
            }
        }

        let name = normalize(String(specification[..<equals]))
        let controlText = String(specification[specification.index(after: equals)...])
        let parts = controlText.components(separatedBy: ":")

        if parts.count == 1 {
            // FOR i="a","b","c" -- a value list.
            for value in Self.splitArguments(controlText) {
                try spend()
                variables[name] = evaluate(value).stringValue
                do {
                    if !body.isEmpty { try execute(commands: body, at: index, depth: depth) }
                    if let range = blockRange(after: index, depth: depth) {
                        try executeBlock(from: range.lowerBound, depth: depth + 1)
                    }
                } catch Signal.quit { return }
            }
            return
        }

        let start = evaluate(parts[0]).doubleValue
        let step = parts.count > 1 ? evaluate(parts[1]).doubleValue : 1
        let limit = parts.count > 2 ? evaluate(parts[2]).doubleValue : Double.infinity
        var counter = start
        while step > 0 ? counter <= limit : counter >= limit {
            try spend()
            variables[name] = SafeExpressionParser.format(counter)
            do {
                if !body.isEmpty { try execute(commands: body, at: index, depth: depth) }
                if let range = blockRange(after: index, depth: depth) {
                    try executeBlock(from: range.lowerBound, depth: depth + 1)
                }
            } catch Signal.quit { return }
            if step == 0 { break }
            counter += step
        }
    }

    private func doCommand(_ arguments: String, at index: Int, depth: Int) throws {
        let trimmed = arguments.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            // `DO` with a dotted block.
            guard let range = blockRange(after: index, depth: depth) else { return }
            let saved = newStack.count
            defer { restoreNew(to: saved) }
            try executeBlock(from: range.lowerBound, depth: depth + 1)
            return
        }
        for target in Self.splitArguments(trimmed) {
            var name = target
            if let open = name.firstIndex(of: "(") { name = String(name[..<open]) }
            name = name.replacingOccurrences(of: "^", with: "").uppercased()
            guard let slot = labels[name] else {
                emit("%MUMPS-W-NOLINE, label \(name) not found")
                continue
            }
            let saved = newStack.count
            do {
                try executeBlock(from: slot, depth: lines[slot].depth)
            } catch Signal.quit {
                // QUIT ends the called routine, not the caller.
            }
            restoreNew(to: saved)
        }
    }

    private func restoreNew(to count: Int) {
        while newStack.count > count {
            guard let frame = newStack.popLast() else { break }
            for (name, value) in frame {
                if let value { variables[name] = value }
                else { variables.removeValue(forKey: name) }
            }
        }
    }

    // MARK: -- expressions
    //
    // MUMPS evaluates strictly left to right with no operator precedence,
    // which is the one place a general expression parser would be wrong.

    private func evaluate(_ expression: String) -> SafeExpressionParser.Value {
        var text = expression.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return .text("") }
        var accumulator = parseOperand(&text)

        while !text.isEmpty {
            let op = text.removeFirst()
            // Two-character relations.
            var operatorText = String(op)
            if let next = text.first, (op == "'" || op == "<" || op == ">") {
                if op == "'" { operatorText += String(next); text.removeFirst() }
            }
            let right = parseOperand(&text)
            accumulator = Self.apply(operatorText, accumulator, right)
        }
        return accumulator
    }

    private func parseOperand(_ text: inout String) -> SafeExpressionParser.Value {
        text = String(text.drop { $0 == " " })
        guard let first = text.first else { return .text("") }

        // Unary minus / not.
        if first == "-" {
            text.removeFirst()
            return .number(-parseOperand(&text).doubleValue)
        }
        if first == "+" {
            text.removeFirst()
            return .number(parseOperand(&text).doubleValue)
        }
        if first == "'" {
            text.removeFirst()
            return .number(parseOperand(&text).boolValue ? 0 : 1)
        }

        // Parenthesised sub-expression.
        if first == "(" {
            let inner = Self.takeBalanced(&text)
            return evaluate(inner)
        }

        // String literal.
        if first == "\"" {
            text.removeFirst()
            var literal = ""
            while let character = text.first {
                text.removeFirst()
                if character == "\"" {
                    if text.first == "\"" { literal.append("\""); text.removeFirst(); continue }
                    break
                }
                literal.append(character)
            }
            return .text(literal)
        }

        // Number.
        if first.isNumber || (first == "." && text.dropFirst().first?.isNumber == true) {
            var literal = ""
            while let character = text.first, character.isNumber || character == "." {
                literal.append(character); text.removeFirst()
            }
            return .number(Double(literal) ?? 0)
        }

        // Intrinsic or variable.
        var name = ""
        if first == "$" || first == "^" { name.append(first); text.removeFirst() }
        while let character = text.first,
              character.isLetter || character.isNumber || character == "%" || character == "$" {
            name.append(character); text.removeFirst()
        }
        var arguments: [String] = []
        if text.first == "(" {
            let inner = Self.takeBalanced(&text)
            arguments = Self.splitArguments(inner)
        }
        if name.hasPrefix("$") {
            return intrinsic(name.uppercased(), arguments)
        }
        let key = arguments.isEmpty
            ? name.uppercased()
            : "\(name.uppercased())(\(arguments.map { evaluate($0).stringValue }.joined(separator: ",")))"
        return .text(variables[key] ?? "")
    }

    private static func apply(_ op: String,
                              _ left: SafeExpressionParser.Value,
                              _ right: SafeExpressionParser.Value) -> SafeExpressionParser.Value {
        switch op {
        case "+": return .number(left.doubleValue + right.doubleValue)
        case "-": return .number(left.doubleValue - right.doubleValue)
        case "*": return .number(left.doubleValue * right.doubleValue)
        case "/": return .number(right.doubleValue == 0 ? 0 : left.doubleValue / right.doubleValue)
        case "\\": return .number(right.doubleValue == 0 ? 0
                                  : (left.doubleValue / right.doubleValue).rounded(.towardZero))
        case "#": return .number(right.doubleValue == 0 ? 0
                                 : left.doubleValue.truncatingRemainder(dividingBy: right.doubleValue))
        case "_": return .text(left.stringValue + right.stringValue)
        case "=": return .number(left.stringValue == right.stringValue ? 1 : 0)
        case "'=": return .number(left.stringValue != right.stringValue ? 1 : 0)
        case "<": return .number(left.doubleValue < right.doubleValue ? 1 : 0)
        case ">": return .number(left.doubleValue > right.doubleValue ? 1 : 0)
        case "'<": return .number(left.doubleValue >= right.doubleValue ? 1 : 0)
        case "'>": return .number(left.doubleValue <= right.doubleValue ? 1 : 0)
        case "&": return .number(left.boolValue && right.boolValue ? 1 : 0)
        case "!": return .number(left.boolValue || right.boolValue ? 1 : 0)
        case "[": return .number(left.stringValue.contains(right.stringValue) ? 1 : 0)
        case "]": return .number(left.stringValue > right.stringValue ? 1 : 0)
        default:  return right
        }
    }

    private func intrinsic(_ name: String, _ arguments: [String]) -> SafeExpressionParser.Value {
        func argument(_ index: Int) -> SafeExpressionParser.Value {
            index < arguments.count ? evaluate(arguments[index]) : .text("")
        }

        switch true {
        case name.hasPrefix("$P"):          // $PIECE(string, delimiter, from[, to])
            let source = argument(0).stringValue
            let separator = argument(1).stringValue
            guard !separator.isEmpty else { return .text(source) }
            let pieces = source.components(separatedBy: separator)
            let from = arguments.count > 2 ? Int(argument(2).doubleValue) : 1
            let to = arguments.count > 3 ? Int(argument(3).doubleValue) : from
            guard from >= 1, from <= pieces.count else { return .text("") }
            let upper = min(max(from, to), pieces.count)
            return .text(pieces[(from - 1)..<upper].joined(separator: separator))

        case name.hasPrefix("$E"):          // $EXTRACT(string, from[, to])
            let source = Array(argument(0).stringValue)
            let from = arguments.count > 1 ? Int(argument(1).doubleValue) : 1
            let to = arguments.count > 2 ? Int(argument(2).doubleValue) : from
            guard from >= 1, from <= source.count else { return .text("") }
            let upper = min(max(from, to), source.count)
            return .text(String(source[(from - 1)..<upper]))

        case name.hasPrefix("$L"):          // $LENGTH(string[, delimiter])
            let source = argument(0).stringValue
            if arguments.count > 1 {
                let separator = argument(1).stringValue
                guard !separator.isEmpty else { return .number(0) }
                return .number(Double(source.components(separatedBy: separator).count))
            }
            return .number(Double(source.count))

        case name.hasPrefix("$G"):          // $GET(name[, default])
            guard let first = arguments.first else { return .text("") }
            let key = normalize(first)
            if let value = variables[key] { return .text(value) }
            return arguments.count > 1 ? argument(1) : .text("")

        case name.hasPrefix("$D"):          // $DATA(name)
            guard let first = arguments.first else { return .number(0) }
            let key = normalize(first)
            let hasValue = variables[key] != nil
            let prefix = key.hasSuffix(")") ? String(key.dropLast()) + "," : key + "("
            let hasChildren = variables.keys.contains { $0.hasPrefix(prefix) }
            return .number(Double((hasValue ? 1 : 0) + (hasChildren ? 10 : 0)))

        case name.hasPrefix("$O"):          // $ORDER(name(subscript))
            guard let first = arguments.first else { return .text("") }
            let key = normalize(first)
            guard let open = key.firstIndex(of: "(") else { return .text("") }
            let base = String(key[..<open]) + "("
            let currentSubscript = String(key[key.index(after: open)...].dropLast())
            let siblings = variables.keys
                .filter { $0.hasPrefix(base) }
                .map { String($0.dropFirst(base.count).dropLast()) }
                .sorted()
            guard let next = siblings.first(where: { $0 > currentSubscript }) else { return .text("") }
            return .text(next)

        case name.hasPrefix("$C"):          // $CHAR(code, ...)
            var text = ""
            for index in arguments.indices {
                let code = Int(argument(index).doubleValue)
                if let scalar = UnicodeScalar(UInt32(max(0, code))) { text.append(Character(scalar)) }
            }
            return .text(text)

        case name.hasPrefix("$A"):          // $ASCII(string[, position])
            let source = Array(argument(0).stringValue.unicodeScalars)
            let position = arguments.count > 1 ? Int(argument(1).doubleValue) : 1
            guard position >= 1, position <= source.count else { return .number(-1) }
            return .number(Double(source[position - 1].value))

        case name.hasPrefix("$J"):          // $JUSTIFY(value, width[, decimals])
            var text = argument(0).stringValue
            if arguments.count > 2 {
                text = String(format: "%.\(Int(argument(2).doubleValue))f", argument(0).doubleValue)
            }
            let width = arguments.count > 1 ? Int(argument(1).doubleValue) : text.count
            return .text(text.count >= width
                         ? text
                         : String(repeating: " ", count: width - text.count) + text)

        case name.hasPrefix("$S"):          // $SELECT(cond:value, ...)
            for pair in arguments {
                guard let colon = pair.firstIndex(of: ":") else { continue }
                if evaluate(String(pair[..<colon])).boolValue {
                    return evaluate(String(pair[pair.index(after: colon)...]))
                }
            }
            return .text("")

        case name.hasPrefix("$H"):          // $HOROLOG
            let days = Int(Date().timeIntervalSince1970 / 86_400) + 47_117
            let seconds = Int(Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400))
            return .text("\(days),\(seconds)")

        case name == "$T" || name == "$TEST":
            return .text(variables["$TEST"] ?? "0")

        case name.hasPrefix("$R"):          // $RANDOM(n) -- deterministic here
            let limit = max(1, Int(argument(0).doubleValue))
            let seed = Int(Date().timeIntervalSince1970) &* 1_103_515_245 &+ 12_345
            return .number(Double(abs(seed) % limit))

        default:
            return .text("")
        }
    }

    /// Turn `^GLOBAL(1,2)` or `X(I)` into the flat key the table uses,
    /// evaluating the subscripts.
    private func normalize(_ reference: String) -> String {
        let trimmed = reference.trimmingCharacters(in: .whitespaces)
        guard let open = trimmed.firstIndex(of: "("), let close = trimmed.lastIndex(of: ")") else {
            return trimmed.uppercased()
        }
        let base = String(trimmed[..<open]).uppercased()
        let subscripts = Self.splitArguments(String(trimmed[trimmed.index(after: open)..<close]))
            .map { evaluate($0).stringValue }
        return "\(base)(\(subscripts.joined(separator: ",")))"
    }

    // MARK: -- text helpers

    private static func splitArguments(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var inQuote = false
        for character in text {
            if character == "\"" { inQuote.toggle(); current.append(character); continue }
            if !inQuote && character == "(" { depth += 1 }
            if !inQuote && character == ")" { depth -= 1 }
            if !inQuote && depth == 0 && character == "," {
                parts.append(current); current = ""
                continue
            }
            current.append(character)
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    /// Take one comma-separated argument off the front of `text`.
    private static func takeArgument(_ text: inout String) -> String {
        var result = ""
        var depth = 0
        var inQuote = false
        while let character = text.first {
            if character == "\"" { inQuote.toggle() }
            if !inQuote && character == "(" { depth += 1 }
            if !inQuote && character == ")" { depth -= 1 }
            if !inQuote && depth == 0 && (character == " " || character == ",") { break }
            result.append(character)
            text.removeFirst()
        }
        if text.first == "," || text.first == " " { text.removeFirst() }
        return result
    }

    /// Take a balanced `( ... )` group, returning its interior.
    private static func takeBalanced(_ text: inout String) -> String {
        guard text.first == "(" else { return "" }
        text.removeFirst()
        var result = ""
        var depth = 1
        var inQuote = false
        while let character = text.first {
            text.removeFirst()
            if character == "\"" { inQuote.toggle() }
            if !inQuote && character == "(" { depth += 1 }
            if !inQuote && character == ")" {
                depth -= 1
                if depth == 0 { break }
            }
            result.append(character)
        }
        return result
    }

    private static func topLevelEquals(_ text: String) -> String.Index? {
        var depth = 0
        var inQuote = false
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "\"" { inQuote.toggle() }
            else if !inQuote && character == "(" { depth += 1 }
            else if !inQuote && character == ")" { depth -= 1 }
            else if !inQuote && depth == 0 && character == "=" { return index }
            index = text.index(after: index)
        }
        return nil
    }

    private func flush() {
        emit(pending)
        pending = ""
    }

    private func emit(_ line: String) {
        guard output.count < context.maximumOutputLines else { return }
        output.append(line)
    }
}
