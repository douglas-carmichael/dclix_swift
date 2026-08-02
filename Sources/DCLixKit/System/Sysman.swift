import Foundation

/// SYSMAN -- the `SYSMAN>` system-management utility, translated from
/// `commands/sysman_utility.py`.
///
/// Same verbs as the Python (SHOW/DISPLAY, SET, DO, HELP, EXIT) plus the
/// `SET ENVIRONMENT` / cluster-wide `DO` that real SYSMAN has and the
/// Python omits. Everything it reports about the machine comes through
/// `DCLixHost.dclixMachineStats`, so in a host app it agrees with that host's
/// own `SHOW MEMORY` rather than sampling twice.
public final class SysmanUtility: BaseSubshell {

    private unowned let host: DCLixHost
    private let sysgen: SysgenParameters
    private let queues: QueueManager
    private let cluster: ClusterManager
    /// Set by the facade so `DO <command>` can re-enter the host's DCL.
    public var commandRunner: ((String) -> String)?

    /// SYSMAN's environment: which nodes a DO applies to.
    private var environmentNodes: [String]
    private var environmentIsCluster = false

    public init(host: DCLixHost,
                sysgen: SysgenParameters,
                queues: QueueManager,
                cluster: ClusterManager) {
        self.host = host
        self.sysgen = sysgen
        self.queues = queues
        self.cluster = cluster
        self.environmentNodes = [host.dclixNodeName.uppercased()]
        super.init(prompt: "SYSMAN> ", facility: "SYSMAN")
    }

    public override func enter() -> String {
        var report = ReportBuilder()
        report.add("\(host.dclixOperatingSystemTitle) "
                   + t("sysman.title", "System Management Utility (SYSMAN)",
                       "Utilitaire de gestion système (SYSMAN)"))
        report.add("\(t("word.version", "Version", "Version")) \(host.dclixOperatingSystemVersion)")
        report.add()
        report.add(contentsOf: environmentLines())
        report.add()
        report.add(t("sysman.enterhint", "Type HELP for help, EXIT to return to DCL",
                     "Tapez HELP pour l'aide, EXIT pour revenir à DCL"))
        report.add()
        return report.text
    }

    public override func execute(_ line: String) -> String {
        let command = DCLixCommand.parse(line)
        switch true {
        case DCLixCommand.matches(command.verb, "HELP", min: 1):
            return help(command)
        case DCLixCommand.matches(command.verb, "SHOW", min: 2),
             DCLixCommand.matches(command.verb, "DISPLAY", min: 4):
            return show(command)
        case DCLixCommand.matches(command.verb, "SET", min: 3):
            return set(command)
        case DCLixCommand.matches(command.verb, "DO", min: 2):
            return doCommand(command, line: line)
        case DCLixCommand.matches(command.verb, "PARAMETERS", min: 3):
            return parametersSubcommand(command)
        case DCLixCommand.matches(command.verb, "STARTUP", min: 5):
            return startupSubcommand(command)
        case DCLixCommand.matches(command.verb, "IO", min: 2):
            return ioSubcommand(command)
        default:
            return DCLixStatus.unrecognizedVerb("SYSMAN", command.verb).message
        }
    }

    /// The `%SYSMAN-I-ENV` block, shown on entry and by SHOW ENVIRONMENT.
    private func environmentLines() -> [String] {
        var lines = [DCLixStatus.info("SYSMAN", "ENV",
                                      "current command environment:",
                                      fr: "environnement de commande courant :").line]
        if environmentIsCluster {
            lines.append("        " + t("sysman.env.cluster",
                                        "Clusterwide on local cluster",
                                        "À l'échelle du cluster local"))
        } else {
            lines.append("        " + t("sysman.env.nodes", "Individual nodes:", "Nœuds individuels :")
                         + " " + environmentNodes.joined(separator: ", "))
        }
        lines.append("        " + t("sysman.env.username",
                                    "Username \(host.dclixUserName) will be used on nonlocal nodes",
                                    "Le nom \(host.dclixUserName) sera utilisé sur les nœuds distants"))
        return lines
    }

    // MARK: -- SHOW

