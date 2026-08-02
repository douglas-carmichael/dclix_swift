import Foundation

/// DIBOL -- translated from `languages/dibol_interpreter.py`.
///
/// The DEC business language: a RECORD division declaring fixed-width
/// `A` (alpha), `D` (decimal) and `L` (label/link) fields, a `PROC`
/// division, `DISPLAY`, `IF` with the `.GT.` / `.EQ.` operator family,
/// `GOTO` labels, `INCR`, `CLEAR`, and the mini-Datacom file verbs
/// `OPEN` / `CLOSE` / `READS` / `READ` / `WRITES` / `WRITE` over
/// pipe-separated data files held in the shell's own file store.
public final class DibolInterpreter: LanguageInterpreter {

    public static let languageName = "DIBOL"
    public static let defaultFileType = "DBL"
    public static var summary: String {
        DCLixStrings.t("lang.sum.dibol", "DIBOL tutor with mini-Datacom file handling",
                       "Interpréteur pédagogique DIBOL avec mini-Datacom")
    }

    /// One declared field.
    private final class Field {
        let name: String
        let kind: Character        // A, D or L
        let width: Int
        var value: String

        init(name: String, kind: Character, width: Int, initial: String?) {
            self.name = name.uppercased()
            self.kind = kind
            self.width = max(1, width)
            self.value = ""
            set(initial ?? (kind == "D" ? "0" : ""))
        }

        func set(_ newValue: String) {
            if kind == "D" {
                let number = Int(Double(newValue.trimmingCharacters(in: .whitespaces)) ?? 0)
                // Decimal fields are zero-filled on the left and truncated
                // to their declared width, as DIBOL specifies.
                let digits = String(abs(number))
                let padded = String(repeating: "0", count: max(0, width - digits.count)) + digits
                value = String(padded.suffix(width))
            } else {
                let text = String(newValue.prefix(width))
                value = text + String(repeating: " ", count: max(0, width - text.count))
            }
        }

        var numeric: Double { Double(value.trimmingCharacters(in: .whitespaces)) ?? 0 }
        var display: String {
            kind == "D" ? String(Int(numeric)) : value.trimmingCharacters(in: .whitespaces)
        }
    }

    /// An open Datacom channel over a pipe-separated file.
    private struct Channel {
        var fileName: String
        var records: [[String]]
        var position: Int
        var mode: String            // I, O, U
        var dirty: Bool
    }

    private let context: LanguageContext
    private var fields: [String: Field] = [:]
    private var fieldOrder: [String] = []
    private var statements: [String] = []
    private var labels: [String: Int] = [:]
    private var channels: [Int: Channel] = [:]
    private var output: [String] = []
    private var budget: Int

    public init(context: LanguageContext) {
        self.context = context
        self.budget = context.statementBudget
    }

    public func run(source: String) throws -> [String] {
        try parse(source)
        guard !statements.isEmpty else {
            throw LanguageError.syntax("no PROC division found", fr: "division PROC introuvable")
        }
        try execute()
        flushChannels()
        return output
    }

    // MARK: -- parsing

    private func parse(_ source: String) throws {
        var inProc = false
        for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine)
            // `;` starts a comment.
            if let semicolon = line.firstIndex(of: ";") { line = String(line[..<semicolon]) }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let upper = trimmed.uppercased()

            if upper == "PROC" || upper.hasPrefix("PROC ") { inProc = true; continue }
            if upper == "RECORD" || upper.hasPrefix("RECORD ") { inProc = false; continue }
            if upper == "END" && !inProc { continue }

