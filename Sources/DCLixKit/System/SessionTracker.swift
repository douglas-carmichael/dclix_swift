import Foundation

/// Interactive sessions across every DCL window, telnet connection and
/// (with a shared state directory) every process on the machine --
/// translated from `session_tracker.py`.
///
/// `SHOW USERS` in either app currently lists only the sessions that one
/// process knows about. Registering here makes the list system-wide, the
/// way it is on a real node, and gives `REPLY/ALL` somewhere to look.
public final class SessionTracker {

    public struct Session: Codable, Sendable {
        public var id: String
        public var username: String
        public var processID: String
        public var terminal: String
        public var node: String
        public var loginTime: Date
        public var lastActivity: Date
        public var processName: String
        public var image: String?
        /// The OS process that owns it, so a stale entry left by a crash
        /// can be reaped.
        public var ownerPID: Int32

        public var idle: TimeInterval { Date().timeIntervalSince(lastActivity) }
        public var connectTime: TimeInterval { Date().timeIntervalSince(loginTime) }
    }

    struct Database: Codable {
        var sessions: [String: Session] = [:]
    }

    private let store: JSONStore<Database>
    /// Sessions untouched for this long are considered dead and pruned.
    public var staleAfter: TimeInterval = 3_600

    public init(stateDirectory: URL) {
        self.store = JSONStore(url: stateDirectory
                                    .appendingPathComponent("sessions", isDirectory: true)
                                    .appendingPathComponent("ACTIVE_SESSIONS.JSON"),
                               default: { Database() })
    }

    // MARK: -- registration

    /// Register (or refresh) the calling session. Returns its id.
    @discardableResult
    public func register(username: String,
                         processID: String,
                         terminal: String,
                         node: String,
                         processName: String? = nil) -> String {
        let id = "\(node.uppercased())_\(terminal.uppercased())_\(processID)"
        let now = Date()
        let pid = ProcessInfo.processInfo.processIdentifier
        let name = processName ?? username.uppercased()
        store.update { database in
            if var existing = database.sessions[id] {
                existing.lastActivity = now
                database.sessions[id] = existing
            } else {
                database.sessions[id] = Session(id: id,
                                                username: username.uppercased(),
                                                processID: processID,
                                                terminal: terminal.uppercased(),
                                                node: node.uppercased(),
                                                loginTime: now,
                                                lastActivity: now,
                                                processName: name,
                                                image: nil,
                                                ownerPID: pid)
            }
            Self.prune(&database, staleAfter: self.staleAfter)
        }
        return id
    }

    public func touch(_ id: String, image: String? = nil) {
        store.update { database in
            guard var session = database.sessions[id] else { return }
            session.lastActivity = Date()
            if let image { session.image = image }
            database.sessions[id] = session
        }
    }

    public func unregister(_ id: String) {
        store.update { database in
            database.sessions.removeValue(forKey: id)
        }
    }

    /// Drop every session this OS process owns -- called on app quit so a
    /// crash doesn't leave phantom users in `SHOW USERS`.
    public func unregisterOwnedSessions() {
        let pid = ProcessInfo.processInfo.processIdentifier
        store.update { database in
            for (id, session) in database.sessions where session.ownerPID == pid {
                database.sessions.removeValue(forKey: id)
            }
        }
    }

    private static func prune(_ database: inout Database, staleAfter: TimeInterval) {
        let cutoff = Date().addingTimeInterval(-staleAfter)
        for (id, session) in database.sessions where session.lastActivity < cutoff {
            database.sessions.removeValue(forKey: id)
        }
    }

    // MARK: -- queries

    public func sessions() -> [Session] {
        store.load().sessions.values
            .sorted { ($0.username, $0.terminal) < ($1.username, $1.terminal) }
    }

    public func sessions(for username: String) -> [Session] {
        sessions().filter { $0.username == username.uppercased() }
    }

    public var interactiveCount: Int { sessions().count }

    // MARK: -- reporting

    /// `SHOW USERS`.
    ///
    /// The authentic VSI layout -- `OpenVMS User Processes at <time>`, the
    /// user / process totals, then Username / Process Name / PID /
    /// Terminal. A host's own SHOW USERS prints exactly this shape, so a
    /// session that falls through to DCLix looks identical.
    public func formatShowUsers(node: String, username filter: String? = nil) -> String {
        var list = sessions()
        if let filter { list = list.filter { $0.username == filter.uppercased() } }

        var report = ReportBuilder()
        report.add()
        report.add("       " + t("users.vsi.title", "OpenVMS User Processes at",
                                 "Processus utilisateur OpenVMS au")
                   + " \(VMSTime.absolute(Date()))")
        report.add("       " + t("users.vsi.totals",
                                 "Total number of users = \(list.count), "
                                 + "number of processes = \(list.count)",
                                 "Nombre total d'utilisateurs = \(list.count), "
                                 + "nombre de processus = \(list.count)"))
        report.add()
        report.add("  " + Pad.cell(t("uaf.col.username", "Username", "Utilisateur"), 12) + " "
                   + Pad.cell(t("users.col.process", "Process Name", "Nom du processus"), 20) + " "
                   + Pad.cell("PID", 8) + " "
                   + t("users.col.terminal", "Terminal", "Terminal"))
        for session in list {
            report.add("  " + Pad.cell(session.username, 12) + " "
                       + Pad.cell(session.processName, 20) + " "
                       + Pad.cell(session.processID, 8) + " "
                       + session.terminal)
        }
        if list.isEmpty {
            report.add("  " + t("users.none", "(no interactive users)",
                                "(aucun utilisateur interactif)"))
        }
        return report.text
    }

    /// The per-session detail `SHOW USERS/FULL` adds.
    public func formatShowUsersFull(node: String) -> String {
        var report = ReportBuilder()
        report.add("      \(node.uppercased())    -- "
                   + t("users.title", "Interactive Users", "Utilisateurs interactifs") + " --")
        report.add("            \(VMSTime.stamp(Date()))")
        report.add()
        for session in sessions() {
            report.add("\(session.username) \(session.terminal)")
            report.add("     PID: \(session.processID)   "
                       + "\(t("users.f.process", "Process name:", "Nom du processus :")) \(session.processName)")
            report.add("     \(t("users.f.login", "Login:", "Connexion :")) "
                       + "\(VMSTime.stamp(session.loginTime))"
                       + "   \(t("users.f.connect", "Connect:", "Durée :")) "
                       + "\(VMSTime.delta(session.connectTime))"
                       + "   \(t("users.f.idle", "Idle:", "Inactif :")) \(VMSTime.delta(session.idle))")
            if let image = session.image {
                report.add("     \(t("users.f.image", "Image:", "Image :")) \(image)")
            }
            report.add()
        }
        if sessions().isEmpty {
            report.add("     " + t("users.none", "(no interactive users)",
                                   "(aucun utilisateur interactif)"))
        }
        return report.text
    }
}