    private func show(_ command: DCLixCommand) -> String {
        guard let what = command.parameters.first?.uppercased() else {
            return DCLixStatus.missingParameter("SYSMAN", DCLixStatus.Element.parameter).message
        }
        switch true {
        case DCLixCommand.matches(what, "PARAMETER", min: 3),
             DCLixCommand.matches(what, "PARAMETERS", min: 3):
            return showParameter(command.parameters.dropFirst().first,
                                 full: command.hasQualifier("FULL", min: 3))
        case DCLixCommand.matches(what, "DISK", min: 4):          return showDisk()
        case DCLixCommand.matches(what, "MEMORY", min: 3):        return showMemory()
        case DCLixCommand.matches(what, "CPU", min: 3):           return showCPU()
        case DCLixCommand.matches(what, "CONFIGURATION", min: 4): return showConfiguration()
        case DCLixCommand.matches(what, "QUEUE", min: 3):
            return queues.formatShowQueue(command.parameters.dropFirst().first)
        case DCLixCommand.matches(what, "STARTUP", min: 5):       return showStartup()
        case DCLixCommand.matches(what, "ENVIRONMENT", min: 3):   return showEnvironment()
        case DCLixCommand.matches(what, "CLUSTER", min: 4):       return cluster.formatSummary()
        case DCLixCommand.matches(what, "TIMEZONE", min: 4):
            return "  \(t("sysman.f.timezone", "Timezone:", "Fuseau horaire :")) \(sysgen.timezone)\n"
        default:
            return DCLixStatus.error("SYSMAN", "INVPARAM", "invalid parameter - \(what)",
                                     fr: "paramètre invalide - \(what)").message
        }
    }

    private func showParameter(_ name: String?, full: Bool) -> String {
        var report = ReportBuilder()
        report.add("\(t("users.col.node", "Node", "Nœud")) \(host.dclixNodeName)   "
                   + "\(t("sysman.paramsinuse", "Parameters in use:", "Paramètres en vigueur :")) ACTIVE")
        report.add()

        if let name {
            guard let parameter = sysgen.parameter(name) else {
                return DCLixStatus.error("SYSMAN", "NOSUCHPAR",
                                         "no such parameter - \(name.uppercased())",
                                         fr: "paramètre inexistant - \(name.uppercased())").message
            }
            report.add(Self.parameterHeader)
            report.add(Self.parameterLine(parameter))
            if full {
                report.add()
                report.add("  \(t("sysman.f.unit", "Unit:", "Unité :")) "
                           + (parameter.unit.isEmpty
                              ? t("sysman.unit.count", "(count)", "(nombre)")
                              : parameter.unit))
                let kind = parameter.isDynamic
                    ? t("sysman.dynamic", "Dynamic -- takes effect immediately",
                        "Dynamique -- prend effet immédiatement")
                    : t("sysman.static", "Static -- requires a reboot",
                        "Statique -- nécessite un redémarrage")
                report.add("  \(kind)")
            }
            return report.text
        }

        report.add(Self.parameterHeader)
        for parameter in sysgen.all() {
            report.add(Self.parameterLine(parameter))
        }
        report.add()
        report.add("\(t("sysman.f.timezone", "Timezone:", "Fuseau horaire :")) \(sysgen.timezone)")
        return report.text
    }

    private static var parameterHeader: String {
        Pad.cell(t("sysman.col.param", "Parameter Name", "Nom du paramètre"), 24) + " "
            + Pad.right(t("sysman.col.current", "Current", "Actuel"), 10) + " "
            + Pad.right(t("sysman.col.default", "Default", "Défaut"), 10) + " "
            + Pad.right(t("sysman.col.min", "Minimum", "Minimum"), 10) + " "
            + Pad.right(t("sysman.col.max", "Maximum", "Maximum"), 10) + " "
            + Pad.cell(t("sysman.col.unit", "Unit", "Unité"), 7) + " "
            + t("sysman.col.dynamic", "Dynamic", "Dynamique")
    }

    private static func parameterLine(_ parameter: SysgenParameters.Parameter) -> String {
        func number(_ value: Int) -> String {
            value == Int.min ? "-" : (value == Int.max ? "-1" : String(value))
        }
        return Pad.cell(parameter.name, 24) + " "
             + Pad.right(number(parameter.current), 10) + " "
             + Pad.right(number(parameter.default), 10) + " "
             + Pad.right(number(parameter.minimum), 10) + " "
             + Pad.right(number(parameter.maximum), 10) + " "
             + Pad.cell(parameter.unit.isEmpty
                         ? t("sysman.unit.countword", "Count", "Nombre") : parameter.unit, 7) + " "
             + (parameter.isDynamic ? "D" : "")
    }

