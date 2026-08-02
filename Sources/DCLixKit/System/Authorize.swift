import Foundation

/// AUTHORIZE -- the `UAF>` utility, translated from
/// `commands/authorize_utility.py`.
///
/// Verb surface: ADD / MODIFY / REMOVE / SHOW / LIST for users, the same
/// five with `/GROUP`, ADD|REMOVE|SHOW `/IDENTIFIER` plus GRANT and
/// REVOKE, and HELP / EXIT. Everything is backed by `UAFManager`, so
/// changes made here are what a later LOGIN authenticates against.
public final class AuthorizeUtility: BaseSubshell {

    private let uaf: UAFManager
    private unowned let host: DCLixHost

    public init(uaf: UAFManager, host: DCLixHost) {
        self.uaf = uaf
        self.host = host
        super.init(prompt: "UAF> ", facility: "UAF")
    }

    public override func enter() -> String {
        var report = ReportBuilder()
        report.banner(utility: "AUTHORIZE", version: "V\(host.dclixOperatingSystemVersion)",
                      node: host.dclixNodeName)
        report.add()
        report.add(DCLixStatus.info("UAF", "DEFAULT",
                                    "default UAF record is SYS$SYSTEM:SYSUAF.DAT",
                                    fr: "enregistrement UAF par défaut : SYS$SYSTEM:SYSUAF.DAT").line)
        report.add(t("uaf.enterhint",
                     "Type HELP for the command list, EXIT to return to DCL.",
                     "Tapez HELP pour la liste des commandes, EXIT pour revenir à DCL."))
        report.add()
        return report.text
    }

    public override func execute(_ line: String) -> String {
        // AUTHORIZE has its own parser in the Python tree specifically so
        // /PASSWORD=Secret keeps its case; ours does that by default.
        let command = DCLixCommand.parse(line)
        let verb = command.verb

        switch true {
        case DCLixCommand.matches(verb, "HELP", min: 1):
            return help(command)

        case DCLixCommand.matches(verb, "SHOW", min: 2):
            if command.hasQualifier("GROUP", min: 1) { return showGroup(command) }
            if command.hasQualifier("IDENTIFIER", min: 1) { return showIdentifier(command) }
            return showUser(command)

        case DCLixCommand.matches(verb, "LIST", min: 2):
            if command.hasQualifier("GROUP", min: 1) { return listGroups() }
            if command.hasQualifier("IDENTIFIER", min: 1) { return listIdentifiers() }
            return uaf.formatUserList()

        case DCLixCommand.matches(verb, "ADD", min: 2):
            if command.hasQualifier("GROUP", min: 1) { return addGroup(command) }
            if command.hasQualifier("IDENTIFIER", min: 1) { return addIdentifier(command) }
            return addUser(command)

        case DCLixCommand.matches(verb, "MODIFY", min: 3):
            if command.hasQualifier("GROUP", min: 1) { return modifyGroup(command) }
            return modifyUser(command)

        case DCLixCommand.matches(verb, "REMOVE", min: 3):
            if command.hasQualifier("GROUP", min: 1) { return removeGroup(command) }
            if command.hasQualifier("IDENTIFIER", min: 1) { return removeIdentifier(command) }
            return removeUser(command)

        case DCLixCommand.matches(verb, "RENAME", min: 3):
            return rename(command)

        case DCLixCommand.matches(verb, "GRANT", min: 2):
            guard command.hasQualifier("IDENTIFIER", min: 1) else {
                return DCLixStatus.error("UAF", "INVQUAL", "GRANT requires /IDENTIFIER",
                                          fr: "GRANT exige /IDENTIFIER").message
            }
            guard command.parameters.count >= 2 else {
                return DCLixStatus.missingParameter("UAF", t("elem.identoruser", "identifier or username",
                                                      "identificateur ou nom d\u{27}utilisateur")).message
            }
            return recordChange(uaf.grantIdentifier(command.parameters[0], to: command.parameters[1]))

        case DCLixCommand.matches(verb, "REVOKE", min: 3):
            guard command.hasQualifier("IDENTIFIER", min: 1) else {
                return DCLixStatus.error("UAF", "INVQUAL", "REVOKE requires /IDENTIFIER",
                                          fr: "REVOKE exige /IDENTIFIER").message
            }
            guard command.parameters.count >= 2 else {
                return DCLixStatus.missingParameter("UAF", t("elem.identoruser", "identifier or username",
                                                      "identificateur ou nom d\u{27}utilisateur")).message
            }
            return recordChange(uaf.revokeIdentifier(command.parameters[0], from: command.parameters[1]))

        case DCLixCommand.matches(verb, "DEFAULT", min: 3):
            return showUser(DCLixCommand(verb: "SHOW", parameters: ["DEFAULT"], qualifiers: []))

        default:
            return DCLixStatus.unrecognizedVerb("UAF", verb).message
        }
    }

