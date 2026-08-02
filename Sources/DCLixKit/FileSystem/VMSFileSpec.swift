import Foundation

/// A parsed OpenVMS file specification:
/// `NODE::DEVICE:[DIR.SUBDIR]NAME.TYPE;VERSION`.
///
/// Translated from `filesystem/vfs.py`'s `VMSFileSpec`, with the parts the
/// Python class derives lazily made explicit so callers can round-trip a
/// spec without touching the disk.
public struct VMSFileSpec: Equatable, Sendable {

    public var node: String?          // "VMSSIM"      (no "::")
    public var device: String?        // "APP$ROOT"  (no ":")
    public var directory: String?     // "CONTROL.ZC"  (no brackets)
    public var name: String           // "STARTUP"
    public var type: String           // "COM"         (no leading dot)
    public var version: Int?          // 3, or nil for "latest"

    public init(node: String? = nil,
                device: String? = nil,
                directory: String? = nil,
                name: String,
                type: String = "",
                version: Int? = nil) {
        self.node = node
        self.device = device
        self.directory = directory
        self.name = name
        self.type = type
        self.version = version
    }

    /// Parse a filespec. Anything unparseable degrades gracefully into a
    /// bare name, which is what DCL does before RMS reports FNF.
    public init(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespaces)
        var node: String?
        var device: String?
        var directory: String?
        var version: Int?

        // NODE::
        if let range = text.range(of: "::") {
            node = String(text[..<range.lowerBound]).uppercased()
            text = String(text[range.upperBound...])
        }

        // [DIR.SUB] or <DIR.SUB>
        for (open, close) in [("[", "]"), ("<", ">")] {
            if let start = text.firstIndex(of: Character(open)),
               let end = text.firstIndex(of: Character(close)),
               start < end {
                directory = String(text[text.index(after: start)..<end]).uppercased()
                // The device is whatever preceded the bracket.
                let head = String(text[..<start])
                if let colon = head.lastIndex(of: ":") {
                    device = String(head[..<colon]).uppercased()
                }
                text = String(text[text.index(after: end)...])
                break
            }
        }

        // DEVICE: with no directory part.
        if directory == nil, let colon = text.lastIndex(of: ":") {
            device = String(text[..<colon]).uppercased()
            text = String(text[text.index(after: colon)...])
        }

        // ;VERSION
        if let semi = text.lastIndex(of: ";") {
            let versionText = String(text[text.index(after: semi)...])
            version = Int(versionText)
            text = String(text[..<semi])
        }

        // NAME.TYPE
        let fileName = text.uppercased()
        if let dot = fileName.lastIndex(of: ".") {
            self.name = String(fileName[..<dot])
            self.type = String(fileName[fileName.index(after: dot)...])
        } else {
            self.name = fileName
            self.type = ""
        }

        self.node = node
        self.device = device
        self.directory = directory
        self.version = version
    }

    /// `NAME.TYPE` -- the key a flat host store is addressed by.
    public var fileName: String {
        type.isEmpty ? name : "\(name).\(type)"
    }

    /// `NAME.TYPE;3` when a version is pinned, else `NAME.TYPE`.
    public var versionedFileName: String {
        guard let version else { return fileName }
        return "\(fileName);\(version)"
    }

    /// The full spec re-rendered in canonical VMS form.
    public var fullSpecification: String {
        var out = ""
        if let node { out += "\(node)::" }
        if let device { out += "\(device):" }
        if let directory { out += "[\(directory)]" }
        out += fileName
        if let version { out += ";\(version)" }
        return out
    }

    /// True when the name or type carries a `*` or `%` wildcard.
    public var isWildcard: Bool {
        name.contains("*") || name.contains("%") || type.contains("*") || type.contains("%")
    }

    /// Apply a default file type when the spec gave none -- DCL's
    /// "defaulting" rule (`TYPE FOO` on a `.LIS` command means `FOO.LIS`).
    public func defaulting(type defaultType: String) -> VMSFileSpec {
        guard type.isEmpty else { return self }
        var copy = self
        copy.type = defaultType.uppercased()
        return copy
    }

    // MARK: -- helpers used by the host bridges

    /// Reduce any spec to the flat `NAME.TYPE` key, applying `defaultType`
    /// when no type was given. This is what a flat host script store keys
    /// on, so `APP$ROOT:[CONTROL]STARTUP.COM;2` and `startup` both find
    /// `STARTUP.COM`.
    public static func canonicalName(_ raw: String, defaultType: String = "") -> String {
        var spec = VMSFileSpec(raw)
        if spec.type.isEmpty && !defaultType.isEmpty {
            spec.type = defaultType.uppercased()
        }
        return spec.fileName
    }

    /// The same, but keeping an explicit `;n`. A host store that wants
    /// real VMS version semantics keys on this; one that keeps a single
    /// generation per name (as a host's flat script store does) keys on
    /// `canonicalName` instead and simply collapses versions.
    public static func storeKey(_ raw: String, defaultType: String = "") -> String {
        var spec = VMSFileSpec(raw)
        if spec.type.isEmpty && !defaultType.isEmpty {
            spec.type = defaultType.uppercased()
        }
        // Version 1 is the bare name, so a file written without a version
        // and one written as `;1` are the same file.
        if spec.version == 1 { spec.version = nil }
        return spec.versionedFileName
    }

    /// VMS wildcard match: `*` is any run of characters, `%` is exactly
    /// one. Comparison is case-insensitive because VMS filenames are.
    public static func matches(name: String, pattern: String) -> Bool {
        let subject = Array(name.uppercased())
        let pat = Array(pattern.uppercased())
        // Classic two-pointer glob with backtracking on '*'.
        var s = 0, p = 0
        var starIndex = -1, sTemp = -1
        while s < subject.count {
            if p < pat.count && (pat[p] == subject[s] || pat[p] == "%") {
                s += 1; p += 1
            } else if p < pat.count && pat[p] == "*" {
                starIndex = p; sTemp = s; p += 1
            } else if starIndex != -1 {
                p = starIndex + 1
                sTemp += 1
                s = sTemp
            } else {
                return false
            }
        }
        while p < pat.count && pat[p] == "*" { p += 1 }
        return p == pat.count
    }
}