    private func showDisk() -> String {
        let stats = host.dclixMachineStats
        var report = ReportBuilder()
        report.add(Pad.cell(t("sysman.col.device", "Device", "Périphérique"), 24) + " "
                   + Pad.right(t("sysman.col.total", "Total", "Total"), 10) + " "
                   + Pad.right(t("sysman.col.used", "Used", "Utilisé"), 10) + " "
                   + Pad.right(t("sysman.col.free", "Free", "Libre"), 10) + " "
                   + Pad.right(t("sysman.col.usepct", "Use%", "Util.%"), 7))
        report.rule(66)
        for volume in stats.volumes {
            report.add(Pad.cell(volume.label.isEmpty ? volume.device : volume.label, 24) + " "
                       + Pad.right(DCLixMachineStats.humanSize(volume.totalBytes), 10) + " "
                       + Pad.right(DCLixMachineStats.humanSize(volume.usedBytes), 10) + " "
                       + Pad.right(DCLixMachineStats.humanSize(volume.freeBytes), 10) + " "
                       + Pad.right(String(format: "%.1f%%", volume.percentUsed), 7))
        }
        if stats.volumes.isEmpty {
            report.add("  " + t("sysman.novolumes", "(no volumes reported)", "(aucun volume signalé)"))
        }
        return report.text
    }

    private func showMemory() -> String {
        let stats = host.dclixMachineStats
        var report = ReportBuilder()
        report.add(t("sysman.memtitle", "System Memory Resources on", "Ressources mémoire système au")
                   + " \(VMSTime.stamp(Date()))")
        report.add()
        report.add(Pad.cell(t("sysman.physmem", "Physical Memory Usage (bytes)",
                              "Mémoire physique (octets)"), 33)
                   + Pad.right(t("sysman.col.total", "Total", "Total"), 6)
                   + Pad.right(t("sysman.col.free", "Free", "Libre"), 12)
                   + Pad.right(t("sysman.col.inuse", "In Use", "Utilisée"), 12))
        report.add("  \(t("sysman.mainmem", "Main Memory", "Mémoire principale")) "
                   + "(\(DCLixMachineStats.humanSize(stats.memoryTotalBytes)))"
                   + Pad.right(String(stats.memoryTotalBytes), 14)
                   + Pad.right(String(stats.memoryFreeBytes), 12)
                   + Pad.right(String(stats.memoryUsedBytes), 12))
        report.add("  \(t("sysman.pctinuse", "Percent in use:", "Pourcentage utilisé :")) "
                   + String(format: "%.1f%%", stats.memoryPercentUsed))
        report.add()
        report.add(Pad.cell(t("sysman.pagefile", "Paging File Usage (bytes)",
                              "Fichier de pagination (octets)"), 33)
                   + Pad.right(t("sysman.col.total", "Total", "Total"), 6)
                   + Pad.right(t("sysman.col.free", "Free", "Libre"), 12)
                   + Pad.right(t("sysman.col.inuse", "In Use", "Utilisée"), 12))
        if stats.swapTotalBytes == 0 {
            report.add("  " + t("sysman.noswap", "(no paging file activated)",
                                "(aucun fichier de pagination actif)"))
        } else {
            report.add("  \(t("sysman.swap", "Swap", "Pagination"))"
                       + Pad.right(String(stats.swapTotalBytes), 26)
                       + Pad.right(String(stats.swapTotalBytes - stats.swapUsedBytes), 12)
                       + Pad.right(String(stats.swapUsedBytes), 12))
            report.add("  \(t("sysman.pctinuse", "Percent in use:", "Pourcentage utilisé :")) "
                       + String(format: "%.1f%%", stats.swapPercentUsed))
        }
        return report.text
    }

