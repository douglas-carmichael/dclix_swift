import Foundation

/// The shared core behind the two MACRO tutors -- translated from
/// `languages/macro_asm_common.py`.
///
/// Comment stripping (respecting `"` `'` and `/.../` string forms), label
/// splitting, `.ASCII` / `.ASCIC` payload extraction, and the instruction
/// stream both assemblers walk.
enum MacroAssemblerCommon {

    /// Remove an assembly comment, honouring quoted strings.
    static func stripComment(_ line: String, characters: String = ";!") -> String {
        var quote: Character?
        var inSlashString = false
        for (offset, character) in line.enumerated() {
            if let active = quote {
                if character == active { quote = nil }
                continue
            }
            if character == "\"" || character == "'" { quote = character; continue }
            if character == "/" && !inSlashString { inSlashString = true; continue }
            if inSlashString {
                if character == "/" { inSlashString = false }
                continue
            }
            if characters.contains(character) {
                return String(line.prefix(offset))
            }
        }
        return line
    }

    /// `LOOP:  MOVL ...` -> ("LOOP", "MOVL ...").
    static func splitLabel(_ line: String) -> (label: String?, rest: String) {
        guard let colon = line.firstIndex(of: ":") else {
            return (nil, line.trimmingCharacters(in: .whitespaces))
        }
        let label = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
        let rest = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty, !label.contains(" ") else {
            return (nil, line.trimmingCharacters(in: .whitespaces))
        }
        return (label.uppercased(), rest)
    }

    /// The string payload of `.ASCII /text/` or `.ASCII "text"`.
    static func asciiPayload(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let upper = trimmed.uppercased()
        var payload = trimmed
        var matched = false
        for prefix in [".ASCIZ", ".ASCIC", ".ASCII"] where upper.hasPrefix(prefix) {
            payload = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            matched = true
            break
        }
        guard matched, let delimiter = payload.first else { return nil }
        guard delimiter == "/" || delimiter == "\"" || delimiter == "'" else { return nil }
        let body = payload.dropFirst()
        guard let end = body.firstIndex(of: delimiter) else { return nil }
        return String(body[..<end])
    }

    struct Instruction {
        let lineNumber: Int
        let text: String
    }

    /// Build the executable instruction stream and the label table.
    static func buildStream(_ source: String,
                            commentCharacters: String = ";!")
    -> (instructions: [Instruction], labels: [String: Int], directives: [(Int, String)]) {
        var instructions: [Instruction] = []
        var labels: [String: Int] = [:]
        var directives: [(Int, String)] = []

        for (offset, rawLine) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = stripComment(String(rawLine), characters: commentCharacters)
                .trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            let (label, rest) = splitLabel(line)
            if let label { labels[label] = instructions.count }
            guard !rest.isEmpty else { continue }

            if rest.hasPrefix(".") {
                directives.append((offset + 1, rest))
                // Storage directives still occupy a slot so a label that
                // points at one resolves to something executable.
                if rest.uppercased().hasPrefix(".ASCI")
                    || rest.uppercased().hasPrefix(".LONG")
                    || rest.uppercased().hasPrefix(".WORD")
                    || rest.uppercased().hasPrefix(".BYTE")
                    || rest.uppercased().hasPrefix(".BLKB")
                    || rest.uppercased().hasPrefix(".BLKL") {
                    instructions.append(Instruction(lineNumber: offset + 1, text: rest))
                }
                continue
            }
            instructions.append(Instruction(lineNumber: offset + 1, text: rest))
        }
        return (instructions, labels, directives)
    }

    /// Split an operand list on commas outside parentheses and strings.
    static func operands(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        for character in text {
            if let active = quote {
                current.append(character)
                if character == active { quote = nil }
                continue
            }
            switch character {
            case "\"", "'": quote = character; current.append(character)
            case "(", "[": depth += 1; current.append(character)
            case ")", "]": depth -= 1; current.append(character)
            case "," where depth == 0:
                result.append(current.trimmingCharacters(in: .whitespaces)); current = ""
            default: current.append(character)
            }
        }
        let last = current.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty { result.append(last) }
        return result
    }
}

