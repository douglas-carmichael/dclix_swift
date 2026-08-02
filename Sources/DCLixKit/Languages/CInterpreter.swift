import Foundation

/// VAX C -- translated from `languages/c_interpreter.py`.
///
/// The Python version is a genuine lexer / parser / tree-walking
/// interpreter rather than a line matcher, and so is this: functions with
/// parameters and returns, `int` / `float` / `double` / `char` / `char[]`
/// declarations, assignment (including `+=` and `++`), `if/else`,
/// `while`, `for`, `do/while`, `return`, `printf` with the usual
/// conversions, and recursion.
///
/// `#include` lines are accepted and ignored -- there is no host libc to
/// include -- and `system()`, `popen()` and the `exec` family are refused
/// by the shared security screen before a program ever runs.
public class CInterpreter: LanguageInterpreter {

    public class var languageName: String { "C" }
    public class var defaultFileType: String { "C" }
    public class var summary: String {
        DCLixStrings.t("lang.sum.c", "VAX C tutor interpreter", "Interpréteur pédagogique VAX C")
    }

    // MARK: -- values

    enum Value {
        case number(Double)
        case text(String)
        case array([Value])
        case void

        var doubleValue: Double {
            switch self {
            case .number(let value): return value
            case .text(let text): return Double(text) ?? 0
            case .array(let values): return Double(values.count)
            case .void: return 0
            }
        }
        var intValue: Int { Int(doubleValue.rounded(.towardZero)) }
        var stringValue: String {
            switch self {
            case .number(let value): return SafeExpressionParser.format(value)
            case .text(let text): return text
            case .array(let values): return values.map(\.stringValue).joined()
            case .void: return ""
            }
        }
        var boolValue: Bool {
            switch self {
            case .number(let value): return value != 0
            case .text(let text): return !text.isEmpty
            case .array(let values): return !values.isEmpty
            case .void: return false
            }
        }
    }

    // MARK: -- tokens

    enum Token: Equatable {
        case identifier(String)
        case number(Double)
        case string(String)
        case character(Character)
        case symbol(String)

        var identifierText: String? {
            if case .identifier(let text) = self { return text }
            return nil
        }
        var symbolText: String? {
            if case .symbol(let text) = self { return text }
            return nil
        }
    }

    // MARK: -- AST

    indirect enum Node {
        case block([Node])
        case declare(type: String, name: String, size: Expression?, initial: Expression?)
        case expression(Expression)
        case ifElse(Expression, Node, Node?)
        case whileLoop(Expression, Node)
        case doWhile(Node, Expression)
        case forLoop(Node?, Expression?, Expression?, Node)
        case returnValue(Expression?)
        case printf([Expression])
        case breakLoop
        case continueLoop
        case empty
    }

    indirect enum Expression {
        case literal(Value)
        case variable(String)
        case subscriptAccess(String, Expression)
        case assign(target: String, index: Expression?, op: String, value: Expression)
        case unary(String, Expression)
        case postfix(String, String)          // name++, name--
        case binary(String, Expression, Expression)
        case ternary(Expression, Expression, Expression)
        case call(String, [Expression])
    }

    struct Function {
        let name: String
        let parameters: [(type: String, name: String)]
        let body: Node
    }

    // MARK: -- state

    let context: LanguageContext
    var functions: [String: Function] = [:]
    var globals: [String: Value] = [:]
    var output: [String] = []
    var pending = ""
    var budget: Int
    var callDepth = 0
    static let maximumCallDepth = 128

    public required init(context: LanguageContext) {
        self.context = context
        self.budget = context.statementBudget
    }

    // MARK: -- entry point

    public func run(source: String) throws -> [String] {
        let prepared = try preprocess(source)
        let tokens = try Self.lex(prepared)
        var parser = Parser(tokens: tokens)
        let program = try parser.parseProgram()
        functions = program.functions
        for global in program.globals {
            if case .declare(let type, let name, let size, let initial) = global {
                try declare(type: type, name: name, size: size, initial: initial, into: &globals)
            }
        }
        guard let main = functions["main"] ?? functions["MAIN"] else {
            throw LanguageError.syntax("no main() function found", fr: "aucune fonction main() trouvée")
        }
        _ = try invoke(main, arguments: [])
        flush()
        return output
    }

