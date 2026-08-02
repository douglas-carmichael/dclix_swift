import Foundation

/// Batch and print queues -- translated from `system/queue_manager.py`,
/// extended with the queue *objects* the Python only implied (it hard-
/// codes three queue names): so INITIALIZE/QUEUE, START/QUEUE and
/// STOP/QUEUE actually create and change state here.
///
/// A host may already have a `SUBMIT` verb that fabricates an entry number
/// and mails a completion notice. Pointing that at this manager gives
/// them a persistent, shared queue file: entries survive a relaunch, and
/// `SHOW QUEUE` in one window sees a job submitted from another.
public final class QueueManager {

    public enum EntryStatus: String, Codable, Sendable {
        case pending   = "PENDING"
        case executing = "RUNNING"
        case holding   = "HOLD"
        case completed = "COMPLETED"
        case failed    = "FAILED"
        case deleted   = "DELETED"

        /// What `SHOW QUEUE` prints in the status column.
        public var display: String {
            switch self {
            case .pending:   return DCLixStrings.t("queue.st.pending", "Pending", "En attente")
            case .executing: return DCLixStrings.t("queue.st.executing", "Executing", "En cours")
            case .holding:   return DCLixStrings.t("queue.st.holding", "Holding", "Retenu")
            case .completed: return DCLixStrings.t("queue.st.completed", "Completed", "Terminé")
            case .failed:    return DCLixStrings.t("queue.st.failed", "Aborted", "Abandonné")
            case .deleted:   return DCLixStrings.t("queue.st.deleted", "Deleted", "Supprimé")
            }
        }

        public var isActive: Bool {
            self == .pending || self == .executing || self == .holding
        }
    }

    public enum QueueKind: String, Codable, Sendable {
        case batch   = "BATCH"
        case printer = "PRINT"
        case generic = "GENERIC"

        public var display: String {
            switch self {
            case .batch:   return DCLixStrings.t("queue.kind.batch", "Batch", "Traitement par lots")
            case .printer: return DCLixStrings.t("queue.kind.print", "Printer", "Impression")
            case .generic: return DCLixStrings.t("queue.kind.generic", "Generic", "Générique")
            }
        }

        /// `Batch queue SYS$BATCH` in English becomes `File de traitement
        /// par lots SYS$BATCH` in French -- the noun leads and the kind
        /// follows, so the phrase has to be built per language rather than
        /// by concatenating a translated adjective in English word order.
        public var queuePhrase: String {
            switch self {
            case .batch:
                return DCLixStrings.t("queue.phrase.batch", "Batch queue",
                                      "File de traitement par lots")
            case .printer:
                return DCLixStrings.t("queue.phrase.print", "Printer queue",
                                      "File d'impression")
            case .generic:
                return DCLixStrings.t("queue.phrase.generic", "Generic queue",
                                      "File générique")
            }
        }
    }

    public struct Queue: Codable, Sendable {
        public var name: String
        public var kind: QueueKind
        public var stopped: Bool
        public var autostart: Bool
        public var jobLimit: Int
        public var device: String?
        public var onNode: String

        public init(name: String, kind: QueueKind, onNode: String,
                    stopped: Bool = false, autostart: Bool = true,
                    jobLimit: Int = 4, device: String? = nil) {
            self.name = name.uppercased()
            self.kind = kind
            self.onNode = onNode.uppercased()
            self.stopped = stopped
            self.autostart = autostart
            self.jobLimit = jobLimit
            self.device = device
        }
    }

    public struct Entry: Codable, Sendable {
        public var number: Int
        public var jobName: String
        public var queue: String
        public var file: String
        public var node: String
        public var username: String
        public var status: EntryStatus
        public var submitted: Date
        public var started: Date?
        public var completed: Date?
        public var afterTime: Date?
        public var logFile: String?
        public var outputFile: String?
        public var priority: Int
        public var parameters: [String]
        /// Set when the job ran: the text its log file holds.
        public var log: String?
        public var exitStatus: String?
    }

    struct Database: Codable {
        var nextEntry: Int = 1000
        var entries: [Int: Entry] = [:]
        var queues: [String: Queue] = [:]
    }

    private let store: JSONStore<Database>
    private let node: String

    public static let defaultQueueNames = ["SYS$BATCH", "SYS$PRINT", "SYS$GENERIC"]

    public init(stateDirectory: URL, node: String) {
        self.node = node.uppercased()
        self.store = JSONStore(url: stateDirectory.appendingPathComponent("QUEUES.JSON"),
                               default: { Database() })
        seedDefaultQueues()
    }

