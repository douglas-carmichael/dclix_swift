import Foundation

/// The column padding the Python utilities get from f-strings
/// (`f"{name:<20}"`). Swift's `String(format:)` can't left-pad
/// variable-width text portably, so these do it explicitly.
public enum Pad {

    public static func left(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }

    public static func right(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }

    public static func center(_ text: String, _ width: Int) -> String {
        guard text.count < width else { return text }
        let total = width - text.count
        let leading = total / 2
        return String(repeating: " ", count: leading) + text
             + String(repeating: " ", count: total - leading)
    }

    /// Truncate to `width`, which VMS reports do rather than wrapping.
    public static func clip(_ text: String, _ width: Int) -> String {
        text.count <= width ? text : String(text.prefix(width))
    }

    /// Clip then pad -- one fixed-width cell.
    public static func cell(_ text: String, _ width: Int) -> String {
        left(clip(text, width), width)
    }

    public static func rule(_ width: Int, _ character: Character = "-") -> String {
        String(repeating: String(character), count: max(0, width))
    }
}

/// Small helper for building the report bodies every utility returns.
/// Collecting lines and joining once avoids the quadratic string
/// concatenation the Python code gets away with via `"\n".join(output)`.
public struct ReportBuilder {
    private var lines: [String] = []

    public init() {}

    public mutating func add(_ line: String = "") {
        lines.append(line)
    }

    public mutating func add(contentsOf newLines: [String]) {
        lines.append(contentsOf: newLines)
    }

    public mutating func rule(_ width: Int, _ character: Character = "-") {
        lines.append(Pad.rule(width, character))
    }

    /// Standard VMS utility banner: `SYSMAN V1.0  on node VMSSIM  17-JUL-2025 09:14:03`.
    public mutating func banner(utility: String, version: String, node: String, date: Date = Date()) {
        lines.append("\(utility) \(version)  on node \(Pad.left(node, 16)) \(VMSTime.stamp(date))")
    }

    /// The joined body, newline-terminated (what a DCL verb returns).
    public var text: String {
        guard !lines.isEmpty else { return "" }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The joined body without a trailing newline.
    public var trimmedText: String {
        lines.joined(separator: "\n")
    }

    public var isEmpty: Bool { lines.isEmpty }
}
