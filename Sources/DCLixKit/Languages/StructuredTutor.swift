import Foundation

/// The shared engine behind the Algol-family tutor interpreters.
///
/// `languages/ada_interpreter.py`, `pl1_interpreter.py`,
/// `coral66_interpreter.py` and `bliss_interpreter.py` are near-copies of
/// one another: the same declaration / assignment / IF / loop / output
/// machinery, with each language's keywords substituted in. Rather than
/// carry four copies of the same 800 lines, the Swift translation keeps
/// one engine and gives each language a `StructuredDialect` describing
/// its spelling. Every statement the Python versions accept is accepted
/// here, and each language's own quirks (Ada's `Put_Line`, PL/I's
/// `PUT SKIP LIST`, CORAL's `[lo:hi]` arrays, BLISS's `.` value-of
/// operator) live in its dialect.
public struct StructuredDialect {

    public let name: String            // "ADA"
    public let fileType: String        // "ADA"
    public let summary: String

    /// Everything after one of these on a line is a comment.
    public var lineComments: [String] = ["--"]
    /// Paired block-comment delimiters, if the language has them.
    public var blockComment: (open: String, close: String)?
    /// `:=` for Ada / CORAL / BLISS, `=` for PL/I.
    public var assignment: String = ":="
    /// Statement separator.
    public var terminator: Character = ";"

    /// Verbs that print with a trailing newline, and without.
    public var writeLineKeywords: [String] = ["PUT_LINE"]
    public var writeKeywords: [String] = ["PUT"]
    /// Verbs that read (always a batch-mode notice).
    public var readKeywords: [String] = ["GET_LINE", "GET"]

    /// `IF cond THEN`
    public var ifKeyword = "IF"
    public var thenKeyword = "THEN"
    public var elseKeyword = "ELSE"
    public var elseIfKeywords = ["ELSIF", "ELSE IF"]
    /// Words that close a block: `END IF`, `END`, `FI`, `ELUDOM`, ...
    public var endKeywords = ["END IF", "ENDIF", "END"]

    public var whileKeyword = "WHILE"
    /// The word that introduces a loop body: `LOOP` for Ada, `DO` for the
    /// rest.
    public var loopKeyword = "LOOP"
    public var endLoopKeywords = ["END LOOP", "ENDLOOP", "END"]

    public var forKeyword = "FOR"
    /// Ada: `FOR i IN 1..10 LOOP`. CORAL: `FOR i := 1 STEP 1 UNTIL 10 DO`.
    public var forStyle: ForStyle = .adaRange

    public var caseKeyword = "CASE"
    public var caseOfKeyword = "IS"
    public var whenKeyword = "WHEN"
    public var othersKeyword = "OTHERS"

    public var declarationKeywords: [String] = ["INTEGER", "FLOAT", "BOOLEAN", "STRING", "CHARACTER"]
    /// A prefix that introduces a declaration line, e.g. PL/I's `DCL`.
    public var declarationPrefixes: [String] = []
    /// Words that start a routine, and the words that end one.
    public var routineKeywords: [String] = ["PROCEDURE", "FUNCTION"]
    public var routineBodyKeywords: [String] = ["IS", "BEGIN"]

    public var returnKeyword = "RETURN"
    public var stopKeywords = ["STOP", "EXIT", "ABORT"]
    public var callKeyword = "CALL"
    public var gotoKeywords = ["GOTO", "GO TO"]

    /// Words the parser should simply drop (module wrappers, `BEGIN`
    /// markers that add no nesting, ...).
    public var ignoredKeywords: [String] = []

    /// Applied to every source line before parsing -- where a dialect's
    /// oddities get normalised (BLISS's `.X` dereference, PL/I's
    /// `PUT SKIP LIST(...)`).
    public var normalize: (String) -> String = { $0 }

    public enum ForStyle {
        /// `FOR i IN 1..10 LOOP` / `FOR i IN REVERSE 1..10 LOOP`
        case adaRange
        /// `FOR i := 1 STEP 1 UNTIL 10 DO`
        case algolStep
        /// `DO i = 1 TO 10 BY 2;`
        case pliDo
    }

    public init(name: String, fileType: String, summary: String) {
        self.name = name
        self.fileType = fileType
        self.summary = summary
    }
}

