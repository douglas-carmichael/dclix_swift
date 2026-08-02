import Foundation

/// What handling a line produced.
public enum DCLixOutcome: Equatable {
    /// DCLix doesn't own this verb -- the host should carry on with its
    /// own dispatch (and, if it has nothing either, report IVVERB).
    case notHandled
    /// Plain text to print.
    case output(String)
    /// A line-mode subshell was entered (AUTHORIZE, SYSMAN). The host
    /// prints `banner`, switches its prompt to `prompt`, and routes every
    /// subsequent line to `handleSubshellLine` until `isSubshellActive`
    /// goes false.
    case enteredSubshell(banner: String, prompt: String)
    /// A DECforms full-screen form was entered. The host writes `raw`
    /// straight to the terminal (it already contains the alternate-screen
    /// switch and the first frame) and routes keystrokes to
    /// `handleFormBytes` until `isFullScreenActive` goes false.
    case enteredFullScreen(raw: String)
}

/// The single object a host DCL engine talks to.
///
/// Design rule: DCLixKit never overrides the app. `handle(_:)` returns
/// `.notHandled` for anything the host engine already simulates, so its
/// domain model, alarms and every verb it owns keep their existing
/// behaviour untouched. DCLix only answers what the engine has no
/// implementation for.
@MainActor
public final class DCLix {

    public let host: DCLixHost
    public let services: DCLixServices
    public let lexicals: LexicalFunctions

    /// A line-mode utility (UAF>, SYSMAN>) currently owning input.
    private var subshell: DCLixSubshell?
    /// A DECforms session currently owning the screen.
    private var forms: DECFormsSession?

    /// Set by the host so SYSMAN's `DO` can re-enter DCL. Takes a command
    /// line, returns what the engine printed.
    public var commandRunner: ((String) -> String)? {
        didSet { (subshell as? SysmanUtility)?.commandRunner = commandRunner }
    }

    /// The width DECforms panels are drawn at. 78 matches the engine's
    /// own full-screen utilities.
    public var formWidth: Int = 78

    public init(host: DCLixHost) {
        self.host = host
        // Point the string table at the host BEFORE building the services:
        // seeding SYSUAF and the cluster writes localized event text.
        DCLixStrings.current = host.dclixLanguage
        DCLixStrings.hostTranslator = { [weak host] key in
            guard let translator = host as? DCLixLocalizing else { return nil }
            // A sentinel the host can't produce: getting it back means the
            // host has no entry for this key, so the package's own text wins.
            let sentinel = "\u{0}"
            let translated = translator.dclixLocalized(key, default: sentinel)
            return translated == sentinel ? nil : translated
        }
        self.services = DCLixServices(host: host)
        self.lexicals = LexicalFunctions(host: host, services: services)
    }

    /// Re-read the host's language. Called at every entry point, so a
    /// runtime EN/FR switch takes effect on the very next command without
    /// the host having to notify anything.
    private func syncLanguage() {
        if DCLixStrings.current != host.dclixLanguage {
            DCLixStrings.current = host.dclixLanguage
        }
    }

    // MARK: -- input routing

    public var isSubshellActive: Bool { subshell?.isActive == true }
    public var isFullScreenActive: Bool { forms?.isActive == true }
    /// True while DCLix owns the terminal in any mode.
    public var isCapturingInput: Bool { isSubshellActive || isFullScreenActive }
    /// The prompt to show while a subshell is active.
    public var prompt: String? { isSubshellActive ? subshell?.prompt : nil }

    /// Route one line typed at a DCLix subshell prompt.
    public func handleSubshellLine(_ line: String) -> String {
        syncLanguage()
        guard let subshell else { return "" }
        let text = subshell.handle(line: line)
        if !subshell.isActive { self.subshell = nil }
        return text
    }

    /// Route raw keystrokes to the active DECforms session. Returns the
    /// raw bytes to emit, whether the session ended, and any text to
    /// print on the scrolling screen afterwards.
    public func handleFormBytes(_ bytes: [UInt8]) -> (raw: String, finished: Bool, message: String) {
        syncLanguage()
        guard let forms else { return ("", true, "") }
        let result = forms.handle(bytes: bytes)
        if result.finished { self.forms = nil }
        return (result.output, result.finished, result.message)
    }

