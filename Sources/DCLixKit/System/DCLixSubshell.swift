import Foundation

/// A utility that owns the terminal until the operator types EXIT --
/// AUTHORIZE's `UAF>`, SYSMAN's `SYSMAN>`, and anything else added later.
///
/// The Python versions each run their own blocking `while True: input()`
/// loop. That can't work inside a GUI app whose DCL shell is driven by an
/// async `submit(_:)`, so the Swift translation inverts it: the host's
/// line discipline keeps calling `handle(line:)` and the subshell says
/// when it's done. It's the same shape a host already uses for its
/// EDT, MAIL and HELP subshells, so it drops straight into their
/// `submit()` routing.
public protocol DCLixSubshell: AnyObject {

    /// e.g. `"UAF> "`. Shown instead of `$ `.
    var prompt: String { get }

    /// Cleared when the operator types EXIT / QUIT (or CTRL/Z).
    var isActive: Bool { get }

    /// Printed when the subshell is entered.
    func enter() -> String

    /// Handle one typed line; returns what to print.
    func handle(line: String) -> String

    /// Forced exit (CTRL/Z, or the session logging out). Returns any
    /// closing text -- AUTHORIZE's "n change(s) to SYSUAF.DAT".
    func forceExit() -> String
}

public extension DCLixSubshell {
    func forceExit() -> String { "" }
}

/// Shared plumbing: EXIT/QUIT handling and the `%FACILITY-I-NORMAL`
/// closer, so each utility only writes its own verbs.
open class BaseSubshell: DCLixSubshell {

    public let promptText: String
    public let facility: String
    private(set) public var active: Bool = true
    /// Counted so AUTHORIZE can report "3 change(s) to SYSUAF.DAT".
    public var changeCount: Int = 0

    public init(prompt: String, facility: String) {
        self.promptText = prompt
        self.facility = facility
    }

    public var prompt: String { promptText }
    public var isActive: Bool { active }

    open func enter() -> String { "" }

    open func handle(line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        // CTRL/Z arrives as a literal SUB from the line discipline.
        if trimmed.contains("\u{1A}") { return forceExit() }

        let verb = trimmed.split(separator: " ").first.map { String($0).uppercased() } ?? ""
        let bare = verb.split(separator: "/").first.map(String.init) ?? verb
        if ["EXIT", "QUIT", "LOGOUT"].contains(bare) {
            return forceExit()
        }
        return execute(trimmed)
    }

    /// Subclass hook: everything that isn't EXIT.
    open func execute(_ line: String) -> String { "" }

    open func forceExit() -> String {
        guard active else { return "" }
        active = false
        var text = ""
        if changeCount > 0 {
            text += DCLixStatus.info(facility, "NAFCOUNT",
                                     "\(changeCount) change(s) to SYSUAF.DAT",
                                     fr: "\(changeCount) modification(s) de SYSUAF.DAT").message
        }
        text += DCLixStatus.info(facility, "NORMAL",
                                 "normal exit", fr: "sortie normale").message
        return text
    }

    /// Note a successful mutation (drives the change counter).
    public func recordChange(_ status: DCLixStatus) -> String {
        if status.isSuccess { changeCount += 1 }
        return status.message
    }
}