    private func seedDefaultQueues() {
        let node = self.node
        store.update { database in
            guard database.queues.isEmpty else { return }
            database.queues["SYS$BATCH"] = Queue(name: "SYS$BATCH", kind: .batch, onNode: node)
            database.queues["SYS$PRINT"] = Queue(name: "SYS$PRINT", kind: .printer,
                                                 onNode: node, device: "LPA0:")
            database.queues["SYS$GENERIC"] = Queue(name: "SYS$GENERIC", kind: .generic, onNode: node)
        }
    }

    // MARK: -- queues

    public func queues() -> [Queue] {
        store.load().queues.values.sorted { $0.name < $1.name }
    }

    public func queue(named name: String) -> Queue? {
        store.load().queues[name.uppercased()]
    }

    @discardableResult
    public func initializeQueue(_ name: String,
                                kind: QueueKind,
                                device: String? = nil,
                                jobLimit: Int = 4,
                                started: Bool = false) -> DCLixStatus {
        let queueName = name.uppercased()
        let node = self.node
        return store.update { database in
            let existed = database.queues[queueName] != nil
            database.queues[queueName] = Queue(name: queueName, kind: kind, onNode: node,
                                               stopped: !started, jobLimit: jobLimit,
                                               device: device)
            return existed
                ? DCLixStatus.info("JBC", "QUEREINIT", "queue \(queueName) reinitialized",
                                 fr: "file \(queueName) réinitialisée")
                : DCLixStatus.info("JBC", "QUEINIT", "queue \(queueName) initialized",
                                 fr: "file \(queueName) initialisée")
        }
    }

    @discardableResult
    public func startQueue(_ name: String) -> DCLixStatus {
        let queueName = name.uppercased()
        return store.update { database in
            guard database.queues[queueName] != nil else {
                return DCLixStatus.warning("JBC", "NOSUCHQUE", "no such queue - \(queueName)",
                                    fr: "file inexistante - \(queueName)")
            }
            database.queues[queueName]?.stopped = false
            return DCLixStatus.info("JBC", "QUESTARTED", "queue \(queueName) started",
                             fr: "file \(queueName) démarrée")
        }
    }

    @discardableResult
    public func stopQueue(_ name: String) -> DCLixStatus {
        let queueName = name.uppercased()
        return store.update { database in
            guard database.queues[queueName] != nil else {
                return DCLixStatus.warning("JBC", "NOSUCHQUE", "no such queue - \(queueName)",
                                    fr: "file inexistante - \(queueName)")
            }
            database.queues[queueName]?.stopped = true
            return DCLixStatus.info("JBC", "QUESTOPPED", "queue \(queueName) stopped",
                             fr: "file \(queueName) arrêtée")
        }
    }

    @discardableResult
    public func deleteQueue(_ name: String) -> DCLixStatus {
        let queueName = name.uppercased()
        if Self.defaultQueueNames.contains(queueName) {
            return .fatal("JBC", "PROTECTED", "cannot delete system queue \(queueName)",
                          fr: "impossible de supprimer la file système \(queueName)")
        }
        return store.update { database in
            guard database.queues.removeValue(forKey: queueName) != nil else {
                return DCLixStatus.warning("JBC", "NOSUCHQUE", "no such queue - \(queueName)",
                                    fr: "file inexistante - \(queueName)")
            }
            for (number, entry) in database.entries where entry.queue == queueName {
                database.entries[number]?.status = .deleted
            }
            return DCLixStatus.info("JBC", "QUEDELETED", "queue \(queueName) deleted",
                             fr: "file \(queueName) supprimée")
        }
    }

    // MARK: -- entries

    /// SUBMIT. Returns the assigned entry number.
    @discardableResult
    public func submit(jobName: String,
                       queue queueName: String = "SYS$BATCH",
                       file: String,
                       username: String,
                       afterTime: Date? = nil,
                       priority: Int = 100,
                       parameters: [String] = [],
                       logFile: String? = nil,
                       outputFile: String? = nil) -> (entry: Int, status: DCLixStatus) {
        let queue = queueName.uppercased()
        let node = self.node
        return store.update { database in
            guard let target = database.queues[queue] else {
                return (0, DCLixStatus.warning("JBC", "NOSUCHQUE", "no such queue - \(queue)",
                                               fr: "file inexistante - \(queue)"))
            }
            let number = database.nextEntry
            database.nextEntry += 1
            let entry = Entry(number: number,
                              jobName: jobName.uppercased(),
                              queue: queue,
                              file: file,
                              node: node,
                              username: username.uppercased(),
                              status: target.stopped ? .holding : .pending,
                              submitted: Date(),
                              started: nil,
                              completed: nil,
                              afterTime: afterTime,
                              logFile: logFile ?? "\(VMSFileSpec(file).name).LOG",
                              outputFile: outputFile,
                              priority: priority,
                              parameters: parameters,
                              log: nil,
                              exitStatus: nil)
            database.entries[number] = entry
            let status = DCLixStatus.info("JBC", "JOBQUED",
                                          "job \(entry.jobName) (queue \(queue), entry \(number)) started on \(queue)",
                                          fr: "travail \(entry.jobName) (file \(queue), entrée \(number)) lancé sur \(queue)")
            return (number, status)
        }
    }

