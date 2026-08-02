import Foundation

/// UIC protection plus access control lists -- translated from
/// `filesystem/acl_manager.py`.
///
/// VMS protects a file two ways: a four-field UIC mask
/// (`S:RWED,O:RWED,G:RE,W:`) and an ordered ACL of
/// `(IDENTIFIER=name,ACCESS=READ+WRITE)` entries checked first. This
/// implements both, so `SET SECURITY`, `SET FILE/ACL`, `SHOW SECURITY`
/// and the access checks in front of the language interpreters behave the
/// way an operator expects.
public struct AccessType: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let read    = AccessType(rawValue: 1 << 0)
    public static let write   = AccessType(rawValue: 1 << 1)
    public static let execute = AccessType(rawValue: 1 << 2)
    public static let delete  = AccessType(rawValue: 1 << 3)
    public static let control = AccessType(rawValue: 1 << 4)

    public static let all: AccessType = [.read, .write, .execute, .delete]

    /// `RWED` order, as VMS prints it.
    public var letters: String {
        var text = ""
        if contains(.read)    { text += "R" }
        if contains(.write)   { text += "W" }
        if contains(.execute) { text += "E" }
        if contains(.delete)  { text += "D" }
        if contains(.control) { text += "C" }
        return text
    }

    /// Parse `RWED`, or the long form `READ+WRITE+EXECUTE`.
    public static func parse(_ text: String) -> AccessType {
        let upper = text.uppercased()
        var result: AccessType = []
        if upper.contains("+") || upper.count > 5 {
            for word in upper.split(whereSeparator: { $0 == "+" || $0 == "," }) {
                switch word.trimmingCharacters(in: .whitespaces) {
                case "READ":    result.insert(.read)
                case "WRITE":   result.insert(.write)
                case "EXECUTE": result.insert(.execute)
                case "DELETE":  result.insert(.delete)
                case "CONTROL": result.insert(.control)
                case "ALL":     result.formUnion(.all)
                case "NONE":    result = []
                default: break
                }
            }
            return result
        }
        for character in upper {
            switch character {
            case "R": result.insert(.read)
            case "W": result.insert(.write)
            case "E": result.insert(.execute)
            case "D": result.insert(.delete)
            case "C": result.insert(.control)
            default: break
            }
        }
        return result
    }

    /// The long form used inside an ACE.
    public var longForm: String {
        var parts: [String] = []
        if contains(.read)    { parts.append("READ") }
        if contains(.write)   { parts.append("WRITE") }
        if contains(.execute) { parts.append("EXECUTE") }
        if contains(.delete)  { parts.append("DELETE") }
        if contains(.control) { parts.append("CONTROL") }
        return parts.isEmpty ? "NONE" : parts.joined(separator: "+")
    }
}

/// `S:RWED,O:RWED,G:RE,W:` -- the four UIC protection categories.
public struct ProtectionMask: Codable, Sendable, Equatable {
    public var system: AccessType
    public var owner: AccessType
    public var group: AccessType
    public var world: AccessType

    public init(system: AccessType = .all,
                owner: AccessType = .all,
                group: AccessType = [.read, .execute],
                world: AccessType = []) {
        self.system = system
        self.owner = owner
        self.group = group
        self.world = world
    }

    public static let `default` = ProtectionMask()

    public var description: String {
        "S:\(system.letters),O:\(owner.letters),G:\(group.letters),W:\(world.letters)"
    }

    /// Parse `(S:RWED,O:RWED,G:RE,W:)`, tolerating the surrounding
    /// parentheses DCL allows and any field order.
    public static func parse(_ text: String) -> ProtectionMask {
        var mask = ProtectionMask(system: [], owner: [], group: [], world: [])
        let body = text.trimmingCharacters(in: CharacterSet(charactersIn: "() "))
        for field in body.split(separator: ",") {
            let parts = field.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard let category = parts.first?.trimmingCharacters(in: .whitespaces).uppercased() else { continue }
            let access = parts.count > 1 ? AccessType.parse(String(parts[1])) : []
            switch category.first {
            case "S": mask.system = access
            case "O": mask.owner = access
            case "G": mask.group = access
            case "W": mask.world = access
            default: break
            }
        }
        return mask
    }
}

