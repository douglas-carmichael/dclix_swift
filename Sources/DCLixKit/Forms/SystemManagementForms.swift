import Foundation

/// The DECforms front end to the system-management utilities.
///
/// `SYSMAN`, `AUTHORIZE` and friends still have their line-mode `SYSMAN>`
/// / `UAF>` subshells -- that is what a real OpenVMS system manager
/// types, and command procedures depend on it. But the *interactive*
/// entry point matches the rest of the shell: a DECforms selector, in the
/// same 78-column frame with the same reverse-video title bar, cursor
/// bar and navigation keys as the engine's `DIAGNOSE` menu and
/// `RUN LRU_DIR` catalogue.
///
/// A real VMS shop did exactly this: FMS/DECforms panels layered over the
/// character-cell utilities so operators didn't have to remember the
/// AUTHORIZE qualifier set.
public final class SystemManagementMenu: DECFormsScreen {

    public struct Entry {
        let image: String
        let description: String
        let make: () -> DECFormsScreen
    }

    public let formTitle: String
    private let subtitle: String
    private let copyright: String
    private let navigation: String
    private let entries: [Entry]
    private var selection = 0
    private var child: DECFormsScreen?

    public init(host: DCLixHost, services: DCLixServices) {
        self.formTitle = t("sysmgmt.suite", "SYSTEM MANAGEMENT UTILITIES", "UTILITAIRES DE GESTION SYSTÈME")
        self.subtitle = t("sysmgmt.menu.title", "Select an image and press RETURN",
                              "Choisissez une image et appuyez sur RETOUR")
        let nodeWord = t("cluster.f.node", "node", "nœud")
        self.copyright = t("sysmgmt.copyright",
                           "\(host.dclixOperatingSystemTitle) "
                           + "\(host.dclixOperatingSystemVersion)  -  \(nodeWord) \(host.dclixNodeName)",
                           "\(host.dclixOperatingSystemTitle) "
                           + "\(host.dclixOperatingSystemVersion)  -  \(nodeWord) \(host.dclixNodeName)")
        self.navigation = t("sysmgmt.menu.nav",
                            "Arrows select  ·  RETURN runs  ·  Ctrl/Z exits",
                            "Flèches : sélection  ·  RETOUR : lancer  ·  Ctrl/Z : quitter")
        self.entries = [
            Entry(image: "AUTHORIZE",
                  description: t("sysmgmt.item.authorize",
                                     "User authorization file -- accounts, privileges, quotas",
                                     "Autorisations -- comptes, privilèges, quotas"),
                  make: { AuthorizeForm(host: host, uaf: services.uaf) }),
            Entry(image: "SYSGEN",
                  description: t("sysmgmt.item.sysgen",
                                     "System parameters -- SYSGEN values and startup files",
                                     "Paramètres système -- valeurs SYSGEN et démarrage"),
                  make: { SysgenForm(host: host, sysgen: services.sysgen) }),
            Entry(image: "JBC$QUEUE",
                  description: t("sysmgmt.item.queue",
                                     "Batch and print queues -- jobs, entries, queue state",
                                     "Files de travaux et d\u{27}impression -- entrées, état"),
                  make: { QueueForm(host: host, queues: services.queues) }),
            Entry(image: "SHOW_CLUSTER",
                  description: t("sysmgmt.item.cluster",
                                     "Cluster -- nodes, votes, quorum, lock manager",
                                     "Cluster -- nœuds, voix, quorum, verrous"),
                  make: { ClusterForm(host: host, cluster: services.cluster) }),
            Entry(image: "ACCOUNTING",
                  description: t("sysmgmt.item.accounting",
                                     "System accounting journal -- process and job records",
                                     "Comptabilité -- processus et travaux"),
                  make: { AccountingForm(host: host, accounting: services.accounting) }),
            Entry(image: "SET_SECURITY",
                  description: t("sysmgmt.item.security",
                                     "Object security -- UIC protection and ACLs",
                                     "Sécurité -- protection UIC et listes de contrôle d\u{27}accès"),
                  make: { SecurityForm(host: host, acl: services.acl, uaf: services.uaf) }),
            Entry(image: "SHOW_USERS",
                  description: t("sysmgmt.item.users",
                                     "Interactive users -- sessions across every terminal",
                                     "Utilisateurs -- sessions de tous les terminaux"),
                  make: { SessionForm(host: host, sessions: services.sessions) }),
        ]
    }

    public func render(width: Int) -> String {
        var panel = DECFormsPanel(width: width)
        panel.top()
        panel.line(panel.centered("\(formTitle)  V1.2"), reverse: true)
        panel.line(panel.centered(copyright))
        panel.line(panel.centered(subtitle))
        panel.middle()
        panel.line("")
        for (index, entry) in entries.enumerated() {
            let marker = index == selection ? " ▶ " : "   "
            let image = DECFormsPanel.clamp(entry.image, 16)
            panel.line(marker + image + " " + entry.description, reverse: index == selection)
        }
        panel.line("")
        panel.middle()
        panel.line("  " + navigation)
        panel.bottom()
        return panel.render()
    }