    /// Force everything closed -- the host logging out, or Ctrl/Y at the
    /// engine level. Returns raw bytes and closing text to emit.
    @discardableResult
    public func abort() -> (raw: String, message: String) {
        var message = ""
        if let subshell, subshell.isActive {
            message += subshell.forceExit()
            self.subshell = nil
        }
        if let forms {
            let result = forms.forceExit()
            self.forms = nil
            return (result.output, message + result.message)
        }
        return ("", message)
    }

    // MARK: -- verb dispatch

    /// Offer a command line to DCLix. Call this from the host engine's
    /// `default:` branch, before it reports an unrecognized verb.
    public func handle(_ line: String) -> DCLixOutcome {
        let command = DCLixCommand.parse(line)
        return handle(command)
    }

    /// The same, when the host has already parsed the line.
    public func handle(_ command: DCLixCommand) -> DCLixOutcome {
        syncLanguage()
        let verb = command.verb
        guard !verb.isEmpty else { return .notHandled }
        services.touch(image: verb)

        // -- layered-product language compilers ------------------------
        if let language = LanguageCatalog.entry(forVerb: verb) {
            guard let filespec = command.parameters.first else {
                return .output(DCLixStatus.error(language.verb, "MISSINGPARAM",
                                                 "missing \(language.verb) program specification",
                                                 fr: "spécification de programme \(language.verb) absente").message)
            }
            if host.dclixIsDryRun {
                return .output(DCLixStatus.info(language.verb, "DRYRUN",
                                               "would compile and run \(filespec)",
                                               fr: "compilerait et exécuterait \(filespec)").message)
            }
            return .output(language.run(services.languageContext, filespec))
        }

        // -- system-management utilities -------------------------------
        switch true {
        case DCLixCommand.matches(verb, "SYSMAN", min: 3):
            return enterSysman(command)

        case DCLixCommand.matches(verb, "AUTHORIZE", min: 4), verb == "UAF":
            return enterAuthorize(command)

        case verb == "SYSMGR" || DCLixCommand.matches(verb, "SYSMANAGER", min: 6):
            return enterForms(SystemManagementMenu(host: host, services: services))

        case verb == "MCR":
            // MCR <utility> -- the RSX-compatibility route into AUTHORIZE
            // and SYSMAN that real procedures still use.
            guard let utility = command.parameters.first?.uppercased() else {
                return .output(DCLixStatus.missingParameter("MCR", DCLixStatus.Element.utilityName).message)
            }
            let rest = DCLixCommand(verb: utility,
                                    parameters: Array(command.parameters.dropFirst()),
                                    qualifiers: command.qualifiers,
                                    rawLine: command.rawLine)
            if utility == "AUTHORIZE" || utility == "UAF" { return enterAuthorize(rest) }
            if utility == "SYSMAN" { return enterSysman(rest) }
            if utility == "SYSGEN" { return .output(sysgenReport(rest)) }
            return .output(DCLixStatus.error("MCR", "NOSUCHIMG",
                                             "no such image - \(utility)",
                                             fr: "image inexistante - \(utility)").message)

        case DCLixCommand.matches(verb, "CLUSTERUI", min: 7):
            return enterForms(ClusterForm(host: host, cluster: services.cluster))

        default:
            return .notHandled
        }
    }

    // MARK: -- SHOW / SET supplements
    //
    // SHOW and SET already exist in both engines, richly. These let the
    // host offer DCLix the keywords it doesn't recognise, so `SHOW
    // CLUSTER` and `SET SECURITY` work without DCLix ever shadowing
    // the verbs and keywords the host owns.