    // MARK: -- users

    private func showUser(_ command: DCLixCommand) -> String {
        guard let name = command.parameters.first else { return uaf.formatUserList() }
        if name.contains("*") {
            let matching = uaf.allUsers().filter {
                VMSFileSpec.matches(name: $0.username, pattern: name)
            }
            guard !matching.isEmpty else {
                return DCLixStatus.warning("UAF", "NOSUCHNAM", "no such user - \(name.uppercased())",
                                        fr: "utilisateur inexistant - \(name.uppercased())").message
            }
            return matching.map { uaf.formatUser($0.username) }.joined(separator: "\n")
        }
        return uaf.formatUser(name)
    }

    private func addUser(_ command: DCLixCommand) -> String {
        guard let name = command.parameters.first else {
            return DCLixStatus.missingParameter("UAF", DCLixStatus.Element.username).message
        }

        var uic: UAFRecord.UIC?
        if let text = command.qualifierValue("UIC", min: 3) {
            guard let parsed = UAFRecord.UIC.parse(text) else {
                return DCLixStatus.error("UAF", "BADVALUE", "invalid UIC format: \(text)",
                                        fr: "format UIC invalide : \(text)").message
            }
            uic = parsed
        }

        let status = uaf.createUser(
            name,
            password: command.qualifierValue("PASSWORD", min: 3),
            owner: command.qualifierValue("OWNER", min: 3),
            uic: uic,
            account: command.qualifierValue("ACCOUNT", min: 3),
            cli: command.qualifierValue("CLI", min: 3),
            directory: command.qualifierValue("DIRECTORY", min: 3),
            privileges: (command.qualifierValue("PRIVILEGES", min: 4)
                         ?? command.qualifierValue("DEFPRIVILEGES", min: 7)).map(Privilege.parseList))

        guard status.isSuccess else { return status.message }
        changeCount += 1

        // Everything else the ADD line carried is applied as a MODIFY, so
        // one code path handles all qualifiers.
        var output = status.message
        output += applyModifiers(command, to: name, skipping: ["UIC", "PASSWORD", "OWNER",
                                                               "ACCOUNT", "CLI", "DIRECTORY",
                                                               "PRIVILEGES", "DEFPRIVILEGES"])
        // The account's own directory is created for it, like the Python
        // `VMSDirectoryStructure().create_user_directory`.
        let record = uaf.user(name)
        if let record {
            let loginCom = "$ ! \(record.directory)LOGIN.COM -- created by AUTHORIZE\n$ SET NOON\n$ EXIT\n"
            if !host.dclixFileExists(named: "LOGIN_\(record.username).COM") {
                host.dclixWriteFile(named: "LOGIN_\(record.username).COM", body: loginCom)
            }
        }
        return output
    }

    private func modifyUser(_ command: DCLixCommand) -> String {
        guard let name = command.parameters.first else {
            return DCLixStatus.missingParameter("UAF", DCLixStatus.Element.username).message
        }
        guard uaf.exists(name) else {
            return DCLixStatus.warning("UAF", "NOSUCHNAM", "no such user - \(name.uppercased())",
                                        fr: "utilisateur inexistant - \(name.uppercased())").message
        }
        guard !command.qualifiers.isEmpty else {
            return DCLixStatus.missingParameter("UAF", DCLixStatus.Element.qualifiers).message
        }
        let output = applyModifiers(command, to: name, skipping: [])
        return output.isEmpty
            ? DCLixStatus.info("UAF", "MDFYMSG", "user record(s) updated",
                                 fr: "enregistrement(s) utilisateur mis à jour").message
            : output
    }

