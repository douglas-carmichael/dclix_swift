import Foundation

/// DECforms-style full-screen panels.
///
/// A VMS-accurate host presents its operator utilities this way -- the
/// `DIAGNOSE` test menu and its other full-screen utilities -- as
/// simulated DECforms applications over the VT320.
/// This reproduces exactly that idiom so the system-management tools
/// (AUTHORIZE, SYSMAN, queues, cluster) look like the rest of the shell
/// instead of like a bolted-on scrolling utility:
///
///   * a 78-column frame in thin box-drawing glyphs,
///   * a reverse-video title bar painted on the *interior* only, so the
///     `│` edges stay plain,
///   * every row positioned absolutely with CUP (`ESC [ r ; 1 H`) and
///     never a trailing newline, so the viewport can't scroll a row into
///     scrollback,
///   * `ESC [ J` after the last row to wipe whatever was below,
///   * the alternate screen buffer entered and left around the form.
///
/// The layout helpers are deliberately the same shapes the engine uses
/// (`boxLine`, `sep`, `centered`, `splitLine`) so a panel written here
/// and one written in the app render identically.
public struct DECFormsPanel {

    public var width: Int
    private var rows: [String] = []

    public init(width: Int = 78) {
        self.width = width
    }

    public var innerWidth: Int { width - 2 }

    // MARK: -- primitive rows

    /// Clamp then pad to a fixed cell.
    public static func clamp(_ text: String, _ cellWidth: Int) -> String {
        let clipped = String(text.prefix(cellWidth))
        return clipped + String(repeating: " ", count: max(0, cellWidth - clipped.count))
    }

    public func centered(_ text: String) -> String {
        let pad = max(0, (innerWidth - text.count) / 2)
        return String(repeating: " ", count: pad) + text
    }

    /// A bordered content row. `reverse` paints only the interior, which
    /// is what keeps the box edges thin.
    public mutating func line(_ inner: String, reverse: Bool = false) {
        let body = Self.clamp(inner, innerWidth)
        let painted = reverse ? "\u{1B}[7m" + body + "\u{1B}[27m" : body
        rows.append("│" + painted + "│")
    }

    /// A full-width horizontal rule: `┌──┐`, `├──┤`, `└──┘`.
    public mutating func rule(left: String, right: String) {
        rows.append(left + String(repeating: "─", count: innerWidth) + right)
    }

    public mutating func top()    { rule(left: "┌", right: "┐") }
    public mutating func middle() { rule(left: "├", right: "┤") }
    public mutating func bottom() { rule(left: "└", right: "┘") }

    /// A rule that also carries the T-pieces of a split pane.
    public mutating func splitRule(left: String, join: String, right: String, listWidth: Int) {
        let detailWidth = innerWidth - listWidth - 1
        rows.append(left + String(repeating: "─", count: listWidth)
                    + join + String(repeating: "─", count: detailWidth) + right)
    }

    /// One row of a two-pane form. The selected list cell is painted in
    /// reverse video -- the DECforms cursor bar.
    public mutating func split(list: String, detail: String,
                               listWidth: Int, selected: Bool = false) {
        let detailWidth = innerWidth - listWidth - 1
        let cell = Self.clamp(list, listWidth)
        let painted = selected ? "\u{1B}[7m" + cell + "\u{1B}[27m" : cell
        rows.append("│" + painted + "│" + Self.clamp(detail, detailWidth) + "│")
    }

    /// The standard title block: reverse-video name bar plus a subtitle.
    public mutating func title(_ text: String, subtitle: String? = nil) {
        top()
        line(centered(text), reverse: true)
        if let subtitle { line(centered(subtitle)) }
        middle()
    }

    /// A right-aligned hint, as the test display uses for its abort line.
    public mutating func hint(_ text: String) {
        let pad = max(0, innerWidth - text.count)
        line(String(repeating: " ", count: pad) + text)
    }

    /// A left label and a right value on one row.
    public mutating func labelled(_ label: String, _ value: String) {
        let pad = max(1, innerWidth - label.count - value.count - 2)
        line("  " + label + String(repeating: " ", count: pad) + value)
    }

    /// A DECforms text field: typed characters fill the underscores.
    public static func field(_ contents: String, length: Int) -> String {
        let filled = String(contents.prefix(length))
        return filled + String(repeating: "_", count: max(0, length - filled.count))
    }