    /// Handle a `SHOW <keyword>` the host doesn't implement. Returns nil
    /// when the keyword isn't ours.
    public func handleShow(_ command: DCLixCommand) -> String? {
        syncLanguage()
        guard let keyword = command.parameters.first?.uppercased() else { return nil }
        guard !isReserved(keyword, for: "SHOW") else { return nil }
        let rest = Array(command.parameters.dropFirst())

        switch true {
        case DCLixCommand.matches(keyword, "CLUSTER", min: 4):
            if command.hasQualifier("NODE", min: 3) {
                let name = command.qualifierValue("NODE", min: 3) ?? rest.first ?? host.dclixNodeName
                return services.cluster.formatNode(name)
            }
            if command.hasQualifier("CONNECTIONS", min: 4) { return services.cluster.formatConnections() }
            if command.hasQualifier("TRAFFIC", min: 4) { return services.cluster.formatTraffic() }
            if command.hasQualifier("EVENTS", min: 4) { return services.cluster.formatEvents() }
            if command.hasQualifier("LOCKS", min: 4) { return services.cluster.formatLocks() }
            return services.cluster.formatSummary()

        case DCLixCommand.matches(keyword, "QUEUE", min: 3),
             DCLixCommand.matches(keyword, "QUEUES", min: 5):
            return services.queues.formatShowQueue(rest.first,
                                                   full: command.hasQualifier("FULL", min: 3),
                                                   includeCompleted: command.hasQualifier("ALL", min: 3))

        case DCLixCommand.matches(keyword, "ENTRY", min: 3):
            guard let number = rest.first.flatMap({ Int($0) }) else {
                return services.queues.formatShowQueue(nil, full: true, includeCompleted: true)
            }
            return services.queues.formatEntry(number)

        case DCLixCommand.matches(keyword, "SECURITY", min: 3),
             DCLixCommand.matches(keyword, "PROTECTION", min: 4):
            guard let filespec = rest.first else {
                return "  SYSTEM=RWED, OWNER=RWED, GROUP=RE, WORLD=NO\n"   // identifiers
            }
            let owner = services.currentUser?.username ?? host.dclixUserName
            return services.acl.formatSecurity(filespec, ownerName: owner)

        case DCLixCommand.matches(keyword, "IDENTIFIER", min: 3):
            let identifiers = services.uaf.identifiers()
            var report = ReportBuilder()
            report.add(Pad.cell(t("uaf.i.name", "Identifier", "Identificateur"), 24)
                       + Pad.cell(t("uaf.i.value2", "Value", "Valeur"), 18)
                       + t("show.col.attributes", "Attributes", "Attributs"))
            report.rule(66)
            for (name, description) in identifiers.sorted(by: { $0.key < $1.key }) {
                report.add(Pad.cell(name, 24)
                           + Pad.cell(UAFManager.identifierValue(name), 18)
                           + description)
            }
            return report.text

        case DCLixCommand.matches(keyword, "USERS", min: 4):
            return command.hasQualifier("FULL", min: 3)
                ? services.sessions.formatShowUsersFull(node: host.dclixNodeName)
                : services.sessions.formatShowUsers(node: host.dclixNodeName,
                                                    username: rest.first)

        case DCLixCommand.matches(keyword, "PRIVILEGES", min: 4):
            var report = ReportBuilder()
            report.add(t("show.processpriv", "Process privileges:", "Privilèges du processus :"))
            report.add(contentsOf: Privilege.format(services.privileges.enabled))
            report.add()
            report.add(t("show.processids", "Process rights identifiers:",
                         "Identificateurs de droits du processus :"))
            let identifiers = services.currentUser?.rightsIdentifiers ?? []
            report.add("  " + (identifiers.isEmpty
                               ? t("word.none", "(none)", "(aucun)")
                               : identifiers.joined(separator: " ")))
            return report.text

        case DCLixCommand.matches(keyword, "ACCOUNTING", min: 5):
            return services.accounting.formatReport(full: command.hasQualifier("FULL", min: 3),
                                                    node: host.dclixNodeName)

        case DCLixCommand.matches(keyword, "SYSGEN", min: 5),
             DCLixCommand.matches(keyword, "PARAMETER", min: 5):
            return sysgenReport(command)

        default:
            return nil
        }
    }