    /// Map AUTHORIZE qualifiers onto `UAFManager.modify`. Stops at the
    /// first error, which is what the Python does.
    private func applyModifiers(_ command: DCLixCommand,
                                to username: String,
                                skipping: Set<String>) -> String {
        var output = ""
        var applied = false
        for qualifier in command.qualifiers where !skipping.contains(qualifier.name) {
            let name = qualifier.name
            let value = qualifier.value ?? ""

            // Boolean-shaped qualifiers.
            switch name {
            case "GROUP", "IDENTIFIER":
                continue            // routing qualifiers, not fields
            case "EXPIRE", "PWDEXPIRED":
                let status = uaf.modify(username, field: "EXPIRE", value: "1")
                if !status.isSuccess { return output + status.message }
                applied = true
                continue
            case "DISUSER":
                let status = uaf.modify(username, field: "FLAGS", value: "DISUSER")
                if !status.isSuccess { return output + status.message }
                applied = true
                continue
            case "NODISUSER":
                let status = uaf.modify(username, field: "NOFLAGS", value: "DISUSER")
                if !status.isSuccess { return output + status.message }
                applied = true
                continue
            default:
                break
            }

            // Field-shaped qualifiers, with the Python's synonym set.
            let field: String
            switch name {
            case "PRIVILEGES", "DEFPRIVILEGES": field = "DEFPRIV"
            case "AUTHPRIVILEGES":              field = "AUTHPRIV"
            case "BASEPRIVILEGES":              field = "BASEPRIV"
            case "FORCEDPRIVILEGES":            field = "FORCEDPRIV"
            case "RIGHTS_IDENTIFIER":           field = "IDENTIFIER"
            case "NORIGHTS_IDENTIFIER":         field = "NOIDENTIFIER"
            case "DISKQUOTA", "QUOTA":          field = "DISK"
            case "MAX_FILES":                   field = "FILES"
            default:                            field = name
            }

            let status = uaf.modify(username, field: field, value: value)
            if !status.isSuccess { return output + status.message }
            applied = true
        }
        if applied {
            changeCount += 1
            output += DCLixStatus.info("UAF", "MDFYMSG", "user record(s) updated",
                                 fr: "enregistrement(s) utilisateur mis à jour").message
        }
        return output
    }

    private func removeUser(_ command: DCLixCommand) -> String {
        guard let name = command.parameters.first else {
            return DCLixStatus.missingParameter("UAF", DCLixStatus.Element.username).message
        }
        return recordChange(uaf.deleteUser(name))
    }

    private func rename(_ command: DCLixCommand) -> String {
        guard command.parameters.count >= 2 else {
            return DCLixStatus.missingParameter("UAF", t("elem.oldnewuser", "old and new username",
                                                  "ancien et nouveau nom d\u{27}utilisateur")).message
        }
        let old = command.parameters[0].uppercased()
        let new = command.parameters[1].uppercased()
        guard var record = uaf.user(old) else {
            return DCLixStatus.warning("UAF", "NOSUCHNAM", "no such user - \(old)",
                                        fr: "utilisateur inexistant - \(old)").message
        }
        guard !uaf.exists(new) else {
            return DCLixStatus.error("UAF", "USERDUPL", "user \(new) already exists",
                                     fr: "l\u{27}utilisateur \(new) existe déjà").message
        }
        record.username = new
        let created = uaf.createUser(new, owner: record.owner, uic: record.uic,
                                     account: record.account, cli: record.cli,
                                     directory: record.directory,
                                     privileges: record.defaultPrivileges)
        guard created.isSuccess else { return created.message }
        _ = uaf.deleteUser(old)
        changeCount += 1
        return DCLixStatus.info("UAF", "RENMSG", "user record renamed to \(new)",
                                 fr: "enregistrement renommé en \(new)").message
    }

    // MARK: -- groups

    private func showGroup(_ command: DCLixCommand) -> String {
        guard let name = command.parameters.first?.uppercased() else { return listGroups() }
        guard let group = uaf.groups()[name] else {
            return DCLixStatus.warning("UAF", "NOSUCHNAM", "no such group - \(name)",
                                        fr: "groupe inexistant - \(name)").message
        }
        var report = ReportBuilder()
        let none = t("word.none", "(none)", "(aucun)")
        report.add("\(t("uaf.g.group", "Group:", "Groupe :")) \(name)")
        report.add("  \(t("uaf.g.description", "Description:", "Description :")) \(group.description)")
        report.add("  \(t("uaf.g.members", "Members:", "Membres :")) \(group.members.count)")
        report.add("  \(t("uaf.g.userlist", "User list:", "Liste des utilisateurs :")) "
                   + (group.members.isEmpty ? none : group.members.joined(separator: ", ")))
        return report.text
    }

