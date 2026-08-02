import Foundation

/// What every interpreter needs from the outside world: the file store
/// its `INCLUDE` / `COPY` statements read, and the execution limits that
/// keep a runaway program from freezing the DCL terminal.
public final class LanguageContext {

    public let fileSystem: DCLixFileSystem
    public unowned let host: DCLixHost

    /// Statement budget. The Python interpreters rely on the operator
    /// hitting Ctrl-C; inside a GUI app that isn't available, so every
    /// loop here decrements a counter and aborts with a runtime error.
    public var statementBudget: Int = 2_000_000
    /// Cap on a single array declaration, so `DIMENSION A(1000000000)`
    /// can't exhaust memory (the C interpreter has the same check).
    public var maximumArrayElements: Int = 1_000_000
    /// Cap on collected output lines.
    public var maximumOutputLines: Int = 10_000

    public init(fileSystem: DCLixFileSystem, host: DCLixHost) {
        self.fileSystem = fileSystem
        self.host = host
    }
}

/// Raised by an interpreter when it must stop: a security violation, a
/// budget overrun, or a genuine program error.
public struct LanguageError: Error {
    public enum Kind {
        case syntax
        case runtime
        case security
        case budget
    }
    public let kind: Kind
    public let message: String
    public let line: Int?

    public init(_ kind: Kind, _ message: String, line: Int? = nil) {
        self.kind = kind
        self.message = message
        self.line = line
    }

    public static func syntax(_ message: String, line: Int? = nil) -> LanguageError {
        LanguageError(.syntax, message, line: line)
    }
    public static func runtime(_ message: String, line: Int? = nil) -> LanguageError {
        LanguageError(.runtime, message, line: line)
    }
    public static func security(_ message: String) -> LanguageError {
        LanguageError(.security, message)
    }
    public static func budget(_ message: String) -> LanguageError {
        LanguageError(.budget, message)
    }

    // Localized shorthands for the conditions every interpreter raises.

    public static func syntax(_ en: String, fr: String, line: Int? = nil) -> LanguageError {
        LanguageError(.syntax, DCLixStrings.t("lang.err." + en, en, fr), line: line)
    }

    public static func runtime(_ en: String, fr: String, line: Int? = nil) -> LanguageError {
        LanguageError(.runtime, DCLixStrings.t("lang.err." + en, en, fr), line: line)
    }

    /// The statement / instruction budget, raised identically everywhere.
    public static func budgetExhausted(_ noun: String = "statement") -> LanguageError {
        LanguageError(.budget,
                      DCLixStrings.t("lang.err.budget",
                                     "\(noun) budget exhausted -- program stopped",
                                     "budget de \(noun == "statement" ? "instructions" : noun) épuisé "
                                     + "-- programme arrêté"))
    }
}

/// The interface the `FORTRAN`, `COBOL`, ... DCL verbs drive.
public protocol LanguageInterpreter: AnyObject {

    /// `FORTRAN`, `COBOL`, ... -- the DCL verb and the message facility.
    static var languageName: String { get }
    /// Default file type when the command line gives none: `FOR`, `COB`, ...
    static var defaultFileType: String { get }
    /// Human description, for `HELP LANGUAGES`.
    static var summary: String { get }

    init(context: LanguageContext)

    /// Run source text. Output lines only -- the `%LANG-S-COMPILING`
    /// wrapper is added by `LanguageRunner`.
    func run(source: String) throws -> [String]
}

/// Shared helpers every interpreter uses. Kept as an extension so each
/// translation stays close in shape to its Python original.
public extension LanguageInterpreter {

    static var facility: String { languageName }