    private func showCPU() -> String {
        let stats = host.dclixMachineStats
        var report = ReportBuilder()
        report.add(t("sysman.cputitle", "CPU Configuration", "Configuration processeur"))
        report.rule(60, "=")
        report.add("  " + Pad.left(t("sysman.f.arch", "Architecture:", "Architecture :"), 20) + stats.architecture)
        report.add("  " + Pad.left(t("sysman.f.physcpu", "Physical CPUs:", "Processeurs physiques :"), 20)
                   + String(stats.physicalCPUs))
        report.add("  " + Pad.left(t("sysman.f.logcpu", "Logical CPUs:", "Processeurs logiques :"), 20)
                   + String(stats.logicalCPUs))
        if stats.cpuFrequencyMHz > 0 {
            report.add("  " + Pad.left(t("sysman.f.freq", "Current frequency:", "Fréquence actuelle :"), 20)
                       + String(format: "%.2f MHz", stats.cpuFrequencyMHz))
        }
        report.add("  " + Pad.left(t("cluster.f.boot", "Boot time:", "Démarrage :"), 20)
                   + VMSTime.stamp(stats.bootTime))
        report.add("  " + Pad.left(t("cluster.col.uptime", "Uptime", "Disponibilité") + ":", 20)
                   + VMSTime.delta(stats.uptime))
        if !stats.perCPUPercent.isEmpty {
            report.add()
            report.add(t("sysman.percpu", "Per-CPU usage:", "Charge par processeur :"))
            for (index, percent) in stats.perCPUPercent.enumerated() {
                report.add(String(format: "  CPU %2d: %6.1f%%", index, percent))
            }
        }
        return report.text
    }

    private func showConfiguration() -> String {
        let stats = host.dclixMachineStats
        var report = ReportBuilder()
        report.add(t("sysman.conftitle", "System Configuration", "Configuration système"))
        report.rule(60, "=")
        func row(_ label: String, _ value: String) { report.add("  " + Pad.left(label, 20) + value) }
        row(t("sysman.f.nodename", "Node name:", "Nom du nœud :"), host.dclixNodeName)
        row(t("sysman.f.os", "Operating system:", "Système d'exploitation :"),
            "\(host.dclixOperatingSystemTitle) \(host.dclixOperatingSystemVersion)")
        row(t("sysman.f.arch", "Architecture:", "Architecture :"), stats.architecture)
        row("CPUs:", String(stats.logicalCPUs))
        row(t("cluster.f.memory", "Memory:", "Mémoire :"),
            DCLixMachineStats.humanSize(stats.memoryTotalBytes))
        report.add()
        row(t("sysman.f.currentuser", "Current user:", "Utilisateur courant :"), host.dclixUserName)
        row(t("users.col.terminal", "Terminal", "Terminal") + ":", host.dclixTerminalName)
        row(t("sysman.f.defaultdir", "Default directory:", "Répertoire par défaut :"),
            "\(host.dclixDefaultDevice)\(host.dclixDefaultDirectory)")
        report.add()
        row(t("sysman.f.boottime", "System boot time:", "Démarrage du système :"),
            VMSTime.stamp(stats.bootTime))
        row(t("cluster.col.uptime", "Uptime", "Disponibilité") + ":", VMSTime.delta(stats.uptime))
        row(t("sysman.f.cluster", "Cluster:", "Cluster :"),
            t("sysman.clustersummary",
              "\(cluster.nodes().count) node(s), quorum \(cluster.quorum) of \(cluster.expectedVotes) vote(s)",
              "\(cluster.nodes().count) nœud(s), quorum \(cluster.quorum) sur \(cluster.expectedVotes) voix"))
        return report.text
    }

    private func showStartup() -> String {
        var report = ReportBuilder()
        report.add(t("sysman.startuptitle", "Startup File Configuration",
                     "Configuration des fichiers de démarrage"))
        report.rule(60, "=")
        report.add(Pad.cell(t("sysman.col.file", "File", "Fichier"), 30)
                   + Pad.cell(t("uaf.col.status", "Status", "État"), 10)
                   + t("sysman.col.phase", "Phase", "Phase"))
        report.rule(60)
        for entry in sysgen.startupFiles() {
            let phase: String
            switch entry.name {
            case "SYLOGICALS.COM":     phase = "LPBEGIN"
            case "SYCONFIG.COM":       phase = "LPBETA"
            case "SYSTARTUP_VMS.COM":  phase = "END"
            case "CLUSTER_CONFIG.COM": phase = "LPMAIN"
            default:                   phase = "-"
            }
            report.add(Pad.cell(entry.name, 30)
                       + Pad.cell(entry.enabled
                                  ? t("word.enabledcaps", "ENABLED", "ACTIVÉ")
                                  : t("word.disabledcaps", "DISABLED", "DÉSACTIVÉ"), 10)
                       + phase)
        }
        return report.text
    }