    private func listGroups() -> String {
        let groups = uaf.groups()
        var report = ReportBuilder()
        report.add(t("uaf.g.title", "User Groups:", "Groupes d'utilisateurs :"))
        report.rule(60, "=")
        report.add(Pad.cell(t("uaf.g.name", "Group Name", "Nom du groupe"), 20) + " "
                   + Pad.cell(t("uaf.g.desc", "Description", "Description"), 40))
        report.rule(60)
        for (name, group) in groups.sorted(by: { $0.key < $1.key }) {
            report.add(Pad.cell(name, 20) + " " + Pad.cell(group.description, 40))
        }
        report.add()
        report.add(t("uaf.g.total", "Total: \(groups.count) group(s)",
                     "Total : \(groups.count) groupe(s)"))
        return report.text
    }

    private func addGroup(_ command: DCLixCommand) -> String {
        guard let name = command.parameters.first else {
            return DCLixStatus.missingParameter("UAF", DCLixStatus.Element.groupName).message
        }
        let description = command.parameters.dropFirst().joined(separator: " ")
        return recordChange(uaf.addGroup(name,
                                         description: description.isEmpty
                                            ? "\(name.uppercased()) group" : description))
    }

    private func modifyGroup(_ command: DCLixCommand) -> String {
        guard let name = command.parameters.first else {
            return DCLixStatus.missingParameter("UAF", DCLixStatus.Element.groupName).message
        }
        let description = command.parameters.dropFirst().joined(separator: " ")
        return recordChange(uaf.modifyGroup(name, description: description))
    }

    private func removeGroup(_ command: DCLixCommand) -> String {
        guard let name = command.parameters.first else {
            return DCLixStatus.missingParameter("UAF", DCLixStatus.Element.groupName).message
        }
        return recordChange(uaf.removeGroup(name))
    }

    // MARK: -- identifiers

    private func showIdentifier(_ command: DCLixCommand) -> String {
        let identifiers = uaf.identifiers()
        guard let name = command.parameters.first?.uppercased() else { return listIdentifiers() }
        guard let description = identifiers[name] else {
            return DCLixStatus.warning("UAF", "NOSUCHID", "identifier \(name) not found",
                                        fr: "identificateur \(name) introuvable").message
        }
        let holders = uaf.allUsers()
            .filter { $0.rightsIdentifiers.contains(name) }
            .map(\.username)
        var report = ReportBuilder()
        report.add("\(t("uaf.i.identifier", "Identifier:", "Identificateur :")) \(name)")
        report.add("  \(t("uaf.i.value", "Value:", "Valeur :")) \(UAFManager.identifierValue(name))")
        report.add("  \(t("uaf.g.description", "Description:", "Description :")) \(description)")
        report.add("  \(t("uaf.i.heldby", "Held by:", "Détenu par :")) "
                   + (holders.isEmpty
                      ? t("word.none", "(none)", "(aucun)")
                      : holders.sorted().joined(separator: ", ")))
        return report.text
    }

    private func listIdentifiers() -> String {
        let identifiers = uaf.identifiers()
        var report = ReportBuilder()
        report.add(t("uaf.i.title", "Identifiers:", "Identificateurs :"))
        report.rule(66, "=")
        report.add(Pad.cell(t("uaf.i.name", "Identifier", "Identificateur"), 20) + " "
                   + Pad.cell(t("uaf.i.value2", "Value", "Valeur"), 16) + " "
                   + t("uaf.g.desc", "Description", "Description"))
        report.rule(66)
        for (name, description) in identifiers.sorted(by: { $0.key < $1.key }) {
            report.add(Pad.cell(name, 20) + " "
                       + Pad.cell(UAFManager.identifierValue(name), 16) + " "
                       + description)
        }
        report.add()
        report.add(t("uaf.i.total", "Total: \(identifiers.count) identifier(s)",
                     "Total : \(identifiers.count) identificateur(s)"))
        return report.text
    }

