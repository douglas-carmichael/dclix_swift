import Foundation

/// OpenVMS condition value plus the `%FACILITY-S-IDENT, text` message it
/// prints. DCLix (Python) builds these strings inline everywhere; giving
/// them a type here means the host engine can also read the *status* of
/// the last DCLix command back into its own `$STATUS` / `$SEVERITY`
/// symbols, which is what a real CLI does.
public struct DCLixStatus: Equatable, Sendable {

    /// VMS severity, encoded in the low three bits of a condition value.
    public enum Severity: Int, Sendable {
        case warning = 0
        case success = 1
        case error   = 2
        case info    = 3
        case fatal   = 4

        /// The letter that appears in `%FACILITY-x-IDENT`.
        public var letter: String {
            switch self {
            case .warning: return "W"
            case .success: return "S"
            case .error:   return "E"
            case .info:    return "I"
            case .fatal:   return "F"
            }
        }

        /// True when the condition means "carry on" (VMS treats odd
        /// condition values -- SUCCESS and INFO -- as success).
        public var isSuccess: Bool { self == .success || self == .info }
    }

    public let facility: String
    public let severity: Severity
    public let identifier: String
    public let text: String

    public init(facility: String, severity: Severity, identifier: String, text: String) {
        self.facility = facility
        self.severity = severity
        self.identifier = identifier
        self.text = text
    }

    /// `%SYSTEM-F-NOPRIV, insufficient privilege...` -- the single line a
    /// DCL verb emits, newline-terminated so it can be concatenated.
    public var message: String {
        "%\(facility)-\(severity.letter)-\(identifier), \(text)\n"
    }

    /// The same message without the trailing newline (for logs).
    public var line: String {
        "%\(facility)-\(severity.letter)-\(identifier), \(text)"
    }