    public func handle(keys: [DECFormsKey]) -> DECFormsOutcome {
        var outcome: DECFormsOutcome = .unchanged
        for key in keys {
            switch key {
            case .exit:
                return .exit
            case .up:
                if selection > 0 { selection -= 1; outcome = .redraw }
            case .down:
                if selection < entries.count - 1 { selection += 1; outcome = .redraw }
            case .home:
                selection = 0; outcome = .redraw
            case .end:
                selection = entries.count - 1; outcome = .redraw
            case .enter:
                child = entries[selection].make()
                return .redraw
            default:
                break
            }
        }
        return outcome
    }

    public func pendingChildForm() -> DECFormsScreen? {
        defer { child = nil }
        return child
    }
}

// MARK: -- AUTHORIZE

/// The SYSUAF browser: accounts on the left, the selected record on the
/// right, exactly the shape of the engine's LRU board catalogue.
public final class AuthorizeForm: ListDetailForm {

    private unowned let host: DCLixHost
    private let uaf: UAFManager
    private var statusLine: String = ""

    public init(host: DCLixHost, uaf: UAFManager) {
        self.host = host
        self.uaf = uaf
        super.init(title: t("uaf.form.title", "AUTHORIZE  -  SYS$SYSTEM:SYSUAF.DAT", "AUTHORIZE  -  SYS$SYSTEM:SYSUAF.DAT"),
                   subtitle: t("uaf.form.subtitle",
                                   "User authorization records on node \(host.dclixNodeName)",
                                   "Enregistrements d\u{27}autorisation sur le nœud \(host.dclixNodeName)"),
                   version: host.dclixOperatingSystemVersion,
                   navigationHint: t("uaf.form.nav",
                     "Arrows · type to find · PF2 lock/unlock · PF3 expire password · Ctrl/Z",
                     "Flèches · chercher · PF2 (dé)verrouiller · PF3 expirer MDP · Ctrl/Z"))
        listWidth = 26
        findLabel = t("form.find", "Find:", "Chercher :")
    }

    public override func items() -> [Item] {
        uaf.allUsers().map { record in
            let status = record.isLocked
                ? t("uaf.status.locked", "LOCKED", "VERROU")
                : (record.isPasswordExpired
                   ? t("uaf.status.pwdexp", "PWD EXP", "MDP EXP")
                   : t("uaf.status.active", "ACTIVE", "ACTIF"))
            return Item(key: record.username,
                        note: status,
                        searchText: "\(record.owner) \(record.account) \(record.uic)",
                        detail: Self.detail(for: record))
        }
    }

    private static func detail(for record: UAFRecord) -> [String] {
        var lines: [String] = []
        lines.append("")
        func field(_ label: String, _ value: String) -> String {
            // 13 columns fits the longest label in either language
            // ("Utilisateur", "Dern. conn.") with a separating space.
            "  " + Pad.left(label, 13) + value
        }
        let none = t("word.none", "(none)", "(aucun)")
        lines.append(field(t("form.f.username", "Username", "Utilisateur"), record.username))
        lines.append(field(t("form.f.owner", "Owner", "Titulaire"), record.owner))
        lines.append(field("UIC", "\(record.uic)      "
                           + "\(t("form.f.account", "Account", "Compte"))  \(record.account)"))
        lines.append(field("CLI", "\(record.cli)          "
                           + "\(t("form.f.tables", "Tables", "Tables"))   DCLTABLES"))
        lines.append(field(t("form.f.default", "Default", "Défaut"), "\(record.device)\(record.directory)"))
        lines.append("")
        lines.append(field(t("form.f.flags", "Flags", "Indic."),
                           record.flags.isEmpty ? none : record.flags.sorted().joined(separator: " ")))
        lines.append(field(t("form.f.lastlogin", "Last login", "Dern. conn."),
                           record.lastLogin.map(VMSTime.stamp) ?? none))
        lines.append("  \(t("form.f.logins", "Logins", "Connexions")) \(record.loginCount)   "
                     + "\(t("form.f.failures", "Failures", "Échecs")) \(record.loginFailures)   "
                     + "\(t("form.f.disk", "Disk", "Disque")) \(record.diskQuotaMB) MB")
        lines.append("")
        let privileges = record.defaultPrivileges == Privilege.allSet
            ? "ALL"
            : record.defaultPrivileges.map(\.rawValue).sorted().joined(separator: " ")
        let privLabel = "  " + Pad.left(t("form.f.defprivs", "Default privs", "Privil. défaut"), 15) + " "
        lines.append(contentsOf: DECFormsPanel.wrap(privileges,
                                                    firstPrefix: privLabel,
                                                    hanging: String(repeating: " ", count: privLabel.count),
                                                    width: 48))
        if !record.rightsIdentifiers.isEmpty {
            let idLabel = "  " + Pad.left(t("form.f.identifiers", "Identifiers", "Identificateurs"), 15) + " "
            lines.append(contentsOf: DECFormsPanel.wrap(record.rightsIdentifiers.joined(separator: " "),
                                                        firstPrefix: idLabel,
                                                        hanging: String(repeating: " ", count: idLabel.count),
                                                        width: 48))
        }
        return lines
    }