    /// Drop preprocessor lines and normalise comments. `#define NAME value`
    /// is honoured as a plain textual constant, which covers what the
    /// tutor programs use it for.
    func preprocess(_ source: String) throws -> String {
        var defines: [String: String] = [:]
        var lines: [String] = []
        for rawLine in Self.stripComments(source).split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let tokens = trimmed.dropFirst().split(separator: " ", maxSplits: 2).map(String.init)
                if tokens.count >= 3, tokens[0].lowercased() == "define" {
                    defines[tokens[1]] = tokens[2]
                }
                lines.append("")
                continue
            }
            lines.append(line)
        }
        var text = lines.joined(separator: "\n")
        for (name, value) in defines {
            text = text.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: name))\\b",
                                             with: value,
                                             options: .regularExpression)
        }
        return text
    }

    static func stripComments(_ source: String) -> String {
        var result = ""
        var index = source.startIndex
        var inString = false
        var inChar = false
        while index < source.endIndex {
            let character = source[index]
            let next = source.index(after: index)
            if inString {
                result.append(character)
                if character == "\\" , next < source.endIndex {
                    result.append(source[next]); index = source.index(after: next); continue
                }
                if character == "\"" { inString = false }
                index = next
                continue
            }
            if inChar {
                result.append(character)
                if character == "\\" , next < source.endIndex {
                    result.append(source[next]); index = source.index(after: next); continue
                }
                if character == "'" { inChar = false }
                index = next
                continue
            }
            if character == "\"" { inString = true; result.append(character); index = next; continue }
            if character == "'"  { inChar = true;  result.append(character); index = next; continue }
            if character == "/", next < source.endIndex {
                if source[next] == "/" {
                    while index < source.endIndex, source[index] != "\n" { index = source.index(after: index) }
                    continue
                }
                if source[next] == "*" {
                    index = source.index(after: next)
                    while index < source.endIndex {
                        if source[index] == "*",
                           source.index(after: index) < source.endIndex,
                           source[source.index(after: index)] == "/" {
                            index = source.index(index, offsetBy: 2)
                            break
                        }
                        if source[index] == "\n" { result.append("\n") }
                        index = source.index(after: index)
                    }
                    continue
                }
            }
            result.append(character)
            index = next
        }
        return result
    }

    // MARK: -- lexer

    static let symbols = ["<<=", ">>=", "...",
                          "++", "--", "->", "<<", ">>", "<=", ">=", "==", "!=",
                          "&&", "||", "+=", "-=", "*=", "/=", "%=",
                          "+", "-", "*", "/", "%", "=", "<", ">", "!", "&", "|", "^", "~",
                          "(", ")", "{", "}", "[", "]", ";", ",", ".", "?", ":"]

    static func lex(_ source: String) throws -> [Token] {
        var tokens: [Token] = []
        let characters = Array(source)
        var index = 0

        while index < characters.count {
            let character = characters[index]
            if character.isWhitespace { index += 1; continue }

            if character == "\"" {
                var text = ""
                index += 1
                while index < characters.count, characters[index] != "\"" {
                    if characters[index] == "\\", index + 1 < characters.count {
                        text.append(escape(characters[index + 1]))
                        index += 2
                        continue
                    }
                    text.append(characters[index]); index += 1
                }
                index += 1
                tokens.append(.string(text))
                continue
            }

            if character == "'" {
                index += 1
                var value: Character = " "
                if index < characters.count {
                    if characters[index] == "\\", index + 1 < characters.count {
                        value = escape(characters[index + 1]); index += 2
                    } else {
                        value = characters[index]; index += 1
                    }
                }
                if index < characters.count, characters[index] == "'" { index += 1 }
                tokens.append(.character(value))
                continue
            }

            if character.isNumber {
                var text = ""
                while index < characters.count,
                      characters[index].isNumber || characters[index] == "."
                        || characters[index] == "x" || characters[index] == "X"
                        || characters[index].isHexDigit {
                    // Stop before a second '.' so `1..2` can't be eaten.
                    if characters[index] == ".", text.contains(".") { break }
                    text.append(characters[index]); index += 1
                }
                if text.lowercased().hasPrefix("0x") {
                    tokens.append(.number(Double(Int(text.dropFirst(2), radix: 16) ?? 0)))
                } else {
                    tokens.append(.number(Double(text) ?? 0))
                }
                continue
            }

            if character.isLetter || character == "_" {
                var text = ""
                while index < characters.count,
                      characters[index].isLetter || characters[index].isNumber || characters[index] == "_" {
                    text.append(characters[index]); index += 1
                }
                tokens.append(.identifier(text))
                continue
            }

            var matched = false
            for symbol in symbols where index + symbol.count <= characters.count {
                if String(characters[index..<(index + symbol.count)]) == symbol {
                    tokens.append(.symbol(symbol))
                    index += symbol.count
                    matched = true
                    break
                }
            }
            if !matched { index += 1 }
        }
        return tokens
    }

    static func escape(_ character: Character) -> Character {
        switch character {
        case "n": return "\n"
        case "t": return "\t"
        case "r": return "\r"
        case "0": return "\0"
        case "\\": return "\\"
        case "\"": return "\""
        case "'": return "'"
        default: return character
        }
    }

    // MARK: -- parser

    struct Program {
        var functions: [String: Function] = [:]
        var globals: [Node] = []
    }

    struct Parser {
        let tokens: [Token]
        var cursor = 0

        static let typeWords: Set<String> = ["int", "float", "double", "char", "void",
                                             "long", "short", "unsigned", "signed",
                                             "bool", "string", "const", "static", "auto"]

        var current: Token? { cursor < tokens.count ? tokens[cursor] : nil }

        mutating func advance() -> Token? {
            defer { cursor += 1 }
            return current
        }

        mutating func expect(_ symbol: String) throws {
            guard current?.symbolText == symbol else {
                throw LanguageError.syntax("expected '\(symbol)'")
            }
            cursor += 1
        }

        mutating func match(_ symbol: String) -> Bool {
            if current?.symbolText == symbol { cursor += 1; return true }
            return false
        }

        mutating func matchIdentifier(_ word: String) -> Bool {
            if current?.identifierText == word { cursor += 1; return true }
            return false
        }

        mutating func parseProgram() throws -> Program {
            var program = Program()
            while cursor < tokens.count {
                // Skip stray semicolons and `using namespace std;`.
                if match(";") { continue }
                if current?.identifierText == "using" {
                    while cursor < tokens.count, !match(";") { cursor += 1 }
                    continue
                }
                guard let type = parseTypeSpecifier() else { cursor += 1; continue }
                guard let name = advance()?.identifierText else { continue }

                if current?.symbolText == "(" {
                    cursor += 1
                    var parameters: [(String, String)] = []
                    while cursor < tokens.count, current?.symbolText != ")" {
                        if match(",") { continue }
                        guard let parameterType = parseTypeSpecifier() else { break }
                        // `char *argv[]` style declarators are tolerated.
                        _ = match("*")
                        // `main(void)` declares no parameters at all.
                        if current?.symbolText == ")" { break }
                        guard let parameterName = advance()?.identifierText else { break }
                        _ = match("[")
                        _ = match("]")
                        parameters.append((parameterType, parameterName))
                    }
                    try expect(")")
                    if match(";") { continue }               // a prototype
                    let body = try parseBlock()
                    program.functions[name] = Function(name: name,
                                                       parameters: parameters,
                                                       body: body)
                } else {
                    program.globals.append(try parseDeclarationTail(type: type, name: name))
                }
            }
            return program
        }

        mutating func parseTypeSpecifier() -> String? {
            var words: [String] = []
            while let word = current?.identifierText, Self.typeWords.contains(word) {
                words.append(word); cursor += 1
            }
            guard !words.isEmpty else { return nil }
            _ = match("*")
            return words.last(where: { $0 != "const" && $0 != "static" && $0 != "auto" }) ?? words[0]
        }

        mutating func parseDeclarationTail(type: String, name: String) throws -> Node {
            var size: Expression?
            if match("[") {
                if current?.symbolText != "]" { size = try parseExpression() }
                try expect("]")
            }
            var initial: Expression?
            if match("=") {
                if current?.symbolText == "{" {
                    // Brace initializer -- collect as a comma expression list.
                    cursor += 1
                    var values: [Expression] = []
                    while cursor < tokens.count, current?.symbolText != "}" {
                        if match(",") { continue }
                        values.append(try parseExpression())
                    }
                    try expect("}")
                    initial = .call("__array", values)
                } else {
                    initial = try parseExpression()
                }
            }
            _ = match(";")
            return .declare(type: type, name: name, size: size, initial: initial)
        }

        mutating func parseBlock() throws -> Node {
            try expect("{")
            var statements: [Node] = []
            while cursor < tokens.count, current?.symbolText != "}" {
                statements.append(try parseStatement())
            }
            try expect("}")
            return .block(statements)
        }

        mutating func parseStatement() throws -> Node {
            guard let token = current else { return .empty }

            if token.symbolText == "{" { return try parseBlock() }
            if token.symbolText == ";" { cursor += 1; return .empty }

            if let word = token.identifierText {
                switch word {
                case "if":
                    cursor += 1
                    try expect("(")
                    let condition = try parseExpression()
                    try expect(")")
                    let thenBranch = try parseStatement()
                    var elseBranch: Node?
                    if matchIdentifier("else") { elseBranch = try parseStatement() }
                    return .ifElse(condition, thenBranch, elseBranch)

                case "while":
                    cursor += 1
                    try expect("(")
                    let condition = try parseExpression()
                    try expect(")")
                    return .whileLoop(condition, try parseStatement())

                case "do":
                    cursor += 1
                    let body = try parseStatement()
                    _ = matchIdentifier("while")
                    try expect("(")
                    let condition = try parseExpression()
                    try expect(")")
                    _ = match(";")
                    return .doWhile(body, condition)

                case "for":
                    cursor += 1
                    try expect("(")
                    var initializer: Node?
                    if current?.symbolText != ";" { initializer = try parseSimpleStatement() }
                    _ = match(";")
                    var condition: Expression?
                    if current?.symbolText != ";" { condition = try parseExpression() }
                    try expect(";")
                    var step: Expression?
                    if current?.symbolText != ")" { step = try parseExpression() }
                    try expect(")")
                    return .forLoop(initializer, condition, step, try parseStatement())

                case "return":
                    cursor += 1
                    var value: Expression?
                    if current?.symbolText != ";" { value = try parseExpression() }
                    _ = match(";")
                    return .returnValue(value)

                case "break":
                    cursor += 1; _ = match(";"); return .breakLoop

                case "continue":
                    cursor += 1; _ = match(";"); return .continueLoop

                case "printf":
                    cursor += 1
                    try expect("(")
                    var arguments: [Expression] = []
                    while cursor < tokens.count, current?.symbolText != ")" {
                        if match(",") { continue }
                        arguments.append(try parseExpression())
                    }
                    try expect(")")
                    _ = match(";")
                    return .printf(arguments)

                default:
                    break
                }
            }
            let statement = try parseSimpleStatement()
            _ = match(";")
            return statement
        }

        mutating func parseSimpleStatement() throws -> Node {
            let save = cursor
            if let type = parseTypeSpecifier(), let name = current?.identifierText {
                cursor += 1
                return try parseDeclarationTail(type: type, name: name)
            }
            cursor = save
            return .expression(try parseExpression())
        }

        // Expression precedence, lowest first.
        mutating func parseExpression() throws -> Expression {
            try parseAssignment()
        }

        mutating func parseAssignment() throws -> Expression {
            let save = cursor
            if let name = current?.identifierText {
                cursor += 1
                var index: Expression?
                if match("[") {
                    index = try parseExpression()
                    try expect("]")
                }
                if let symbol = current?.symbolText,
                   ["=", "+=", "-=", "*=", "/=", "%="].contains(symbol) {
                    cursor += 1
                    let value = try parseAssignment()
                    return .assign(target: name, index: index, op: symbol, value: value)
                }
            }
            cursor = save
            return try parseTernary()
        }

        mutating func parseTernary() throws -> Expression {
            let condition = try parseBinary(0)
            guard match("?") else { return condition }
            let whenTrue = try parseExpression()
            try expect(":")
            let whenFalse = try parseExpression()
            return .ternary(condition, whenTrue, whenFalse)
        }

        static let precedence: [[String]] = [
            ["||"], ["&&"], ["|"], ["^"], ["&"],
            ["==", "!="], ["<", ">", "<=", ">="],
            ["<<", ">>"], ["+", "-"], ["*", "/", "%"],
        ]

        mutating func parseBinary(_ level: Int) throws -> Expression {
            guard level < Self.precedence.count else { return try parseUnary() }
            var left = try parseBinary(level + 1)
            while let symbol = current?.symbolText, Self.precedence[level].contains(symbol) {
                cursor += 1
                let right = try parseBinary(level + 1)
                left = .binary(symbol, left, right)
            }
            return left
        }

        mutating func parseUnary() throws -> Expression {
            if let symbol = current?.symbolText {
                if symbol == "-" || symbol == "!" || symbol == "~" || symbol == "+" {
                    cursor += 1
                    return .unary(symbol, try parseUnary())
                }
                if symbol == "++" || symbol == "--" {
                    cursor += 1
                    guard let name = advance()?.identifierText else {
                        throw LanguageError.syntax("\(symbol) needs a variable")
                    }
                    return .assign(target: name, index: nil,
                                   op: symbol == "++" ? "+=" : "-=", value: .literal(.number(1)))
                }
                if symbol == "&" || symbol == "*" {
                    cursor += 1                       // address-of / deref: a no-op here
                    return try parseUnary()
                }
            }
            return try parsePostfix()
        }

        mutating func parsePostfix() throws -> Expression {
            var expression = try parsePrimary()
            while let symbol = current?.symbolText, symbol == "++" || symbol == "--" {
                cursor += 1
                if case .variable(let name) = expression {
                    expression = .postfix(name, symbol)
                }
            }
            return expression
        }

        mutating func parsePrimary() throws -> Expression {
            guard let token = advance() else { return .literal(.number(0)) }
            switch token {
            case .number(let value):    return .literal(.number(value))
            case .string(let text):     return .literal(.text(text))
            case .character(let value): return .literal(.number(Double(value.asciiValue ?? 0)))
            case .symbol("("):
                let inner = try parseExpression()
                try expect(")")
                return inner
            case .identifier(let name):
                if match("(") {
                    var arguments: [Expression] = []
                    while cursor < tokens.count, current?.symbolText != ")" {
                        if match(",") { continue }
                        arguments.append(try parseExpression())
                    }
                    try expect(")")
                    return .call(name, arguments)
                }
                if match("[") {
                    let index = try parseExpression()
                    try expect("]")
                    return .subscriptAccess(name, index)
                }
                return .variable(name)
            default:
                return .literal(.number(0))
            }
        }
    }

    // MARK: -- execution

    enum Flow: Error {
        case returnValue(Value)
        case breakLoop
        case continueLoop
    }

    func spend() throws {
        budget -= 1
        if budget <= 0 {
            throw LanguageError.budgetExhausted()
        }
    }

    func invoke(_ function: Function, arguments: [Value]) throws -> Value {
        guard callDepth < Self.maximumCallDepth else {
            throw LanguageError.runtime("call stack exhausted in \(function.name)()")
        }
        callDepth += 1
        defer { callDepth -= 1 }

        var scope: [String: Value] = [:]
        for (index, parameter) in function.parameters.enumerated() {
            scope[parameter.name] = index < arguments.count ? arguments[index] : .number(0)
        }
        do {
            try execute(function.body, scope: &scope)
        } catch let Flow.returnValue(value) {
            return value
        }
        return .void
    }

    func execute(_ node: Node, scope: inout [String: Value]) throws {
        try spend()
        switch node {
        case .empty:
            return

        case .block(let statements):
            for statement in statements { try execute(statement, scope: &scope) }

        case .declare(let type, let name, let size, let initial):
            try declare(type: type, name: name, size: size, initial: initial, into: &scope)

        case .expression(let expression):
            _ = try evaluate(expression, scope: &scope)

        case .printf(let arguments):
            try printf(arguments, scope: &scope)

        case .ifElse(let condition, let thenBranch, let elseBranch):
            if try evaluate(condition, scope: &scope).boolValue {
                try execute(thenBranch, scope: &scope)
            } else if let elseBranch {
                try execute(elseBranch, scope: &scope)
            }

        case .whileLoop(let condition, let body):
            while try evaluate(condition, scope: &scope).boolValue {
                try spend()
                do { try execute(body, scope: &scope) }
                catch Flow.breakLoop { break }
                catch Flow.continueLoop { continue }
            }

        case .doWhile(let body, let condition):
            repeat {
                try spend()
                do { try execute(body, scope: &scope) }
                catch Flow.breakLoop { break }
                catch Flow.continueLoop { continue }
            } while try evaluate(condition, scope: &scope).boolValue

        case .forLoop(let initializer, let condition, let step, let body):
            if let initializer { try execute(initializer, scope: &scope) }
            while true {
                try spend()
                if let condition, try !evaluate(condition, scope: &scope).boolValue { break }
                do { try execute(body, scope: &scope) }
                catch Flow.breakLoop { break }
                catch Flow.continueLoop { }
                if let step { _ = try evaluate(step, scope: &scope) }
            }

        case .returnValue(let expression):
            let value = try expression.map { try evaluate($0, scope: &scope) } ?? Value.void
            throw Flow.returnValue(value)

        case .breakLoop:    throw Flow.breakLoop
        case .continueLoop: throw Flow.continueLoop
        }
    }

    func declare(type: String, name: String, size: Expression?,
                 initial: Expression?, into scope: inout [String: Value]) throws {
        if let size {
            let count = try evaluate(size, scope: &scope).intValue
            guard count > 0, count <= context.maximumArrayElements else {
                throw LanguageError.runtime("array \(name) has an invalid size (\(count))")
            }
            var elements = [Value](repeating: .number(0), count: count)
            if let initial, case .call("__array", let values) = initial {
                for (index, value) in values.enumerated() where index < count {
                    elements[index] = try evaluate(value, scope: &scope)
                }
            } else if let initial, case .literal(.text(let text)) = initial {
                for (index, character) in text.unicodeScalars.enumerated() where index < count {
                    elements[index] = .number(Double(character.value))
                }
            }
            scope[name] = .array(elements)
            return
        }
        if let initial {
            if case .call("__array", let values) = initial {
                var elements: [Value] = []
                for value in values { elements.append(try evaluate(value, scope: &scope)) }
                scope[name] = .array(elements)
                return
            }
            var value = try evaluate(initial, scope: &scope)
            if type == "int" || type == "long" || type == "short" || type == "char" {
                value = .number(value.doubleValue.rounded(.towardZero))
            }
            scope[name] = value
            return
        }
        scope[name] = type == "char" ? .number(0) : .number(0)
    }

    func evaluate(_ expression: Expression, scope: inout [String: Value]) throws -> Value {
        switch expression {
        case .literal(let value):
            return value

        case .variable(let name):
            return scope[name] ?? globals[name] ?? .number(0)

        case .subscriptAccess(let name, let indexExpression):
            let index = try evaluate(indexExpression, scope: &scope).intValue
            guard case .array(let elements)? = (scope[name] ?? globals[name]),
                  elements.indices.contains(index) else { return .number(0) }
            return elements[index]

        case .assign(let name, let indexExpression, let op, let valueExpression):
            let incoming = try evaluate(valueExpression, scope: &scope)
            if let indexExpression {
                let index = try evaluate(indexExpression, scope: &scope).intValue
                guard case .array(var elements)? = (scope[name] ?? globals[name]),
                      elements.indices.contains(index) else { return .number(0) }
                let combined = Self.combine(op, current: elements[index], incoming: incoming)
                elements[index] = combined
                if scope[name] != nil { scope[name] = .array(elements) }
                else { globals[name] = .array(elements) }
                return combined
            }
            let current = scope[name] ?? globals[name] ?? .number(0)
            let combined = Self.combine(op, current: current, incoming: incoming)
            if scope[name] != nil || globals[name] == nil { scope[name] = combined }
            else { globals[name] = combined }
            return combined

        case .postfix(let name, let op):
            let current = scope[name] ?? globals[name] ?? .number(0)
            let updated = Value.number(current.doubleValue + (op == "++" ? 1 : -1))
            if scope[name] != nil || globals[name] == nil { scope[name] = updated }
            else { globals[name] = updated }
            return current

        case .unary(let op, let operand):
            let value = try evaluate(operand, scope: &scope)
            switch op {
            case "-": return .number(-value.doubleValue)
            case "+": return value
            case "!": return .number(value.boolValue ? 0 : 1)
            case "~": return .number(Double(~value.intValue))
            default:  return value
            }

        case .binary(let op, let leftExpression, let rightExpression):
            // Short-circuit before evaluating the right operand.
            if op == "&&" {
                let left = try evaluate(leftExpression, scope: &scope)
                guard left.boolValue else { return .number(0) }
                return .number(try evaluate(rightExpression, scope: &scope).boolValue ? 1 : 0)
            }
            if op == "||" {
                let left = try evaluate(leftExpression, scope: &scope)
                if left.boolValue { return .number(1) }
                return .number(try evaluate(rightExpression, scope: &scope).boolValue ? 1 : 0)
            }
            let left = try evaluate(leftExpression, scope: &scope)
            let right = try evaluate(rightExpression, scope: &scope)
            return Self.binary(op, left, right)

        case .ternary(let condition, let whenTrue, let whenFalse):
            return try evaluate(condition, scope: &scope).boolValue
                ? try evaluate(whenTrue, scope: &scope)
                : try evaluate(whenFalse, scope: &scope)

        case .call(let name, let argumentExpressions):
            var arguments: [Value] = []
            for expression in argumentExpressions {
                arguments.append(try evaluate(expression, scope: &scope))
            }
            if let function = functions[name] { return try invoke(function, arguments: arguments) }
            if let result = try builtin(name, arguments: arguments, scope: &scope) { return result }
            return .number(0)
        }
    }

    static func combine(_ op: String, current: Value, incoming: Value) -> Value {
        switch op {
        case "=":  return incoming
        case "+=":
            if case .text(let text) = current { return .text(text + incoming.stringValue) }
            return .number(current.doubleValue + incoming.doubleValue)
        case "-=": return .number(current.doubleValue - incoming.doubleValue)
        case "*=": return .number(current.doubleValue * incoming.doubleValue)
        case "/=":
            let divisor = incoming.doubleValue
            return .number(divisor == 0 ? 0 : current.doubleValue / divisor)
        case "%=":
            let divisor = incoming.doubleValue
            return .number(divisor == 0 ? 0 : current.doubleValue
                            .truncatingRemainder(dividingBy: divisor))
        default:   return incoming
        }
    }

    static func binary(_ op: String, _ left: Value, _ right: Value) -> Value {
        // String comparison when either side is genuinely textual.
        if case .text(let leftText) = left, case .text(let rightText) = right {
            switch op {
            case "+":  return .text(leftText + rightText)
            case "==": return .number(leftText == rightText ? 1 : 0)
            case "!=": return .number(leftText != rightText ? 1 : 0)
            case "<":  return .number(leftText < rightText ? 1 : 0)
            case ">":  return .number(leftText > rightText ? 1 : 0)
            default: break
            }
        }
        let l = left.doubleValue, r = right.doubleValue
        switch op {
        case "+":  return .number(l + r)
        case "-":  return .number(l - r)
        case "*":  return .number(l * r)
        case "/":  return .number(r == 0 ? 0 : l / r)
        case "%":  return .number(r == 0 ? 0 : l.truncatingRemainder(dividingBy: r))
        case "==": return .number(l == r ? 1 : 0)
        case "!=": return .number(l != r ? 1 : 0)
        case "<":  return .number(l < r ? 1 : 0)
        case ">":  return .number(l > r ? 1 : 0)
        case "<=": return .number(l <= r ? 1 : 0)
        case ">=": return .number(l >= r ? 1 : 0)
        case "&":  return .number(Double(Int(l) & Int(r)))
        case "|":  return .number(Double(Int(l) | Int(r)))
        case "^":  return .number(Double(Int(l) ^ Int(r)))
        case "<<": return .number(Double(Int(l) << max(0, min(62, Int(r)))))
        case ">>": return .number(Double(Int(l) >> max(0, min(62, Int(r)))))
        default:   return .number(0)
        }
    }

    /// The handful of libc entry points the tutor programs use. Anything
    /// that would reach the host is absent by construction.
    func builtin(_ name: String, arguments: [Value],
                 scope: inout [String: Value]) throws -> Value? {
        func first() -> Double { arguments.first?.doubleValue ?? 0 }
        switch name {
        case "puts":
            emit(arguments.first?.stringValue ?? "")
            return .number(1)
        case "putchar":
            pending.append(Character(UnicodeScalar(UInt8(clamping: Int(first())))))
            if pending.hasSuffix("\n") { flush() }
            return .number(first())
        case "strlen":  return .number(Double((arguments.first?.stringValue ?? "").count))
        case "abs", "fabs": return .number(abs(first()))
        case "sqrt":    return .number(max(0, first()).squareRoot())
        case "pow":
            let exponent = arguments.count > 1 ? arguments[1].doubleValue : 0
            return .number(abs(exponent) < 100 ? pow(first(), exponent) : 0)
        case "sin":     return .number(sin(first()))
        case "cos":     return .number(cos(first()))
        case "tan":     return .number(tan(first()))
        case "exp":     return .number(exp(first()))
        case "log":     return .number(first() > 0 ? log(first()) : 0)
        case "floor":   return .number(first().rounded(.down))
        case "ceil":    return .number(first().rounded(.up))
        case "atoi", "atof": return .number(Double(arguments.first?.stringValue ?? "") ?? 0)
        case "scanf", "gets", "fgets":
            emit("%\(Self.languageName)-I-INPUT, standard input is not available in batch mode")
            return .number(0)
        case "exit":
            throw Flow.returnValue(.number(first()))
        case "malloc", "calloc", "free":
            return .number(0)
        case "__array":
            return .array(arguments)
        default:
            return nil
        }
    }

    // MARK: -- printf

    func printf(_ arguments: [Expression], scope: inout [String: Value]) throws {
        guard let formatExpression = arguments.first else { return }
        let format = try evaluate(formatExpression, scope: &scope).stringValue
        var values: [Value] = []
        for expression in arguments.dropFirst() {
            values.append(try evaluate(expression, scope: &scope))
        }
        pending += Self.render(format: format, values: values)
        while let newline = pending.firstIndex(of: "\n") {
            emit(String(pending[..<newline]))
            pending = String(pending[pending.index(after: newline)...])
        }
    }

    /// The `%d %i %u %f %e %g %s %c %x %o %%` conversions, with optional
    /// width, `-` (left justify), `0` fill and `.precision`.
    static func render(format: String, values: [Value]) -> String {
        var result = ""
        var argumentIndex = 0
        var characters = Array(format)
        var index = 0

        while index < characters.count {
            let character = characters[index]
            guard character == "%" else { result.append(character); index += 1; continue }
            index += 1
            guard index < characters.count else { break }
            if characters[index] == "%" { result.append("%"); index += 1; continue }

            var leftJustify = false
            var zeroFill = false
            var plusSign = false
            loop: while index < characters.count {
                switch characters[index] {
                case "-": leftJustify = true; index += 1
                case "0": zeroFill = true; index += 1
                case "+": plusSign = true; index += 1
                case " ": index += 1
                default: break loop
                }
            }
            var widthText = ""
            while index < characters.count, characters[index].isNumber {
                widthText.append(characters[index]); index += 1
            }
            var precisionText = ""
            if index < characters.count, characters[index] == "." {
                index += 1
                while index < characters.count, characters[index].isNumber {
                    precisionText.append(characters[index]); index += 1
                }
            }
            // Length modifiers are accepted and ignored.
            while index < characters.count, "hlLqjzt".contains(characters[index]) { index += 1 }
            guard index < characters.count else { break }

            let conversion = characters[index]
            index += 1
            let value = argumentIndex < values.count ? values[argumentIndex] : Value.number(0)
            argumentIndex += 1

            var piece: String
            switch conversion {
            case "d", "i":
                piece = String(value.intValue)
                if plusSign && value.intValue >= 0 { piece = "+" + piece }
            case "u":
                piece = String(max(0, value.intValue))
            case "f", "F":
                let precision = Int(precisionText) ?? 6
                piece = String(format: "%.\(precision)f", value.doubleValue)
                if plusSign && value.doubleValue >= 0 { piece = "+" + piece }
            case "e", "E":
                let precision = Int(precisionText) ?? 6
                piece = String(format: "%.\(precision)\(conversion == "e" ? "e" : "E")",
                               value.doubleValue)
            case "g", "G":
                piece = SafeExpressionParser.format(value.doubleValue)
            case "s":
                piece = value.stringValue
                if let precision = Int(precisionText) { piece = String(piece.prefix(precision)) }
            case "c":
                if case .text(let text) = value { piece = String(text.prefix(1)) }
                else { piece = String(Character(UnicodeScalar(UInt8(clamping: value.intValue)))) }
            case "x": piece = String(value.intValue, radix: 16)
            case "X": piece = String(value.intValue, radix: 16).uppercased()
            case "o": piece = String(value.intValue, radix: 8)
            case "p": piece = "0x" + String(value.intValue, radix: 16)
            default:
                piece = String(conversion)
                argumentIndex -= 1
            }

            if let width = Int(widthText), piece.count < width {
                let padding = String(repeating: zeroFill && !leftJustify ? "0" : " ",
                                     count: width - piece.count)
                piece = leftJustify ? piece + padding : padding + piece
            }
            result += piece
        }
        _ = characters
        return result
    }

    // MARK: -- output

    func emit(_ line: String) {
        guard output.count < context.maximumOutputLines else { return }
        output.append(line)
    }

    func flush() {
        if !pending.isEmpty { emit(pending); pending = "" }
    }
}