/// One access control entry.
public struct ACLEntry: Codable, Sendable, Equatable {
    /// The rights identifier or username the ACE names.
    public var identifier: String
    public var access: AccessType
    /// False for a `(CREATOR,...)` or `(DEFAULT_PROTECTION,...)` ACE.
    public var isIdentifier: Bool

    public init(identifier: String, access: AccessType, isIdentifier: Bool = true) {
        self.identifier = identifier.uppercased()
        self.access = access
        self.isIdentifier = isIdentifier
    }

    /// `(IDENTIFIER=PCC_OPERATOR,ACCESS=READ+WRITE)`.
    public var description: String {
        isIdentifier
            ? "(IDENTIFIER=\(identifier),ACCESS=\(access.longForm))"
            : "(\(identifier),ACCESS=\(access.longForm))"
    }

    /// Parse an ACE as typed on a `SET SECURITY/ACL=` line.
    public static func parse(_ text: String) -> ACLEntry? {
        let body = text.trimmingCharacters(in: CharacterSet(charactersIn: "() "))
        var identifier = ""
        var access: AccessType = []
        var isIdentifier = true
        for field in body.split(separator: ",") {
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = parts[0].trimmingCharacters(in: .whitespaces).uppercased()
            let value = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            switch key {
            case "IDENTIFIER", "ID": identifier = value.uppercased()
            case "ACCESS":           access = AccessType.parse(value)
            case "CREATOR", "DEFAULT_PROTECTION":
                identifier = key
                isIdentifier = false
            default:
                if identifier.isEmpty && parts.count == 1 { identifier = key }
            }
        }
        guard !identifier.isEmpty else { return nil }
        return ACLEntry(identifier: identifier, access: access, isIdentifier: isIdentifier)
    }
}

/// The security metadata for one file, and the store that holds it.
public final class ACLManager {

    public struct FileSecurity: Codable, Sendable {
        public var ownerUIC: String
        public var protection: ProtectionMask
        public var acl: [ACLEntry]

        public init(ownerUIC: String = "[200,200]",
                    protection: ProtectionMask = .default,
                    acl: [ACLEntry] = []) {
            self.ownerUIC = ownerUIC
            self.protection = protection
            self.acl = acl
        }
    }

    private let store: JSONStore<[String: FileSecurity]>

    public init(stateDirectory: URL) {
        self.store = JSONStore(url: stateDirectory
                                    .appendingPathComponent("acl", isDirectory: true)
                                    .appendingPathComponent("SECURITY.JSON"),
                               default: { [:] })
    }

    private func key(_ filespec: String) -> String {
        VMSFileSpec.canonicalName(filespec)
    }

    public func security(of filespec: String) -> FileSecurity {
        store.load()[key(filespec)] ?? FileSecurity()
    }

    @discardableResult
    public func setProtection(_ mask: ProtectionMask, on filespec: String) -> DCLixStatus {
        let name = key(filespec)
        return store.update { table in
            var record = table[name] ?? FileSecurity()
            record.protection = mask
            table[name] = record
            return DCLixStatus.info("SET", "PROTECTION",
                                    "protection on \(name) set to (\(mask.description))",
                                    fr: "protection de \(name) réglée à (\(mask.description))")
        }
    }

    @discardableResult
    public func setOwner(_ uic: String, on filespec: String) -> DCLixStatus {
        let name = key(filespec)
        return store.update { table in
            var record = table[name] ?? FileSecurity()
            record.ownerUIC = uic
            table[name] = record
            return DCLixStatus.info("SET", "OWNER", "owner of \(name) set to \(uic)",
                             fr: "titulaire de \(name) réglé à \(uic)")
        }
    }

    /// `SET SECURITY/ACL=(...)`. New ACEs go to the front of the list,
    /// which is where VMS puts them unless `/AFTER` says otherwise.
    @discardableResult
    public func addACE(_ entry: ACLEntry, to filespec: String) -> DCLixStatus {
        let name = key(filespec)
        return store.update { table in
            var record = table[name] ?? FileSecurity()
            record.acl.removeAll { $0.identifier == entry.identifier && $0.isIdentifier == entry.isIdentifier }
            record.acl.insert(entry, at: 0)
            table[name] = record
            return DCLixStatus.info("SET", "ACLADDED",
                                    "ACE added to \(name) - \(entry.description)",
                                    fr: "ACE ajoutée à \(name) - \(entry.description)")
        }
    }