    public override func footerRows() -> [String] {
        statusLine.isEmpty ? [] : ["  " + statusLine]
    }

    public override func handleFormKey(_ key: DECFormsKey, selected: Item?) -> DECFormsOutcome? {
        guard case .function(let number) = key, let username = selected?.key else { return nil }
        switch number {
        case 2:     // PF2 -- toggle DISUSER
            guard let record = uaf.user(username) else { return .unchanged }
            let status = record.flags.contains("DISUSER")
                ? uaf.modify(username, field: "NOFLAGS", value: "DISUSER")
                : uaf.modify(username, field: "FLAGS", value: "DISUSER")
            statusLine = status.line
            closingMessage += status.message
            return .redraw
        case 3:     // PF3 -- force a password change
            let status = uaf.modify(username, field: "EXPIRE", value: "1")
            statusLine = status.line
            closingMessage += status.message
            return .redraw
        default:
            return nil
        }
    }
}

// MARK: -- SYSGEN

/// System parameters, with an in-place value field: RETURN opens the
/// field, digits type into it, RETURN again commits.
public final class SysgenForm: ListDetailForm {

    private unowned let host: DCLixHost
    private let sysgen: SysgenParameters
    private var editing = false
    private var editBuffer = ""
    private var statusLine = ""

    public init(host: DCLixHost, sysgen: SysgenParameters) {
        self.host = host
        self.sysgen = sysgen
        super.init(title: t("sysgen.form.title", "SYSGEN  -  SYSTEM PARAMETERS", "SYSGEN  -  PARAMÈTRES SYSTÈME"),
                   subtitle: t("sysgen.form.subtitle",
                                   "Active parameter set on node \(host.dclixNodeName)",
                                   "Jeu de paramètres actif sur le nœud \(host.dclixNodeName)"),
                   version: "V1.0",
                   navigationHint: t("sysgen.form.nav",
                     "Arrows select · RETURN edits value · PF4 restore defaults · Ctrl/Z exit",
                     "Flèches · RETOUR : modifier · PF4 : défauts · Ctrl/Z : quitter"))
        listWidth = 26
        findLabel = t("form.find", "Find:", "Chercher :")
    }

    public override func items() -> [Item] {
        sysgen.all().map { parameter in
            Item(key: parameter.name,
                 note: parameter.isDynamic ? "D" : "",
                 searchText: parameter.unit,
                 detail: Self.detail(for: parameter))
        }
    }

    private static func detail(for parameter: SysgenParameters.Parameter) -> [String] {
        func number(_ value: Int) -> String {
            value == Int.min ? "-"
                : (value == Int.max ? DCLixStrings.t("word.unlimited", "unlimited", "illimité") : String(value))
        }
        func field(_ label: String, _ value: String) -> String { "  " + Pad.left(label, 13) + value }
        var lines: [String] = []
        lines.append("")
        lines.append(field(t("form.f.parameter", "Parameter", "Paramètre"), parameter.name))
        lines.append("")
        lines.append(field(t("sysman.col.current", "Current", "Actuel"), number(parameter.current)))
        lines.append(field(t("sysman.col.default", "Default", "Défaut"), number(parameter.default)))
        lines.append(field(t("sysman.col.min", "Minimum", "Minimum"), number(parameter.minimum)))
        lines.append(field(t("sysman.col.max", "Maximum", "Maximum"), number(parameter.maximum)))
        lines.append(field(t("sysman.col.unit", "Unit", "Unité"),
                           parameter.unit.isEmpty
                           ? t("sysman.unit.countword", "Count", "Nombre").lowercased()
                           : parameter.unit))
        lines.append("")
        lines.append("  " + (parameter.isDynamic
                     ? t("form.sysgen.dynamic", "Dynamic -- a change takes effect at once.",
                         "Dynamique -- la modification prend effet immédiatement.")
                     : t("form.sysgen.static", "Static -- a change needs a reboot to take effect.",
                         "Statique -- la modification nécessite un redémarrage.")))
        return lines
    }

    public override func footerRows() -> [String] {
        var rows: [String] = []
        if editing {
            rows.append("  " + Pad.left(t("form.f.newvalue", "New value", "Nouvelle valeur"), 16)
                        + DECFormsPanel.field(editBuffer, length: 12) + "     "
                        + t("form.editkeys",
                            "RETURN commits · Ctrl/U clears · Ctrl/Z cancels",
                            "RETOUR valide · Ctrl/U efface · Ctrl/Z annule"))
        }
        if !statusLine.isEmpty { rows.append("  " + statusLine) }
        return rows
    }