    private func showEnvironment() -> String {
        var report = ReportBuilder()
        report.add(contentsOf: environmentLines())
        report.add()

        let logicals = host.dclixAllLogicals()
        if !logicals.isEmpty {
            report.add(t("sysman.logicals", "Logical names:", "Noms logiques :"))
            for (name, value) in logicals.sorted(by: { $0.key < $1.key }) {
                report.add("    \(Pad.cell(name, 24)) = \"\(value)\"")
            }
            report.add()
        }
        let symbols = host.dclixAllSymbols()
        if !symbols.isEmpty {
            report.add(t("sysman.symbols", "Symbols:", "Symboles :"))
            for (name, value) in symbols.sorted(by: { $0.key < $1.key }) {
                report.add("    \(Pad.cell(name, 24)) = \"\(value)\"")
            }
        }
        return report.text
    }

    // MARK: -- SET

    private func set(_ command: DCLixCommand) -> String {
        guard let what = command.parameters.first?.uppercased() else {
            return DCLixStatus.missingParameter("SYSMAN", DCLixStatus.Element.parameter).message
        }
        let rest = Array(command.parameters.dropFirst())

        switch true {
        case DCLixCommand.matches(what, "PARAMETER", min: 3),
             DCLixCommand.matches(what, "PARAMETERS", min: 3):
            return setParameter(rest, command: command)

        case DCLixCommand.matches(what, "TIMEZONE", min: 4):
            guard let zone = rest.first else {
                return DCLixStatus.missingParameter("SYSMAN", DCLixStatus.Element.timezone).message
            }
            return sysgen.setTimezone(zone).message

        case DCLixCommand.matches(what, "QUEUE", min: 3):
            guard let name = rest.first else {
                return DCLixStatus.missingParameter("SYSMAN", DCLixStatus.Element.queueName).message
            }
            if command.hasQualifier("START", min: 4) { return queues.startQueue(name).message }
            if command.hasQualifier("STOP", min: 4)  { return queues.stopQueue(name).message }
            return DCLixStatus.error("SYSMAN", "SYNTAX", "missing qualifier (/START or /STOP)",
                                     fr: "qualificateur absent (/START ou /STOP)").message

        case DCLixCommand.matches(what, "STARTUP", min: 5):
            guard let name = rest.first else {
                return DCLixStatus.missingParameter("SYSMAN", DCLixStatus.Element.startupFile).message
            }
            if command.hasQualifier("ENABLE", min: 3) {
                return sysgen.setStartupFile(name, enabled: true).message
            }
            if command.hasQualifier("DISABLE", min: 3) {
                return sysgen.setStartupFile(name, enabled: false).message
            }
            return DCLixStatus.error("SYSMAN", "SYNTAX", "missing qualifier (/ENABLE or /DISABLE)",
                                     fr: "qualificateur absent (/ENABLE ou /DISABLE)").message

        case DCLixCommand.matches(what, "ENVIRONMENT", min: 3):
            return setEnvironment(command)

        default:
            return DCLixStatus.error("SYSMAN", "INVPARAM", "invalid parameter - \(what)",
                                     fr: "paramètre invalide - \(what)").message
        }
    }

    private func setParameter(_ parameters: [String], command: DCLixCommand) -> String {
        // Accept "SET PARAMETER GBLPAGES=40000", "SET PARAMETER GBLPAGES 40000"
        // and "SET PARAMETER/DEFAULT".
        if command.hasQualifier("DEFAULT", min: 3) && parameters.isEmpty {
            return sysgen.useDefaults().message
        }
        guard let first = parameters.first else {
            return DCLixStatus.missingParameter("SYSMAN", DCLixStatus.Element.parameterSpec).message
        }
        var name = first
        var valueText: String?
        if let equals = first.firstIndex(of: "=") {
            name = String(first[..<equals])
            valueText = String(first[first.index(after: equals)...])
        } else if parameters.count >= 2 {
            valueText = parameters[1]
        }
        guard let valueText else {
            return DCLixStatus.error("SYSMAN", "SYNTAX",
                                     "invalid parameter syntax (use NAME=VALUE)",
                                     fr: "syntaxe de paramètre invalide (utilisez NOM=VALEUR)").message
        }
        guard let value = Int(valueText) else {
            return DCLixStatus.error("SYSMAN", "BADVALUE",
                                     "\(name.uppercased()) requires an integer value",
                                     fr: "\(name.uppercased()) exige une valeur entière").message
        }
        return sysgen.set(name, to: value).message
    }

