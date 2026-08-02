import Foundation

/// One SYSUAF record. Field-for-field with the Python `uaf.py` user dict
/// (including the four privilege vectors, the ten PQL process quotas and
/// the eight audit flags) so a `syduaf.dat` written by either shell is
/// readable by the other.
public struct UAFRecord: Codable, Sendable {

    public struct UIC: Codable, Sendable, Equatable, CustomStringConvertible {
        public var group: Int
        public var member: Int

        public init(group: Int, member: Int) {
            self.group = group
            self.member = member
        }

        public var description: String { String(format: "[%o,%o]", group, member) }

        /// Parse `[200,201]`, `200,201` or the octal forms AUTHORIZE takes.
        public static func parse(_ text: String) -> UIC? {
            var body = text.trimmingCharacters(in: .whitespaces).uppercased()
            body = body.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let parts = body.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { return nil }
            // AUTHORIZE UICs are octal; accept decimal too so a plain
            // "[200,200]" from a script keeps working.
            let group = Int(parts[0], radix: 8) ?? Int(parts[0])
            let member = Int(parts[1], radix: 8) ?? Int(parts[1])
            guard let g = group, let m = member else { return nil }
            return UIC(group: g, member: m)
        }
    }

    public struct ProcessQuota: Codable, Sendable {
        public var wsdef: Int = 512        // working-set default (pages)
        public var wsquo: Int = 2048       // working-set quota
        public var wsextent: Int = 4096    // working-set extent
        public var biolm: Int = 100        // buffered I/O limit
        public var diolm: Int = 100        // direct I/O limit
        public var bufio: Int = 100        // buffered I/O byte count
        public var astlm: Int = 50         // AST limit
        public var enqlm: Int = 200        // enqueue limit
        public var fillm: Int = 100        // open-file limit
        public var pgflquo: Int = 20480    // paging-file quota
        public var tqelm: Int = 32         // timer-queue-entry limit
        public var prclm: Int = 8          // subprocess limit
        public var cpu: Int = 0            // CPU time limit (0 = none)

        public init() {}

        /// Set by AUTHORIZE qualifier name. Returns false for an unknown one.
        public mutating func set(_ name: String, _ value: Int) -> Bool {
            switch name.uppercased() {
            case "WSDEF":    wsdef = value
            case "WSQUO":    wsquo = value
            case "WSEXTENT": wsextent = value
            case "BIOLM":    biolm = value
            case "DIOLM":    diolm = value
            case "BUFIO", "BYTLM": bufio = value
            case "ASTLM":    astlm = value
            case "ENQLM":    enqlm = value
            case "FILLM":    fillm = value
            case "PGFLQUO":  pgflquo = value
            case "TQELM":    tqelm = value
            case "PRCLM":    prclm = value
            case "CPU", "CPUTIME": cpu = value
            default: return false
            }
            return true
        }

        public var pairs: [(String, Int)] {
            [("Maxjobs", 0), ("Fillm", fillm), ("Bytlm", bufio),
             ("Maxacctjobs", 0), ("Shrfillm", 0), ("Pbytlm", 0),
             ("Maxdetach", 0), ("BIOlm", biolm), ("JTquota", 4096),
             ("Prclm", prclm), ("DIOlm", diolm), ("WSdef", wsdef),
             ("Prio", 4), ("ASTlm", astlm), ("WSquo", wsquo),
             ("Queprio", 0), ("TQElm", tqelm), ("WSextent", wsextent),
             ("CPU", cpu), ("Enqlm", enqlm), ("Pgflquo", pgflquo)]
        }
    }

    public struct AuditFlags: Codable, Sendable {
        public var login = true
        public var logout = true
        public var loginFailure = true
        public var fileAccess = false
        public var privilege = true
        public var uafModify = true
        public var delete = false
        public var security = true

        public init() {}

        public mutating func set(_ name: String, _ value: Bool) -> Bool {
            switch name.uppercased() {
            case "LOGIN":         login = value
            case "LOGOUT":        logout = value
            case "LOGIN_FAILURE": loginFailure = value
            case "FILE_ACCESS":   fileAccess = value
            case "PRIVILEGE":     privilege = value
            case "UAF_MODIFY":    uafModify = value
            case "DELETE":        delete = value
            case "SECURITY":      security = value
            default: return false
            }
            return true
        }

        public var pairs: [(String, Bool)] {
            [("LOGIN", login), ("LOGOUT", logout), ("LOGIN_FAILURE", loginFailure),
             ("FILE_ACCESS", fileAccess), ("PRIVILEGE", privilege),
             ("UAF_MODIFY", uafModify), ("DELETE", delete), ("SECURITY", security)]
        }
    }