    public override func handleFormKey(_ key: DECFormsKey, selected: Item?) -> DECFormsOutcome? {
        // While the value field is open it owns every keystroke.
        if editing {
            switch key {
            case .enter:
                editing = false
                guard let name = selected?.key, let value = Int(editBuffer) else {
                    statusLine = DCLixStatus.error("SYSGEN", "BADVALUE",
                                                   "an integer value is required",
                                                   fr: "une valeur entière est requise").line
                    editBuffer = ""
                    return .redraw
                }
                let status = sysgen.set(name, to: value)
                statusLine = status.line
                closingMessage += status.message
                editBuffer = ""
                return .redraw
            case .exit:
                editing = false
                editBuffer = ""
                statusLine = ""
                return .redraw
            case .backspace:
                if !editBuffer.isEmpty { editBuffer.removeLast() }
                return .redraw
            case .clearField:
                editBuffer = ""
                return .redraw
            case .character(let character):
                if character.isNumber || (character == "-" && editBuffer.isEmpty),
                   editBuffer.count < 12 {
                    editBuffer.append(character)
                }
                return .redraw
            default:
                return .unchanged
            }
        }

        switch key {
        case .enter:
            guard let name = selected?.key, let parameter = sysgen.parameter(name) else {
                return .unchanged
            }
            editing = true
            editBuffer = String(parameter.current)
            statusLine = ""
            return .redraw
        case .function(4):
            let status = sysgen.useDefaults()
            statusLine = status.line
            closingMessage += status.message
            return .redraw
        default:
            return nil
        }
    }
}

// MARK: -- queues

/// Batch and print queues, and the jobs on them.
public final class QueueForm: ListDetailForm {

    private unowned let host: DCLixHost
    private let queues: QueueManager
    private var statusLine = ""

    public init(host: DCLixHost, queues: QueueManager) {
        self.host = host
        self.queues = queues
        super.init(title: t("queue.form.title", "QUEUE MANAGER", "GESTIONNAIRE DE FILES"),
                   subtitle: t("queue.form.subtitle",
                                   "Batch and print queues on node \(host.dclixNodeName)",
                                   "Files de traitement et d\u{27}impression du nœud \(host.dclixNodeName)"),
                   version: "V1.0",
                   navigationHint: t("queue.form.nav",
                     "Arrows · PF2 start/stop · PF3 hold/release · PF4 delete · Ctrl/Z",
                     "Flèches · PF2 marche/arrêt · PF3 retenir/libérer · PF4 supprimer · Ctrl/Z"))
        listWidth = 26
        findLabel = t("form.find", "Find:", "Chercher :")
    }

    /// Queue rows, each followed by its jobs -- a flat list so one cursor
    /// walks the whole tree, the way DECforms scrolling lists behave.
    public override func items() -> [Item] {
        var list: [Item] = []
        for queue in queues.queues() {
            let jobs = queues.entries(queue: queue.name, includeCompleted: true)
            let active = jobs.filter { $0.status.isActive }
            list.append(Item(key: queue.name,
                             note: queue.stopped ? "STOPPED" : "\(active.count) job",
                             searchText: queue.kind.rawValue,
                             detail: Self.queueDetail(queue, jobs: jobs)))
            for job in jobs {
                list.append(Item(key: "  \(job.number) \(job.jobName)",
                                 note: job.status.display,
                                 searchText: "\(job.username) \(job.file)",
                                 detail: Self.jobDetail(job)))
            }
        }
        if list.isEmpty {
            list.append(Item(key: t("form.noqueues", "(no queues)", "(aucune file)"),
                             detail: ["", "  " + t("form.noqueuesdetail",
                                                  "No queues are initialized.",
                                                  "Aucune file n'est initialisée.")]))
        }
        return list
    }

    private static func queueDetail(_ queue: QueueManager.Queue,
                                    jobs: [QueueManager.Entry]) -> [String] {
        var lines: [String] = []
        lines.append("")
        func field(_ label: String, _ value: String) -> String { "  " + Pad.left(label, 13) + value }
        lines.append(field(t("form.f.queue", "Queue", "File"), queue.name))
        lines.append(field(t("cluster.col.type", "Type", "Type"), queue.kind.display))
        lines.append(field(t("cluster.col.state", "State", "État"),
                           queue.stopped
                           ? t("queue.state.stopped", "stopped", "arrêtée")
                           : t("queue.state.accepting", "idle / accepting", "au repos / accepte")))
        lines.append(field(t("users.col.node", "Node", "Nœud"), queue.onNode))
        if let device = queue.device {
            lines.append(field(t("sysman.col.device", "Device", "Périph."), device))
        }
        lines.append(field(t("form.f.joblimit", "Job limit", "Limite trav."), String(queue.jobLimit)))
        lines.append(field(t("form.f.autostart", "Autostart", "Auto-dém."),
                           queue.autostart ? t("word.yes", "yes", "oui") : t("word.no", "no", "non")))
        lines.append("")
        lines.append(field(t("form.f.jobs", "Jobs", "Travaux"),
                           t("form.jobcount",
                             "\(jobs.filter { $0.status.isActive }.count) active, \(jobs.count) total",
                             "\(jobs.filter { $0.status.isActive }.count) actif(s), \(jobs.count) au total")))
        return lines
    }