    private func setEnvironment(_ command: DCLixCommand) -> String {
        if command.hasQualifier("CLUSTER", min: 4) {
            environmentIsCluster = true
            environmentNodes = cluster.nodes().filter { $0.state == .member }.map(\.name)
            return environmentLines().joined(separator: "\n") + "\n"
        }
        if let node = command.qualifierValue("NODE", min: 3) ?? command.parameters.dropFirst().first {
            let name = node.uppercased()
            guard cluster.node(named: name) != nil else {
                return DCLixStatus.error("SYSMAN", "NOSUCHNODE",
                                         "node \(name) is not a cluster member",
                                         fr: "le nœud \(name) n'est pas membre du cluster").message
            }
            environmentIsCluster = false
            environmentNodes = [name]
            return environmentLines().joined(separator: "\n") + "\n"
        }
        environmentIsCluster = false
        environmentNodes = [host.dclixNodeName.uppercased()]
        return environmentLines().joined(separator: "\n") + "\n"
    }

    // MARK: -- DO

    private func doCommand(_ command: DCLixCommand, line: String) -> String {
        // Everything after the verb, verbatim, so quoting survives.
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let space = trimmed.firstIndex(of: " ") else {
            return DCLixStatus.missingParameter("SYSMAN", DCLixStatus.Element.command).message
        }
        let dclCommand = String(trimmed[trimmed.index(after: space)...])
            .trimmingCharacters(in: .whitespaces)
        guard !dclCommand.isEmpty else {
            return DCLixStatus.missingParameter("SYSMAN", DCLixStatus.Element.command).message
        }
        guard let runner = commandRunner else {
            return DCLixStatus.error("SYSMAN", "NOPARSE", "DCL parser not available",
                                     fr: "analyseur DCL indisponible").message
        }

        var report = ReportBuilder()
        for node in environmentNodes {
            report.add(DCLixStatus.info("SYSMAN", "OUTPUT",
                                        "command execution on node \(node)",
                                        fr: "exécution de la commande sur le nœud \(node)").line)
            if node == host.dclixNodeName.uppercased() {
                let output = runner(dclCommand)
                if !output.isEmpty {
                    report.add(contentsOf: output
                        .split(separator: "\n", omittingEmptySubsequences: false)
                        .map(String.init))
                }
            } else {
                // Remote nodes are simulated: the command is accepted and
                // acknowledged, as it would be over SCS.
                report.add(DCLixStatus.info("SYSMAN", "REMOTE",
                                            "\(dclCommand) accepted on \(node)",
                                            fr: "\(dclCommand) acceptée sur \(node)").line)
            }
        }
        return report.text
    }

    // MARK: -- PARAMETERS / STARTUP / IO subcommands
    //
    // Real SYSMAN groups these under their own verbs; the Python has only
    // SHOW/SET. Supporting both spellings means procedures copied from a
    // real system's SYSMAN scripts run here.

    private func parametersSubcommand(_ command: DCLixCommand) -> String {
        guard let action = command.parameters.first?.uppercased() else {
            return DCLixStatus.missingParameter("SYSMAN", t("elem.subcmd", "subcommand", "sous-commande")).message
        }
        switch true {
        case DCLixCommand.matches(action, "SHOW", min: 2):
            return showParameter(command.parameters.dropFirst().first,
                                 full: command.hasQualifier("FULL", min: 3))
        case DCLixCommand.matches(action, "SET", min: 3):
            return setParameter(Array(command.parameters.dropFirst()), command: command)
        case DCLixCommand.matches(action, "USE", min: 3):
            let source = command.parameters.dropFirst().first?.uppercased() ?? "ACTIVE"
            return DCLixStatus.info("SYSMAN", "PARUSE",
                                    "parameter source \(source) selected",
                                    fr: "source de paramètres \(source) sélectionnée").message
        case DCLixCommand.matches(action, "WRITE", min: 3):
            let target = command.parameters.dropFirst().first?.uppercased() ?? "ACTIVE"
            return DCLixStatus.info("SYSMAN", "PARWRITE",
                                    "parameters written to \(target)",
                                    fr: "paramètres écrits dans \(target)").message
        case DCLixCommand.matches(action, "DEFAULT", min: 3):
            return sysgen.useDefaults().message
        default:
            return DCLixStatus.error("SYSMAN", "INVPARAM",
                                     "invalid PARAMETERS subcommand - \(action)",
                                     fr: "sous-commande PARAMETERS invalide - \(action)").message
        }
    }

