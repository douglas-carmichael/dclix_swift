import Foundation

/// OpenVMS date / time formatting. VMS prints `17-JUL-2025 09:14:03.42`
/// (day-month-year, upper-case three-letter month) essentially everywhere,
/// and delta times as `dddd hh:mm:ss.cc`. The Python DCLix scatters
/// `strftime("%d-%b-%Y %H:%M:%S")` through every module; this collects it
/// so a host and every utility here agree byte-for-byte.
public enum VMSTime {

    private static let posix = Locale(identifier: "en_US_POSIX")

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = posix
        f.timeZone = TimeZone.current
        f.dateFormat = format
        return f
    }

    /// `17-JUL-2025 09:14:03.42` -- the full VMS absolute time.
    public static func absolute(_ date: Date) -> String {
        formatter("dd-MMM-yyyy HH:mm:ss.SS").string(from: date).uppercased()
    }

    /// `17-JUL-2025 09:14:03` -- second resolution, as used by the
    /// utilities' banner lines (SHOW QUEUE, ACCOUNTING, AUTHORIZE).
    public static func stamp(_ date: Date) -> String {
        formatter("dd-MMM-yyyy HH:mm:ss").string(from: date).uppercased()
    }

    /// `17-JUL-2025` -- date only.
    public static func day(_ date: Date) -> String {
        formatter("dd-MMM-yyyy").string(from: date).uppercased()
    }

    /// `09:14:03` -- time only.
    public static func clock(_ date: Date) -> String {
        formatter("HH:mm:ss").string(from: date)
    }

    /// ISO-8601 with fractional seconds -- the on-disk form for every
    /// JSON record this package persists (matches the Python
    /// `datetime.isoformat()` files closely enough to round-trip).
    public static func iso(_ date: Date) -> String {
        formatter("yyyy-MM-dd'T'HH:mm:ss.SSSSSS").string(from: date)
    }

    /// Parse the ISO form written by `iso(_:)` *or* by Python's
    /// `datetime.isoformat()` (which omits microseconds when they're
    /// zero), so a data directory produced by the Python shell can be
    /// read by this one.
    public static func parseISO(_ text: String) -> Date? {
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSS",
                       "yyyy-MM-dd'T'HH:mm:ss.SSS",
                       "yyyy-MM-dd'T'HH:mm:ss",
                       "yyyy-MM-dd HH:mm:ss"] {
            if let date = formatter(format).date(from: text) { return date }
        }
        return nil
    }

    /// `   3 04:15:22` -- VMS delta time (days, then hh:mm:ss).
    public static func delta(_ interval: TimeInterval) -> String {
        let total = Int(max(0, interval))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        let seconds = total % 60
        return String(format: "%3d %02d:%02d:%02d", days, hours, minutes, seconds)
    }

    /// `0 00:04:15.22` -- delta with hundredths, used in the accounting
    /// records and the LOGOUT/FULL summary.
    public static func deltaHundredths(_ interval: TimeInterval) -> String {
        let total = max(0, interval)
        let whole = Int(total)
        let hundredths = Int((total - Double(whole)) * 100)
        let days = whole / 86_400
        let hours = (whole % 86_400) / 3_600
        let minutes = (whole % 3_600) / 60
        let seconds = whole % 60
        return String(format: "%d %02d:%02d:%02d.%02d", days, hours, minutes, seconds, hundredths)
    }

    /// Parse a VMS delta-time literal (`[dddd-]hh:mm:ss[.cc]`) into
    /// seconds -- what `WAIT`, `SUBMIT/AFTER` and `SET ENTRY/AFTER` take.
    /// Returns nil for anything that isn't a delta time.
    public static func parseDelta(_ text: String) -> TimeInterval? {
        var body = text.trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty else { return nil }
        var days = 0.0
        if let dash = body.firstIndex(of: "-") {
            guard let d = Double(body[..<dash]) else { return nil }
            days = d
            body = String(body[body.index(after: dash)...])
        }
        let parts = body.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts.count <= 3 else { return nil }
        var seconds = days * 86_400
        guard let hours = Double(parts[0]), let minutes = Double(parts[1]) else { return nil }
        seconds += hours * 3_600 + minutes * 60
        if parts.count == 3 {
            guard let secs = Double(parts[2]) else { return nil }
            seconds += secs
        }
        return seconds
    }
}