    private static func jobDetail(_ job: QueueManager.Entry) -> [String] {
        var lines: [String] = []
        lines.append("")
        func field(_ label: String, _ value: String) -> String { "  " + Pad.left(label, 13) + value }
        lines.append(field(t("queue.col.entry", "Entry", "Entrée"), String(job.number)))
        lines.append(field(t("queue.col.jobname", "Job name", "Travail"), job.jobName))
        lines.append(field(t("form.f.submitter", "Submitter", "Soumis par"), job.username))
        lines.append(field(t("uaf.col.status", "Status", "État"), job.status.display))
        lines.append(field(t("form.f.queue", "Queue", "File"), job.queue))
        lines.append(field(t("sysman.col.file", "File", "Fichier"), job.file))
        lines.append(field(t("queue.f.submitted", "Submitted", "Soumis"), VMSTime.stamp(job.submitted)))
        if let started = job.started {
            lines.append(field(t("queue.f.started", "Started", "Démarré"), VMSTime.stamp(started)))
        }
        if let done = job.completed {
            lines.append(field(t("queue.f.completed", "Completed", "Terminé"), VMSTime.stamp(done)))
        }
        if let after = job.afterTime, after > Date() {
            lines.append(field(t("queue.f.helduntil", "Held until", "Retenu jusqu'au"), VMSTime.stamp(after)))
        }
        if let log = job.logFile {
            lines.append(field(t("queue.f.log", "Log", "Journal"), log))
        }
        if let status = job.exitStatus {
            lines.append(field(t("uaf.col.status", "Status", "État"), status))
        }
        return lines
    }

    public override func footerRows() -> [String] {
        statusLine.isEmpty ? [] : ["  " + statusLine]
    }

    public override func handleFormKey(_ key: DECFormsKey, selected: Item?) -> DECFormsOutcome? {
        guard case .function(let number) = key, let item = selected else { return nil }
        let isJob = item.key.hasPrefix("  ")
        let entryNumber = isJob ? Int(item.key.trimmingCharacters(in: .whitespaces)
                                        .split(separator: " ").first.map(String.init) ?? "") : nil

        switch number {
        case 2 where !isJob:
            guard let queue = queues.queue(named: item.key) else { return .unchanged }
            let status = queue.stopped
                ? queues.startQueue(queue.name)
                : queues.stopQueue(queue.name)
            statusLine = status.line
            closingMessage += status.message
            return .redraw
        case 3 where isJob:
            guard let entryNumber, let job = queues.entry(entryNumber) else { return .unchanged }
            let status = job.status == .holding
                ? queues.releaseEntry(entryNumber)
                : queues.holdEntry(entryNumber)
            statusLine = status.line
            closingMessage += status.message
            return .redraw
        case 4 where isJob:
            guard let entryNumber else { return .unchanged }
            let status = queues.deleteEntry(entryNumber)
            statusLine = status.line
            closingMessage += status.message
            return .redraw
        default:
            return nil
        }
    }
}

// MARK: -- cluster

public final class ClusterForm: ListDetailForm {

    private unowned let host: DCLixHost
    private let cluster: ClusterManager
    private var statusLine = ""

    public init(host: DCLixHost, cluster: ClusterManager) {
        self.host = host
        self.cluster = cluster
        super.init(title: t("cluster.form.title", "SHOW CLUSTER", "SHOW CLUSTER"),
                   subtitle: t("cluster.form.subtitle", "Cluster membership and quorum",
                                   "Membres du cluster et quorum"),
                   version: "V1.0",
                   navigationHint: t("cluster.form.nav",
                                     "Arrows · type to find · PF2 rescan peers · PF4 drop a FAILED node · Ctrl/Z",
                                     "Flèches · chercher · PF2 relire les pairs · PF4 retirer un nœud · Ctrl/Z"))
        listWidth = 24
        findLabel = t("form.find", "Find:", "Chercher :")
    }

    /// `items()` runs on every repaint, and `cluster.nodes()` reconciles
    /// against the host's peer transport first -- so the panel tracks
    /// ClusterDaemon nodes coming and going without any timer of its own.
    public override func items() -> [Item] {
        var list = cluster.nodes().map { node in
            Item(key: node.name,
                 note: node.state == .member
                    ? (node.isLivePeer ? "\(node.votes)v•" : "\(node.votes)v")
                    : node.state.rawValue,
                 searchText: "\(node.kind.rawValue) \(node.address ?? "") \(node.peerId ?? "")",
                 detail: Self.nodeDetail(node))
        }
        for lock in cluster.locks() {
            list.append(Item(key: "  \(lock.resource)",
                             note: lock.mode,
                             searchText: lock.holder,
                             detail: ["",
                                      "  " + Pad.left(t("cluster.col.resource", "Resource", "Ressource"), 13) + lock.resource,
                                      "  " + Pad.left(t("cluster.col.holder", "Holder", "Détenteur"), 13) + lock.holder,
                                      "  " + Pad.left(t("cluster.col.mode", "Mode", "Mode"), 13) + lock.mode,
                                      "  " + Pad.left(t("uaf.col.status", "Status", "État"), 13) + lock.status,
                                      "  " + Pad.left(t("cluster.col.waiting", "Waiting", "En attente"), 13)
                                      + (lock.waiting.isEmpty
                                         ? t("word.none", "(none)", "(aucun)")
                                         : lock.waiting.joined(separator: " "))]))
        }
        return list
    }