    private func startupSubcommand(_ command: DCLixCommand) -> String {
        guard let action = command.parameters.first?.uppercased() else {
            return showStartup()
        }
        switch true {
        case DCLixCommand.matches(action, "SHOW", min: 2):
            return showStartup()
        case DCLixCommand.matches(action, "ENABLE", min: 3):
            guard let file = command.parameters.dropFirst().first else {
                return DCLixStatus.missingParameter("SYSMAN", DCLixStatus.Element.fileSpecification).message
            }
            return sysgen.setStartupFile(file, enabled: true).message
        case DCLixCommand.matches(action, "DISABLE", min: 3):
            guard let file = command.parameters.dropFirst().first else {
                return DCLixStatus.missingParameter("SYSMAN", DCLixStatus.Element.fileSpecification).message
            }
            return sysgen.setStartupFile(file, enabled: false).message
        default:
            return DCLixStatus.error("SYSMAN", "INVPARAM",
                                     "invalid STARTUP subcommand - \(action)",
                                     fr: "sous-commande STARTUP invalide - \(action)").message
        }
    }

    private func ioSubcommand(_ command: DCLixCommand) -> String {
        guard let action = command.parameters.first?.uppercased() else {
            return DCLixStatus.missingParameter("SYSMAN", t("elem.subcmd", "subcommand", "sous-commande")).message
        }
        switch true {
        case DCLixCommand.matches(action, "AUTOCONFIGURE", min: 4):
            return DCLixStatus.info("SYSMAN", "IOAUTO",
                                    "autoconfiguration complete, 0 new devices found",
                                    fr: "autoconfiguration terminée, 0 nouveau périphérique").message
        case DCLixCommand.matches(action, "SHOW", min: 2):
            let stats = host.dclixMachineStats
            var report = ReportBuilder()
            report.add(Pad.cell(t("sysman.col.device", "Device", "Périphérique"), 25)
                       + t("uaf.col.status", "Status", "État"))
            report.rule(48)
            for volume in stats.volumes {
                report.add(Pad.cell(volume.label.isEmpty ? volume.device : volume.label, 25)
                           + t("sysman.io.mounted", "Online, mounted", "En ligne, monté"))
            }
            report.add(Pad.cell(host.dclixTerminalName, 25)
                       + t("sysman.io.allocated", "Online, allocated", "En ligne, alloué"))
            return report.text
        default:
            return DCLixStatus.error("SYSMAN", "INVPARAM",
                                     "invalid IO subcommand - \(action)",
                                     fr: "sous-commande IO invalide - \(action)").message
        }
    }

    // MARK: -- HELP

