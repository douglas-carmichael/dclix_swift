import Foundation

/// Arithmetic without `eval()`.
///
/// Every DCLix language interpreter evaluates user arithmetic through
/// `security/security.py`'s `SafeExpressionParser` -- a recursive-descent
/// parser deliberately built so a program running inside the simulator can
/// never reach the host. Swift has no `eval` to be tempted by, but the
/// interpreters still need one shared, predictable evaluator, and the
/// original's exact quirks (division by zero yields 0, unknown symbols
/// yield 0, `**` is capped) are load-bearing for the sample programs.
///
/// This version keeps those semantics and adds what the individual Python
/// interpreters bolted on top of the shared parser: unary `+`, `MOD`, the
/// comparison and boolean operators the FORTRAN/PASCAL/ADA translators
/// need, and a function table.
public struct SafeExpressionParser {

    /// Values flowing through an expression. The Python parser is
    /// float-only; the Swift one carries strings too so one evaluator can
    /// serve BASIC's `A$ + B$` and COBOL's alphanumerics.
    public enum Value: Equatable {
        case number(Double)
        case text(String)

        public var doubleValue: Double {
            switch self {
            case .number(let d): return d
            case .text(let s): return Double(s.trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }

        public var stringValue: String {
            switch self {
            case .number(let d): return SafeExpressionParser.format(d)
            case .text(let s): return s
            }
        }

        public var boolValue: Bool {
            switch self {
            case .number(let d): return d != 0
            case .text(let s): return !s.isEmpty
            }
        }

        public var isText: Bool { if case .text = self { return true } else { return false } }
    }

    /// Symbol table supplied per evaluation.
    public typealias Environment = [String: Value]

    /// Extra functions an interpreter wants visible (BASIC's `SQR`,
    /// PL/I's `MOD`, ...). Names are matched upper-case.
    public typealias FunctionTable = [String: ([Value]) -> Value]

    public var functions: FunctionTable
    /// Case-insensitive lookup of undeclared identifiers yields 0 rather
    /// than an error, mirroring the Python parser.
    public var undefinedIsZero: Bool

    public init(functions: FunctionTable = SafeExpressionParser.standardFunctions,
                undefinedIsZero: Bool = true) {
        self.functions = functions
        self.undefinedIsZero = undefinedIsZero
    }

    // MARK: -- entry points

    /// Evaluate to a `Value`. Never throws: malformed input yields 0,
    /// which is what every caller in the Python tree relies on.
    public func evaluate(_ expression: String, variables: Environment = [:]) -> Value {
        var scanner = Scanner(text: expression, variables: variables, parser: self)
        let value = scanner.parseExpression()
        return value
    }

    /// Numeric convenience -- the shape the Python `evaluate()` has.
    public func evaluateNumber(_ expression: String, variables: Environment = [:]) -> Double {
        evaluate(expression, variables: variables).doubleValue
    }

    /// Boolean convenience for IF conditions.
    public func evaluateCondition(_ expression: String, variables: Environment = [:]) -> Bool {
        evaluate(expression, variables: variables).boolValue
    }

    // MARK: -- number formatting
    //
    // BASIC/FORTRAN print `3` not `3.0`, but keep decimals when there are
    // any. Python's `str(int(x)) if x == int(x)` idiom, centralised.

    public static func format(_ value: Double) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value > 0 ? "Inf" : "-Inf" }
        if value == value.rounded() && abs(value) < 1e15 {
            return String(Int(value))
        }
        return String(value)
    }

    // MARK: -- standard functions