    /// The detail pane is 14 rows, so pairs of related fields share a
    /// line rather than letting the peer statistics scroll out of sight.
    private static func nodeDetail(_ node: ClusterManager.Node) -> [String] {
        func field(_ label: String, _ value: String) -> String { "  " + Pad.left(label, 13) + value }
        // 2 + 13 + 15 + 9 + 10 = 49, the exact interior of the detail
        // pane -- wide enough for a whole delta time and still leaving a
        // separating space after the longest second label.
        func pair(_ label: String, _ value: String,
                  _ label2: String, _ value2: String) -> String {
            "  " + Pad.left(label, 13) + Pad.left(value, 15) + Pad.left(label2, 9)
                + value2.trimmingCharacters(in: .whitespaces)
        }

        var lines = ["",
                     field(t("users.col.node", "Node", "Nœud"), node.name),
                     pair(t("cluster.col.type", "Type", "Type"), node.kind.rawValue,
                          t("cluster.col.state", "State", "État"), node.state.rawValue)]

        // A discovered peer doesn't broadcast its boot time, so what we
        // can honestly show is how long it has been in the cluster.
        let uptimeLabel = node.isLivePeer
            ? t("cluster.f.incluster", "In clus.", "Ds clus.")
            : t("cluster.col.uptime", "Uptime", "Disponib.")
        lines.append(pair(t("cluster.col.votes", "Votes", "Voix"), String(node.votes),
                          uptimeLabel, VMSTime.delta(node.uptime)))

        if node.isLivePeer {
            // Straight from the peer transport -- the same `hello` /
            // `stats` messages ClusterDaemon broadcasts.
            lines.append("")
            lines.append("  " + t("cluster.livesection", "Reported by the peer transport:",
                                  "Signalé par le transport pair :"))
            lines.append(field(t("cluster.f.peerid", "Peer id", "Id du pair"),
                               node.peerId.map { String($0.prefix(8)) } ?? "-"))
            if let address = node.address, !address.isEmpty {
                lines.append(field(t("cluster.f.address", "Address", "Adresse"), address))
            }
            if node.hasFreshStats {
                lines.append(pair(t("cluster.f.cpubusy", "CPU busy", "CPU occupé"),
                                  node.cpuBusyPercent.map { String(format: "%.1f%%", $0) } ?? "-",
                                  t("cluster.f.memshort", "Memory", "Mém."),
                                  node.memoryUsedPercent.map { String(format: "%.1f%%", $0) } ?? "-"))
                if let buffered = node.bufferedIORate, let direct = node.directIORate {
                    lines.append(field(t("cluster.f.iorates", "I/O rates", "Débits E/S"),
                                       String(format: "%.1f buf/s  %.1f dir/s", buffered, direct)))
                }
                lines.append(pair(t("cluster.f.lockrate", "Lock rate", "Verrous/s"),
                                  node.lockRate.map { String(format: "%.1f/s", $0) } ?? "-",
                                  t("cluster.f.procshort", "Proc.", "Proc."),
                                  node.processCount.map(String.init) ?? "-"))
            } else {
                lines.append("  " + t("cluster.nostatsshort", "No recent statistics.",
                                      "Aucune statistique récente."))
            }
        } else {
            lines.append(pair("CPUs", String(node.cpus),
                              t("cluster.f.memshort", "Memory", "Mém."), "\(node.memoryMB) MB"))
        }

        lines.append("")
        if node.jobs.isEmpty {
            lines.append("  " + t("cluster.nojobs", "No jobs owned.",
                                  "Aucune tâche détenue."))
        } else {
            let label = "  " + Pad.left(t("cluster.f.owns", "Owns", "Détient"), 13)
            lines.append(contentsOf: DECFormsPanel.wrap(node.jobs.joined(separator: " "),
                                                        firstPrefix: label,
                                                        hanging: String(repeating: " ", count: label.count),
                                                        width: 46))
        }
        lines.append("  " + Pad.left(t("cluster.f.localnode", "Local node", "Nœud local"), 13)
                     + (node.isLocal
                        ? t("cluster.localyes", "Yes (live system data)", "Oui (données système réelles)")
                        : (node.isLivePeer
                           ? t("cluster.remotelive", "No (live peer)", "Non (pair actif)")
                           : t("cluster.remoteseeded", "No (seeded member)", "Non (membre initial)"))))
        return lines
    }

    public override func footerRows() -> [String] {
        var rows: [String] = []
        let votes = cluster.expectedVotes
        let quorum = cluster.quorum
        let health = cluster.hasQuorum
            ? t("cluster.healthy", "Healthy", "Sain")
            : t("cluster.degraded", "DEGRADED - quorum at risk", "DÉGRADÉ - quorum menacé")
        var line = "  \(t("cluster.col.votes", "Votes", "Voix")) \(votes)   "
            + "Quorum \(quorum)   \(t("uaf.col.status", "Status", "État")) \(health)"
        let live = cluster.nodes().filter { $0.isLivePeer && $0.state == .member }.count
        if cluster.hasLivePeers {
            line += "   " + t("cluster.livecount", "\(live) live", "\(live) actif(s)")
        }
        rows.append(line)
        if !statusLine.isEmpty { rows.append("  " + statusLine) }
        return rows
    }