    private func help(_ command: DCLixCommand) -> String {
        guard let topic = command.parameters.first?.uppercased() else {
            return t("sysman.help.main", """
            Available SYSMAN commands:

            Display
              SHOW PARAMETER [name] [/FULL]  system parameters
              SHOW DISK                      mounted volumes
              SHOW MEMORY                    physical and paging memory
              SHOW CPU                       processor configuration
              SHOW CONFIGURATION             node summary
              SHOW QUEUE [name]              batch and print queues
              SHOW STARTUP                   startup file configuration
              SHOW ENVIRONMENT               command environment, logicals, symbols
              SHOW CLUSTER                   cluster membership and quorum

            Configure
              SET PARAMETER name=value       change a SYSGEN parameter
              SET PARAMETER/DEFAULT          restore every parameter
              SET TIMEZONE zone
              SET QUEUE queue/START|/STOP
              SET STARTUP file/ENABLE|/DISABLE
              SET ENVIRONMENT/NODE=name      target one node
              SET ENVIRONMENT/CLUSTER        target every member

            Grouped forms
              PARAMETERS SHOW|SET|USE|WRITE|DEFAULT
              STARTUP SHOW|ENABLE|DISABLE file
              IO SHOW|AUTOCONFIGURE

            Utility
              DO command                     run a DCL command in the environment
              HELP [topic]                   this text
              EXIT                           return to DCL

            Parameter changes affect the simulated system only.

            """, """
            Commandes SYSMAN disponibles :

            Affichage
              SHOW PARAMETER [nom] [/FULL]   paramètres système
              SHOW DISK                      volumes montés
              SHOW MEMORY                    mémoire physique et pagination
              SHOW CPU                       configuration processeur
              SHOW CONFIGURATION             synthèse du nœud
              SHOW QUEUE [nom]               files de traitement et d'impression
              SHOW STARTUP                   fichiers de démarrage
              SHOW ENVIRONMENT               environnement, noms logiques, symboles
              SHOW CLUSTER                   membres du cluster et quorum

            Configuration
              SET PARAMETER nom=valeur       modifier un paramètre SYSGEN
              SET PARAMETER/DEFAULT          rétablir tous les paramètres
              SET TIMEZONE fuseau
              SET QUEUE file/START|/STOP
              SET STARTUP fichier/ENABLE|/DISABLE
              SET ENVIRONMENT/NODE=nom       cibler un nœud
              SET ENVIRONMENT/CLUSTER        cibler tous les membres

            Formes groupées
              PARAMETERS SHOW|SET|USE|WRITE|DEFAULT
              STARTUP SHOW|ENABLE|DISABLE fichier
              IO SHOW|AUTOCONFIGURE

            Utilitaire
              DO commande                    exécuter une commande DCL dans l'environnement
              HELP [sujet]                   ce texte
              EXIT                           revenir à DCL

            Les modifications de paramètres n'affectent que le système simulé.

            """)
        }
        switch topic {
        case "SHOW", "DISPLAY":
            return t("sysman.help.show", """
            SHOW -- display system information.

              SYSMAN> SHOW PARAMETER
              SYSMAN> SHOW PARAMETER GBLPAGES/FULL
              SYSMAN> SHOW MEMORY
              SYSMAN> SHOW CLUSTER

            """, """
            SHOW -- afficher des informations système.

              SYSMAN> SHOW PARAMETER
              SYSMAN> SHOW PARAMETER GBLPAGES/FULL
              SYSMAN> SHOW MEMORY
              SYSMAN> SHOW CLUSTER

            """)
        case "SET":
            return t("sysman.help.set", """
            SET -- change the simulated system configuration.

              SYSMAN> SET PARAMETER GBLPAGES=40000
              SYSMAN> SET TIMEZONE CET
              SYSMAN> SET QUEUE SYS$BATCH/STOP
              SYSMAN> SET STARTUP CLUSTER_CONFIG.COM/ENABLE
              SYSMAN> SET ENVIRONMENT/CLUSTER

            A static parameter reports that a reboot is required; a
            dynamic one takes effect at once.

            """, """
            SET -- modifier la configuration du système simulé.

              SYSMAN> SET PARAMETER GBLPAGES=40000
              SYSMAN> SET TIMEZONE CET
              SYSMAN> SET QUEUE SYS$BATCH/STOP
              SYSMAN> SET STARTUP CLUSTER_CONFIG.COM/ENABLE
              SYSMAN> SET ENVIRONMENT/CLUSTER

            Un paramètre statique signale qu'un redémarrage est nécessaire ;
            un paramètre dynamique prend effet immédiatement.

            """)
        case "DO":
            return t("sysman.help.do", """
            DO -- run a DCL command on every node in the environment.

              SYSMAN> SET ENVIRONMENT/CLUSTER
              SYSMAN> DO SHOW TIME

            The local node runs the command for real; remote members
            acknowledge it, as they would over SCS.

            """, """
            DO -- exécuter une commande DCL sur chaque nœud de l'environnement.

              SYSMAN> SET ENVIRONMENT/CLUSTER
              SYSMAN> DO SHOW TIME

            Le nœud local exécute réellement la commande ; les membres
            distants l'acquittent, comme ils le feraient via SCS.

            """)
        default:
            return DCLixStatus.warning("SYSMAN", "NOTOPIC",
                                       "no help available for \(topic)",
                                       fr: "aucune aide disponible pour \(topic)").message
        }
    }
}