/// VAX C++ -- translated from `languages/cpp_interpreter.py`.
///
/// The same core as C, plus what the tutor subset adds: `//` comments
/// (already handled), `bool` / `true` / `false`, `using namespace std;`,
/// and `cout << ... << endl` / `cerr <<` stream output. Classes and
/// templates are outside the subset, as in the original.
public final class CPlusPlusInterpreter: CInterpreter {

    public override class var languageName: String { "CXX" }
    public override class var defaultFileType: String { "CXX" }
    public override class var summary: String {
        DCLixStrings.t("lang.sum.cxx", "VAX C++ tutor interpreter", "Interpréteur pédagogique VAX C++")
    }

    /// Rewrite `cout << a << " " << b << endl;` into `printf`-shaped
    /// calls the shared parser already understands. Doing it textually
    /// keeps one parser for both languages, which is how the Python
    /// arranges it too.
    override func preprocess(_ source: String) throws -> String {
        let stripped = try super.preprocess(source)
        var lines: [String] = []
        for rawLine in stripped.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("cout") || trimmed.hasPrefix("std::cout")
                    || trimmed.hasPrefix("cerr") || trimmed.hasPrefix("std::cerr") else {
                lines.append(line)
                continue
            }
            lines.append(Self.rewriteStream(trimmed))
        }
        return lines.joined(separator: "\n")
    }

    private static func rewriteStream(_ statement: String) -> String {
        var body = statement
        while body.hasSuffix(";") { body.removeLast() }
        for prefix in ["std::cout", "cout", "std::cerr", "cerr"] where body.hasPrefix(prefix) {
            body = String(body.dropFirst(prefix.count))
            break
        }

        // Split on `<<` outside strings.
        var pieces: [String] = []
        var current = ""
        var index = body.startIndex
        var inString = false
        while index < body.endIndex {
            let character = body[index]
            if character == "\"" { inString.toggle(); current.append(character) }
            else if !inString, body[index...].hasPrefix("<<") {
                pieces.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                index = body.index(index, offsetBy: 2)
                continue
            } else {
                current.append(character)
            }
            index = body.index(after: index)
        }
        pieces.append(current.trimmingCharacters(in: .whitespaces))

        var format = ""
        var arguments: [String] = []
        for piece in pieces where !piece.isEmpty {
            if piece == "endl" || piece == "std::endl" { format += "\\n"; continue }
            if piece.hasPrefix("\"") && piece.hasSuffix("\"") {
                format += String(piece.dropFirst().dropLast())
                continue
            }
            // A bare expression: print it with %s if it looks textual,
            // otherwise with %g so integers and reals both read naturally.
            let looksTextual = piece.contains("\"")
            format += looksTextual ? "%s" : "%g"
            arguments.append(piece)
        }
        let argumentList = arguments.isEmpty ? "" : ", " + arguments.joined(separator: ", ")
        return "printf(\"\(format)\"\(argumentList));"
    }
}