    public static let standardFunctions: FunctionTable = [
        "ABS":   { .number(abs($0.first?.doubleValue ?? 0)) },
        "INT":   { .number((($0.first?.doubleValue ?? 0)).rounded(.towardZero)) },
        "SQR":   { .number(max(0, $0.first?.doubleValue ?? 0).squareRoot()) },
        "SQRT":  { .number(max(0, $0.first?.doubleValue ?? 0).squareRoot()) },
        "SIN":   { .number(sin($0.first?.doubleValue ?? 0)) },
        "COS":   { .number(cos($0.first?.doubleValue ?? 0)) },
        "TAN":   { .number(tan($0.first?.doubleValue ?? 0)) },
        "ATN":   { .number(atan($0.first?.doubleValue ?? 0)) },
        "EXP":   { .number(exp($0.first?.doubleValue ?? 0)) },
        "LOG":   { args in
            let x = args.first?.doubleValue ?? 0
            return .number(x > 0 ? log(x) : 0)
        },
        "SGN":   { args in
            let x = args.first?.doubleValue ?? 0
            return .number(x > 0 ? 1 : (x < 0 ? -1 : 0))
        },
        "MOD":   { args in
            guard args.count >= 2 else { return .number(0) }
            let b = args[1].doubleValue
            return .number(b == 0 ? 0 : args[0].doubleValue.truncatingRemainder(dividingBy: b))
        },
        "MAX":   { .number($0.map(\.doubleValue).max() ?? 0) },
        "MIN":   { .number($0.map(\.doubleValue).min() ?? 0) },
        "LEN":   { .number(Double(($0.first?.stringValue ?? "").count)) },
        "CHR$":  { args in
            let code = Int(args.first?.doubleValue ?? 0)
            guard let scalar = UnicodeScalar(UInt8(exactly: UInt8(clamping: code)) ?? 32) as UnicodeScalar? else {
                return .text(" ")
            }
            return .text(String(Character(scalar)))
        },
        "ASC":   { args in
            let s = args.first?.stringValue ?? ""
            return .number(Double(s.utf8.first ?? 0))
        },
        "STR$":  { .text(($0.first ?? .number(0)).stringValue) },
        "VAL":   { .number(Double(($0.first?.stringValue ?? "").trimmingCharacters(in: .whitespaces)) ?? 0) },
        "LEFT$": { args in
            guard args.count >= 2 else { return .text("") }
            let s = args[0].stringValue
            return .text(String(s.prefix(max(0, Int(args[1].doubleValue)))))
        },
        "RIGHT$": { args in
            guard args.count >= 2 else { return .text("") }
            let s = args[0].stringValue
            return .text(String(s.suffix(max(0, Int(args[1].doubleValue)))))
        },
        "MID$":  { args in
            guard args.count >= 2 else { return .text("") }
            let s = Array(args[0].stringValue)
            let start = max(1, Int(args[1].doubleValue)) - 1     // BASIC is 1-based
            guard start < s.count else { return .text("") }
            let count = args.count >= 3 ? max(0, Int(args[2].doubleValue)) : s.count - start
            return .text(String(s[start..<min(s.count, start + count)]))
        },
    ]

    // MARK: -- the parser itself

    /// Recursive-descent over a character array. Precedence, low to high:
    /// OR / AND / NOT, comparison, additive, multiplicative, power, unary,
    /// primary.
    private struct Scanner {
        let chars: [Character]
        var pos: Int = 0
        let variables: Environment
        let parser: SafeExpressionParser

        init(text: String, variables: Environment, parser: SafeExpressionParser) {
            self.chars = Array(text)
            self.variables = variables
            self.parser = parser
        }

        mutating func skipSpaces() {
            while pos < chars.count && chars[pos].isWhitespace { pos += 1 }
        }

        var atEnd: Bool { pos >= chars.count }

        func peek(_ offset: Int = 0) -> Character? {
            let index = pos + offset
            return index < chars.count ? chars[index] : nil
        }

        /// Consume `word` (case-insensitive) when it appears next as a
        /// whole word. Used for the alphabetic operators.
        mutating func consumeWord(_ word: String) -> Bool {
            skipSpaces()
            let letters = Array(word.uppercased())
            guard pos + letters.count <= chars.count else { return false }
            for (offset, letter) in letters.enumerated() {
                guard Character(chars[pos + offset].uppercased()) == letter else { return false }
            }
            let after = pos + letters.count
            if after < chars.count, chars[after].isLetter || chars[after].isNumber || chars[after] == "_" {
                return false
            }
            pos = after
            return true
        }

        mutating func consume(_ symbol: String) -> Bool {
            skipSpaces()
            let letters = Array(symbol)
            guard pos + letters.count <= chars.count else { return false }
            for (offset, letter) in letters.enumerated() where chars[pos + offset] != letter {
                return false
            }
            pos += letters.count
            return true
        }

        // expression := orExpr
        mutating func parseExpression() -> Value {
            parseOr()
        }

        mutating func parseOr() -> Value {
            var left = parseAnd()
            while true {
                skipSpaces()
                let save = pos
                if consumeWord("OR") || consume(".OR.") || consume("||") {
                    let right = parseAnd()
                    left = .number((left.boolValue || right.boolValue) ? 1 : 0)
                } else {
                    pos = save
                    break
                }
            }
            return left
        }

        mutating func parseAnd() -> Value {
            var left = parseNot()
            while true {
                skipSpaces()
                let save = pos
                if consumeWord("AND") || consume(".AND.") || consume("&&") {
                    let right = parseNot()
                    left = .number((left.boolValue && right.boolValue) ? 1 : 0)
                } else {
                    pos = save
                    break
                }
            }
            return left
        }