    /// Wrap `text` into the given width with a hanging indent, the way the
    /// LRU browser lays out a description field.
    public static func wrap(_ text: String, firstPrefix: String,
                            hanging: String, width: Int) -> [String] {
        var lines: [String] = []
        var current = firstPrefix
        for word in text.split(separator: " ") {
            let candidate = (current.hasSuffix(" ") || current.isEmpty)
                ? current + word
                : current + " " + word
            if candidate.count > width && current != firstPrefix && current != hanging {
                lines.append(current)
                current = hanging + word
            } else {
                current = candidate
            }
        }
        lines.append(current)
        return lines
    }

    public var rowCount: Int { rows.count }

    // MARK: -- emission

    /// The raw escape string that paints the whole frame. Reset SGR at
    /// the top so nothing bleeds in from a previous screen, position each
    /// row with CUP, and erase below the last row.
    public func render() -> String {
        var out = "\u{1B}[0m"
        for (index, row) in rows.enumerated() {
            out += "\u{1B}[\(index + 1);1H" + row
        }
        out += "\u{1B}[0m\u{1B}[\(rows.count + 1);1H\u{1B}[J"
        return out
    }

    /// Enter / leave the alternate screen buffer -- the same pair the
    /// engine's `enterLiveScreen` / `exitLiveScreen` emit.
    public static let enterAlternateScreen = "\u{1B}[?1049h\u{1B}[2J\u{1B}[H"
    public static let exitAlternateScreen  = "\u{1B}[?1049l"
}

// MARK: -- keyboard

/// A decoded keystroke from the VT line discipline.
public enum DECFormsKey: Equatable {
    case up, down, left, right
    case pageUp, pageDown
    case home, end
    case enter
    case backspace
    case clearField          // Ctrl/U
    case tab
    case exit                // Ctrl/C, Ctrl/Y, Ctrl/Z, ESC ESC
    case function(Int)       // PF1-PF4 / F6-F20 where the terminal sends them
    case character(Character)

    /// Decode a byte run into keys, understanding CSI and SS3 sequences
    /// exactly as `handleLRUBrowserKey` does.
    public static func decode(_ bytes: [UInt8]) -> [DECFormsKey] {
        var keys: [DECFormsKey] = []
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]

            // ESC ESC -- the exit fallback for terminals that swallow
            // control bytes.
            if byte == 0x1B, index + 1 < bytes.count, bytes[index + 1] == 0x1B {
                keys.append(.exit)
                return keys
            }

            // CSI: ESC [ ... final
            if byte == 0x1B, index + 1 < bytes.count, bytes[index + 1] == 0x5B {
                var end = index + 2
                while end < bytes.count, !(0x40...0x7E).contains(bytes[end]) { end += 1 }
                guard end < bytes.count else { break }      // incomplete
                let parameters = bytes[(index + 2)..<end]
                    .map { Character(UnicodeScalar($0)) }
                    .reduce(into: "") { $0.append($1) }
                switch bytes[end] {
                case 0x41: keys.append(.up)
                case 0x42: keys.append(.down)
                case 0x43: keys.append(.right)
                case 0x44: keys.append(.left)
                case 0x48: keys.append(.home)
                case 0x46: keys.append(.end)
                case 0x7E:                                   // ESC [ n ~
                    switch parameters {
                    case "1", "7": keys.append(.home)
                    case "4", "8": keys.append(.end)
                    case "5":  keys.append(.pageUp)
                    case "6":  keys.append(.pageDown)
                    case "17": keys.append(.function(6))
                    case "18": keys.append(.function(7))
                    case "19": keys.append(.function(8))
                    case "20": keys.append(.function(9))
                    case "21": keys.append(.function(10))
                    case "23": keys.append(.function(11))
                    case "24": keys.append(.function(12))
                    default: break
                    }
                default: break
                }
                index = end + 1
                continue
            }

            // SS3: ESC O P..S -- the VT keypad PF1-PF4.
            if byte == 0x1B, index + 1 < bytes.count, bytes[index + 1] == 0x4F,
               index + 2 < bytes.count {
                switch bytes[index + 2] {
                case 0x50: keys.append(.function(1))
                case 0x51: keys.append(.function(2))
                case 0x52: keys.append(.function(3))
                case 0x53: keys.append(.function(4))
                case 0x41: keys.append(.up)
                case 0x42: keys.append(.down)
                case 0x43: keys.append(.right)
                case 0x44: keys.append(.left)
                default: break
                }
                index += 3
                continue
            }