/// The canonical statement tree every structured tutor compiles to.
indirect enum TutorStatement {
    case block([TutorStatement])
    case assign(target: String, index: String?, expression: String)
    case output(items: [String], newline: Bool)
    case input(names: [String])
    case ifThen(condition: String, then: TutorStatement, otherwise: TutorStatement?)
    case whileDo(condition: String, body: TutorStatement)
    case forLoop(variable: String, from: String, to: String, step: String,
                 reverse: Bool, body: TutorStatement)
    case caseOf(selector: String, arms: [(labels: [String], body: TutorStatement)],
                otherwise: TutorStatement?)
    case call(name: String)
    case label(String)
    case jump(String)
    case returnFromRoutine
    case stop
    case noop
}

/// Runs a `TutorStatement` tree. Shared by every structured tutor and by
/// the DIBOL interpreter's procedure division.
final class TutorRuntime {

    enum Signal: Error {
        case stop
        case returnFromRoutine
        case jump(String)
    }

    let context: LanguageContext
    let dialectName: String
    var variables: [String: SafeExpressionParser.Value] = [:]
    var arrays: [String: [SafeExpressionParser.Value]] = [:]
    /// Lower bound per array, so CORAL's `ARRAY[5:10]` indexes correctly.
    var arrayLowerBounds: [String: Int] = [:]
    var integerNames: Set<String> = []
    var stringNames: Set<String> = []
    var routines: [String: TutorStatement] = [:]
    var output: [String] = []
    private var pending = ""
    private var budget: Int
    private let parser = SafeExpressionParser()

    init(context: LanguageContext, dialectName: String) {
        self.context = context
        self.dialectName = dialectName
        self.budget = context.statementBudget
    }

    func spend() throws {
        budget -= 1
        if budget <= 0 {
            throw LanguageError.budgetExhausted()
        }
    }

    // MARK: -- execution

    func run(_ statement: TutorStatement) throws -> [String] {
        do {
            try execute(resolveEntryPoint(statement))
        } catch Signal.stop {
            // A normal STOP / EXIT.
        } catch Signal.returnFromRoutine {
            // RETURN at the outermost level ends the program.
        } catch let Signal.jump(label) {
            throw LanguageError.runtime("undefined label \(label)",
                                        fr: "étiquette indéfinie \(label)")
        }
        flushTrailing()
        return output
    }

    /// In Ada, CORAL and BLISS the whole program lives inside a named
    /// procedure / routine, so a compiled unit whose top level is empty
    /// but which declared exactly one routine means "run that routine" --
    /// the language's main-program rule.
    private func resolveEntryPoint(_ statement: TutorStatement) -> TutorStatement {
        guard case .block(let statements) = statement else { return statement }
        let executable = statements.filter {
            if case .noop = $0 { return false }
            if case .label = $0 { return false }
            return true
        }
        guard executable.isEmpty, !routines.isEmpty else { return statement }
        if let main = routines["MAIN"] { return main }
        if routines.count == 1, let only = routines.values.first { return only }
        return statement
    }

    func execute(_ statement: TutorStatement) throws {
        try spend()
        switch statement {
        case .noop, .label:
            return

        case .block(let statements):
            try runBlock(statements)

        case .assign(let target, let indexExpression, let expression):
            let value = evaluate(expression)
            store(value, in: target, index: indexExpression)

        case .output(let items, let newline):
            for item in items { pending += render(item) }
            if newline { flush() }

        case .input(let names):
            let list = names.isEmpty ? "" : " " + names.joined(separator: ", ")
            emit(DCLixStatus.info(dialectName, "INPUT",
                                  "input\(list) is not available in batch mode",
                                  fr: "la saisie\(list) est indisponible en mode différé").line)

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

        case .forLoop(let name, let fromExpression, let toExpression,
                      let stepExpression, let reverse, let body):
            let from = evaluate(fromExpression).doubleValue
            let to = evaluate(toExpression).doubleValue
            var step = evaluate(stepExpression).doubleValue
            if step == 0 { step = 1 }
            if reverse { step = -abs(step) }
            var counter = reverse ? max(from, to) : from
            let limit = reverse ? min(from, to) : to
            while step > 0 ? counter <= limit : counter >= limit {
                try spend()
                variables[name.uppercased()] = .number(counter)
                try execute(body)
                counter += step
            }

        case .caseOf(let selector, let arms, let otherwise):
            let value = evaluate(selector)
            for arm in arms {
                let matched = arm.labels.contains { label in
                    // `1 .. 5` range labels, as Ada allows.
                    if let range = label.range(of: "..") {
                        let low = evaluate(String(label[..<range.lowerBound])).doubleValue
                        let high = evaluate(String(label[range.upperBound...])).doubleValue
                        return value.doubleValue >= low && value.doubleValue <= high
                    }
                    let labelValue = evaluate(label)
                    if labelValue.isText || value.isText {
                        return labelValue.stringValue == value.stringValue
                    }
                    return labelValue.doubleValue == value.doubleValue
                }
                if matched { try execute(arm.body); return }
            }
            if let otherwise { try execute(otherwise) }

        case .call(let name):
            guard let routine = routines[name.uppercased()] else {
                emit(DCLixStatus.warning(dialectName, "NOROUTINE",
                                         "routine \(name.uppercased()) not found",
                                         fr: "routine \(name.uppercased()) introuvable").line)
                return
            }
            do {
                try execute(routine)
            } catch Signal.returnFromRoutine {
                return
            }

        case .jump(let label):
            throw Signal.jump(label.uppercased())

        case .returnFromRoutine:
            throw Signal.returnFromRoutine

        case .stop:
            throw Signal.stop
        }
    }