    public func entry(_ number: Int) -> Entry? {
        store.load().entries[number]
    }

    public func entries(queue queueName: String? = nil,
                        username: String? = nil,
                        includeCompleted: Bool = false) -> [Entry] {
        store.load().entries.values
            .filter { entry in
                if entry.status == .deleted { return false }
                if let queueName, entry.queue != queueName.uppercased() { return false }
                if let username, entry.username != username.uppercased() { return false }
                if !includeCompleted && !entry.status.isActive { return false }
                return true
            }
            .sorted { $0.number < $1.number }
    }

    @discardableResult
    public func update(_ number: Int, _ mutate: @escaping (inout Entry) -> Void) -> Bool {
        store.update { database in
            guard var entry = database.entries[number] else { return false }
            mutate(&entry)
            database.entries[number] = entry
            return true
        }
    }

    @discardableResult
    public func deleteEntry(_ number: Int) -> DCLixStatus {
        store.update { database in
            guard let entry = database.entries[number] else {
                return DCLixStatus.warning("DELETE", "NOSUCHENT", "no such queue entry - \(number)",
                                    fr: "entrée de file inexistante - \(number)")
            }
            guard entry.status != .executing else {
                return DCLixStatus.fatal("DELETE", "ACTIVE", "entry \(number) is currently executing",
                                  fr: "l\u{27}entrée \(number) est en cours d\u{27}exécution")
            }
            database.entries[number]?.status = .deleted
            return DCLixStatus.info("DELETE", "DELETED", "entry \(number) deleted",
                             fr: "entrée \(number) supprimée")
        }
    }

    @discardableResult
    public func holdEntry(_ number: Int) -> DCLixStatus {
        store.update { database in
            guard let entry = database.entries[number] else {
                return DCLixStatus.error("SET", "NOSUCHENT", "no such queue entry - \(number)",
                                  fr: "entrée de file inexistante - \(number)")
            }
            guard entry.status == .pending || entry.status == .holding else {
                return DCLixStatus.fatal("SET", "INVSTATUS",
                                         "entry \(number) status is \(entry.status.rawValue)",
                                         fr: "l'entrée \(number) est à l'état \(entry.status.rawValue)")
            }
            database.entries[number]?.status = .holding
            return DCLixStatus.info("SET", "HELD", "entry \(number) held",
                             fr: "entrée \(number) retenue")
        }
    }

    @discardableResult
    public func releaseEntry(_ number: Int) -> DCLixStatus {
        store.update { database in
            guard let entry = database.entries[number] else {
                return DCLixStatus.error("SET", "NOSUCHENT", "no such queue entry - \(number)",
                                  fr: "entrée de file inexistante - \(number)")
            }
            guard entry.status == .holding else {
                return DCLixStatus.fatal("SET", "INVSTATUS", "entry \(number) is not held",
                                  fr: "l\u{27}entrée \(number) n\u{27}est pas retenue")
            }
            database.entries[number]?.status = .pending
            return DCLixStatus.info("SET", "RELEASED", "entry \(number) released",
                             fr: "entrée \(number) libérée")
        }
    }

    /// The next job the host's batch executor should run, if any. The
    /// caller (the app's SUBMIT implementation) actually executes the
    /// procedure -- this only picks it and marks it RUNNING.
    public func claimNextPendingJob() -> Entry? {
        store.update { database in
            let ready = database.entries.values
                .filter { entry in
                    guard entry.status == .pending else { return false }
                    guard let queue = database.queues[entry.queue], !queue.stopped else { return false }
                    if let after = entry.afterTime, after > Date() { return false }
                    return true
                }
                // Highest priority first, then oldest entry number.
                .sorted { $0.priority != $1.priority ? $0.priority > $1.priority : $0.number < $1.number }
            guard var next = ready.first else { return nil }
            next.status = .executing
            next.started = Date()
            database.entries[next.number] = next
            return next
        }
    }

    @discardableResult
    public func completeJob(_ number: Int, log: String, failed: Bool = false) -> Bool {
        update(number) { entry in
            entry.status = failed ? .failed : .completed
            entry.completed = Date()
            entry.log = log
            entry.exitStatus = failed ? "%X0000002C" : "%X00000001"
        }
    }

    // MARK: -- SHOW QUEUE