    /// Handle a `SET <keyword>` the host doesn't implement.
    public func handleSet(_ command: DCLixCommand) -> String? {
        syncLanguage()
        guard let keyword = command.parameters.first?.uppercased() else { return nil }
        guard !isReserved(keyword, for: "SET") else { return nil }
        let rest = Array(command.parameters.dropFirst())

        switch true {
        case DCLixCommand.matches(keyword, "SECURITY", min: 3):
            guard let filespec = rest.first else {
                return DCLixStatus.missingParameter("SET", DCLixStatus.Element.fileSpecification).message
            }
            var output = ""
            if let protection = command.qualifierValue("PROTECTION", min: 4) {
                output += services.acl.setProtection(ProtectionMask.parse(protection),
                                                     on: filespec).message
            }
            if let owner = command.qualifierValue("OWNER", min: 3) {
                output += services.acl.setOwner(owner, on: filespec).message
            }
            if let ace = command.qualifierValue("ACL", min: 3) {
                if let entry = ACLEntry.parse(ace) {
                    output += services.acl.addACE(entry, to: filespec).message
                } else {
                    output += DCLixStatus.error("SET", "IVACE", "invalid ACE - \(ace)",
                                              fr: "ACE invalide - \(ace)").message
                }
            }
            if command.hasQualifier("DELETE", min: 3) && command.hasQualifier("ACL", min: 3) {
                output += services.acl.deleteACL(on: filespec).message
            }
            return output.isEmpty
                ? DCLixStatus.missingParameter("SET", t("elem.secqual", "/PROTECTION, /OWNER or /ACL",
                                                      "/PROTECTION, /OWNER ou /ACL")).message
                : output

        case DCLixCommand.matches(keyword, "ACL", min: 3):
            guard let filespec = rest.first else {
                return DCLixStatus.missingParameter("SET", DCLixStatus.Element.fileSpecification).message
            }
            if command.hasQualifier("DELETE", min: 3) {
                return services.acl.deleteACL(on: filespec).message
            }
            guard let ace = command.qualifierValue("ACL", min: 3)
                    ?? command.qualifierValue("ACE", min: 3),
                  let entry = ACLEntry.parse(ace) else {
                return DCLixStatus.missingParameter("SET", "/ACL=(...)").message
            }
            return services.acl.addACE(entry, to: filespec).message

        case DCLixCommand.matches(keyword, "QUEUE", min: 3):
            guard let name = rest.first else {
                return DCLixStatus.missingParameter("SET", DCLixStatus.Element.queueName).message
            }
            if command.hasQualifier("START", min: 4) { return services.queues.startQueue(name).message }
            if command.hasQualifier("STOP", min: 4) { return services.queues.stopQueue(name).message }
            return DCLixStatus.missingParameter("SET", t("elem.startstop", "/START or /STOP", "/START ou /STOP")).message

        case DCLixCommand.matches(keyword, "ENTRY", min: 3):
            guard let number = rest.first.flatMap({ Int($0) }) else {
                return DCLixStatus.missingParameter("SET", DCLixStatus.Element.entryNumber).message
            }
            if command.hasQualifier("HOLD", min: 3) { return services.queues.holdEntry(number).message }
            if command.hasQualifier("RELEASE", min: 3) || command.hasQualifier("NOHOLD", min: 5) {
                return services.queues.releaseEntry(number).message
            }
            return DCLixStatus.missingParameter("SET", t("elem.holdrelease", "/HOLD or /RELEASE", "/HOLD ou /RELEASE")).message

        case DCLixCommand.matches(keyword, "PROCESS", min: 4):
            guard let list = command.qualifierValue("PRIVILEGE", min: 4) else { return nil }
            let removing = list.uppercased().hasPrefix("NO")
            let privileges = Privilege.parseList(
                removing ? String(list.dropFirst(2)) : list)
            if removing {
                services.privileges.disable(privileges)
                return DCLixStatus.info("SET", "PRVDIS",
                                        "privileges disabled",
                                        fr: "privilèges désactivés").message
            }
            let refused = services.privileges.enable(privileges)
            guard refused.isEmpty else {
                return DCLixStatus.fatal("SYSTEM", "NOPRIV",
                                         "not authorized for \(refused.joined(separator: ", "))",
                                         fr: "non autorisé pour \(refused.joined(separator: ", "))").message
            }
            return DCLixStatus.info("SET", "PRVENA", "privileges enabled",
                                    fr: "privilèges activés").message

        default:
            return nil
        }
    }

    /// True when the host's own engine implements this keyword, honouring
    /// DCL abbreviation: a host that reserves `CLUSTER` also reserves
    /// `CLUS`, so `SHOW CLUS` can't slip past to a DCLix report.
    private func isReserved(_ keyword: String, for verb: String) -> Bool {
        let reserved = host.dclixReservedKeywords(for: verb)
        guard !reserved.isEmpty else { return false }
        return reserved.contains { DCLixCommand.matches(keyword, $0, min: 1) }
    }