/// The register / memory machine both MACRO tutors execute on.
class MacroMachine {

    /// R0-R11, AP, FP, SP, PC.
    var registers: [String: Int] = [:]
    /// Named storage created by `.LONG`, `.WORD`, `.BYTE`, `.ASCII` and
    /// friends, keyed by the label that precedes them.
    var memory: [String: Int] = [:]
    var strings: [String: String] = [:]
    var stack: [Int] = []
    /// The VAX condition codes the branch instructions test.
    var zero = false
    var negative = false
    var carry = false
    var overflow = false

    var output: [String] = []
    let context: LanguageContext
    private var budget: Int

    init(context: LanguageContext, registerCount: Int, registerPrefix: String) {
        self.context = context
        self.budget = context.statementBudget
        for index in 0..<registerCount {
            registers["\(registerPrefix)\(index)"] = 0
        }
        for name in ["AP", "FP", "SP", "PC"] { registers[name] = 0 }
    }

    func spend() throws {
        budget -= 1
        if budget <= 0 {
            throw LanguageError.budgetExhausted("instruction")
        }
    }

    /// Resolve an operand: `#42` immediate, `R3` register, `LABEL`
    /// memory, `(R3)` indirect, `@LABEL` deferred.
    func value(of operand: String) -> Int {
        var text = operand.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") {
            let literal = String(text.dropFirst())
            if literal.hasPrefix("^X") { return Int(literal.dropFirst(2), radix: 16) ?? 0 }
            if literal.hasPrefix("^O") { return Int(literal.dropFirst(2), radix: 8) ?? 0 }
            if literal.hasPrefix("^B") { return Int(literal.dropFirst(2), radix: 2) ?? 0 }
            return Int(literal) ?? memory[literal.uppercased()] ?? 0
        }
        if text.hasPrefix("@") { text = String(text.dropFirst()) }
        if text.hasPrefix("("), text.hasSuffix(")") {
            let inner = String(text.dropFirst().dropLast()).uppercased()
            let pointer = registers[inner] ?? 0
            return pointer
        }
        let name = text.uppercased()
        if let register = registers[name] { return register }
        if let cell = memory[name] { return cell }
        if let literal = Int(text) { return literal }
        return 0
    }

    func store(_ value: Int, into operand: String) {
        var text = operand.trimmingCharacters(in: .whitespaces).uppercased()
        if text.hasPrefix("@") { text = String(text.dropFirst()) }
        if text.hasPrefix("("), text.hasSuffix(")") {
            text = String(text.dropFirst().dropLast())
        }
        if registers[text] != nil { registers[text] = value; return }
        memory[text] = value
    }

    func setConditionCodes(_ result: Int) {
        zero = result == 0
        negative = result < 0
    }

    func compare(_ left: Int, _ right: Int) {
        zero = left == right
        negative = left < right
        carry = left < right
    }

    func emit(_ line: String) {
        guard output.count < context.maximumOutputLines else { return }
        output.append(line)
    }

    /// Render a `$FAO`-style control string: `!AS` (string), `!SL`
    /// (signed longword), `!UL`, `!XL` (hex), `!/` (newline).
    func formatFAO(_ control: String, arguments: [String]) -> String {
        var result = ""
        var argumentIndex = 0
        var index = control.startIndex
        while index < control.endIndex {
            let character = control[index]
            guard character == "!" else {
                result.append(character)
                index = control.index(after: index)
                continue
            }
            let next = control.index(after: index)
            guard next < control.endIndex else { break }
            if control[next] == "/" { result.append("\n"); index = control.index(after: next); continue }
            let directive = String(control[next...].prefix(2)).uppercased()
            let operand = argumentIndex < arguments.count ? arguments[argumentIndex] : ""
            argumentIndex += 1
            switch directive {
            case "AS": result += strings[operand.uppercased()] ?? operand
            case "SL", "UL": result += String(value(of: operand))
            case "XL": result += String(value(of: operand), radix: 16).uppercased()
            case "ZL": result += String(format: "%08d", value(of: operand))
            default:
                result += operand
            }
            index = control.index(next, offsetBy: min(2, control.distance(from: next, to: control.endIndex)))
        }
        return result
    }
}