            switch byte {
            case 0x03, 0x19, 0x1A:              // Ctrl-C / Ctrl-Y / Ctrl-Z
                keys.append(.exit)
                return keys
            case 0x0D, 0x0A:
                keys.append(.enter)
            case 0x09:
                keys.append(.tab)
            case 0x7F, 0x08:
                keys.append(.backspace)
            case 0x15:
                keys.append(.clearField)
            case 0x20...0x7E:
                keys.append(.character(Character(UnicodeScalar(byte))))
            default:
                break
            }
            index += 1
        }
        return keys
    }
}

/// What a form wants the host to do after handling a key run.
public enum DECFormsOutcome: Equatable {
    /// Repaint the current form.
    case redraw
    /// Leave full-screen mode and return to the DCL prompt.
    case exit
    /// Leave this form and return to whichever pushed it.
    case pop
    /// Nothing changed; don't repaint.
    case unchanged
}

/// A full-screen system-management form.
public protocol DECFormsScreen: AnyObject {
    /// Shown in the frame's title bar.
    var formTitle: String { get }
    /// The raw escape string that paints the form.
    func render(width: Int) -> String
    /// Handle a decoded key run.
    func handle(keys: [DECFormsKey]) -> DECFormsOutcome
    /// A form the last key run asked to open, consumed by the session.
    func pendingChildForm() -> DECFormsScreen?
    /// Text to print on the scrolling screen after the form exits (an
    /// AUTHORIZE change count, say). Empty for none.
    func exitMessage() -> String
}

public extension DECFormsScreen {
    func pendingChildForm() -> DECFormsScreen? { nil }
    func exitMessage() -> String { "" }
}

/// Drives a stack of DECforms screens for the host.
///
/// The host's DCL engine owns one of these while `liveMode` is a DCLix
/// form; it feeds keystrokes in and writes the returned escape strings
/// out, the same way it drives its own `DIAGNOSE` menu.
public final class DECFormsSession {

    private var stack: [DECFormsScreen]
    public let width: Int

    public init(root: DECFormsScreen, width: Int = 78) {
        self.stack = [root]
        self.width = width
    }

    public var current: DECFormsScreen? { stack.last }
    public var isActive: Bool { !stack.isEmpty }

    /// The escape string that enters the alternate screen and paints the
    /// first frame.
    public func start() -> String {
        DECFormsPanel.enterAlternateScreen + repaint()
    }

    public func repaint() -> String {
        guard let screen = stack.last else { return "" }
        return screen.render(width: width)
    }

    /// Feed raw bytes from the line discipline.
    /// Returns the raw output to emit, and whether the session ended.
    public func handle(bytes: [UInt8]) -> (output: String, finished: Bool, message: String) {
        guard let screen = stack.last else { return ("", true, "") }
        let keys = DECFormsKey.decode(bytes)
        guard !keys.isEmpty else { return ("", false, "") }

        let outcome = screen.handle(keys: keys)

        if let child = screen.pendingChildForm() {
            stack.append(child)
            return (repaint(), false, "")
        }

        switch outcome {
        case .unchanged:
            return ("", false, "")
        case .redraw:
            return (repaint(), false, "")
        case .pop:
            let message = screen.exitMessage()
            stack.removeLast()
            if stack.isEmpty {
                return (DECFormsPanel.exitAlternateScreen, true, message)
            }
            return (repaint(), false, message)
        case .exit:
            var message = ""
            for form in stack.reversed() {
                let text = form.exitMessage()
                if !text.isEmpty { message += text }
            }
            stack.removeAll()
            return (DECFormsPanel.exitAlternateScreen, true, message)
        }
    }

    /// Force the session closed (the host logging out, or Ctrl/Y at the
    /// engine level).
    public func forceExit() -> (output: String, message: String) {
        var message = ""
        for form in stack.reversed() {
            let text = form.exitMessage()
            if !text.isEmpty { message += text }
        }
        stack.removeAll()
        return (DECFormsPanel.exitAlternateScreen, message)
    }
}