        mutating func parseNot() -> Value {
            skipSpaces()
            let save = pos
            if consumeWord("NOT") || consume(".NOT.") {
                let value = parseNot()
                return .number(value.boolValue ? 0 : 1)
            }
            pos = save
            return parseComparison()
        }

        mutating func parseComparison() -> Value {
            let left = parseAdditive()
            skipSpaces()
            // Longest operators first so "<=" beats "<".
            let operators: [(token: String, isWord: Bool)] = [
                ("<>", false), ("<=", false), (">=", false), ("==", false),
                (".NES.", true), (".EQS.", true), (".GES.", true), (".LES.", true),
                (".GTS.", true), (".LTS.", true),
                (".NE.", true), (".EQ.", true), (".GE.", true), (".LE.", true),
                (".GT.", true), (".LT.", true),
                ("!=", false), ("=", false), ("<", false), (">", false),
            ]
            for op in operators {
                let save = pos
                let matched = op.isWord ? consumeCaseInsensitive(op.token) : consume(op.token)
                guard matched else { pos = save; continue }
                let right = parseAdditive()
                return .number(Self.compare(left, right, op: op.token) ? 1 : 0)
            }
            return left
        }

        mutating func consumeCaseInsensitive(_ token: String) -> Bool {
            skipSpaces()
            let letters = Array(token.uppercased())
            guard pos + letters.count <= chars.count else { return false }
            for (offset, letter) in letters.enumerated() {
                guard Character(chars[pos + offset].uppercased()) == letter else { return false }
            }
            pos += letters.count
            return true
        }

        static func compare(_ left: Value, _ right: Value, op: String) -> Bool {
            // String comparison when either side is textual and both
            // aren't parseable as numbers -- VMS `.EQS.` semantics.
            let stringy = op.hasSuffix("S.") ||
                (left.isText && Double(left.stringValue) == nil) ||
                (right.isText && Double(right.stringValue) == nil)
            if stringy {
                let l = left.stringValue, r = right.stringValue
                switch op.uppercased() {
                case "<>", "!=", ".NE.", ".NES.": return l != r
                case "=", "==", ".EQ.", ".EQS.":  return l == r
                case ">=", ".GE.", ".GES.":       return l >= r
                case "<=", ".LE.", ".LES.":       return l <= r
                case ">", ".GT.", ".GTS.":        return l > r
                case "<", ".LT.", ".LTS.":        return l < r
                default: return false
                }
            }
            let l = left.doubleValue, r = right.doubleValue
            switch op.uppercased() {
            case "<>", "!=", ".NE.", ".NES.": return l != r
            case "=", "==", ".EQ.", ".EQS.":  return l == r
            case ">=", ".GE.", ".GES.":       return l >= r
            case "<=", ".LE.", ".LES.":       return l <= r
            case ">", ".GT.", ".GTS.":        return l > r
            case "<", ".LT.", ".LTS.":        return l < r
            default: return false
            }
        }

        mutating func parseAdditive() -> Value {
            var left = parseMultiplicative()
            while true {
                skipSpaces()
                if let ch = peek(), ch == "+" || ch == "-" {
                    pos += 1
                    let right = parseMultiplicative()
                    if ch == "+" && (left.isText || right.isText),
                       Double(left.stringValue) == nil || Double(right.stringValue) == nil {
                        left = .text(left.stringValue + right.stringValue)
                    } else {
                        left = .number(ch == "+"
                                       ? left.doubleValue + right.doubleValue
                                       : left.doubleValue - right.doubleValue)
                    }
                } else {
                    break
                }
            }
            return left
        }

        mutating func parseMultiplicative() -> Value {
            var left = parsePower()
            while true {
                skipSpaces()
                let save = pos
                if consume("**") { pos = save; break }   // handled by parsePower
                if let ch = peek(), ch == "*" || ch == "/" {
                    pos += 1
                    let right = parsePower()
                    if ch == "*" {
                        left = .number(left.doubleValue * right.doubleValue)
                    } else {
                        // The Python parser returns 0 on divide-by-zero
                        // rather than raising; sample programs depend on it.
                        let divisor = right.doubleValue
                        left = .number(divisor == 0 ? 0 : left.doubleValue / divisor)
                    }
                } else if consumeWord("MOD") {
                    let right = parsePower()
                    let divisor = right.doubleValue
                    left = .number(divisor == 0 ? 0 : left.doubleValue.truncatingRemainder(dividingBy: divisor))
                } else if consumeWord("DIV") {
                    let right = parsePower()
                    let divisor = right.doubleValue
                    left = .number(divisor == 0 ? 0 : (left.doubleValue / divisor).rounded(.towardZero))
                } else {
                    break
                }
            }
            return left
        }