    /// The keywords DCLix *would* answer, minus anything the host has
    /// reserved. Useful for a host's HELP text, so it advertises only what
    /// is actually reachable.
    public func availableShowKeywords() -> [String] {
        Self.showKeywords.filter { !isReserved($0, for: "SHOW") }.sorted()
    }

    public func availableSetKeywords() -> [String] {
        Self.setKeywords.filter { !isReserved($0, for: "SET") }.sorted()
    }

    static let showKeywords: Set<String> = [
        "CLUSTER", "QUEUE", "QUEUES", "ENTRY", "SECURITY", "PROTECTION",
        "IDENTIFIER", "USERS", "PRIVILEGES", "ACCOUNTING", "SYSGEN", "PARAMETER",
    ]
    static let setKeywords: Set<String> = [
        "SECURITY", "ACL", "QUEUE", "ENTRY", "PROCESS",
    ]

    // MARK: -- subshell / form entry

    private func enterAuthorize(_ command: DCLixCommand) -> DCLixOutcome {
        // AUTHORIZE with no parameters and a terminal: the DECforms front
        // end. With a command on the line (`UAF SHOW SMITH`) or in a
        // command procedure: the line-mode utility, so scripts still work.
        if host.dclixIsDryRun {
            return .output(DCLixStatus.info("UAF", "DRYRUN",
                                           "would open the AUTHORIZE utility",
                                           fr: "ouvrirait l'utilitaire AUTHORIZE").message)
        }
        let utility = AuthorizeUtility(uaf: services.uaf, host: host)
        if !command.parameters.isEmpty {
            // One-shot: run the command and return, as `MCR AUTHORIZE` does.
            let inline = command.rawLine
                .drop { !$0.isWhitespace }
                .trimmingCharacters(in: .whitespaces)
            return .output(utility.execute(inline))
        }
        if command.hasQualifier("INTERFACE", min: 3),
           command.qualifierValue("INTERFACE", min: 3)?.uppercased() == "CHARACTER" {
            subshell = utility
            return .enteredSubshell(banner: utility.enter(), prompt: utility.prompt)
        }
        return enterForms(AuthorizeForm(host: host, uaf: services.uaf))
    }

    private func enterSysman(_ command: DCLixCommand) -> DCLixOutcome {
        if host.dclixIsDryRun {
            return .output(DCLixStatus.info("SYSMAN", "DRYRUN",
                                           "would open the SYSMAN utility",
                                           fr: "ouvrirait l'utilitaire SYSMAN").message)
        }
        let utility = SysmanUtility(host: host,
                                    sysgen: services.sysgen,
                                    queues: services.queues,
                                    cluster: services.cluster)
        utility.commandRunner = commandRunner
        if !command.parameters.isEmpty {
            let inline = command.rawLine
                .drop { !$0.isWhitespace }
                .trimmingCharacters(in: .whitespaces)
            return .output(utility.execute(inline))
        }
        subshell = utility
        return .enteredSubshell(banner: utility.enter(), prompt: utility.prompt)
    }

    private func enterForms(_ screen: DECFormsScreen) -> DCLixOutcome {
        if host.dclixIsDryRun {
            return .output(DCLixStatus.info("SYSMGR", "DRYRUN",
                                           "would open the \(screen.formTitle) form",
                                           fr: "ouvrirait le formulaire \(screen.formTitle)").message)
        }
        let session = DECFormsSession(root: screen, width: formWidth)
        forms = session
        return .enteredFullScreen(raw: session.start())
    }

    /// Open the DECforms system-management menu directly -- what a host
    /// menu item or toolbar button calls.
    public func presentSystemManagementForms() -> DCLixOutcome {
        enterForms(SystemManagementMenu(host: host, services: services))
    }