    private func addIdentifier(_ command: DCLixCommand) -> String {
        guard let name = command.parameters.first else {
            return DCLixStatus.missingParameter("UAF", DCLixStatus.Element.identifierName).message
        }
        let description = command.parameters.dropFirst().joined(separator: " ")
        return recordChange(uaf.addIdentifier(name,
                                              description: description.isEmpty
                                                ? "\(command.hasQualifier("GROUP", min: 1) ? "GROUP" : "USER") identifier"
                                                : description))
    }

    private func removeIdentifier(_ command: DCLixCommand) -> String {
        guard let name = command.parameters.first else {
            return DCLixStatus.missingParameter("UAF", DCLixStatus.Element.identifierName).message
        }
        return recordChange(uaf.removeIdentifier(name))
    }

    // MARK: -- help

    private func help(_ command: DCLixCommand) -> String {
        guard let topic = command.parameters.first?.uppercased() else {
            return t("uaf.help.main", """
            AUTHORIZE commands:

            User records
              ADD username /PASSWORD=x /UIC=[g,m] /OWNER="name" /ACCOUNT=x
                           /CLI=DCL /DIRECTORY=[DIR] /PRIVILEGES=p,p
              MODIFY username /qualifier[=value] ...
              REMOVE username
              RENAME oldname newname
              SHOW username | SHOW *
              LIST

            Groups
              ADD/GROUP name [description]      MODIFY/GROUP name description
              REMOVE/GROUP name                 SHOW/GROUP [name]
              LIST/GROUP

            Rights identifiers
              ADD/IDENTIFIER name [description]  REMOVE/IDENTIFIER name
              SHOW/IDENTIFIER [name]             LIST/IDENTIFIER
              GRANT/IDENTIFIER id username       REVOKE/IDENTIFIER id username

            Common MODIFY qualifiers
              /PASSWORD=  /PASSWORD2=  /EXPIRE  /DISUSER  /NODISUSER
              /PRIVILEGES=  /AUTHPRIVILEGES=  /BASEPRIVILEGES=  /FORCEDPRIVILEGES=
              /FLAGS=  /NOFLAGS=  /UIC=  /ACCOUNT=  /CLI=  /DIRECTORY=  /OWNER=
              /DISKQUOTA=  /MAX_FILES=  /INACTIVITY_DAYS=
              /WSDEF= /WSQUO= /WSEXTENT= /BIOLM= /DIOLM= /BYTLM= /ASTLM=
              /ENQLM= /FILLM= /PGFLQUO= /TQELM= /PRCLM= /CPU=
              /AUDIT_LOGIN= /AUDIT_LOGOUT= /AUDIT_LOGIN_FAILURE= /AUDIT_FILE_ACCESS=
              /AUDIT_PRIVILEGE= /AUDIT_UAF_MODIFY= /AUDIT_DELETE= /AUDIT_SECURITY=

              HELP [topic]     EXIT

            """, """
            Commandes AUTHORIZE :

            Enregistrements utilisateur
              ADD nom /PASSWORD=x /UIC=[g,m] /OWNER="nom" /ACCOUNT=x
                      /CLI=DCL /DIRECTORY=[REP] /PRIVILEGES=p,p
              MODIFY nom /qualificateur[=valeur] ...
              REMOVE nom
              RENAME ancien nouveau
              SHOW nom | SHOW *
              LIST

            Groupes
              ADD/GROUP nom [description]       MODIFY/GROUP nom description
              REMOVE/GROUP nom                  SHOW/GROUP [nom]
              LIST/GROUP

            Identificateurs de droits
              ADD/IDENTIFIER nom [description]   REMOVE/IDENTIFIER nom
              SHOW/IDENTIFIER [nom]              LIST/IDENTIFIER
              GRANT/IDENTIFIER id nom            REVOKE/IDENTIFIER id nom

            Qualificateurs MODIFY courants
              /PASSWORD=  /PASSWORD2=  /EXPIRE  /DISUSER  /NODISUSER
              /PRIVILEGES=  /AUTHPRIVILEGES=  /BASEPRIVILEGES=  /FORCEDPRIVILEGES=
              /FLAGS=  /NOFLAGS=  /UIC=  /ACCOUNT=  /CLI=  /DIRECTORY=  /OWNER=
              /DISKQUOTA=  /MAX_FILES=  /INACTIVITY_DAYS=
              /WSDEF= /WSQUO= /WSEXTENT= /BIOLM= /DIOLM= /BYTLM= /ASTLM=
              /ENQLM= /FILLM= /PGFLQUO= /TQELM= /PRCLM= /CPU=
              /AUDIT_LOGIN= /AUDIT_LOGOUT= /AUDIT_LOGIN_FAILURE= /AUDIT_FILE_ACCESS=
              /AUDIT_PRIVILEGE= /AUDIT_UAF_MODIFY= /AUDIT_DELETE= /AUDIT_SECURITY=

              HELP [sujet]     EXIT

            """)
        }
        switch topic {
        case "ADD":
            return t("uaf.help.add", """
            ADD -- create a SYSUAF record.

              UAF> ADD SMITH /PASSWORD=Corridor7 /UIC=[200,17] /OWNER="J Smith"
              UAF> ADD/GROUP MAINTENANCE Depot maintenance staff
              UAF> ADD/IDENTIFIER PCC_OPERATOR Dispatcher console access

            A record created with no /PASSWORD is marked LOCKED until one
            is set with MODIFY.

            """, """
            ADD -- créer un enregistrement SYSUAF.

              UAF> ADD SMITH /PASSWORD=Corridor7 /UIC=[200,17] /OWNER="J Smith"
              UAF> ADD/GROUP MAINTENANCE Personnel de maintenance du dépôt
              UAF> ADD/IDENTIFIER PCC_OPERATOR Accès pupitre régulation

            Un enregistrement créé sans /PASSWORD est marqué LOCKED jusqu'à
            ce qu'un mot de passe soit défini par MODIFY.

            """)
        case "MODIFY":
            return t("uaf.help.modify", """
            MODIFY -- change one or more fields of an existing record.

              UAF> MODIFY SMITH /PRIVILEGES=TMPMBX,NETMBX,OPER
              UAF> MODIFY SMITH /DISKQUOTA=250 /MAX_FILES=4000
              UAF> MODIFY SMITH /EXPIRE            ! force a password change
              UAF> MODIFY SMITH /DISUSER           ! disable the account

            """, """
            MODIFY -- modifier un ou plusieurs champs d'un enregistrement.

              UAF> MODIFY SMITH /PRIVILEGES=TMPMBX,NETMBX,OPER
              UAF> MODIFY SMITH /DISKQUOTA=250 /MAX_FILES=4000
              UAF> MODIFY SMITH /EXPIRE            ! forcer le changement de mot de passe
              UAF> MODIFY SMITH /DISUSER           ! désactiver le compte

            """)
        case "SHOW", "LIST":
            return t("uaf.help.show", """
            SHOW -- display one record in full; LIST -- one line per record.

              UAF> SHOW SMITH        UAF> SHOW *
              UAF> LIST              UAF> LIST/GROUP     UAF> LIST/IDENTIFIER

            """, """
            SHOW -- afficher un enregistrement complet ; LIST -- une ligne par enregistrement.

              UAF> SHOW SMITH        UAF> SHOW *
              UAF> LIST              UAF> LIST/GROUP     UAF> LIST/IDENTIFIER

            """)
        case "GRANT", "REVOKE":
            return t("uaf.help.grant", """
            GRANT/IDENTIFIER and REVOKE/IDENTIFIER attach a rights
            identifier to an account; ACLs then test for it.

              UAF> ADD/IDENTIFIER PCC_OPERATOR
              UAF> GRANT/IDENTIFIER PCC_OPERATOR SMITH
              UAF> REVOKE/IDENTIFIER PCC_OPERATOR SMITH

            """, """
            GRANT/IDENTIFIER et REVOKE/IDENTIFIER attachent un identificateur
            de droits à un compte ; les ACL le testent ensuite.

              UAF> ADD/IDENTIFIER PCC_OPERATOR
              UAF> GRANT/IDENTIFIER PCC_OPERATOR SMITH
              UAF> REVOKE/IDENTIFIER PCC_OPERATOR SMITH

            """)
        default:
            return DCLixStatus.info("UAF", "HELP", "type HELP for the command list",
                             fr: "tapez HELP pour la liste des commandes").message
        }
    }
}