    public override func handleFormKey(_ key: DECFormsKey, selected: Item?) -> DECFormsOutcome? {
        guard case .function(let number) = key else { return nil }
        switch number {
        case 2:
            // Reconcile against the transport now rather than waiting for
            // the next repaint -- what an operator expects from a rescan.
            cluster.refreshFromPeers()
            statusLine = t("cluster.rescanned",
                           "Peer list re-read from the transport.",
                           "Liste des pairs relue depuis le transport.")
            return .redraw
        case 4:
            guard let name = selected?.key, !name.hasPrefix("  "),
                  let node = cluster.node(named: name) else { return .unchanged }
            guard node.state != .member else {
                statusLine = DCLixStatus.warning("CLUSTER", "STILLMEMBER",
                                                 "\(name) is still a member -- stop it first",
                                                 fr: "\(name) est encore membre -- arrêtez-le d'abord").line
                return .redraw
            }
            let status = cluster.removeNode(name)
            statusLine = status.line
            closingMessage += status.message
            return .redraw
        default:
            return nil
        }
    }
}

// MARK: -- accounting

public final class AccountingForm: ListDetailForm {

    private unowned let host: DCLixHost
    private let accounting: AccountingManager

    public init(host: DCLixHost, accounting: AccountingManager) {
        self.host = host
        self.accounting = accounting
        super.init(title: t("acct.form.title", "ACCOUNTING", "COMPTABILITÉ"),
                   subtitle: t("acct.form.subtitle",
                                   "SYS$MANAGER:ACCOUNTNG.DAT on node \(host.dclixNodeName)",
                                   "SYS$MANAGER:ACCOUNTNG.DAT sur le nœud \(host.dclixNodeName)"),
                   version: "V3.4",
                   navigationHint: t("form.nav.simple", "Arrows select · type to find · Ctrl/Z exit",
                                         "Flèches · saisie : recherche · Ctrl/Z : quitter"))
        listWidth = 28
        findLabel = t("form.find", "Find:", "Chercher :")
    }

    private static func detail(for record: AccountingManager.Record) -> [String] {
        func field(_ label: String, _ value: String) -> String { "  " + Pad.left(label, 13) + value }
        var lines = ["",
                     field(t("acct.col.type", "Type", "Type"), record.type.rawValue),
                     field(t("form.f.username", "Username", "Utilisateur"),
                           "\(record.username)   UIC \(record.uic)"),
                     field(t("form.f.account", "Account", "Compte"), record.account),
                     field(t("form.f.process", "Process", "Processus"),
                           "\(record.processID)   "
                           + "\(t("users.col.terminal", "Terminal", "Terminal")) \(record.terminal)"),
                     field(t("users.col.node", "Node", "Nœud"), record.node)]
        if let job = record.jobName {
            lines.append(field(t("acct.f.jobshort", "Job", "Travail"), job))
        }
        lines.append(contentsOf: [
            "",
            field(t("queue.f.started", "Started", "Démarré"), VMSTime.stamp(record.startTime)),
            field(t("acct.f.finished", "Finished", "Terminé"), VMSTime.stamp(record.endTime)),
            field(t("acct.col.elapsed", "Elapsed", "Écoulé"), VMSTime.deltaHundredths(record.elapsed)),
            field("CPU", VMSTime.deltaHundredths(record.cpuSeconds)),
            "  \(t("acct.col.bufio", "Buf I/O", "E/S tamp.")) \(record.bufferedIO)   "
            + "\(t("acct.col.dirio", "Dir I/O", "E/S dir.")) \(record.directIO)   "
            + "\(t("acct.col.faults", "Faults", "Défauts")) \(record.pageFaults)",
            field(t("acct.f.finalstatusshort", "Final st.", "État final"), record.exitStatus)])
        return lines
    }

    public override func items() -> [Item] {
        let records = accounting.records().suffix(500).reversed()
        guard !records.isEmpty else {
            return [Item(key: t("uaf.norecords", "(no records)", "(aucun enregistrement)"),
                         detail: ["", "  " + t("form.noacct",
                                              "No accounting records have been written.",
                                              "Aucun enregistrement de comptabilité n'a été écrit.")])]
        }
        return records.map { record in
            Item(key: "\(record.username) \(record.type.rawValue)",
                 note: VMSTime.clock(record.endTime),
                 searchText: "\(record.terminal) \(record.jobName ?? "") \(record.imageName ?? "")",
                 detail: Self.detail(for: record))
        }
    }
}

// MARK: -- security

public final class SecurityForm: ListDetailForm {

    private unowned let host: DCLixHost
    private let acl: ACLManager
    private let uaf: UAFManager

    public init(host: DCLixHost, acl: ACLManager, uaf: UAFManager) {
        self.host = host
        self.acl = acl
        self.uaf = uaf
        super.init(title: t("security.form.title", "SET SECURITY  -  OBJECT PROTECTION", "SET SECURITY  -  PROTECTION DES OBJETS"),
                   subtitle: t("security.form.subtitle",
                                   "Files carrying a non-default protection or ACL",
                                   "Fichiers ayant une protection ou une ACL non standard"),
                   version: "V1.0",
                   navigationHint: t("form.nav.simple", "Arrows select · type to find · Ctrl/Z exit",
                                         "Flèches · saisie : recherche · Ctrl/Z : quitter"))
        listWidth = 28
        findLabel = t("form.find", "Find:", "Chercher :")
    }