    /// The security screen every Python interpreter performs before
    /// running a program: no shell-outs, no process creation, no reaching
    /// outside the simulated file store.
    static func securityCheck(_ source: String) throws {
        let upper = source.uppercased()
        // Word-ish matching so a variable called `SYSTEMSTATE` is fine
        // but a `SYSTEM(` call is not.
        let banned: [(pattern: String, reason: String)] = [
            ("SYSTEM(",     "system()"),
            ("POPEN(",      "popen()"),
            ("EXECVE",      "the exec family"),
            ("EXECLP",      "the exec family"),
            ("FORK(",       "fork()"),
            ("CALL SYSTEM", "CALL SYSTEM"),
            ("SPAWN(",      "SPAWN"),
            ("$ ZSYSTEM",   "ZSYSTEM"),
            ("LIB$SPAWN",   "LIB$SPAWN"),
            ("SYS$CREPRC",  "SYS$CREPRC"),
        ]
        for entry in banned where upper.contains(entry.pattern) {
            throw LanguageError.security(
                DCLixStrings.t("lang.security",
                               "\(entry.reason) is not available in the restricted environment",
                               "\(entry.reason) n'est pas disponible dans l'environnement restreint"))
        }
    }
}

/// Wraps an interpreter in the `%LANG-S-COMPILING / EXECUTING /
/// COMPLETED` frame the Python `execute_program` prints, resolves the
/// source file through the VMS file system, and turns a thrown
/// `LanguageError` into the right `%LANG-x-...` line.
public struct LanguageRunner {

    private let context: LanguageContext

    public init(context: LanguageContext) {
        self.context = context
    }

    /// Run `filespec` with the interpreter for `Interpreter`.
    public func run<Interpreter: LanguageInterpreter>(_ type: Interpreter.Type,
                                                      filespec: String) -> String {
        let name = Interpreter.languageName
        guard !filespec.isEmpty else {
            return DCLixStatus.error(name, "MISSINGPARAM",
                                     "missing \(name) program specification",
                                     fr: "spécification de programme \(name) absente").message
        }
        guard let source = context.fileSystem.read(filespec,
                                                   defaultType: Interpreter.defaultFileType) else {
            return DCLixStatus.error(name, "FILENOTFOUND",
                                     VMSFileSpec.canonicalName(filespec,
                                                               defaultType: Interpreter.defaultFileType)).message
        }
        return runSource(type, source: source,
                         displayName: VMSFileSpec.canonicalName(filespec,
                                                                defaultType: Interpreter.defaultFileType))
    }

    /// Run source text directly -- what RATFOR does after translating to
    /// FORTRAN, and what the test suite uses.
    public func runSource<Interpreter: LanguageInterpreter>(_ type: Interpreter.Type,
                                                            source: String,
                                                            displayName: String) -> String {
        let name = Interpreter.languageName
        var report = ReportBuilder()
        report.add(DCLixStatus.success(name, "COMPILING",
                                       "compiling \(displayName)",
                                       fr: "compilation de \(displayName)").line)

        do {
            try Interpreter.securityCheck(source)
            let interpreter = Interpreter(context: context)
            report.add(DCLixStatus.success(name, "EXECUTING",
                                           "executing \(displayName)",
                                           fr: "exécution de \(displayName)").line)
            report.add()
            let output = try interpreter.run(source: source)
            report.add(contentsOf: Array(output.prefix(context.maximumOutputLines)))
            if output.count > context.maximumOutputLines {
                report.add(DCLixStatus.warning(name, "TRUNCATED",
                                               "output truncated at \(context.maximumOutputLines) lines",
                                               fr: "sortie tronquée à \(context.maximumOutputLines) lignes").line)
            }
            report.add()
            report.add(DCLixStatus.success(name, "COMPLETED",
                                           "program completed",
                                           fr: "programme terminé").line)
        } catch let error as LanguageError {
            report.add(Self.message(for: error, facility: name))
        } catch {
            report.add("%\(name)-F-ERROR, \(error)")
        }
        return report.text
    }

