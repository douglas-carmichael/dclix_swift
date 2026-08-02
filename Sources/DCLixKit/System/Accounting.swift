import Foundation

/// The system accounting journal -- translated from `system/accounting.py`.
///
/// VMS writes one record per process termination, batch job and print job
/// into SYS$MANAGER:ACCOUNTNG.DAT; `ACCOUNTING` then reports over it.
/// DCLix keeps a JSON-lines file; this keeps the same one-record-per-line
/// shape so the two can share a data directory.
public final class AccountingManager {

    public enum RecordType: String, Codable, Sendable {
        case process = "PROCESS"
        case login   = "LOGIN"
        case logout  = "LOGOUT"
        case batch   = "BATCH"
        case print   = "PRINT"
        case image   = "IMAGE"
    }

    public struct Record: Codable, Sendable {
        public var type: RecordType
        public var username: String
        public var account: String
        public var uic: String
        public var processID: String
        public var terminal: String
        public var node: String
        public var imageName: String?
        public var jobName: String?
        public var entryNumber: Int?
        public var startTime: Date
        public var endTime: Date
        public var cpuSeconds: Double
        public var bufferedIO: Int
        public var directIO: Int
        public var pageFaults: Int
        public var peakWorkingSet: Int
        public var peakPageFile: Int
        public var volumesMounted: Int
        public var imagesActivated: Int
        public var exitStatus: String

        public var elapsed: TimeInterval { endTime.timeIntervalSince(startTime) }

        public init(type: RecordType,
                    username: String,
                    account: String = "DEFAULT",
                    uic: String = "[200,200]",
                    processID: String,
                    terminal: String,
                    node: String,
                    imageName: String? = nil,
                    jobName: String? = nil,
                    entryNumber: Int? = nil,
                    startTime: Date,
                    endTime: Date = Date(),
                    cpuSeconds: Double = 0,
                    bufferedIO: Int = 0,
                    directIO: Int = 0,
                    pageFaults: Int = 0,
                    peakWorkingSet: Int = 1648,
                    peakPageFile: Int = 20384,
                    volumesMounted: Int = 0,
                    imagesActivated: Int = 1,
                    exitStatus: String = "%X00000001") {
            self.type = type
            self.username = username.uppercased()
            self.account = account.uppercased()
            self.uic = uic
            self.processID = processID
            self.terminal = terminal
            self.node = node.uppercased()
            self.imageName = imageName
            self.jobName = jobName
            self.entryNumber = entryNumber
            self.startTime = startTime
            self.endTime = endTime
            self.cpuSeconds = cpuSeconds
            self.bufferedIO = bufferedIO
            self.directIO = directIO
            self.pageFaults = pageFaults
            self.peakWorkingSet = peakWorkingSet
            self.peakPageFile = peakPageFile
            self.volumesMounted = volumesMounted
            self.imagesActivated = imagesActivated
            self.exitStatus = exitStatus
        }
    }

    private let url: URL
    private let lock = NSLock()
    /// Cap so a long-running simulator can't grow the journal without
    /// bound. VMS rotates ACCOUNTNG.DAT; we trim the oldest records.
    public var maximumRecords = 5_000