/// VAX MACRO-32 -- translated from `languages/macro32_interpreter.py`.
///
/// `.TITLE` / `.PSECT` / `.ENTRY` framing, `.LONG` / `.WORD` / `.BYTE` /
/// `.ASCII` / `.ASCIZ` storage, the MOV/CLR/ADD/SUB/MUL/DIV/CMP/TST/INC/
/// DEC instruction set on longwords, the conditional branches, PUSHL /
/// POPL, CALLS / RET / JSB / RSB, and the `$PUTMSG` / `$FAOL` /
/// `$EXIT_S` system-service stubs that make a tutor program print.
public final class Macro32Interpreter: LanguageInterpreter {

    public static let languageName = "MACRO"
    public static let defaultFileType = "MAR"
    public static var summary: String {
        DCLixStrings.t("lang.sum.macro", "VAX MACRO-32 assembler tutor",
                       "Assembleur pédagogique VAX MACRO-32")
    }

    let context: LanguageContext

    public init(context: LanguageContext) {
        self.context = context
    }

    public func run(source: String) throws -> [String] {
        let machine = MacroMachine(context: context, registerCount: 12, registerPrefix: "R")
        let stream = MacroAssemblerCommon.buildStream(source)
        try Self.loadStorage(stream, into: machine)
        try Self.execute(stream, on: machine)
        if machine.output.isEmpty {
            machine.emit("%MACRO-I-NOOUTPUT, module assembled and executed with no output")
        }
        return machine.output
    }

    /// Walk the directives, giving each labelled `.LONG` / `.ASCII` its
    /// initial value.
    static func loadStorage(_ stream: (instructions: [MacroAssemblerCommon.Instruction],
                                       labels: [String: Int],
                                       directives: [(Int, String)]),
                            into machine: MacroMachine) throws {
        // The label that precedes an instruction slot names its storage.
        var labelForSlot: [Int: String] = [:]
        for (name, slot) in stream.labels { labelForSlot[slot] = name }

        for (slot, instruction) in stream.instructions.enumerated() {
            let text = instruction.text
            let upper = text.uppercased()
            guard upper.hasPrefix(".") else { continue }
            let name = labelForSlot[slot] ?? "..\(slot)"

            if let payload = MacroAssemblerCommon.asciiPayload(text) {
                machine.strings[name] = payload
                machine.memory[name] = payload.count
                continue
            }
            for directive in [".LONG", ".WORD", ".BYTE", ".QUAD"] where upper.hasPrefix(directive) {
                let operands = MacroAssemblerCommon.operands(String(text.dropFirst(directive.count)))
                machine.memory[name] = operands.first.map { machine.value(of: $0) } ?? 0
                break
            }
            for directive in [".BLKB", ".BLKL", ".BLKW"] where upper.hasPrefix(directive) {
                machine.memory[name] = 0
                break
            }
        }
    }