    /// A stable pseudo condition value. Real VMS packs facility number,
    /// message number and severity; we hash the facility/ident pair into
    /// the message-number field so a given status always reports the same
    /// `$STATUS`, and keep the severity bits authentic.
    public var conditionValue: UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in Array("\(facility).\(identifier)".utf8) {
            hash = (hash ^ UInt32(byte)) &* 16_777_619
        }
        let messageNumber = (hash & 0x0000_1FFF) << 3
        let facilityNumber = (hash & 0x0FFF_0000)
        return facilityNumber | messageNumber | UInt32(severity.rawValue)
    }

    /// `%X0000056C` form used by `SHOW STATUS` / `WRITE SYS$OUTPUT $STATUS`.
    public var hexStatus: String {
        String(format: "%%X%08X", conditionValue)
    }

    public var isSuccess: Bool { severity.isSuccess }

    // MARK: -- shorthands
    //
    // Two forms of each. The one-text form is for messages whose body is
    // pure identifier ("no such user - SMITH"); the `fr:` form localizes
    // the descriptive text while the `%FACILITY-x-IDENT,` prefix stays
    // language-neutral, exactly as a host's own messages do.

    public static func success(_ facility: String, _ ident: String, _ text: String) -> DCLixStatus {
        DCLixStatus(facility: facility, severity: .success, identifier: ident, text: text)
    }

    public static func info(_ facility: String, _ ident: String, _ text: String) -> DCLixStatus {
        DCLixStatus(facility: facility, severity: .info, identifier: ident, text: text)
    }

    public static func warning(_ facility: String, _ ident: String, _ text: String) -> DCLixStatus {
        DCLixStatus(facility: facility, severity: .warning, identifier: ident, text: text)
    }

    public static func error(_ facility: String, _ ident: String, _ text: String) -> DCLixStatus {
        DCLixStatus(facility: facility, severity: .error, identifier: ident, text: text)
    }

    public static func fatal(_ facility: String, _ ident: String, _ text: String) -> DCLixStatus {
        DCLixStatus(facility: facility, severity: .fatal, identifier: ident, text: text)
    }

    /// Build a localized message. The key defaults to
    /// `msg.<facility>.<ident>`, so a host can override any single message
    /// through its own string table.
    public static func localized(_ facility: String,
                                 _ severity: Severity,
                                 _ ident: String,
                                 _ en: String,
                                 _ fr: String,
                                 key: String? = nil) -> DCLixStatus {
        let lookup = key ?? "msg.\(facility.lowercased()).\(ident.lowercased())"
        return DCLixStatus(facility: facility, severity: severity, identifier: ident,
                           text: DCLixStrings.t(lookup, en, fr))
    }

    public static func info(_ facility: String, _ ident: String,
                            _ en: String, fr: String) -> DCLixStatus {
        localized(facility, .info, ident, en, fr)
    }

    public static func success(_ facility: String, _ ident: String,
                               _ en: String, fr: String) -> DCLixStatus {
        localized(facility, .success, ident, en, fr)
    }

    public static func warning(_ facility: String, _ ident: String,
                               _ en: String, fr: String) -> DCLixStatus {
        localized(facility, .warning, ident, en, fr)
    }

    public static func error(_ facility: String, _ ident: String,
                             _ en: String, fr: String) -> DCLixStatus {
        localized(facility, .error, ident, en, fr)
    }

    public static func fatal(_ facility: String, _ ident: String,
                             _ en: String, fr: String) -> DCLixStatus {
        localized(facility, .fatal, ident, en, fr)
    }

    // MARK: -- the handful DCLix uses everywhere

    public static var normal: DCLixStatus {
        .success("SYSTEM", "NORMAL",
                 "normal successful completion",
                 fr: "exécution terminée avec succès")
    }

    /// `what` names a syntactic element (a qualifier, a file
    /// specification), so it is supplied already localized by the caller.
    public static func missingParameter(_ facility: String, _ what: String) -> DCLixStatus {
        DCLixStatus(facility: facility, severity: .error, identifier: "MISSINGPARAM",
                    text: DCLixStrings.t("msg.missingparam",
                                         "missing \(what)",
                                         "\(what) absent"))
    }

    public static func noSuchFile(_ facility: String, _ spec: String) -> DCLixStatus {
        .error(facility, "FILENOTFOUND", spec)
    }

    public static func invalidQualifier(_ facility: String, _ qualifier: String) -> DCLixStatus {
        DCLixStatus(facility: facility, severity: .error, identifier: "INVQUAL",
                    text: DCLixStrings.t("msg.invqual",
                                         "invalid qualifier - /\(qualifier)",
                                         "qualificateur invalide - /\(qualifier)"))
    }

    public static func unrecognizedVerb(_ facility: String, _ verb: String) -> DCLixStatus {
        DCLixStatus(facility: facility, severity: .error, identifier: "INVVERB",
                    text: DCLixStrings.t("msg.invverb",
                                         "unrecognized command verb - \(verb)",
                                         "verbe de commande non reconnu - \(verb)"))
    }

    public static func noPrivilege(_ operation: String) -> DCLixStatus {
        DCLixStatus(facility: "SYSTEM", severity: .fatal, identifier: "NOPRIV",
                    text: DCLixStrings.t("msg.nopriv",
                                         "insufficient privilege to execute \(operation)",
                                         "privilège insuffisant pour exécuter \(operation)"))
    }

    // MARK: -- localized names of syntactic elements
    //
    // These feed `missingParameter`, so `%UAF-E-MISSINGPARAM, nom
    // d'utilisateur absent` reads naturally rather than being half
    // translated.

    public enum Element {
        public static var username: String { DCLixStrings.t("elem.username", "username", "nom d'utilisateur") }
        public static var groupName: String { DCLixStrings.t("elem.group", "group name", "nom de groupe") }
        public static var identifierName: String { DCLixStrings.t("elem.identifier", "identifier name", "nom d'identificateur") }
        public static var fileSpecification: String { DCLixStrings.t("elem.filespec", "file specification", "spécification de fichier") }
        public static var queueName: String { DCLixStrings.t("elem.queue", "queue name", "nom de file") }
        public static var entryNumber: String { DCLixStrings.t("elem.entry", "entry number", "numéro d'entrée") }
        public static var qualifiers: String { DCLixStrings.t("elem.qualifiers", "qualifiers", "qualificateurs") }
        public static var command: String { DCLixStrings.t("elem.command", "command", "commande") }
        public static var timezone: String { DCLixStrings.t("elem.timezone", "timezone", "fuseau horaire") }
        public static var startupFile: String { DCLixStrings.t("elem.startup", "startup file", "fichier de démarrage") }
        public static var parameter: String { DCLixStrings.t("elem.parameter", "required parameter", "paramètre requis") }
        public static var parameterSpec: String { DCLixStrings.t("elem.paramspec", "parameter specification", "spécification de paramètre") }
        public static var utilityName: String { DCLixStrings.t("elem.utility", "utility name", "nom d'utilitaire") }
        public static var nodeName: String { DCLixStrings.t("elem.node", "node name", "nom de nœud") }
    }
}
