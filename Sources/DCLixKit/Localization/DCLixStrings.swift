import Foundation

/// The interface language.
public enum DCLixLanguage: String, Sendable, CaseIterable {
    case en
    case fr

    public var code: String { rawValue.uppercased() }
    public var displayName: String {
        switch self {
        case .en: return "English"
        case .fr: return "Français"
        }
    }
}

/// Bilingual text for everything DCLixKit puts on the screen.
///
/// LANGUAGE DISCIPLINE -- the rule a bilingual host states in its own
/// string table,
/// applied here:
///
///  * **Identifiers are language-neutral and identical in both modes.**
///    DCL verbs and qualifiers (`SHOW CLUSTER`, `/PROTECTION=`), the
///    `%FACILITY-x-IDENT,` prefix of every message, SYSGEN parameter names
///    (`GBLPAGES`), privilege names (`CMKRNL`), queue names (`SYS$BATCH`),
///    usernames, node names, UICs, file specifications and VMS date
///    stamps never change. An operator can type what they read, and a
///    command procedure behaves identically in either mode.
///
///  * **Everything a human reads localizes.** The descriptive text after
///    the comma in a message, every report heading and column header,
///    every DECforms label, prompt, status line and navigation hint, and
///    the HELP bodies.
///
/// This mirrors a host's own `%ACK-W-NOSYSTEM, alarm system not attached`
/// / `%ACK-W-NOSYSTEM, système d'alarmes non attaché` pattern exactly.
///
/// A host that already has a string table can override any key through
/// `hostTranslator`, so an app's wording wins over the package's.
public enum DCLixStrings {

    /// The active language. `DCLix` keeps this in step with the host on
    /// every entry point, so a lookup anywhere in the package -- including
    /// deep inside an interpreter -- sees the current setting without
    /// threading a context through.
    public nonisolated(unsafe) static var current: DCLixLanguage = .en

    /// Optional host override: return non-nil to supply your own wording
    /// for a key. Set by `DCLix` from a `DCLixLocalizing` host.
    public nonisolated(unsafe) static var hostTranslator: (@Sendable (String) -> String?)?

    /// Look up `key`, falling back to the supplied text. Callers always
    /// pass both languages, so the package reads correctly even with no
    /// table entry and no host.
    public static func t(_ key: String, _ en: String, _ fr: String) -> String {
        if let override = hostTranslator?(key) { return override }
        return current == .fr ? fr : en
    }

    /// `String(format:)` over a localized template.
    public static func t(_ key: String, _ en: String, _ fr: String,
                         _ arguments: CVarArg...) -> String {
        String(format: t(key, en, fr), arguments: arguments)
    }

    /// Reset to the shipped defaults (used by tests).
    public static func reset() {
        current = .en
        hostTranslator = nil
    }
}

/// Shorthand used throughout the package: `t("key", "English", "Français")`.
@inline(__always)
func t(_ key: String, _ en: String, _ fr: String) -> String {
    DCLixStrings.t(key, en, fr)
}

@inline(__always)
func t(_ key: String, _ en: String, _ fr: String, _ arguments: CVarArg...) -> String {
    String(format: DCLixStrings.t(key, en, fr), arguments: arguments)
}

public extension DCLixHost {
    /// The interface language. A host overrides this from its own
    /// language setting; the default is English.
    var dclixLanguage: DCLixLanguage { .en }
}