    static func execute(_ stream: (instructions: [MacroAssemblerCommon.Instruction],
                                   labels: [String: Int],
                                   directives: [(Int, String)]),
                        on machine: MacroMachine) throws {
        var programCounter = stream.labels["START"] ?? stream.labels["MAIN"] ?? 0
        var returnStack: [Int] = []

        while programCounter < stream.instructions.count {
            try machine.spend()
            let instruction = stream.instructions[programCounter]
            let text = instruction.text
            if text.hasPrefix(".") { programCounter += 1; continue }

            let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
            let opcode = parts[0].uppercased()
            let operands = parts.count > 1 ? MacroAssemblerCommon.operands(parts[1]) : []

            func operand(_ index: Int) -> String { index < operands.count ? operands[index] : "#0" }
            func source(_ index: Int) -> Int { machine.value(of: operand(index)) }

            /// Branch helper: resolve the target label.
            func branch(_ taken: Bool) -> Bool {
                guard taken, let target = stream.labels[operand(0).uppercased()] else { return false }
                programCounter = target
                return true
            }

            switch opcode {
            // -- data movement ------------------------------------------
            case "MOVL", "MOVW", "MOVB", "MOVQ", "MOVAL", "MOVAB":
                let value = source(0)
                machine.store(value, into: operand(1))
                machine.setConditionCodes(value)
            case "MOVZBL", "MOVZWL":
                machine.store(abs(source(0)), into: operand(1))
            case "CLRL", "CLRW", "CLRB", "CLRQ":
                machine.store(0, into: operand(0))
                machine.setConditionCodes(0)
            case "PUSHL", "PUSHAL", "PUSHAB":
                machine.stack.append(source(0))
            case "POPL", "POPR":
                machine.store(machine.stack.popLast() ?? 0, into: operand(0))

            // -- arithmetic ---------------------------------------------
            case "ADDL2", "ADDW2", "ADDB2":
                let result = machine.value(of: operand(1)) + source(0)
                machine.store(result, into: operand(1)); machine.setConditionCodes(result)
            case "ADDL3", "ADDW3":
                let result = source(0) + source(1)
                machine.store(result, into: operand(2)); machine.setConditionCodes(result)
            case "SUBL2", "SUBW2", "SUBB2":
                let result = machine.value(of: operand(1)) - source(0)
                machine.store(result, into: operand(1)); machine.setConditionCodes(result)
            case "SUBL3", "SUBW3":
                let result = source(1) - source(0)
                machine.store(result, into: operand(2)); machine.setConditionCodes(result)
            case "MULL2", "MULW2":
                let result = machine.value(of: operand(1)) * source(0)
                machine.store(result, into: operand(1)); machine.setConditionCodes(result)
            case "MULL3":
                let result = source(0) * source(1)
                machine.store(result, into: operand(2)); machine.setConditionCodes(result)
            case "DIVL2", "DIVW2":
                let divisor = source(0)
                let result = divisor == 0 ? 0 : machine.value(of: operand(1)) / divisor
                machine.store(result, into: operand(1)); machine.setConditionCodes(result)
            case "DIVL3":
                let divisor = source(0)
                let result = divisor == 0 ? 0 : source(1) / divisor
                machine.store(result, into: operand(2)); machine.setConditionCodes(result)
            case "INCL", "INCW", "INCB":
                let result = machine.value(of: operand(0)) + 1
                machine.store(result, into: operand(0)); machine.setConditionCodes(result)
            case "DECL", "DECW", "DECB":
                let result = machine.value(of: operand(0)) - 1
                machine.store(result, into: operand(0)); machine.setConditionCodes(result)
            case "MNEGL":
                let result = -source(0)
                machine.store(result, into: operand(1)); machine.setConditionCodes(result)
            case "BICL2", "BICL3":
                let result = machine.value(of: operand(1)) & ~source(0)
                machine.store(result, into: operand(operands.count > 2 ? 2 : 1))
                machine.setConditionCodes(result)
            case "BISL2", "BISL3":
                let result = machine.value(of: operand(1)) | source(0)
                machine.store(result, into: operand(operands.count > 2 ? 2 : 1))
                machine.setConditionCodes(result)
            case "XORL2", "XORL3":
                let result = machine.value(of: operand(1)) ^ source(0)
                machine.store(result, into: operand(operands.count > 2 ? 2 : 1))
                machine.setConditionCodes(result)
            case "ASHL":
                let count = source(0)
                let value = source(1)
                let result = count >= 0 ? value << min(62, count) : value >> min(62, -count)
                machine.store(result, into: operand(2)); machine.setConditionCodes(result)

            // -- comparison ---------------------------------------------
            case "CMPL", "CMPW", "CMPB":
                machine.compare(source(0), source(1))
            case "TSTL", "TSTW", "TSTB":
                machine.setConditionCodes(source(0))

            // -- branches -----------------------------------------------
            case "BEQL", "BEQLU":  if branch(machine.zero) { continue }
            case "BNEQ", "BNEQU":  if branch(!machine.zero) { continue }
            case "BLSS", "BLSSU":  if branch(machine.negative) { continue }
            case "BGTR", "BGTRU":  if branch(!machine.negative && !machine.zero) { continue }
            case "BLEQ", "BLEQU":  if branch(machine.negative || machine.zero) { continue }
            case "BGEQ", "BGEQU":  if branch(!machine.negative) { continue }
            case "BRB", "BRW", "JMP":
                if branch(true) { continue }
            case "BLBC":  if branch(source(0) & 1 == 0) { continue }
            case "BLBS":  if branch(source(0) & 1 == 1) { continue }
            case "SOBGTR":
                let result = machine.value(of: operand(0)) - 1
                machine.store(result, into: operand(0))
                if result > 0, let target = stream.labels[operand(1).uppercased()] {
                    programCounter = target
                    continue
                }
            case "AOBLSS":
                let result = machine.value(of: operand(1)) + 1
                machine.store(result, into: operand(1))
                if result < source(0), let target = stream.labels[operand(2).uppercased()] {
                    programCounter = target
                    continue
                }

            // -- subroutines --------------------------------------------
            case "JSB", "BSBB", "BSBW", "CALLS", "CALLG":
                // CALLS takes an argument count first; the routine name is
                // the last operand either way.
                let targetName = operands.last?.uppercased() ?? ""
                if let target = stream.labels[targetName] {
                    returnStack.append(programCounter + 1)
                    programCounter = target
                    continue
                }
            case "RSB", "RET":
                if let target = returnStack.popLast() {
                    programCounter = target
                    continue
                }
                return

            // -- system services ----------------------------------------
            case "$EXIT_S", "$EXIT":
                return
            case "$PUTMSG", "$PUTMSG_S", "$PUT", "$PUT_S":
                let name = operand(0)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "#@"))
                    .uppercased()
                machine.emit(machine.strings[name] ?? name)
            case "$FAO", "$FAOL", "$FAO_S", "$FAOL_S":
                let controlName = operand(0)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "#@"))
                    .uppercased()
                let control = machine.strings[controlName] ?? controlName
                machine.emit(machine.formatFAO(control, arguments: Array(operands.dropFirst())))
            case "NOP", "HALT":
                if opcode == "HALT" { return }
            default:
                // Unknown opcodes are reported once and then skipped, the
                // way an assembler would flag them rather than abort.
                machine.emit("%MACRO-W-UNKOPC, unrecognized opcode \(opcode) at line \(instruction.lineNumber)")
            }
            programCounter += 1
        }
    }
}