    public init(stateDirectory: URL) {
        self.url = stateDirectory.appendingPathComponent("ACCOUNTNG.JSONL")
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    // MARK: -- writing

    public func append(_ record: Record) {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Self.encoder.encode(record),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"

        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url, options: .atomic)
        }
        trimIfNeeded()
    }

    private func trimIfNeeded() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard lines.count > maximumRecords else { return }
        lines = Array(lines.suffix(maximumRecords))
        try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: -- reading

    public func records(since: Date? = nil,
                        username: String? = nil,
                        type: RecordType? = nil) -> [Record] {
        lock.lock(); defer { lock.unlock() }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line -> Record? in
                guard let data = line.data(using: .utf8) else { return nil }
                return try? Self.decoder.decode(Record.self, from: data)
            }
            .filter { record in
                if let since, record.endTime < since { return false }
                if let username, record.username != username.uppercased() { return false }
                if let type, record.type != type { return false }
                return true
            }
    }

    // MARK: -- reports

    /// The default `ACCOUNTING` brief listing.
    public func formatReport(since: Date? = nil,
                             username: String? = nil,
                             type: RecordType? = nil,
                             full: Bool = false,
                             node: String) -> String {
        let records = self.records(since: since, username: username, type: type)
        var report = ReportBuilder()
        report.banner(utility: "ACCOUNTING", version: "V3.4", node: node)
        report.add()

        guard !records.isEmpty else {
            report.add(DCLixStatus.info("ACCOUNTING", "NORECORDS",
                                        "no accounting records selected",
                                        fr: "aucun enregistrement de compte sélectionné").line)
            return report.text
        }

        if full {
            for record in records {
                report.add(contentsOf: Self.fullRecordLines(record))
                report.add()
            }
        } else {
            report.add(Pad.cell(t("acct.col.type", "Type", "Type"), 9) + " "
                       + Pad.cell(t("uaf.col.username", "Username", "Utilisateur"), 12) + " "
                       + Pad.cell(t("users.col.terminal", "Terminal", "Terminal"), 9) + " "
                       + Pad.cell(t("acct.col.start", "Start", "Début"), 24) + " "
                       + Pad.cell(t("acct.col.elapsed", "Elapsed", "Écoulé"), 12) + " "
                       + Pad.right("CPU", 8) + "  "
                       + t("uaf.col.status", "Status", "État"))
            report.rule(96)
            for record in records {
                report.add(Pad.cell(record.type.rawValue, 9) + " "
                           + Pad.cell(record.username, 12) + " "
                           + Pad.cell(record.terminal, 9) + " "
                           + Pad.cell(VMSTime.stamp(record.startTime), 24) + " "
                           + Pad.cell(VMSTime.delta(record.elapsed), 12) + " "
                           + Pad.right(String(format: "%.2f", record.cpuSeconds), 8) + "  "
                           + record.exitStatus)
            }
        }

        report.add()
        report.add(t("acct.totalrecords", "Total records: \(records.count)",
                     "Total des enregistrements : \(records.count)"))
        let totalCPU = records.reduce(0) { $0 + $1.cpuSeconds }
        report.add(t("acct.totalcpu", String(format: "Total CPU time: %.2f seconds", totalCPU),
                     String(format: "Temps CPU total : %.2f secondes", totalCPU)))
        return report.text
    }

    /// The `/SUMMARY=USER` cross-tab.
    public func formatSummaryByUser(since: Date? = nil, node: String) -> String {
        let records = self.records(since: since)
        var report = ReportBuilder()
        report.banner(utility: "ACCOUNTING", version: "V3.4", node: node)
        report.add()
        report.add(t("acct.summarybyuser", "Summary by user", "Synthèse par utilisateur"))
        report.add()
        report.add(Pad.cell(t("uaf.col.username", "Username", "Utilisateur"), 13) + " "
                   + Pad.right(t("acct.col.records", "Records", "Enreg."), 7) + " "
                   + Pad.cell(t("acct.col.elapsed", "Elapsed", "Écoulé"), 13) + " "
                   + Pad.right("CPU", 9) + " "
                   + Pad.right(t("acct.col.bufio", "BufIO", "E/S tamp."), 9) + " "
                   + Pad.right(t("acct.col.dirio", "DirIO", "E/S dir."), 8) + " "
                   + Pad.right(t("acct.col.faults", "Faults", "Défauts"), 8))
        report.rule(76)

        var byUser: [String: [Record]] = [:]
        for record in records { byUser[record.username, default: []].append(record) }

        for (user, userRecords) in byUser.sorted(by: { $0.key < $1.key }) {
            let elapsed = userRecords.reduce(0.0) { $0 + $1.elapsed }
            let cpu = userRecords.reduce(0.0) { $0 + $1.cpuSeconds }
            let bufferedIO = userRecords.reduce(0) { $0 + $1.bufferedIO }
            let directIO = userRecords.reduce(0) { $0 + $1.directIO }
            let faults = userRecords.reduce(0) { $0 + $1.pageFaults }
            report.add(Pad.cell(user, 13) + " "
                       + Pad.right(String(userRecords.count), 7) + " "
                       + Pad.cell(VMSTime.delta(elapsed), 13) + " "
                       + Pad.right(String(format: "%.2f", cpu), 9) + " "
                       + Pad.right(String(bufferedIO), 9) + " "
                       + Pad.right(String(directIO), 8) + " "
                       + Pad.right(String(faults), 8))
        }
        report.add()
        report.add(t("acct.usersrecords",
                     "Users: \(byUser.count)   Records: \(records.count)",
                     "Utilisateurs : \(byUser.count)   Enregistrements : \(records.count)"))
        return report.text
    }

    private static func fullRecordLines(_ record: Record) -> [String] {
        var lines: [String] = []
        lines.append("\(record.type.rawValue) \(t("acct.termination", "termination", "fin"))")
        lines.append("  \(Pad.left(t("uaf.f.username", "Username:", "Utilisateur :"), 12))"
                     + "\(Pad.left(record.username, 16))UIC: \(record.uic)")
        lines.append("  \(Pad.left(t("uaf.f.account", "Account:", "Compte :"), 12))"
                     + "\(Pad.left(record.account, 16))"
                     + "\(t("acct.f.finish", "Finish time:", "Fin :")) \(VMSTime.stamp(record.endTime))")
        lines.append("  \(Pad.left(t("acct.f.pid", "Process ID:", "ID processus :"), 14))"
                     + "\(Pad.left(record.processID, 14))"
                     + "\(t("acct.f.start", "Start time:", "Début :"))  \(VMSTime.stamp(record.startTime))")
        lines.append("  \(t("acct.f.terminal", "Terminal name:", "Nom du terminal :")) \(record.terminal)")
        if let image = record.imageName {
            lines.append("  \(t("acct.f.image", "Image name:", "Nom de l'image :")) \(image)")
        }
        if let job = record.jobName {
            lines.append("  \(t("acct.f.job", "Job name:", "Travail :")) \(Pad.left(job, 18))"
                         + "\(t("acct.f.entry", "Entry number:", "N° d'entrée :")) "
                         + "\(record.entryNumber.map(String.init) ?? "-")")
        }
        lines.append("  \(t("acct.f.node", "Node name:", "Nom du nœud :")) \(record.node)")
        lines.append("  \(Pad.left(t("acct.f.elapsed", "Elapsed time:", "Temps écoulé :"), 18))"
                     + "\(VMSTime.deltaHundredths(record.elapsed))   "
                     + "\(t("acct.f.bufio", "Buffered I/O count:", "E/S tamponnées :"))  \(record.bufferedIO)")
        lines.append("  \(Pad.left(t("acct.f.cputime", "Processor time:", "Temps processeur :"), 18))"
                     + "\(VMSTime.deltaHundredths(record.cpuSeconds))   "
                     + "\(t("acct.f.dirio", "Direct I/O count:", "E/S directes :"))    \(record.directIO)")
        lines.append("  \(Pad.left(t("acct.f.faults", "Page faults:", "Défauts de page :"), 18))"
                     + "\(Pad.left(String(record.pageFaults), 13))  "
                     + "\(t("acct.f.peakws", "Peak working set:", "Ensemble actif max :"))    \(record.peakWorkingSet)")
        lines.append("  \(Pad.left(t("acct.f.images", "Images activated:", "Images activées :"), 18))"
                     + "\(Pad.left(String(record.imagesActivated), 13))  "
                     + "\(t("acct.f.peakpgfl", "Peak page file:", "Fichier de pagination max :"))      \(record.peakPageFile)")
        lines.append("  \(t("acct.f.volumes", "Mounted volumes:", "Volumes montés :"))  \(record.volumesMounted)")
        lines.append("  \(t("acct.f.finalstatus", "Final status code:", "Code d'état final :")) \(record.exitStatus)")
        return lines
    }
}