    public var username: String
    public var passwordHash: String?
    public var password2Hash: String?
    public var owner: String
    public var uic: UIC
    public var account: String
    public var cli: String
    public var directory: String
    public var device: String
    public var created: Date
    public var lastLogin: Date?
    public var lastNonInteractiveLogin: Date?
    public var loginCount: Int
    public var loginFailures: Int

    public var defaultPrivileges: Set<Privilege>
    public var authorizedPrivileges: Set<Privilege>
    public var basePrivileges: Set<Privilege>
    public var forcedPrivileges: Set<Privilege>
    public var rightsIdentifiers: [String]

    public var diskQuotaMB: Int
    public var maxFiles: Int?
    public var processQuota: ProcessQuota
    public var auditFlags: AuditFlags

    public var expiration: Date?
    public var inactivityDays: Int?
    /// LOCKED, DISUSER, PWD_EXPIRED, CAPTIVE, RESTRICTED, DISCTLY, ...
    public var flags: Set<String>
    /// INTERACTIVE / BATCH / NETWORK / LOCAL / DIALUP / REMOTE
    public var allowedLoginClasses: Set<String>

    public init(username: String,
                owner: String? = nil,
                uic: UIC = UIC(group: 200, member: 200),
                privileges: Set<Privilege> = Privilege.normalSet) {
        let name = username.uppercased()
        self.username = name
        self.passwordHash = nil
        self.password2Hash = nil
        self.owner = owner?.uppercased() ?? name
        self.uic = uic
        self.account = "DEFAULT"
        self.cli = "DCL"
        self.directory = "[\(name)]"
        self.device = "SYS$SYSDEVICE:"
        self.created = Date()
        self.lastLogin = nil
        self.lastNonInteractiveLogin = nil
        self.loginCount = 0
        self.loginFailures = 0
        self.defaultPrivileges = privileges
        self.authorizedPrivileges = privileges
        self.basePrivileges = []
        self.forcedPrivileges = []
        self.rightsIdentifiers = []
        self.diskQuotaMB = 50
        self.maxFiles = nil
        self.processQuota = ProcessQuota()
        self.auditFlags = AuditFlags()
        self.expiration = nil
        self.inactivityDays = nil
        self.flags = []
        self.allowedLoginClasses = ["INTERACTIVE", "BATCH", "NETWORK", "LOCAL", "DIALUP", "REMOTE"]
    }

    public var isLocked: Bool { flags.contains("LOCKED") || flags.contains("DISUSER") }
    public var isPasswordExpired: Bool {
        if flags.contains("PWD_EXPIRED") { return true }
        if let expiration, expiration < Date() { return true }
        return false
    }
}

/// SYSUAF: accounts, passwords, privileges, quotas -- translated from
/// `uaf.py`. Persisted as JSON under the host's state directory, updated
/// through `JSONStore.update` so two DCL sessions can't lose each other's
/// changes.
public final class UAFManager {

    struct Database: Codable {
        var users: [String: UAFRecord] = [:]
        /// Rights database: identifier name -> description. VMS keeps this
        /// in RIGHTSLIST.DAT; DCLix keeps it beside the UAF.
        var identifiers: [String: String] = [:]
        var groups: [String: GroupRecord] = [:]
    }

    public struct GroupRecord: Codable, Sendable {
        public var description: String
        public var members: [String]

        public init(description: String, members: [String] = []) {
            self.description = description
            self.members = members
        }
    }

    private let store: JSONStore<Database>
    /// Failed-login timestamps per user, in memory only (the Python keeps
    /// them in `self.failed_attempts` too).
    private var failedAttempts: [String: [Date]] = [:]
    private let lock = NSLock()

    public static let maxAttempts = 5
    public static let lockoutWindow: TimeInterval = 300      // 5 minutes

    public init(stateDirectory: URL) {
        let url = stateDirectory
            .appendingPathComponent("uaf", isDirectory: true)
            .appendingPathComponent("SYSUAF.JSON")
        self.store = JSONStore(url: url, default: { Database() })
        seedDefaultsIfEmpty()
    }

    private func seedDefaultsIfEmpty() {
        store.update { database in
            guard database.users.isEmpty else { return }
            // SYSTEM starts LOCKED with no password: the first login sets
            // one, exactly as the Python `_initialize_default_accounts`.
            var system = UAFRecord(username: "SYSTEM",
                                   uic: UAFRecord.UIC(group: 1, member: 4),
                                   privileges: Privilege.allSet)
            system.account = "SYSTEM"
            system.directory = "[SYSMGR]"
            system.diskQuotaMB = 1_000_000
            system.flags = ["LOCKED"]
            database.users["SYSTEM"] = system

            var field = UAFRecord(username: "FIELD",
                                  uic: UAFRecord.UIC(group: 1, member: 5),
                                  privileges: Privilege.allSet)
            field.account = "FIELD"
            field.directory = "[FIELD]"
            field.flags = ["DISUSER"]
            database.users["FIELD"] = field

            var operatorRecord = UAFRecord(username: "OPERATOR",
                                           uic: UAFRecord.UIC(group: 10, member: 1),
                                           privileges: [.tmpmbx, .netmbx, .oper, .group])
            operatorRecord.account = "OPS"
            operatorRecord.authorizedPrivileges = [.tmpmbx, .netmbx, .oper, .group, .world, .diagnose]
            database.users["OPERATOR"] = operatorRecord

            database.groups = [
                "SYSTEM": GroupRecord(description: "System group"),
                "USERS":  GroupRecord(description: "General users"),
                "ADMIN":  GroupRecord(description: "Administrators"),
            ]
            database.identifiers = [
                "SYSTEM": "System identifier",
                "USERS":  "General users group",
                "ADMIN":  "Administrators group",
            ]
        }
    }

