import Foundation

/// Every DCLix subsystem, built once per DCL session and shared by the
/// verbs, the subshells and the DECforms panels.
///
/// Splitting this out of the facade means a host that only wants, say,
/// the queue manager can reach it directly (`dclix.services.queues`)
/// without going through the command surface.
public final class DCLixServices {

    public unowned let host: DCLixHost

    public let fileSystem: DCLixFileSystem
    public let uaf: UAFManager
    public let sysgen: SysgenParameters
    public let queues: QueueManager
    public let cluster: ClusterManager
    public let accounting: AccountingManager
    public let acl: ACLManager
    public let sessions: SessionTracker
    public let languageContext: LanguageContext

    /// The session's privilege mask, initialised from the account record
    /// and mutated by `SET PROCESS/PRIVILEGE`.
    public var privileges: PrivilegeMask

    /// The session id `SessionTracker` allocated, so the host can
    /// deregister on logout.
    public private(set) var sessionID: String = ""

    public init(host: DCLixHost) {
        self.host = host
        let state = host.dclixStateDirectory
        self.fileSystem = DCLixFileSystem(host: host)
        self.uaf = UAFManager(stateDirectory: state)
        self.sysgen = SysgenParameters(stateDirectory: state)
        self.queues = QueueManager(stateDirectory: state, node: host.dclixNodeName)
        self.cluster = ClusterManager(host: host)
        self.accounting = AccountingManager(stateDirectory: state)
        self.acl = ACLManager(stateDirectory: state)
        self.sessions = SessionTracker(stateDirectory: state)
        self.languageContext = LanguageContext(fileSystem: fileSystem, host: host)

        // An account the host runs as but that SYSUAF has never seen gets
        // a record now, so AUTHORIZE and SHOW USERS agree with the shell's
        // idea of who is logged in.
        if uaf.user(host.dclixUserName) == nil {
            uaf.createUser(host.dclixUserName,
                           privileges: [.tmpmbx, .netmbx, .oper, .group, .world])
        }
        self.privileges = uaf.privilegeMask(host.dclixUserName)

        self.sessionID = sessions.register(username: host.dclixUserName,
                                           processID: host.dclixProcessID,
                                           terminal: host.dclixTerminalName,
                                           node: host.dclixNodeName)
    }

    /// The record for whoever is driving this session.
    public var currentUser: UAFRecord? { uaf.user(host.dclixUserName) }

    /// Mark the session alive -- called from the host's `submit()`.
    public func touch(image: String? = nil) {
        sessions.touch(sessionID, image: image)
    }

    /// Write the LOGOUT accounting record and drop the session.
    public func endSession(loginTime: Date, cpuSeconds: Double = 0) {
        let record = AccountingManager.Record(
            type: .logout,
            username: host.dclixUserName,
            account: currentUser?.account ?? "DEFAULT",
            uic: currentUser?.uic.description ?? "[200,200]",
            processID: host.dclixProcessID,
            terminal: host.dclixTerminalName,
            node: host.dclixNodeName,
            startTime: loginTime,
            cpuSeconds: cpuSeconds)
        accounting.append(record)
        sessions.unregister(sessionID)
    }

    /// Write the LOGIN accounting record.
    public func beginSession() {
        let record = AccountingManager.Record(
            type: .login,
            username: host.dclixUserName,
            account: currentUser?.account ?? "DEFAULT",
            uic: currentUser?.uic.description ?? "[200,200]",
            processID: host.dclixProcessID,
            terminal: host.dclixTerminalName,
            node: host.dclixNodeName,
            startTime: Date())
        accounting.append(record)
    }
}