    private func sysgenReport(_ command: DCLixCommand) -> String {
        var report = ReportBuilder()
        report.add("\(t("users.col.node", "Node", "Nœud")) \(host.dclixNodeName)   "
                   + "\(t("sysman.paramsinuse", "Parameters in use:", "Paramètres en vigueur :")) ACTIVE")
        report.add()
        report.add(Pad.cell(t("sysman.col.param", "Parameter Name", "Nom du paramètre"), 24) + " "
                   + Pad.right(t("sysman.col.current", "Current", "Actuel"), 10) + " "
                   + Pad.right(t("sysman.col.default", "Default", "Défaut"), 10) + " "
                   + Pad.right(t("sysman.col.min", "Minimum", "Minimum"), 10) + " "
                   + Pad.right(t("sysman.col.max", "Maximum", "Maximum"), 10) + " "
                   + Pad.cell(t("sysman.col.unit", "Unit", "Unité"), 7) + " "
                   + t("sysman.col.dynamic", "Dynamic", "Dynamique"))
        for parameter in services.sysgen.all() {
            func number(_ value: Int) -> String {
                value == Int.min ? "-" : (value == Int.max ? "-1" : String(value))
            }
            report.add(Pad.cell(parameter.name, 24) + " "
                       + Pad.right(number(parameter.current), 10) + " "
                       + Pad.right(number(parameter.default), 10) + " "
                       + Pad.right(number(parameter.minimum), 10) + " "
                       + Pad.right(number(parameter.maximum), 10) + " "
                       + Pad.cell(parameter.unit.isEmpty
                                   ? t("sysman.unit.countword", "Count", "Nombre") : parameter.unit, 7) + " "
                       + (parameter.isDynamic ? "D" : ""))
        }
        return report.text
    }

    // MARK: -- HELP

    /// The verbs DCLix adds, for the host's HELP and SELFTEST sweeps.
    public static var addedVerbs: [String] {
        LanguageCatalog.entries.map(\.verb) + ["SYSMAN", "AUTHORIZE", "UAF", "MCR", "CLUSTERUI"]
    }

    /// The HELP topic body describing everything DCLix contributes.
    public static func helpText() -> String {
        var report = ReportBuilder()
        report.add("DCLIX")
        report.add()
        report.add(contentsOf: t("dclix.help.intro", """
          The system-management and layered-product language surface added
          by DCLixKit. The host's own domain simulation, its alarms, and
          every verb the DCL engine already implements are unchanged.
        """, """
          La couche de gestion système et les langages en produits couches
          ajoutés par DCLixKit. La simulation propre à l'application, ses
          alarmes et tous les verbes déjà implémentés par le moteur DCL
          restent inchangés.
        """).split(separator: "\n").map(String.init))
        report.add()
        report.add("  " + t("dclix.help.more", "Additional Information Available:",
                            "Informations complémentaires disponibles :"))
        report.add()
        report.add("    Languages   SYSMAN   AUTHORIZE   Queues   Cluster   Security")
        report.add()
        report.add(LanguageCatalog.helpText())
        report.add("  " + t("dclix.help.sysmgmt", "System management", "Gestion système"))
        report.add()
        func row(_ verb: String, _ en: String, _ fr: String) {
            report.add("    " + Pad.cell(verb, 18) + t("dclix.help." + verb.lowercased(), en, fr))
        }
        row("SYSMAN", "system parameters, startup, queues, cluster-wide DO",
            "paramètres système, démarrage, files, DO à l'échelle du cluster")
        row("AUTHORIZE / UAF", "SYSUAF accounts, privileges, quotas, identifiers",
            "comptes SYSUAF, privilèges, quotas, identificateurs")
        row("SYSMGR", "the DECforms front end to all of the above",
            "l'interface DECforms de tout ce qui précède")
        row("SHOW CLUSTER", "membership, votes, quorum, interconnect, locks",
            "membres, voix, quorum, interconnexion, verrous")
        row("SHOW QUEUE", "batch and print queues; SHOW ENTRY n for one job",
            "files de traitement et d'impression ; SHOW ENTRY n pour un travail")
        row("SHOW SECURITY", "UIC protection and ACLs on a file",
            "protection UIC et ACL d'un fichier")
        row("SHOW USERS", "interactive sessions on every terminal",
            "sessions interactives de tous les terminaux")
        row("SET SECURITY", "/PROTECTION= /OWNER= /ACL=(...)",
            "/PROTECTION= /OWNER= /ACL=(...)")
        row("SET QUEUE", "/START /STOP;  SET ENTRY n /HOLD /RELEASE",
            "/START /STOP ;  SET ENTRY n /HOLD /RELEASE")
        row("SET PROCESS", "/PRIVILEGE=(...)", "/PRIVILEGE=(...)")
        report.add()
        return report.text
    }
}