    public override func items() -> [Item] {
        let secured = acl.securedFiles()
        guard !secured.isEmpty else {
            return [Item(key: t("form.noobjects", "(no objects)", "(aucun objet)"),
                         detail: ["",
                                  "  " + t("form.nosecurity",
                                           "No file carries a non-default protection or ACL.",
                                           "Aucun fichier n'a de protection ou d'ACL non standard."),
                                  "",
                                  "  " + t("form.securityhint1",
                                           "Use  SET SECURITY/PROTECTION=(S:RWED,O:RWED,G:RE,W:) file",
                                           "Utilisez  SET SECURITY/PROTECTION=(S:RWED,O:RWED,G:RE,W:) fichier"),
                                  "  " + t("form.securityhint2",
                                           "or   SET SECURITY/ACL=(IDENTIFIER=name,ACCESS=READ) file",
                                           "ou       SET SECURITY/ACL=(IDENTIFIER=nom,ACCESS=READ) fichier")])]
        }
        return secured.map { entry in
            let owner = UAFRecord.UIC.parse(entry.security.ownerUIC)
                .flatMap { uic in uaf.allUsers().first { $0.uic == uic }?.username }
                ?? "SYSTEM"
            func field(_ label: String, _ value: String) -> String { "  " + Pad.left(label, 13) + value }
            var detail: [String] = ["",
                                    field(t("form.f.object", "Object", "Objet"),
                                          "\(entry.name)  (\(t("form.classfile", "class FILE", "classe FILE")))"),
                                    field(t("form.f.owner", "Owner", "Titulaire"),
                                          "\(entry.security.ownerUIC) (\(owner))"),
                                    field(t("security.protection", "Protection", "Protection"),
                                          "(\(entry.security.protection.description))"),
                                    ""]
            if entry.security.acl.isEmpty {
                detail.append("  \(t("security.acl", "Access Control List:", "Liste de contrôle d'accès :")) "
                              + t("security.aclempty", "<empty>", "<vide>"))
            } else {
                detail.append("  \(t("security.acl", "Access Control List:", "Liste de contrôle d'accès :"))")
                for ace in entry.security.acl {
                    detail.append(contentsOf: DECFormsPanel.wrap(ace.description,
                                                                 firstPrefix: "    ",
                                                                 hanging: "      ",
                                                                 width: 46))
                }
            }
            return Item(key: entry.name,
                        note: entry.security.acl.isEmpty ? "" : "ACL",
                        searchText: entry.security.ownerUIC,
                        detail: detail)
        }
    }
}

// MARK: -- sessions

public final class SessionForm: ListDetailForm {

    private unowned let host: DCLixHost
    private let sessions: SessionTracker

    public init(host: DCLixHost, sessions: SessionTracker) {
        self.host = host
        self.sessions = sessions
        super.init(title: t("users.form.title", "SHOW USERS  -  INTERACTIVE SESSIONS", "SHOW USERS  -  SESSIONS INTERACTIVES"),
                   subtitle: t("users.form.subtitle",
                                   "Sessions known to node \(host.dclixNodeName)",
                                   "Sessions connues du nœud \(host.dclixNodeName)"),
                   version: "V1.0",
                   navigationHint: t("form.nav.simple", "Arrows select · type to find · Ctrl/Z exit",
                                         "Flèches · saisie : recherche · Ctrl/Z : quitter"))
        listWidth = 26
        findLabel = t("form.find", "Find:", "Chercher :")
    }

    private static func detail(for session: SessionTracker.Session) -> [String] {
        func field(_ label: String, _ value: String) -> String { "  " + Pad.left(label, 13) + value }
        var lines = ["",
                     field(t("form.f.username", "Username", "Utilisateur"), session.username),
                     field(t("users.col.terminal", "Terminal", "Terminal"), session.terminal),
                     field(t("users.col.node", "Node", "Nœud"), session.node),
                     field(t("form.f.process", "Process", "Processus"),
                           "\(session.processName)  (\(session.processID))"),
                     "",
                     field(t("form.f.login", "Login", "Connexion"), VMSTime.stamp(session.loginTime)),
                     field(t("form.f.connect", "Connect", "Durée"), VMSTime.delta(session.connectTime)),
                     field(t("form.f.idle", "Idle", "Inactif"), VMSTime.delta(session.idle))]
        if let image = session.image {
            lines.append(field(t("users.f.imageshort", "Image", "Image"), image))
        }
        return lines
    }

    public override func items() -> [Item] {
        let list = sessions.sessions()
        guard !list.isEmpty else {
            return [Item(key: t("form.nousers", "(no users)", "(aucun utilisateur)"),
                         detail: ["", "  " + t("form.nousersdetail",
                                              "No interactive users are logged in.",
                                              "Aucun utilisateur interactif n'est connecté.")])]
        }
        return list.map { session in
            Item(key: "\(session.username) \(session.terminal)",
                 note: VMSTime.clock(session.loginTime),
                 searchText: "\(session.node) \(session.processName) \(session.processID)",
                 detail: Self.detail(for: session))
        }
    }
}