        mutating func parsePower() -> Value {
            let base = parseUnary()
            skipSpaces()
            let save = pos
            if consume("**") || consume("^") {
                let exponent = parsePower()          // right-associative
                let e = exponent.doubleValue
                // The Python parser caps the exponent to keep a runaway
                // program from hanging the shell.
                guard abs(e) < 100 else { return .number(0) }
                return .number(pow(base.doubleValue, e))
            }
            pos = save
            return base
        }

        mutating func parseUnary() -> Value {
            skipSpaces()
            if consume("-") { return .number(-parseUnary().doubleValue) }
            if consume("+") { return parseUnary() }
            return parsePrimary()
        }

        mutating func parsePrimary() -> Value {
            skipSpaces()
            guard let ch = peek() else { return .number(0) }

            // Parenthesised sub-expression.
            if ch == "(" {
                pos += 1
                let value = parseExpression()
                skipSpaces()
                _ = consume(")")
                return value
            }

            // String literal, single or double quoted.
            if ch == "\"" || ch == "'" {
                let quote = ch
                pos += 1
                var text = ""
                while let c = peek(), c != quote {
                    text.append(c)
                    pos += 1
                }
                _ = consume(String(quote))
                return .text(text)
            }

            // Numeric literal, including 1.5E-3.
            if ch.isNumber || (ch == "." && (peek(1)?.isNumber ?? false)) {
                var text = ""
                while let c = peek(), c.isNumber || c == "." {
                    text.append(c); pos += 1
                }
                if let e = peek(), e == "E" || e == "e" || e == "D" || e == "d" {
                    let save = pos
                    var exponent = "E"
                    pos += 1
                    if let sign = peek(), sign == "+" || sign == "-" { exponent.append(sign); pos += 1 }
                    var digits = ""
                    while let c = peek(), c.isNumber { digits.append(c); pos += 1 }
                    if digits.isEmpty { pos = save } else { text += exponent + digits }
                }
                return .number(Double(text) ?? 0)
            }

            // Identifier: variable, array element or function call.
            if ch.isLetter || ch == "_" || ch == "$" {
                var name = ""
                while let c = peek(), c.isLetter || c.isNumber || c == "_" || c == "$" || c == "." {
                    // A trailing '.' belongs to a `.AND.`-style operator,
                    // not to the name -- stop unless a letter follows AND
                    // the dotted word isn't an operator.
                    if c == "." { break }
                    name.append(c); pos += 1
                }
                if let c = peek(), c == "%" || c == "!" || c == "#" {
                    // BASIC type-suffix characters are part of the name.
                    name.append(c); pos += 1
                }

                skipSpaces()
                if peek() == "(" {
                    pos += 1
                    var arguments: [Value] = []
                    skipSpaces()
                    if peek() != ")" {
                        repeat {
                            arguments.append(parseExpression())
                            skipSpaces()
                        } while consume(",")
                    }
                    _ = consume(")")

                    let upper = name.uppercased()
                    if let function = parser.functions[upper] {
                        return function(arguments)
                    }
                    // Not a known function: treat as an array reference,
                    // flattened to NAME(i,j) the way the interpreters key
                    // their own array storage.
                    let key = upper + "(" + arguments.map { Self.indexKey($0) }.joined(separator: ",") + ")"
                    if let value = variables[key] { return value }
                    return parser.undefinedIsZero ? .number(0) : .text("")
                }

                let upper = name.uppercased()
                if let value = variables[upper] { return value }
                if let function = parser.functions[upper] { return function([]) }
                switch upper {
                case "TRUE":  return .number(1)
                case "FALSE": return .number(0)
                case "PI":    return .number(Double.pi)
                default:      return parser.undefinedIsZero ? .number(0) : .text("")
                }
            }

            // Anything else: skip it so a stray character can't loop.
            pos += 1
            return .number(0)
        }

        static func indexKey(_ value: Value) -> String {
            switch value {
            case .number(let d): return String(Int(d.rounded()))
            case .text(let s):   return s
            }
        }
    }

    /// Build the flattened key the parser uses for array references, so
    /// interpreters store elements under the same name it looks them up by.
    public static func arrayKey(_ name: String, _ indices: [Int]) -> String {
        name.uppercased() + "(" + indices.map(String.init).joined(separator: ",") + ")"
    }
}