/// Alpha MACRO (AMACRO) -- translated from
/// `languages/alpha_macro_interpreter.py`.
///
/// The Alpha assembler that OpenVMS shipped to recompile VAX MACRO
/// sources: 64-bit registers R0-R31, RISC three-operand instructions
/// (`ADDQ Ra,Rb,Rc`), `LDA`/`LDQ`/`STQ` memory access, `BEQ`/`BNE`/`BLT`
/// style register branches, and `BSR`/`RET`.
public final class AlphaMacroInterpreter: LanguageInterpreter {

    public static let languageName = "AMACRO"
    public static let defaultFileType = "MAR"
    public static var summary: String {
        DCLixStrings.t("lang.sum.amacro", "Alpha MACRO (AMACRO) assembler tutor",
                       "Assembleur pédagogique Alpha MACRO (AMACRO)")
    }

    let context: LanguageContext

    public init(context: LanguageContext) {
        self.context = context
    }

    public func run(source: String) throws -> [String] {
        let machine = MacroMachine(context: context, registerCount: 32, registerPrefix: "R")
        machine.registers["R31"] = 0                    // Alpha's hardwired zero
        let stream = MacroAssemblerCommon.buildStream(source)
        try Macro32Interpreter.loadStorage(stream, into: machine)

        var programCounter = stream.labels["START"] ?? stream.labels["MAIN"] ?? 0
        var returnStack: [Int] = []

        while programCounter < stream.instructions.count {
            try machine.spend()
            let instruction = stream.instructions[programCounter]
            if instruction.text.hasPrefix(".") { programCounter += 1; continue }

            let parts = instruction.text.split(separator: " ", maxSplits: 1).map(String.init)
            let opcode = parts[0].uppercased()
            let operands = parts.count > 1 ? MacroAssemblerCommon.operands(parts[1]) : []

            func operand(_ index: Int) -> String { index < operands.count ? operands[index] : "#0" }
            func source(_ index: Int) -> Int { machine.value(of: operand(index)) }
            func branch(_ taken: Bool, target: String) -> Bool {
                guard taken, let slot = stream.labels[target.uppercased()] else { return false }
                programCounter = slot
                return true
            }

            switch opcode {
            case "MOV", "BIS":
                // `BIS R31,Rb,Rc` is Alpha's canonical register move.
                let value = opcode == "MOV" ? source(0) : (source(0) | source(1))
                machine.store(value, into: operand(operands.count - 1))
                machine.setConditionCodes(value)
            case "CLR":
                machine.store(0, into: operand(0))
            case "LDA", "LDQ", "LDL", "LDAH":
                machine.store(source(1), into: operand(0))
            case "STQ", "STL":
                machine.store(source(0), into: operand(1))
            case "ADDQ", "ADDL":
                let result = source(0) + source(1)
                machine.store(result, into: operand(2)); machine.setConditionCodes(result)
            case "SUBQ", "SUBL":
                let result = source(0) - source(1)
                machine.store(result, into: operand(2)); machine.setConditionCodes(result)
            case "MULQ", "MULL":
                let result = source(0) * source(1)
                machine.store(result, into: operand(2)); machine.setConditionCodes(result)
            case "DIVQ", "DIVL":
                let divisor = source(1)
                let result = divisor == 0 ? 0 : source(0) / divisor
                machine.store(result, into: operand(2)); machine.setConditionCodes(result)
            case "CMPEQ":
                machine.store(source(0) == source(1) ? 1 : 0, into: operand(2))
            case "CMPLT":
                machine.store(source(0) < source(1) ? 1 : 0, into: operand(2))
            case "CMPLE":
                machine.store(source(0) <= source(1) ? 1 : 0, into: operand(2))
            case "AND":
                machine.store(source(0) & source(1), into: operand(2))
            case "XOR":
                machine.store(source(0) ^ source(1), into: operand(2))
            case "SLL":
                machine.store(source(0) << max(0, min(62, source(1))), into: operand(2))
            case "SRL":
                machine.store(source(0) >> max(0, min(62, source(1))), into: operand(2))
            case "BEQ":  if branch(source(0) == 0, target: operand(1)) { continue }
            case "BNE":  if branch(source(0) != 0, target: operand(1)) { continue }
            case "BLT":  if branch(source(0) < 0, target: operand(1)) { continue }
            case "BLE":  if branch(source(0) <= 0, target: operand(1)) { continue }
            case "BGT":  if branch(source(0) > 0, target: operand(1)) { continue }
            case "BGE":  if branch(source(0) >= 0, target: operand(1)) { continue }
            case "BR", "JMP":
                if branch(true, target: operands.last ?? "") { continue }
            case "BSR", "JSR":
                if let slot = stream.labels[(operands.last ?? "").uppercased()] {
                    returnStack.append(programCounter + 1)
                    programCounter = slot
                    continue
                }
            case "RET":
                if let target = returnStack.popLast() { programCounter = target; continue }
                return machine.output.isEmpty
                    ? ["%AMACRO-I-NOOUTPUT, module assembled and executed with no output"]
                    : machine.output
            case "$EXIT_S", "$EXIT", "HALT":
                return machine.output.isEmpty
                    ? ["%AMACRO-I-NOOUTPUT, module assembled and executed with no output"]
                    : machine.output
            case "$PUTMSG", "$PUT", "$PUTMSG_S":
                let name = operand(0)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "#@"))
                    .uppercased()
                machine.emit(machine.strings[name] ?? name)
            case "$FAO", "$FAOL":
                let controlName = operand(0)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "#@"))
                    .uppercased()
                let control = machine.strings[controlName] ?? controlName
                machine.emit(machine.formatFAO(control, arguments: Array(operands.dropFirst())))
            case "NOP", "TRAPB", "MB":
                break
            default:
                machine.emit("%AMACRO-W-UNKOPC, unrecognized opcode \(opcode) "
                             + "at line \(instruction.lineNumber)")
            }
            programCounter += 1
        }
        if machine.output.isEmpty {
            machine.emit("%AMACRO-I-NOOUTPUT, module assembled and executed with no output")
        }
        return machine.output
    }
}