    // MARK: -- queries

    public func user(_ username: String) -> UAFRecord? {
        store.load().users[username.uppercased()]
    }

    public func allUsers() -> [UAFRecord] {
        store.load().users.values.sorted { $0.username < $1.username }
    }

    public func identifiers() -> [String: String] { store.load().identifiers }

    public func groups() -> [String: GroupRecord] { store.load().groups }

    public func exists(_ username: String) -> Bool { user(username) != nil }

    // MARK: -- account lifecycle

    @discardableResult
    public func createUser(_ username: String,
                           password: String? = nil,
                           owner: String? = nil,
                           uic: UAFRecord.UIC? = nil,
                           account: String? = nil,
                           cli: String? = nil,
                           directory: String? = nil,
                           privileges: Set<Privilege>? = nil) -> DCLixStatus {
        let name = username.uppercased()
        guard isValidUsername(name) else {
            return .error("UAF", "INVUSER", "invalid username - \(username)",
                          fr: "nom d'utilisateur invalide - \(username)")
        }

        var hash: String?
        var flags: Set<String> = []
        if let password {
            if let complaint = Self.passwordComplaint(password) {
                return .error("UAF", "INVPASSWD", complaint)
            }
            hash = PasswordHash.make(password)
        } else {
            flags.insert("LOCKED")
        }

        return store.update { database in
            guard database.users[name] == nil else {
                return DCLixStatus.error("UAF", "USERDUPL", "user \(name) already exists",
                                  fr: "l'utilisateur \(name) existe déjà")
            }
            var record = UAFRecord(username: name,
                                   owner: owner,
                                   uic: uic ?? Self.allocateUIC(existing: database.users.values.map(\.uic)),
                                   privileges: privileges ?? Privilege.normalSet)
            record.passwordHash = hash
            record.flags = flags
            if let account { record.account = account.uppercased() }
            if let cli { record.cli = cli.uppercased() }
            if let directory { record.directory = directory }
            database.users[name] = record
            return DCLixStatus.info("UAF", "ADDMSG", "user record successfully added",
                                 fr: "enregistrement utilisateur ajouté")
        }
    }

    @discardableResult
    public func deleteUser(_ username: String) -> DCLixStatus {
        let name = username.uppercased()
        if name == "SYSTEM" {
            return .fatal("UAF", "PROTECTED", "cannot remove the SYSTEM account",
                          fr: "impossible de supprimer le compte SYSTEM")
        }
        return store.update { database in
            guard database.users.removeValue(forKey: name) != nil else {
                return DCLixStatus.warning("UAF", "NOSUCHNAM", "no such user - \(name)",
                                    fr: "utilisateur inexistant - \(name)")
            }
            for key in database.groups.keys {
                database.groups[key]?.members.removeAll { $0 == name }
            }
            return DCLixStatus.info("UAF", "REMMSG", "record removed from SYSUAF.DAT",
                                 fr: "enregistrement retiré de SYSUAF.DAT")
        }
    }