    /// The OpenVMS `SHOW QUEUE` report. `/ALL` includes finished jobs and
    /// `/FULL` adds the per-job detail block.
    public func formatShowQueue(_ queueName: String? = nil,
                                full: Bool = false,
                                includeCompleted: Bool = false,
                                username: String? = nil) -> String {
        let database = store.load()
        var wanted: [Queue]
        if let queueName {
            let name = queueName.uppercased()
            guard let queue = database.queues[name] else {
                return DCLixStatus.warning("SHOW", "NOSUCHQUE", "queue \(name) does not exist",
                                        fr: "la file \(name) n\u{27}existe pas").message
            }
            wanted = [queue]
        } else {
            wanted = database.queues.values.sorted { $0.name < $1.name }
        }

        var report = ReportBuilder()
        for queue in wanted {
            let jobs = entries(queue: queue.name,
                               username: username,
                               includeCompleted: includeCompleted)
            let state: String
            if queue.stopped {
                state = t("queue.state.stopped", "stopped", "arrêtée")
            } else if jobs.contains(where: { $0.status == .executing }) {
                state = t("queue.state.busy", "busy", "occupée")
            } else {
                state = t("queue.state.idle", "idle", "au repos")
            }
            let on = t("word.on", "on", "sur")
            let deviceSuffix = queue.device.map { " \(on) \($0)" } ?? ""
            report.add("\(queue.kind.queuePhrase) "
                       + "\(queue.name)\(deviceSuffix), \(state), \(on) \(queue.onNode)::")
            report.add()
            if jobs.isEmpty {
                report.add("  " + t("queue.nojobs", "(no jobs)", "(aucun travail)"))
            } else {
                for job in jobs {
                    report.add("  \(Pad.cell(job.jobName, 16)) "
                               + "\(Pad.cell(job.username, 12)) "
                               + "\(Pad.right(String(job.number), 5))   "
                               + job.status.display)
                    if full {
                        report.add("      \(t("queue.f.submitted", "Submitted", "Soumis")) "
                                   + "\(VMSTime.stamp(job.submitted))  /PRIORITY=\(job.priority)")
                        report.add("      \(t("queue.f.file", "File:", "Fichier :")) \(job.file)")
                        if let after = job.afterTime, after > Date() {
                            report.add("      \(t("queue.f.helduntil", "Held until", "Retenu jusqu'au")) "
                                       + VMSTime.stamp(after))
                        }
                        if let log = job.logFile {
                            report.add("      \(t("queue.f.log", "Log:", "Journal :")) \(log)")
                        }
                        if !job.parameters.isEmpty {
                            report.add("      \(t("queue.f.parameters", "Parameters:", "Paramètres :")) "
                                       + job.parameters.joined(separator: ", "))
                        }
                        if let completed = job.completed {
                            report.add("      \(t("queue.f.completed", "Completed", "Terminé")) "
                                       + "\(VMSTime.stamp(completed))  "
                                       + "\(t("word.status", "status", "état")) \(job.exitStatus ?? "%X00000001")")
                        }
                    }
                }
            }
            report.add()
        }
        return report.text
    }

    /// `SHOW ENTRY n` -- one job in detail.
    public func formatEntry(_ number: Int) -> String {
        guard let job = entry(number) else {
            return DCLixStatus.warning("SHOW", "NOSUCHENT", "no such queue entry - \(number)",
                                        fr: "entrée de file inexistante - \(number)").message
        }
        var report = ReportBuilder()
        report.add(Pad.cell(t("queue.col.entry", "Entry", "Entrée"), 5) + "  "
                   + Pad.cell(t("queue.col.jobname", "Jobname", "Travail"), 16) + " "
                   + Pad.cell(t("uaf.col.username", "Username", "Utilisateur"), 12) + " "
                   + Pad.cell(t("queue.col.blocks", "Blocks", "Blocs"), 6) + "  "
                   + t("uaf.col.status", "Status", "État"))
        report.rule(62)
        report.add("\(Pad.right(String(job.number), 5))  \(Pad.cell(job.jobName, 16)) "
                   + "\(Pad.cell(job.username, 12)) "
                   + "\(Pad.right(String(max(1, (job.file.count + 511) / 512)), 6))  \(job.status.display)")
        let phrase = job.queue == "SYS$PRINT"
            ? QueueKind.printer.queuePhrase
            : QueueKind.batch.queuePhrase
        report.add("       \(t("word.on", "On", "Sur")) \(phrase.lowercased()) \(job.queue)")
        report.add("       \(t("queue.f.submitted", "Submitted", "Soumis")) \(VMSTime.stamp(job.submitted))")
        if let started = job.started {
            report.add("       \(t("queue.f.started", "Started", "Démarré"))   \(VMSTime.stamp(started))")
        }
        if let completed = job.completed {
            report.add("       \(t("queue.f.completed", "Completed", "Terminé")) \(VMSTime.stamp(completed))")
        }
        report.add("       \(t("queue.f.file", "File:", "Fichier :")) \(job.file)")
        return report.text
    }
}