    /// Run a statement list, honouring GOTO to a label *within* the list.
    private func runBlock(_ statements: [TutorStatement]) throws {
        var index = 0
        while index < statements.count {
            do {
                try execute(statements[index])
                index += 1
            } catch let Signal.jump(label) {
                guard let target = statements.firstIndex(where: {
                    if case .label(let name) = $0 { return name.uppercased() == label }
                    return false
                }) else {
                    throw Signal.jump(label)     // let an outer block catch it
                }
                index = target + 1
            }
        }
    }

    // MARK: -- values

    func store(_ value: SafeExpressionParser.Value, in target: String, index indexExpression: String?) {
        let name = target.uppercased()
        if let indexExpression, var array = arrays[name] {
            let lower = arrayLowerBounds[name] ?? 1
            let index = Int(evaluate(indexExpression).doubleValue) - lower
            if array.indices.contains(index) {
                array[index] = coerce(value, for: name)
                arrays[name] = array
            }
            return
        }
        variables[name] = coerce(value, for: name)
    }

    private func coerce(_ value: SafeExpressionParser.Value,
                        for name: String) -> SafeExpressionParser.Value {
        if integerNames.contains(name) { return .number(value.doubleValue.rounded(.towardZero)) }
        if stringNames.contains(name) { return .text(value.stringValue) }
        return value
    }

    func evaluate(_ expression: String) -> SafeExpressionParser.Value {
        let text = expression.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return .number(0) }
        // Single-quoted strings are literals in every dialect here.
        if text.count >= 2, text.hasPrefix("'"), text.hasSuffix("'") {
            return .text(String(text.dropFirst().dropLast()))
        }
        return parser.evaluate(text, variables: environment())
    }

    func environment() -> SafeExpressionParser.Environment {
        var table = variables
        for (name, elements) in arrays {
            let lower = arrayLowerBounds[name] ?? 1
            for (offset, value) in elements.enumerated() {
                table[SafeExpressionParser.arrayKey(name, [offset + lower])] = value
            }
        }
        table["TRUE"] = .number(1)
        table["FALSE"] = .number(0)
        return table
    }

    private func render(_ item: String) -> String {
        let text = item.trimmingCharacters(in: .whitespaces)
        if text.count >= 2,
           (text.hasPrefix("'") && text.hasSuffix("'"))
            || (text.hasPrefix("\"") && text.hasSuffix("\"")) {
            return String(text.dropFirst().dropLast())
        }
        let value = evaluate(text)
        switch value {
        case .text(let string): return string
        case .number(let number):
            return number == number.rounded()
                ? String(Int(number))
                : SafeExpressionParser.format(number)
        }
    }

    /// Emit the accumulated `Put` / `WRITE` text as one line.
    func flush() {
        emit(pending)
        pending = ""
    }

    /// Flush at the end of the program: an already-emptied buffer must not
    /// add a spurious blank line.
    func flushTrailing() {
        guard !pending.isEmpty else { return }
        flush()
    }

    func emit(_ line: String) {
        guard output.count < context.maximumOutputLines else { return }
        output.append(line)
    }
}
