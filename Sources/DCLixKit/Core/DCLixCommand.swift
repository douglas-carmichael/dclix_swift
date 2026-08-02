import Foundation

/// A DCL command line after tokenizing: verb, positional parameters and
/// qualifiers. Mirrors a host `DCLEngine.Parsed` so a host can hand
/// its already-parsed line straight over (see `DCLixCommand.init(verb:
/// parameters:qualifiers:)`) instead of re-parsing.
public struct DCLixCommand: Sendable {

    public struct Qualifier: Sendable, Equatable {
        public let name: String       // upper-case, no leading slash
        public let value: String?     // text after '=', quotes stripped

        public init(name: String, value: String? = nil) {
            self.name = name.uppercased()
            self.value = value
        }
    }

    public let verb: String
    public let parameters: [String]
    public let qualifiers: [Qualifier]
    /// The line as typed, kept so utilities that want the raw text
    /// (SYSMAN `DO`, AUTHORIZE `/PASSWORD=` which must preserve case)
    /// don't have to reconstruct it.
    public let rawLine: String

    public init(verb: String, parameters: [String], qualifiers: [Qualifier], rawLine: String = "") {
        self.verb = verb.uppercased()
        self.parameters = parameters
        self.qualifiers = qualifiers
        self.rawLine = rawLine
    }

    // MARK: -- qualifier lookup (VMS minimum-abbreviation rules)

    /// True when `/name` (or any unambiguous abbreviation of it at least
    /// `min` characters long) was given.
    public func hasQualifier(_ name: String, min: Int = 3) -> Bool {
        qualifiers.contains { Self.matches($0.name, name, min: min) }
    }

    /// The value of `/name=value`, or nil when the qualifier is absent.
    /// Present-but-valueless qualifiers return nil too -- use
    /// `hasQualifier` to distinguish.
    public func qualifierValue(_ name: String, min: Int = 3) -> String? {
        for q in qualifiers where Self.matches(q.name, name, min: min) {
            return q.value
        }
        return nil
    }

    /// The first qualifier whose name matches any of `names` -- for the
    /// several places DCLix accepts synonyms (`/QUOTA` == `/DISKQUOTA`).
    public func firstQualifier(of names: [String], min: Int = 3) -> Qualifier? {
        for name in names {
            for q in qualifiers where Self.matches(q.name, name, min: min) {
                return q
            }
        }
        return nil
    }

    public func parameter(_ index: Int) -> String? {
        index < parameters.count ? parameters[index] : nil
    }

    /// Case-insensitive prefix match honouring a minimum abbreviation
    /// length, exactly like a host `DCLEngine.matches`.
    public static func matches(_ token: String, _ canonical: String, min: Int = 2) -> Bool {
        let t = token.uppercased()
        let c = canonical.uppercased()
        return t.count >= min && c.hasPrefix(t)
    }

    // MARK: -- parsing

    /// Tokenize a raw DCL line. Understands quoted strings, qualifiers
    /// attached to the verb (`DIR/SIZE`), qualifiers attached to a
    /// parameter (`SYS$BATCH/START`) and `/QUAL=value` forms.
    ///
    /// `preserveCaseQualifiers` names the qualifiers whose value must NOT
    /// be upper-cased -- passwords, chiefly, which is why the Python
    /// AUTHORIZE has its own parser instead of reusing the DCL one.
    public static func parse(_ line: String,
                             preserveCaseQualifiers: Set<String> = ["PASSWORD", "PASSWORD2"]) -> DCLixCommand {
        var tokens: [String] = []
        var current = ""
        var inQuote = false
        for ch in line {
            if ch == "\"" {
                inQuote.toggle()
                current.append(ch)
                continue
            }
            if ch.isWhitespace && !inQuote {
                if !current.isEmpty { tokens.append(current); current = "" }
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty { tokens.append(current) }

        var verb = ""
        var parameters: [String] = []
        var qualifiers: [Qualifier] = []

        func addQualifier(_ body: String) {
            guard !body.isEmpty else { return }
            if let equals = body.firstIndex(of: "=") {
                let name = String(body[..<equals]).uppercased()
                var value = String(body[body.index(after: equals)...])
                value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if !preserveCaseQualifiers.contains(name) {
                    // Values stay verbatim; callers upper-case what they
                    // need. Only the NAME is canonicalized here, matching
                    // the Python `_parse_uaf_qualifier`.
                }
                qualifiers.append(Qualifier(name: name, value: value))
            } else {
                qualifiers.append(Qualifier(name: body.uppercased(), value: nil))
            }
        }

        for (index, raw) in tokens.enumerated() {
            if index == 0 {
                let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                verb = parts[0].uppercased()
                for part in parts.dropFirst() { addQualifier(part) }
            } else if raw.hasPrefix("/") {
                addQualifier(String(raw.dropFirst()))
            } else if raw.hasPrefix("\"") {
                // A quoted string is one literal parameter -- never mined
                // for qualifiers, so a message body containing '/' survives.
                parameters.append(raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
            } else {
                let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                if !parts[0].isEmpty { parameters.append(parts[0]) }
                for part in parts.dropFirst() { addQualifier(part) }
            }
        }

        return DCLixCommand(verb: verb, parameters: parameters,
                            qualifiers: qualifiers, rawLine: line)
    }
}