    static func message(for error: LanguageError, facility: String) -> String {
        let position = error.line.map {
            DCLixStrings.t("lang.atline", " at line \($0)", " à la ligne \($0)")
        } ?? ""
        switch error.kind {
        case .syntax:   return "%\(facility)-E-SYNTAX, \(error.message)\(position)"
        case .runtime:  return "%\(facility)-E-RUNTIME, \(error.message)\(position)"
        case .security: return "%\(facility)-F-SECURITY, \(error.message)"
        case .budget:   return "%\(facility)-F-EXQUOTA, \(error.message)"
        }
    }
}

/// The `LANGUAGE` command table -- the single source of truth for the DCL
/// verbs, the HELP listing and the SELFTEST sweep, mirroring
/// `PROGRAMMING_LANGUAGE_HELP` in `commands/language_commands.py`.
public enum LanguageCatalog {

    public struct Entry {
        public let verb: String
        public let fileType: String
        public let summary: String
        /// Runs a program of this language through the given context.
        public let run: (LanguageContext, String) -> String
    }

    public static let entries: [Entry] = [
        entry(FortranInterpreter.self),
        entry(CobolInterpreter.self),
        entry(BasicInterpreter.self),
        entry(PascalInterpreter.self),
        entry(CInterpreter.self),
        entry(CPlusPlusInterpreter.self),
        entry(AdaInterpreter.self),
        entry(BlissInterpreter.self),
        entry(PL1Interpreter.self),
        entry(MUMPSInterpreter.self),
        entry(RatforInterpreter.self),
        entry(Coral66Interpreter.self),
        entry(DibolInterpreter.self),
        entry(Macro32Interpreter.self),
        entry(AlphaMacroInterpreter.self),
    ]

    private static func entry<Interpreter: LanguageInterpreter>(_ type: Interpreter.Type) -> Entry {
        Entry(verb: Interpreter.languageName,
              fileType: Interpreter.defaultFileType,
              summary: Interpreter.summary,
              run: { context, filespec in
                  LanguageRunner(context: context).run(type, filespec: filespec)
              })
    }

    /// Find the entry a DCL verb selects, honouring VMS abbreviation
    /// rules but requiring the full word for the one-letter `C` verb (so
    /// `C` never swallows `COBOL` or `CORAL`).
    public static func entry(forVerb verb: String) -> Entry? {
        let upper = verb.uppercased()
        // Exact match first -- C, CXX, ADA and CORAL all start with a
        // letter another language shares.
        if let exact = entries.first(where: { $0.verb == upper }) { return exact }
        guard upper.count >= 3 else { return nil }
        let candidates = entries.filter { $0.verb.hasPrefix(upper) }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// The `HELP LANGUAGES` table.
    public static func helpText() -> String {
        var report = ReportBuilder()
        report.add(t("lang.catalogtitle", "Layered-product programming languages",
                     "Langages de programmation (produits en couches)"))
        report.add()
        report.add("  " + Pad.cell(t("lang.col.command", "Command", "Commande"), 9) + " "
                   + Pad.cell(t("lang.col.type", "Type", "Type"), 6) + " "
                   + t("uaf.g.desc", "Description", "Description"))
        report.rule(72)
        for entry in entries {
            report.add("  " + Pad.cell(entry.verb, 9) + " "
                       + Pad.cell("." + entry.fileType, 6) + " "
                       + entry.summary)
        }
        report.add()
        report.add("  \(t("lang.usage", "Usage:", "Utilisation :"))  $ FORTRAN HELLO.FOR")
        report.add("          $ BASIC   DEMO.BAS")
        report.add()
        report.add("  " + t("lang.defaulttype1",
                            "The default file type is supplied when the command line omits",
                            "Le type de fichier par défaut est ajouté quand la ligne de commande"))
        report.add("  " + t("lang.defaulttype2",
                            "one, so  $ COBOL PAYROLL  compiles PAYROLL.COB.",
                            "l'omet : $ COBOL PAYROLL  compile PAYROLL.COB."))
        return report.text
    }
}