            if inProc {
                // A label is a bare word ending in `,`.
                if trimmed.hasSuffix(","), !trimmed.dropLast().contains(" ") {
                    labels[String(trimmed.dropLast()).uppercased()] = statements.count
                    continue
                }
                statements.append(trimmed)
            } else {
                try declareField(trimmed)
            }
        }
    }

    /// `NAME,     A20` / `COUNT,   D5` / `TOTAL, D8, 0`
    private func declareField(_ line: String) throws {
        let parts = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2 else { return }
        let name = parts[0].uppercased()
        let specification = parts[1].uppercased()
        guard let kind = specification.first, "ADL".contains(kind) else { return }
        let width = Int(specification.dropFirst()) ?? 1
        guard width <= 4096 else {
            throw LanguageError.runtime("field \(name) is too wide")
        }
        var initial: String?
        if parts.count >= 3 {
            initial = parts[2].trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        }
        fields[name] = Field(name: name, kind: kind, width: width, initial: initial)
        fieldOrder.append(name)
    }

    // MARK: -- execution

    private func spend() throws {
        budget -= 1
        if budget <= 0 {
            throw LanguageError.budgetExhausted()
        }
    }

    private func execute() throws {
        var index = 0
        while index < statements.count {
            try spend()
            let statement = statements[index]
            switch try run(statement) {
            case .next:
                index += 1
            case .stop:
                return
            case .jump(let label):
                guard let target = labels[label.uppercased()] else {
                    throw LanguageError.runtime("undefined label \(label)")
                }
                index = target
            }
        }
    }

    private enum Flow {
        case next
        case stop
        case jump(String)
    }

    private func run(_ statement: String) throws -> Flow {
        let upper = statement.uppercased()

        if upper.hasPrefix("DISPLAY ") {
            emit(displayText(String(statement.dropFirst(8))))
            return .next
        }
        if upper.hasPrefix("WRITES ") || upper.hasPrefix("WRITE ") {
            try writeRecord(statement)
            return .next
        }
        if upper.hasPrefix("READS ") {
            try readSequential(statement)
            return .next
        }
        if upper.hasPrefix("READ ") {
            try readIndexed(statement)
            return .next
        }
        if upper.hasPrefix("OPEN ") {
            try open(statement)
            return .next
        }
        if upper.hasPrefix("CLOSE ") {
            close(statement)
            return .next
        }
        if upper.hasPrefix("IF ") {
            return try ifStatement(statement)
        }
        if upper.hasPrefix("GOTO ") {
            let target = statement.dropFirst(5).trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "()"))
            return .jump(target)
        }
        if upper.hasPrefix("INCR ") {
            let name = statement.dropFirst(5).trimmingCharacters(in: .whitespaces).uppercased()
            if let field = fields[name] { field.set(String(field.numeric + 1)) }
            return .next
        }
        if upper.hasPrefix("CLEAR ") {
            for name in statement.dropFirst(6).split(separator: ",") {
                let key = name.trimmingCharacters(in: .whitespaces).uppercased()
                fields[key]?.set(fields[key]?.kind == "D" ? "0" : "")
            }
            return .next
        }
        if upper == "STOP" || upper == "END" || upper.hasPrefix("STOP ") { return .stop }
        if upper.hasPrefix("XCALL ") || upper.hasPrefix("CALL ") {
            throw LanguageError.security("external calls are not available in the restricted environment")
        }
        if upper == "RETURN" { return .stop }

        // Assignment: `NAME = expression`
        if let equals = statement.firstIndex(of: "="),
           !upper.contains(".EQ.") {
            let name = String(statement[..<equals]).trimmingCharacters(in: .whitespaces).uppercased()
            let expression = String(statement[statement.index(after: equals)...])
            let value = evaluate(expression)
            if let field = fields[name] {
                field.set(value.isText ? value.stringValue : SafeExpressionParser.format(value.doubleValue))
            }
            return .next
        }
        return .next
    }

    private func ifStatement(_ statement: String) throws -> Flow {
        // IF (cond) statement   |   IF cond THEN statement
        var body = String(statement.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        var conditionText = ""
        var tail = ""

        if body.hasPrefix("(") {
            var depth = 0
            var index = body.startIndex
            while index < body.endIndex {
                if body[index] == "(" { depth += 1 }
                if body[index] == ")" {
                    depth -= 1
                    if depth == 0 {
                        conditionText = String(body[body.index(after: body.startIndex)..<index])
                        tail = String(body[body.index(after: index)...])
                        break
                    }
                }
                index = body.index(after: index)
            }
        } else if let thenRange = body.uppercased().range(of: " THEN ") {
            conditionText = String(body[..<thenRange.lowerBound])
            tail = String(body[thenRange.upperBound...])
        } else {
            conditionText = body
            body = ""
        }

        guard evaluate(conditionText).boolValue else { return .next }
        let trimmedTail = tail.trimmingCharacters(in: .whitespaces)
        guard !trimmedTail.isEmpty else { return .next }
        return try run(trimmedTail)
    }

    // MARK: -- Datacom channels

    private func open(_ statement: String) throws {
        // OPEN (channel, mode, "FILE.DAT")
        let arguments = Self.arguments(statement)
        guard arguments.count >= 3, let channel = Int(arguments[0]) else { return }
        let mode = arguments[1].uppercased()
        let fileName = arguments[2].trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))

        var records: [[String]] = []
        if let contents = context.fileSystem.read(fileName, defaultType: "DAT") {
            records = contents
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.components(separatedBy: "|") }
        } else if mode.hasPrefix("I") || mode.hasPrefix("U") {
            emit("%DIBOL-W-FNF, file \(VMSFileSpec.canonicalName(fileName, defaultType: "DAT")) not found")
        }
        channels[channel] = Channel(fileName: fileName, records: records,
                                    position: 0, mode: mode, dirty: false)
    }

    private func close(_ statement: String) {
        let arguments = Self.arguments(statement)
        guard let first = arguments.first, let channel = Int(first) else { return }
        flush(channel: channel)
        channels.removeValue(forKey: channel)
    }

    private func readSequential(_ statement: String) throws {
        // READS (channel, record-fields, eof-label)
        let arguments = Self.arguments(statement)
        guard arguments.count >= 2, let number = Int(arguments[0]),
              var channel = channels[number] else { return }
        guard channel.position < channel.records.count else {
            if arguments.count >= 3 {
                // The EOF label is handled by the caller's GOTO; signal it
                // by setting the conventional flag field.
                fields["EOF"]?.set("1")
            }
            return
        }
        let record = channel.records[channel.position]
        channel.position += 1
        channels[number] = channel
        distribute(record, into: Array(arguments.dropFirst()))
    }

    private func readIndexed(_ statement: String) throws {
        // READ (channel, record-fields, key)
        let arguments = Self.arguments(statement)
        guard arguments.count >= 3, let number = Int(arguments[0]),
              let channel = channels[number] else { return }
        let key = value(of: arguments[arguments.count - 1]).trimmingCharacters(in: .whitespaces)
        guard let record = channel.records.first(where: {
            $0.first?.trimmingCharacters(in: .whitespaces) == key
        }) else {
            fields["EOF"]?.set("1")
            return
        }
        distribute(record, into: Array(arguments.dropFirst().dropLast()))
    }

    private func writeRecord(_ statement: String) throws {
        let arguments = Self.arguments(statement)
        guard arguments.count >= 2, let number = Int(arguments[0]),
              var channel = channels[number] else { return }
        let record = arguments.dropFirst().map { value(of: $0) }
        channel.records.append(record)
        channel.dirty = true
        channels[number] = channel
    }

    private func distribute(_ record: [String], into names: [String]) {
        for (offset, name) in names.enumerated() {
            let key = name.trimmingCharacters(in: .whitespaces).uppercased()
            guard let field = fields[key], offset < record.count else { continue }
            field.set(record[offset])
        }
    }

    private func flush(channel number: Int) {
        guard let channel = channels[number], channel.dirty else { return }
        let text = channel.records.map { $0.joined(separator: "|") }.joined(separator: "\n") + "\n"
        context.fileSystem.overwrite(channel.fileName, body: text, defaultType: "DAT")
    }

    private func flushChannels() {
        for number in channels.keys { flush(channel: number) }
    }

    // MARK: -- values

    private func displayText(_ body: String) -> String {
        var text = ""
        for item in Self.split(body) {
            let trimmed = item.trimmingCharacters(in: .whitespaces)
            if trimmed.count >= 2,
               (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
                || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
                text += String(trimmed.dropFirst().dropLast())
            } else if let field = fields[trimmed.uppercased()] {
                text += field.display
            } else {
                text += SafeExpressionParser().evaluate(trimmed, variables: environment()).stringValue
            }
        }
        return text
    }

    private func value(of token: String) -> String {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        if trimmed.count >= 2,
           (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
            || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
            return String(trimmed.dropFirst().dropLast())
        }
        if let field = fields[trimmed.uppercased()] { return field.display }
        return trimmed
    }

    private func evaluate(_ expression: String) -> SafeExpressionParser.Value {
        // DIBOL relations are FORTRAN-shaped: .GT. .LT. .EQ. .NE. .GE. .LE.
        SafeExpressionParser().evaluate(expression, variables: environment())
    }

    private func environment() -> SafeExpressionParser.Environment {
        var table: SafeExpressionParser.Environment = [:]
        for (name, field) in fields {
            table[name] = field.kind == "D" ? .number(field.numeric) : .text(field.display)
        }
        return table
    }

    private static func arguments(_ statement: String) -> [String] {
        guard let open = statement.firstIndex(of: "("),
              let close = statement.lastIndex(of: ")") else {
            // `READS 1, REC, EOF` -- the parenthesis-free spelling.
            let parts = statement.split(separator: " ", maxSplits: 1)
            guard parts.count > 1 else { return [] }
            return split(String(parts[1])).map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return split(String(statement[statement.index(after: open)..<close]))
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func split(_ text: String) -> [String] {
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
            case "\"", "'":
                quote = character; current.append(character)
            case "(":
                depth += 1; current.append(character)
            case ")":
                depth -= 1; current.append(character)
            case "," where depth == 0:
                parts.append(current); current = ""
            default:
                current.append(character)
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(current) }
        return parts
    }

    private func emit(_ line: String) {
        guard output.count < context.maximumOutputLines else { return }
        output.append(line)
    }
}