    /// The `modify_user(username, field, value)` surface, one field at a
    /// time, returning the status DCL prints.
    @discardableResult
    public func modify(_ username: String, field rawField: String, value: String) -> DCLixStatus {
        let name = username.uppercased()
        let field = rawField.uppercased()

        // Hash outside the transaction: PBKDF2 is deliberately slow and
        // shouldn't be holding the SYSUAF lock.
        var newHash: String?
        if field == "PASSWORD" || field == "PASSWORD2" {
            if let complaint = Self.passwordComplaint(value) {
                return .error("UAF", "INVPASSWD", complaint)
            }
            newHash = PasswordHash.make(value)
        }

        return store.update { database in
            guard var record = database.users[name] else {
                return DCLixStatus.warning("UAF", "NOSUCHNAM", "no such user - \(name)",
                                    fr: "utilisateur inexistant - \(name)")
            }
            defer { database.users[name] = record }

            switch field {
            case "PASSWORD":
                record.passwordHash = newHash
                record.flags.remove("LOCKED")
                record.flags.remove("PWD_EXPIRED")
                record.expiration = nil
            case "PASSWORD2":
                record.password2Hash = newHash
            case "EXPIRE":
                record.flags.insert("PWD_EXPIRED")
            case "INACTIVITY_DAYS":
                guard let days = Int(value) else {
                    return DCLixStatus.error("UAF", "BADVALUE", "INACTIVITY_DAYS must be an integer",
                                      fr: "INACTIVITY_DAYS doit être un entier")
                }
                record.inactivityDays = days
            case "PRIVILEGES", "DEFPRIV":
                record.defaultPrivileges = Privilege.parseList(value)
                record.authorizedPrivileges.formUnion(record.defaultPrivileges)
            case "AUTHPRIV":
                record.authorizedPrivileges = Privilege.parseList(value)
            case "BASEPRIV":
                record.basePrivileges = Privilege.parseList(value)
            case "FORCEDPRIV":
                record.forcedPrivileges = Privilege.parseList(value)
            case "IDENTIFIER", "RIGHTS_IDENTIFIER":
                let added = value.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
                    .filter { !$0.isEmpty }
                record.rightsIdentifiers = Array(Set(record.rightsIdentifiers).union(added)).sorted()
            case "NOIDENTIFIER", "NORIGHTS_IDENTIFIER":
                let removed = Set(value.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).uppercased() })
                record.rightsIdentifiers.removeAll { removed.contains($0) }
            case "FLAGS":
                record.flags = Set(value.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
                    .filter { !$0.isEmpty })
            case "NOFLAGS":
                let removed = Set(value.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).uppercased() })
                record.flags.subtract(removed)
            case "UIC":
                guard let uic = UAFRecord.UIC.parse(value) else {
                    return DCLixStatus.error("UAF", "BADVALUE", "invalid UIC format: \(value)",
                                      fr: "format UIC invalide : \(value)")
                }
                record.uic = uic
            case "ACCOUNT":   record.account = value.uppercased()
            case "CLI":       record.cli = value.uppercased()
            case "DIRECTORY": record.directory = value
            case "DEVICE":    record.device = value.uppercased()
            case "OWNER":     record.owner = value.uppercased()
            case "DISK", "DISKQUOTA", "QUOTA", "DISK_MB":
                guard let megabytes = Int(value), megabytes >= 0 else {
                    return DCLixStatus.error("UAF", "INVVAL", "invalid disk quota value: \(value)",
                                      fr: "quota disque invalide : \(value)")
                }
                record.diskQuotaMB = megabytes
            case "FILES", "MAX_FILES":
                guard let files = Int(value), files >= 0 else {
                    return DCLixStatus.error("UAF", "INVVAL", "invalid file quota value: \(value)",
                                      fr: "quota fichiers invalide : \(value)")
                }
                record.maxFiles = files
            default:
                // Process quotas, then audit flags, then give up.
                if let number = Int(value), record.processQuota.set(field, number) { break }
                if field.hasPrefix("AUDIT_") {
                    let flag = String(field.dropFirst("AUDIT_".count))
                    let enabled = !["0", "FALSE", "NO", "OFF"].contains(value.uppercased())
                    guard record.auditFlags.set(flag, enabled) else {
                        return DCLixStatus.invalidQualifier("UAF", field)
                    }
                    break
                }
                return DCLixStatus.invalidQualifier("UAF", field)
            }
            return DCLixStatus.info("UAF", "MDFYMSG", "user record(s) updated",
                             fr: "enregistrement(s) utilisateur mis à jour")
        }
    }

    // MARK: -- authentication

    public enum AuthenticationResult: Equatable {
        case success
        case invalidCredentials
        case accountLocked
        case passwordExpired
        /// Rate-limited; the payload is seconds remaining.
        case tooManyFailures(retryAfter: Int)
        /// The account has no password yet: the caller must set one (this
        /// is how the Python shell bootstraps the SYSTEM account).
        case mustSetPassword
    }

    public func authenticate(username: String, password: String) -> AuthenticationResult {
        let name = username.uppercased()

        if case let .limited(seconds) = rateLimitState(for: name) {
            return .tooManyFailures(retryAfter: seconds)
        }

        guard let record = user(name) else {
            recordFailure(name)
            return .invalidCredentials
        }

        if record.flags.contains("DISUSER") { return .accountLocked }

        // Inactivity auto-disable, matching `_is_inactive_and_disable`.
        if let days = record.inactivityDays, let lastLogin = record.lastLogin,
           Date().timeIntervalSince(lastLogin) > Double(days) * 86_400 {
            _ = modify(name, field: "FLAGS", value: "DISUSER")
            return .accountLocked
        }

        // LOCKED with no hash means "password not yet set".
        if record.passwordHash == nil {
            return record.isLocked ? .mustSetPassword : .invalidCredentials
        }
        if record.isLocked { return .accountLocked }

        guard PasswordHash.verify(password, against: record.passwordHash!) else {
            recordFailure(name)
            return .invalidCredentials
        }

        clearFailures(name)
        if PasswordHash.needsUpgrade(record.passwordHash!) {
            _ = modify(name, field: "PASSWORD", value: password)
        }
        if record.isPasswordExpired { return .passwordExpired }
        recordSuccessfulLogin(name)
        return .success
    }

    /// Verify the secondary password, when the account has one.
    public func verifySecondaryPassword(username: String, password: String) -> Bool {
        guard let record = user(username), let hash = record.password2Hash else { return true }
        return PasswordHash.verify(password, against: hash)
    }

    public func recordSuccessfulLogin(_ username: String) {
        let name = username.uppercased()
        store.update { database in
            guard var record = database.users[name] else { return }
            record.lastLogin = Date()
            record.loginCount += 1
            record.loginFailures = 0
            database.users[name] = record
        }
    }

    // MARK: -- rate limiting (translated from check_rate_limit)

    private enum RateLimit { case allowed, limited(Int) }

    private func rateLimitState(for username: String) -> RateLimit {
        lock.lock(); defer { lock.unlock() }
        let cutoff = Date().addingTimeInterval(-Self.lockoutWindow)
        let attempts = (failedAttempts[username] ?? []).filter { $0 > cutoff }
        failedAttempts[username] = attempts
        guard attempts.count >= Self.maxAttempts, let oldest = attempts.first else {
            return .allowed
        }
        let remaining = Int(Self.lockoutWindow - Date().timeIntervalSince(oldest))
        return .limited(max(1, remaining))
    }

    private func recordFailure(_ username: String) {
        lock.lock()
        failedAttempts[username, default: []].append(Date())
        lock.unlock()
        store.update { database in
            database.users[username]?.loginFailures += 1
        }
    }

    private func clearFailures(_ username: String) {
        lock.lock(); defer { lock.unlock() }
        failedAttempts[username] = nil
    }

    // MARK: -- privileges and identifiers

    /// The privileges in force after login: DEFAULT plus BASE plus FORCED.
    public func activePrivileges(_ username: String) -> Set<Privilege> {
        guard let record = user(username) else { return [] }
        return record.defaultPrivileges
            .union(record.basePrivileges)
            .union(record.forcedPrivileges)
    }

    public func privilegeMask(_ username: String) -> PrivilegeMask {
        guard let record = user(username) else {
            return PrivilegeMask(authorized: [], enabled: [])
        }
        return PrivilegeMask(
            authorized: record.authorizedPrivileges.union(record.defaultPrivileges),
            enabled: activePrivileges(username))
    }

    @discardableResult
    public func addIdentifier(_ name: String, description: String) -> DCLixStatus {
        let identifier = name.uppercased()
        return store.update { database in
            guard database.identifiers[identifier] == nil else {
                return DCLixStatus.warning("UAF", "DUPIDENT", "identifier \(identifier) already exists",
                                       fr: "l'identificateur \(identifier) existe déjà")
            }
            database.identifiers[identifier] = description
            return DCLixStatus.info("UAF", "RDBADDMSG",
                                    "identifier \(identifier) value \(Self.identifierValue(identifier)) added to rights database",
                                    fr: "identificateur \(identifier) valeur \(Self.identifierValue(identifier)) ajouté à la base des droits")
        }
    }

    @discardableResult
    public func removeIdentifier(_ name: String) -> DCLixStatus {
        let identifier = name.uppercased()
        if ["SYSTEM", "USERS", "ADMIN"].contains(identifier) {
            return .fatal("UAF", "PROTECTED", "cannot remove system identifier \(identifier)",
                          fr: "impossible de supprimer l'identificateur système \(identifier)")
        }
        return store.update { database in
            guard database.identifiers.removeValue(forKey: identifier) != nil else {
                return DCLixStatus.warning("UAF", "NOSUCHID", "identifier \(identifier) not found",
                                       fr: "identificateur \(identifier) introuvable")
            }
            let holders = database.users.values.filter { $0.rightsIdentifiers.contains(identifier) }
            if !holders.isEmpty {
                database.identifiers[identifier] = ""   // put it back
                return DCLixStatus.fatal("UAF", "INUSE",
                                         "identifier \(identifier) is held by \(holders.count) user(s) - REVOKE first",
                                         fr: "identificateur \(identifier) détenu par \(holders.count) utilisateur(s) - REVOKE d'abord")
            }
            return DCLixStatus.info("UAF", "RDBDELMSG",
                                    "identifier \(identifier) removed from rights database",
                                    fr: "identificateur \(identifier) retiré de la base des droits")
        }
    }

    @discardableResult
    public func grantIdentifier(_ name: String, to username: String) -> DCLixStatus {
        let identifier = name.uppercased()
        let user = username.uppercased()
        return store.update { database in
            guard database.identifiers[identifier] != nil else {
                return DCLixStatus.warning("UAF", "NOSUCHID",
                                           "identifier \(identifier) not found - create with ADD/IDENTIFIER first",
                                           fr: "identificateur \(identifier) introuvable - créez-le avec ADD/IDENTIFIER")
            }
            guard var record = database.users[user] else {
                return DCLixStatus.warning("UAF", "NOSUCHNAM", "no such user - \(user)",
                                           fr: "utilisateur inexistant - \(user)")
            }
            guard !record.rightsIdentifiers.contains(identifier) else {
                return DCLixStatus.warning("UAF", "ALREADYHELD", "\(user) already holds \(identifier)",
                                          fr: "\(user) détient déjà \(identifier)")
            }
            record.rightsIdentifiers.append(identifier)
            record.rightsIdentifiers.sort()
            database.users[user] = record
            return DCLixStatus.info("UAF", "GRANTED", "identifier \(identifier) granted to \(user)",
                             fr: "identificateur \(identifier) accordé à \(user)")
        }
    }

    @discardableResult
    public func revokeIdentifier(_ name: String, from username: String) -> DCLixStatus {
        let identifier = name.uppercased()
        let user = username.uppercased()
        return store.update { database in
            guard var record = database.users[user],
                  record.rightsIdentifiers.contains(identifier) else {
                return DCLixStatus.warning("UAF", "NOTHELD", "\(user) does not hold \(identifier)",
                                           fr: "\(user) ne détient pas \(identifier)")
            }
            record.rightsIdentifiers.removeAll { $0 == identifier }
            database.users[user] = record
            return DCLixStatus.info("UAF", "REVOKED", "identifier \(identifier) revoked from \(user)",
                             fr: "identificateur \(identifier) retiré à \(user)")
        }
    }

    // MARK: -- groups

    @discardableResult
    public func addGroup(_ name: String, description: String) -> DCLixStatus {
        let group = name.uppercased()
        return store.update { database in
            guard database.groups[group] == nil else {
                return DCLixStatus.warning("UAF", "DUPSYSID", "group \(group) already exists",
                                       fr: "le groupe \(group) existe déjà")
            }
            database.groups[group] = GroupRecord(description: description)
            database.identifiers[group] = description
            return DCLixStatus.info("UAF", "GRPADD", "group \(group) added",
                             fr: "groupe \(group) ajouté")
        }
    }

    @discardableResult
    public func removeGroup(_ name: String) -> DCLixStatus {
        let group = name.uppercased()
        if ["SYSTEM", "USERS", "ADMIN"].contains(group) {
            return .fatal("UAF", "PROTECTED", "cannot remove system group \(group)",
                          fr: "impossible de supprimer le groupe système \(group)")
        }
        return store.update { database in
            guard let record = database.groups[group] else {
                return DCLixStatus.warning("UAF", "NOSUCHNAM", "no such group - \(group)",
                                           fr: "groupe inexistant - \(group)")
            }
            guard record.members.isEmpty else {
                return DCLixStatus.fatal("UAF", "HASMEMBERS",
                                         "group \(group) has \(record.members.count) member(s) - remove them first",
                                         fr: "le groupe \(group) compte \(record.members.count) membre(s) - retirez-les d'abord")
            }
            database.groups.removeValue(forKey: group)
            database.identifiers.removeValue(forKey: group)
            return DCLixStatus.info("UAF", "REMMSG", "group \(group) removed",
                             fr: "groupe \(group) supprimé")
        }
    }

    @discardableResult
    public func modifyGroup(_ name: String, description: String) -> DCLixStatus {
        let group = name.uppercased()
        return store.update { database in
            guard database.groups[group] != nil else {
                return DCLixStatus.warning("UAF", "NOSUCHNAM", "no such group - \(group)",
                                           fr: "groupe inexistant - \(group)")
            }
            database.groups[group]?.description = description
            database.identifiers[group] = description
            return DCLixStatus.info("UAF", "MDFYMSG", "group \(group) modified",
                             fr: "groupe \(group) modifié")
        }
    }

    // MARK: -- rendering

    /// The multi-line record AUTHORIZE `SHOW username` prints. Laid out
    /// like the real utility rather than the Python's flat list, since
    /// a VMS operator terminal is 132 columns and this is what an operator
    /// expects to see.
    public func formatUser(_ username: String) -> String {
        let name = username.uppercased()
        guard let record = user(name) else {
            return DCLixStatus.warning("UAF", "NOSUCHNAM", "no such user - \(name)",
                                    fr: "utilisateur inexistant - \(name)").message
        }

        var report = ReportBuilder()
        let none = t("word.none", "(none)", "(aucun)")
        report.add("\(Pad.left(t("uaf.f.username", "Username:", "Utilisateur :"), 10))"
                   + "\(Pad.left(record.username, 22))"
                   + "\(t("uaf.f.owner", "Owner:", "Titulaire :")) \(record.owner)")
        report.add("\(Pad.left(t("uaf.f.account", "Account:", "Compte :"), 10))"
                   + "\(Pad.left(record.account, 22))"
                   + "\(t("uaf.f.uic", "UIC:", "UIC :")) \(record.uic) ([\(record.owner)])")
        report.add("\(Pad.left(t("uaf.f.cli", "CLI:", "CLI :"), 10))"
                   + "\(Pad.left(record.cli, 22))"
                   + "\(t("uaf.f.tables", "Tables:", "Tables :")) DCLTABLES")
        report.add("\(Pad.left(t("uaf.f.default", "Default:", "Défaut :"), 10))\(record.device)\(record.directory)")
        report.add("\(Pad.left(t("uaf.f.lgicmd", "LGICMD:", "LGICMD :"), 10))LOGIN.COM")
        report.add("\(Pad.left(t("uaf.f.flags", "Flags:", "Indicateurs :"), 10))"
                   + (record.flags.isEmpty ? none : record.flags.sorted().joined(separator: " ")))
        report.add(t("uaf.f.primary", "Primary days:   Mon Tue Wed Thu Fri",
                     "Jours principaux :  lun mar mer jeu ven"))
        report.add(t("uaf.f.secondary", "Secondary days:                     Sat Sun",
                     "Jours secondaires :                     sam dim"))
        report.add(t("uaf.f.norestrict", "No access restrictions", "Aucune restriction d'accès"))
        report.add("\(t("uaf.f.expiration", "Expiration:", "Expiration :")) "
                   + "\(record.expiration.map(VMSTime.stamp) ?? none)"
                   + "    \(t("uaf.f.pwdmin", "Pwdminimum:", "Long. mini :"))  8   "
                   + "\(t("uaf.f.loginfails", "Login Fails:", "Échecs :")) \(record.loginFailures)")
        report.add("\(t("uaf.f.pwdlife", "Pwdlifetime:", "Durée mot de passe :")) 90 00:00        "
                   + "\(t("uaf.f.pwdchange", "Pwdchange:", "Dernier changement :")) "
                   + (record.lastLogin.map(VMSTime.day) ?? t("uaf.f.preexpired", "(pre-expired)", "(pré-expiré)")))
        report.add("\(t("uaf.f.lastlogin", "Last Login:", "Dernière connexion :"))  "
                   + "\(record.lastLogin.map(VMSTime.stamp) ?? none) "
                   + "(\(t("uaf.f.interactive", "interactive", "interactive"))), "
                   + "\(record.lastNonInteractiveLogin.map(VMSTime.stamp) ?? none) "
                   + "(\(t("uaf.f.noninteractive", "non-interactive", "non interactive")))")
        report.add("Maxjobs:         0  Fillm:     \(Pad.right(String(record.processQuota.fillm), 5))"
                   + "  Bytlm:        \(record.processQuota.bufio)")
        report.add("Maxacctjobs:     0  Shrfillm:      0  Pbytlm:             0")
        report.add("Maxdetach:       0  BIOlm:     \(Pad.right(String(record.processQuota.biolm), 5))"
                   + "  JTquota:         4096")
        report.add("Prclm:     \(Pad.right(String(record.processQuota.prclm), 7))  DIOlm:     "
                   + "\(Pad.right(String(record.processQuota.diolm), 5))  WSdef:      \(record.processQuota.wsdef)")
        report.add("Prio:            4  ASTlm:     \(Pad.right(String(record.processQuota.astlm), 5))"
                   + "  WSquo:      \(record.processQuota.wsquo)")
        report.add("Queprio:         0  TQElm:     \(Pad.right(String(record.processQuota.tqelm), 5))"
                   + "  WSextent:   \(record.processQuota.wsextent)")
        report.add("CPU:        \(record.processQuota.cpu == 0 ? none : String(record.processQuota.cpu))"
                   + "      Enqlm:     \(Pad.right(String(record.processQuota.enqlm), 5))"
                   + "  Pgflquo:    \(record.processQuota.pgflquo)")
        report.add("\(t("uaf.f.diskquota", "Disk quota:", "Quota disque :"))  \(record.diskQuotaMB) MB"
                   + (record.maxFiles.map { "     \(t("uaf.f.maxfiles", "Max files:", "Fichiers max :")) \($0)" } ?? ""))
        report.add("\(t("uaf.f.logincount", "Login count:", "Nombre de connexions :")) \(record.loginCount)"
                   + (record.inactivityDays.map {
                       "        \(t("uaf.f.inactivity", "Inactivity:", "Inactivité :")) \($0) "
                       + t("word.days", "days", "jours") } ?? ""))
        report.add(t("uaf.f.authpriv", "Authorized Privileges:", "Privilèges autorisés :"))
        report.add(contentsOf: Privilege.format(record.authorizedPrivileges))
        report.add(t("uaf.f.defpriv", "Default Privileges:", "Privilèges par défaut :"))
        report.add(contentsOf: Privilege.format(record.defaultPrivileges))
        if !record.rightsIdentifiers.isEmpty {
            report.add(t("uaf.f.identifiers", "Identifiers:", "Identificateurs :"))
            report.add("  " + record.rightsIdentifiers.joined(separator: " "))
        }
        let enabled = record.auditFlags.pairs.filter(\.1).map(\.0)
        let disabled = record.auditFlags.pairs.filter { !$0.1 }.map(\.0)
        if !enabled.isEmpty {
            report.add(t("uaf.f.auditon", "Audit enabled:  ", "Audit activé :   ") + enabled.joined(separator: " "))
        }
        if !disabled.isEmpty {
            report.add(t("uaf.f.auditoff", "Audit disabled: ", "Audit désactivé : ") + disabled.joined(separator: " "))
        }
        return report.text
    }

    /// The `LIST` table.
    public func formatUserList() -> String {
        let users = allUsers()
        var report = ReportBuilder()
        report.add(Pad.cell(t("uaf.col.owner", "Owner", "Titulaire"), 18) + " "
                   + Pad.cell(t("uaf.col.username", "Username", "Utilisateur"), 16) + " "
                   + Pad.cell("UIC", 10) + " "
                   + Pad.cell(t("uaf.col.account", "Account", "Compte"), 9) + " "
                   + Pad.cell(t("uaf.col.privs", "Privs", "Privil."), 7) + " "
                   + t("uaf.col.status", "Status", "État"))
        report.rule(76)
        if users.isEmpty {
            report.add(t("uaf.norecords", "(no records)", "(aucun enregistrement)"))
        } else {
            for record in users {
                let status = record.isLocked
                    ? t("uaf.status.locked", "LOCKED", "VERROU")
                    : (record.isPasswordExpired
                       ? t("uaf.status.pwdexp", "PWD EXP", "MDP EXP")
                       : t("uaf.status.active", "ACTIVE", "ACTIF"))
                let privileges = record.defaultPrivileges == Privilege.allSet
                    ? "ALL" : String(record.defaultPrivileges.count)
                report.add(Pad.cell(record.owner, 18) + " "
                           + Pad.cell(record.username, 16) + " "
                           + Pad.cell(record.uic.description, 10) + " "
                           + Pad.cell(record.account, 9) + " "
                           + Pad.cell(privileges, 7) + " "
                           + status)
            }
        }
        report.add()
        report.add(t("uaf.total", "Total: \(users.count) record(s)",
                     "Total : \(users.count) enregistrement(s)"))
        return report.text
    }

    // MARK: -- helpers

    /// Password rules, translated from `validate_password_complexity`.
    /// Returns nil when acceptable, else the complaint text.
    public static func passwordComplaint(_ password: String) -> String? {
        if password.isEmpty { return t("uaf.pwd.empty", "password cannot be empty", "le mot de passe ne peut pas être vide") }
        if password.count < 8 { return t("uaf.pwd.short", "password must be at least 8 characters long", "le mot de passe doit compter au moins 8 caractères") }
        if password.count > 128 { return t("uaf.pwd.long", "password must be no more than 128 characters", "le mot de passe ne doit pas dépasser 128 caractères") }
        let common: Set<String> = ["password", "12345678", "qwerty", "abc123", "password1",
                                   "welcome", "admin", "letmein", "monkey", "dragon"]
        if common.contains(password.lowercased()) {
            return t("uaf.pwd.common", "password is too common, please choose a stronger one",
                     "mot de passe trop courant, choisissez-en un plus robuste")
        }
        return nil
    }

    /// VMS usernames: 1-12 characters, alphanumerics plus `$` and `_`.
    public func isValidUsername(_ name: String) -> Bool {
        guard (1...12).contains(name.count) else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "$" || $0 == "_" }
    }

    /// Deterministic rights-database identifier value. (The Python uses
    /// `hash()`, which is salted per interpreter run and therefore
    /// changes between sessions -- a bug this translation fixes.)
    public static func identifierValue(_ name: String) -> String {
        let digest = SHA256.hexDigest(name.uppercased()).prefix(8)
        return "%X8001\(digest.uppercased().prefix(4))"
    }

    private static func allocateUIC(existing: [UAFRecord.UIC]) -> UAFRecord.UIC {
        let used = Set(existing.filter { $0.group == 200 }.map(\.member))
        var member = 201
        while used.contains(member) && member < 32_768 { member += 1 }
        return UAFRecord.UIC(group: 200, member: member)
    }
}