    @discardableResult
    public func removeACE(identifier: String, from filespec: String) -> DCLixStatus {
        let name = key(filespec)
        let wanted = identifier.uppercased()
        return store.update { table in
            guard var record = table[name],
                  record.acl.contains(where: { $0.identifier == wanted }) else {
                return DCLixStatus.warning("SET", "NOSUCHACE",
                                           "no ACE for \(wanted) on \(name)",
                                           fr: "aucune ACE pour \(wanted) sur \(name)")
            }
            record.acl.removeAll { $0.identifier == wanted }
            table[name] = record
            return DCLixStatus.info("SET", "ACLREMOVED", "ACE for \(wanted) removed from \(name)",
                             fr: "ACE pour \(wanted) retirée de \(name)")
        }
    }

    @discardableResult
    public func deleteACL(on filespec: String) -> DCLixStatus {
        let name = key(filespec)
        return store.update { table in
            guard var record = table[name], !record.acl.isEmpty else {
                return DCLixStatus.warning("SET", "NOACL", "\(name) has no ACL",
                                           fr: "\(name) n\u{27}a pas d\u{27}ACL")
            }
            record.acl.removeAll()
            table[name] = record
            return DCLixStatus.info("SET", "ACLDELETED", "ACL deleted from \(name)",
                             fr: "ACL supprimée de \(name)")
        }
    }

    // MARK: -- access checking

    /// The VMS order: an ACL match wins outright; otherwise the first
    /// applicable UIC category (SYSTEM, then OWNER, then GROUP, then
    /// WORLD) decides. BYPASS / READALL / SYSPRV short-circuit it.
    public func hasAccess(_ wanted: AccessType,
                          to filespec: String,
                          userUIC: UAFRecord.UIC,
                          identifiers: [String],
                          username: String,
                          privileges: PrivilegeMask) -> Bool {
        if privileges.has(.bypass) { return true }
        if wanted == .read && privileges.has(.readall) { return true }

        let record = security(of: filespec)

        // 1. ACL -- first matching ACE decides, grant or deny.
        let held = Set(identifiers.map { $0.uppercased() } + [username.uppercased()])
        for entry in record.acl where entry.isIdentifier && held.contains(entry.identifier) {
            return entry.access.isSuperset(of: wanted)
        }

        // 2. UIC categories.
        let owner = UAFRecord.UIC.parse(record.ownerUIC) ?? UAFRecord.UIC(group: 200, member: 200)
        if privileges.has(.sysprv) || userUIC.group <= 10 {
            return record.protection.system.isSuperset(of: wanted)
        }
        if userUIC == owner {
            return record.protection.owner.isSuperset(of: wanted)
        }
        if userUIC.group == owner.group {
            return record.protection.group.isSuperset(of: wanted)
        }
        return record.protection.world.isSuperset(of: wanted)
    }

    // MARK: -- reporting

    /// `SHOW SECURITY filespec`.
    public func formatSecurity(_ filespec: String, ownerName: String) -> String {
        let record = security(of: filespec)
        let name = key(filespec)
        var report = ReportBuilder()
        report.add("\(name) \(t("security.objectclass", "object of class FILE", "objet de classe FILE"))")
        report.add("     \(t("uaf.f.owner", "Owner:", "Titulaire :")) \(record.ownerUIC) (\(ownerName))")
        report.add("     \(t("security.protection", "Protection:", "Protection :")) "
                   + "(\(record.protection.description))")
        if record.acl.isEmpty {
            report.add("     \(t("security.acl", "Access Control List:", "Liste de contrôle d'accès :")) "
                       + t("security.aclempty", "<empty>", "<vide>"))
        } else {
            report.add("     \(t("security.acl", "Access Control List:", "Liste de contrôle d'accès :"))")
            for entry in record.acl {
                report.add("        \(entry.description)")
            }
        }
        return report.text
    }

    /// Every file that has non-default security -- handy for an audit.
    public func securedFiles() -> [(name: String, security: FileSecurity)] {
        store.load()
            .map { (name: $0.key, security: $0.value) }
            .sorted { $0.name < $1.name }
    }
}
