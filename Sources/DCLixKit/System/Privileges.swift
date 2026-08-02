import Foundation

/// The OpenVMS process-privilege set.
///
/// DCLix models four privilege vectors per account (`default_privileges`,
/// `authorized_privileges`, `base_privileges`, `forced_privileges` in
/// `uaf.py`), which is the real VMS model: AUTHORISED is what you *may*
/// enable, DEFAULT is what you get at login, BASE/FORCED are always on.
public enum Privilege: String, CaseIterable, Codable, Sendable {
    case acnt      = "ACNT"        // suppress accounting
    case allspool  = "ALLSPOOL"    // allocate spooled device
    case altpri    = "ALTPRI"      // set any priority
    case audit     = "AUDIT"       // write to the audit journal
    case bugchk    = "BUGCHK"      // make bugcheck error-log entries
    case bypass    = "BYPASS"      // bypass all protection
    case cmexec    = "CMEXEC"      // change to executive mode
    case cmkrnl    = "CMKRNL"      // change to kernel mode
    case diagnose  = "DIAGNOSE"    // diagnose devices
    case downgrade = "DOWNGRADE"   // write to a lower classification
    case exquota   = "EXQUOTA"     // exceed disk quota
    case group     = "GROUP"       // affect other processes in the group
    case grpnam    = "GRPNAM"      // insert in the group logical name table
    case grpprv    = "GRPPRV"      // group access via system protection
    case impersonate = "IMPERSONATE"
    case import_   = "IMPORT"      // mount a non-labelled tape
    case log_io    = "LOG_IO"      // logical I/O
    case mount     = "MOUNT"       // execute the mount ACP function
    case netmbx    = "NETMBX"      // create a network device
    case oper      = "OPER"        // all operator privileges
    case pfnmap    = "PFNMAP"      // map to a specific physical page
    case phy_io    = "PHY_IO"      // physical I/O
    case prmceb    = "PRMCEB"      // create permanent common event clusters
    case prmgbl    = "PRMGBL"      // create permanent global sections
    case prmmbx    = "PRMMBX"      // create permanent mailboxes
    case psswd     = "PSSWD"       // change another user's password
    case readall   = "READALL"     // read anything as the owner
    case security  = "SECURITY"    // perform security functions
    case setprv    = "SETPRV"      // enable any privilege
    case share     = "SHARE"       // assign a channel to a non-shared device
    case shmem     = "SHMEM"       // create/delete structures in memory shared
    case sysgbl    = "SYSGBL"      // create system global sections
    case syslck    = "SYSLCK"      // lock system-wide resources
    case sysnam    = "SYSNAM"      // insert in the system logical name table
    case sysprv    = "SYSPRV"      // system access via system protection
    case tmpmbx    = "TMPMBX"      // create temporary mailboxes
    case upgrade   = "UPGRADE"     // write to a higher classification
    case volpro    = "VOLPRO"      // override volume protection
    case world     = "WORLD"       // affect any process in the system

    public var name: String { rawValue }

    /// Parse a comma or plus separated privilege list, tolerating the
    /// `ALL` / `NORMAL` / `NONE` group names AUTHORIZE accepts.
    public static func parseList(_ text: String) -> Set<Privilege> {
        var result: Set<Privilege> = []
        let tokens = text
            .uppercased()
            .split(whereSeparator: { $0 == "," || $0 == "+" || $0 == " " })
            .map(String.init)
        for token in tokens {
            switch token {
            case "ALL":    result.formUnion(Privilege.allCases)
            case "NONE":   result.removeAll()
            case "NORMAL": result.formUnion(Privilege.normalSet)
            case "":       continue
            default:
                if let privilege = Privilege(rawValue: token) { result.insert(privilege) }
            }
        }
        return result
    }

    /// The privileges an ordinary interactive account carries -- what VMS
    /// hands out with `/PRIVILEGES=NORMAL`.
    public static let normalSet: Set<Privilege> = [.tmpmbx, .netmbx]

    /// The set SYSTEM gets.
    public static let allSet: Set<Privilege> = Set(Privilege.allCases)

    /// Render a set the way AUTHORIZE's `SHOW` does: sorted, wrapped into
    /// indented lines of at most `width` characters.
    public static func format(_ privileges: Set<Privilege>,
                              width: Int = 62,
                              indent: String = "  ") -> [String] {
        guard !privileges.isEmpty else {
            return [indent + DCLixStrings.t("word.none", "(none)", "(aucun)")]
        }
        if privileges == allSet { return [indent + "ALL"] }
        let names = privileges.map(\.rawValue).sorted()
        var lines: [String] = []
        var current = indent
        for name in names {
            if current.count + name.count + 1 > width {
                lines.append(current)
                current = indent
            }
            current += name + " "
        }
        if current.trimmingCharacters(in: .whitespaces).isEmpty == false { lines.append(current) }
        return lines
    }
}

/// The live privilege mask of a process: what the account authorises, and
/// which of those are currently enabled. `SET PROCESS/PRIVILEGE=` and
/// `F$SETPRV` move privileges between the two.
public struct PrivilegeMask: Sendable {
    public var authorized: Set<Privilege>
    public var enabled: Set<Privilege>

    public init(authorized: Set<Privilege>, enabled: Set<Privilege>) {
        self.authorized = authorized
        self.enabled = enabled
    }

    public func has(_ privilege: Privilege) -> Bool {
        enabled.contains(privilege) || enabled.contains(.bypass)
    }

    /// Enable privileges. Ones the account isn't authorised for are
    /// refused unless SETPRV is already enabled -- the real VMS rule.
    /// Returns the names that were refused.
    @discardableResult
    public mutating func enable(_ privileges: Set<Privilege>) -> [String] {
        var refused: [String] = []
        let mayGrantAnything = enabled.contains(.setprv)
        for privilege in privileges {
            if mayGrantAnything || authorized.contains(privilege) {
                enabled.insert(privilege)
            } else {
                refused.append(privilege.rawValue)
            }
        }
        return refused.sorted()
    }

    public mutating func disable(_ privileges: Set<Privilege>) {
        enabled.subtract(privileges)
    }
}
