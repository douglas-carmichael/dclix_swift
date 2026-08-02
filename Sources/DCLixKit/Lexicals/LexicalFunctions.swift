import Foundation

/// The `F$` lexical functions -- translated from
/// `commands/lexical_functions.py` and extended to the set a real DCL
/// procedure expects.
///
/// A host's script interpreter typically implements about a dozen
/// (F$TIME, F$EXTRACT, F$LENGTH, F$LOCATE, F$EDIT, F$SEARCH, F$TRNLNM,
/// F$USER, F$MODE, F$PID, F$INTEGER, F$STRING, F$ENVIRONMENT, F$NAME,
/// F$LANGUAGE). This adds the rest -- F$PARSE, F$ELEMENT, F$CVTIME,
/// F$DIRECTORY, F$FILE_ATTRIBUTES, F$GETJPI, F$GETSYI, F$GETDVI,
/// F$PRIVILEGE, F$SETPRV, F$VERIFY, F$TYPE, F$MESSAGE, F$IDENTIFIER,
/// F$FAO, F$CONTEXT, F$PROCESS, F$DEVICE, F$LOGICAL, F$SYMBOL -- and
/// leaves the host's own implementations authoritative for anything it
/// already answers.
public final class LexicalFunctions {

    private unowned let host: DCLixHost
    private let services: DCLixServices

    public init(host: DCLixHost, services: DCLixServices) {
        self.host = host
        self.services = services
    }

    /// The names this class answers. A host consults it only for names
    /// its own evaluator doesn't already handle.
    public static let supportedNames: Set<String> = [
        "F$PARSE", "F$ELEMENT", "F$CVTIME", "F$DIRECTORY", "F$FILE_ATTRIBUTES",
        "F$GETJPI", "F$GETSYI", "F$GETDVI", "F$GETQUI", "F$PRIVILEGE", "F$SETPRV",
        "F$VERIFY", "F$TYPE", "F$MESSAGE", "F$IDENTIFIER", "F$FAO", "F$CONTEXT",
        "F$PROCESS", "F$DEVICE", "F$LOGICAL", "F$SYMBOL", "F$EXIST", "F$CVSI",
        "F$CVUI", "F$UNIQUE", "F$JOB",
    ]

    /// Evaluate one lexical call. Returns nil when the name isn't ours,
    /// so the host can fall through to its own table.
    public func evaluate(name rawName: String, arguments: [String]) -> String? {
        let name = rawName.uppercased()
        guard Self.supportedNames.contains(name) else { return nil }
        let unquoted = arguments.map { Self.unquote($0) }

        func argument(_ index: Int) -> String {
            index < unquoted.count ? unquoted[index] : ""
        }

        switch name {
        case "F$EXIST":
            return services.fileSystem.exists(argument(0)) ? "1" : "0"

        case "F$PARSE":
            return parse(filespec: argument(0),
                         defaultSpec: argument(1),
                         relatedSpec: argument(2),
                         field: unquoted.count > 3 ? unquoted[3].uppercased() : "")

        case "F$ELEMENT":
            // F$ELEMENT(number, delimiter, string)
            let index = Int(argument(0)) ?? 0
            let delimiter = argument(1)
            let source = argument(2)
            guard !delimiter.isEmpty else { return source }
            let pieces = source.components(separatedBy: delimiter)
            return index >= 0 && index < pieces.count ? pieces[index] : delimiter

        case "F$CVTIME":
            return convertTime(input: argument(0),
                               outputFormat: argument(1).uppercased(),
                               field: argument(2).uppercased())

        case "F$DIRECTORY":
            return host.dclixDefaultDirectory

        case "F$FILE_ATTRIBUTES":
            return fileAttribute(argument(0), attribute: argument(1).uppercased())

        case "F$GETJPI":
            return processInformation(argument(1).uppercased())

        case "F$GETSYI":
            return systemInformation(argument(0).uppercased())

        case "F$GETDVI":
            return deviceInformation(device: argument(0).uppercased(),
                                     item: argument(1).uppercased())

        case "F$GETQUI":
            return queueInformation(function: argument(0).uppercased(),
                                    item: argument(1).uppercased(),
                                    object: argument(2).uppercased())

        case "F$PRIVILEGE":
            let wanted = Privilege.parseList(argument(0))
            let held = services.privileges.enabled
            return wanted.isSubset(of: held) && !wanted.isEmpty ? "TRUE" : "FALSE"

        case "F$SETPRV":
            let requested = argument(0).uppercased()
            let removing = requested.contains("NO")
            let privileges = Privilege.parseList(requested.replacingOccurrences(of: "NO", with: ""))
            if removing {
                services.privileges.disable(privileges)
            } else {
                services.privileges.enable(privileges)
            }
            return privileges.map(\.rawValue).sorted().joined(separator: ",")

        case "F$VERIFY":
            let current = host.dclixSymbol(named: "$VERIFY") ?? "0"
            if !unquoted.isEmpty {
                host.dclixSetSymbol(named: "$VERIFY", to: argument(0))
            }
            return current

        case "F$TYPE":
            guard let value = host.dclixSymbol(named: argument(0)) else { return "" }
            return Int(value) != nil ? "INTEGER" : "STRING"

        case "F$MESSAGE":
            return message(for: argument(0))

        case "F$IDENTIFIER":
            // F$IDENTIFIER(name, "NAME_TO_NUMBER" | "NUMBER_TO_NAME")
            let conversion = argument(1).uppercased()
            if conversion.hasPrefix("NUMBER") {
                let identifiers = services.uaf.identifiers().keys.sorted()
                let number = Int(argument(0)) ?? 0
                return identifiers.indices.contains(number) ? identifiers[number] : ""
            }
            return UAFManager.identifierValue(argument(0))

        case "F$FAO":
            return formatFAO(control: argument(0), arguments: Array(unquoted.dropFirst()))

        case "F$CONTEXT", "F$PROCESS":
            return name == "F$PROCESS"
                ? "\(host.dclixUserName)_\(host.dclixTerminalName.replacingOccurrences(of: ":", with: ""))"
                : host.dclixProcessID

        case "F$DEVICE":
            let devices = services.cluster.nodes().map { "_\($0.name)$DKA0:" }
            let index = Int(argument(0)) ?? 0
            return devices.indices.contains(index) ? devices[index] : ""

        case "F$LOGICAL":
            return host.dclixLogical(named: argument(0)) ?? ""

        case "F$SYMBOL":
            return host.dclixSymbol(named: argument(0)) ?? ""

        case "F$CVSI", "F$CVUI":
            // F$CVSI(start-bit, count, string) -- extract a bit field.
            let start = Int(argument(0)) ?? 0
            let count = Int(argument(1)) ?? 0
            let source = argument(2)
            var bits = 0
            for byte in source.utf8.prefix(8).reversed() { bits = (bits << 8) | Int(byte) }
            guard count > 0, count < 63 else { return "0" }
            let mask = (1 << count) - 1
            let value = (bits >> max(0, start)) & mask
            if name == "F$CVSI", count < 63, value & (1 << (count - 1)) != 0 {
                return String(value - (1 << count))
            }
            return String(value)

        case "F$UNIQUE":
            // A per-session unique string, as VMS builds from the PID.
            return "\(host.dclixNodeName)\(host.dclixProcessID)"

        case "F$JOB":
            return host.dclixProcessID

        default:
            return nil
        }
    }

    // MARK: -- individual functions

    private func parse(filespec: String, defaultSpec: String,
                       relatedSpec: String, field: String) -> String {
        var spec = VMSFileSpec(filespec)
        let defaults = VMSFileSpec(defaultSpec)
        let related = VMSFileSpec(relatedSpec)

        if spec.device == nil { spec.device = defaults.device ?? related.device }
        if spec.directory == nil { spec.directory = defaults.directory ?? related.directory }
        if spec.name.isEmpty { spec.name = defaults.name.isEmpty ? related.name : defaults.name }
        if spec.type.isEmpty { spec.type = defaults.type.isEmpty ? related.type : defaults.type }
        if spec.device == nil {
            spec.device = String(host.dclixDefaultDevice.dropLast())   // strip ':'
        }
        if spec.directory == nil {
            spec.directory = host.dclixDefaultDirectory
                .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        }

        switch field {
        case "NODE":      return spec.node.map { "\($0)::" } ?? ""
        case "DEVICE":    return spec.device.map { "\($0):" } ?? ""
        case "DIRECTORY": return spec.directory.map { "[\($0)]" } ?? ""
        case "NAME":      return spec.name
        case "TYPE":      return spec.type.isEmpty ? "" : ".\(spec.type)"
        case "VERSION":   return spec.version.map { ";\($0)" } ?? ""
        default:          return spec.fullSpecification
        }
    }

    private func convertTime(input: String, outputFormat: String, field: String) -> String {
        let date: Date
        if input.isEmpty {
            date = Date()
        } else if let parsed = VMSTime.parseISO(input) {
            date = parsed
        } else if let delta = VMSTime.parseDelta(input) {
            date = Date().addingTimeInterval(delta)
        } else {
            date = Date()
        }

        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute,
                                             .second, .weekday], from: date)
        switch field.isEmpty ? outputFormat : field {
        case "YEAR":       return String(parts.year ?? 0)
        case "MONTH":      return String(format: "%02d", parts.month ?? 0)
        case "DAY":        return String(format: "%02d", parts.day ?? 0)
        case "HOUR":       return String(format: "%02d", parts.hour ?? 0)
        case "MINUTE":     return String(format: "%02d", parts.minute ?? 0)
        case "SECOND":     return String(format: "%02d", parts.second ?? 0)
        case "HUNDREDTH":  return "00"
        case "WEEKDAY":
            let names = ["", "Sunday", "Monday", "Tuesday", "Wednesday",
                         "Thursday", "Friday", "Saturday"]
            return names[min(max(0, parts.weekday ?? 0), 7)]
        case "DATE":       return VMSTime.day(date)
        case "TIME":       return VMSTime.clock(date)
        case "DATETIME", "ABSOLUTE", "":
            return VMSTime.absolute(date)
        case "COMPARISON":
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SS"
            return formatter.string(from: date)
        default:
            return VMSTime.absolute(date)
        }
    }

    private func fileAttribute(_ filespec: String, attribute: String) -> String {
        guard let resolved = services.fileSystem.resolve(filespec) else { return "" }
        let entry = host.dclixListFiles().first { $0.name == resolved.key }
        switch attribute {
        case "ALQ", "EOF":  return String(((entry?.bytes ?? 0) + 511) / 512)
        case "BLS":         return "512"
        case "CDT":         return VMSTime.absolute(entry?.modified ?? Date())
        case "RDT", "MDT":  return VMSTime.absolute(entry?.modified ?? Date())
        case "KNOWN":       return "0"
        case "ORG":         return "SEQ"
        case "RFM":         return "VAR"
        case "UIC":         return services.acl.security(of: filespec).ownerUIC
        case "PRO":         return "(\(services.acl.security(of: filespec).protection.description))"
        case "VERSION":     return String(resolved.version)
        case "FILE_LENGTH_HINT": return String(entry?.bytes ?? 0)
        default:            return ""
        }
    }

    private func processInformation(_ item: String) -> String {
        let stats = host.dclixMachineStats
        switch item {
        case "USERNAME":  return Pad.left(host.dclixUserName, 12)
        case "PID":       return host.dclixProcessID
        case "PRCNAM":    return host.dclixUserName
        case "TERMINAL":  return host.dclixTerminalName
        case "NODENAME":  return host.dclixNodeName
        case "MODE":      return "INTERACTIVE"
        case "STATE":     return "CUR"
        case "PRIB", "PRI": return "4"
        case "UIC":       return services.currentUser?.uic.description ?? "[200,200]"
        case "ACCOUNT":   return services.currentUser?.account ?? "DEFAULT"
        case "CURPRIV":   return services.privileges.enabled.map(\.rawValue).sorted().joined(separator: ",")
        case "AUTHPRIV":  return services.privileges.authorized.map(\.rawValue).sorted().joined(separator: ",")
        case "IMAGNAME":  return "SYS$SYSTEM:DCL.EXE"
        case "LOGINTIM":  return VMSTime.absolute(host.dclixBootTime)
        case "CPUTIM":    return String(Int(stats.uptime * 3))
        case "WSSIZE":    return "2048"
        case "WSQUOTA":   return String(services.currentUser?.processQuota.wsquo ?? 2048)
        case "PAGEFLTS":  return String(Int(stats.uptime / 2))
        case "BIOCNT", "DIOCNT": return String(services.currentUser?.processQuota.biolm ?? 100)
        case "MASTER_PID": return host.dclixProcessID
        case "JOBTYPE":   return "LOCAL"
        default:          return ""
        }
    }

    private func systemInformation(_ item: String) -> String {
        let stats = host.dclixMachineStats
        switch item {
        case "NODENAME", "SCSNODE": return host.dclixNodeName
        case "VERSION":             return host.dclixOperatingSystemVersion
        case "HW_NAME":             return "\(stats.architecture) processor"
        case "ARCH_NAME":           return stats.architecture
        case "CPU":                 return String(stats.logicalCPUs)
        case "ACTIVECPU_CNT":       return String(stats.logicalCPUs)
        case "MEMSIZE":             return String(stats.memoryTotalBytes / 512)
        case "PAGEFILE_FREE":       return String((stats.swapTotalBytes - stats.swapUsedBytes) / 512)
        case "BOOTTIME":            return VMSTime.absolute(stats.bootTime)
        case "CLUSTER_MEMBER":      return services.cluster.nodes().count > 1 ? "TRUE" : "FALSE"
        case "CLUSTER_NODES":       return String(services.cluster.nodes().count)
        case "CLUSTER_VOTES", "VOTES": return String(services.cluster.expectedVotes)
        case "QUORUM":              return String(services.cluster.quorum)
        case "MAXPROCESSCNT":       return String(services.sysgen.parameter("MAXPROCESSCNT")?.current ?? 128)
        case "GBLPAGES":            return String(services.sysgen.parameter("GBLPAGES")?.current ?? 32_768)
        case "SID":                 return "%X0A000000"
        default:
            // Any SYSGEN parameter is a valid F$GETSYI item.
            if let parameter = services.sysgen.parameter(item) { return String(parameter.current) }
            return ""
        }
    }

    private func deviceInformation(device: String, item: String) -> String {
        let stats = host.dclixMachineStats
        let volume = stats.volumes.first
        switch item {
        case "DEVNAM":     return device
        case "DEVCLASS":   return device.hasPrefix("_T") || device.hasPrefix("T") ? "66" : "1"
        case "MAXBLOCK":   return String((volume?.totalBytes ?? 0) / 512)
        case "FREEBLOCKS": return String((volume?.freeBytes ?? 0) / 512)
        case "VOLNAM":     return volume?.label ?? "SCRATCH"
        case "MNT":        return "TRUE"
        case "EXISTS":     return "TRUE"
        case "ALL":        return "FALSE"
        case "DEVBUFSIZ":  return "512"
        case "TT_PAGE":    return String(host.dclixTerminalPageLength)
        case "DEVDEPEND":  return String(host.dclixTerminalWidth)
        default:           return ""
        }
    }

    private func queueInformation(function: String, item: String, object: String) -> String {
        switch item {
        case "QUEUE_NAME":   return services.queues.queues().first?.name ?? ""
        case "QUEUE_STOPPED":
            return services.queues.queue(named: object)?.stopped == true ? "TRUE" : "FALSE"
        case "JOB_COUNT":
            return String(services.queues.entries(queue: object.isEmpty ? nil : object).count)
        case "ENTRY_NUMBER":
            return String(services.queues.entries().first?.number ?? 0)
        default: return ""
        }
    }

    /// `F$MESSAGE(code)` -- render a condition value as its message text.
    private func message(for code: String) -> String {
        let numeric = code.hasPrefix("%X")
            ? UInt32(code.dropFirst(2), radix: 16) ?? 0
            : UInt32(code) ?? 0
        // The handful DCL procedures actually test for.
        switch numeric {
        case 1:          return "%SYSTEM-S-NORMAL, normal successful completion"
        case 0x0000_0004: return "%SYSTEM-F-ABORT, abort"
        case 0x0001_8292: return "%RMS-E-FNF, file not found"
        case 0x0000_056C: return "%SYSTEM-F-NOPRIV, insufficient privilege or object protection violation"
        case 0x0003_8090: return "%DCL-W-IVVERB, unrecognized command verb - check validity and spelling"
        default:
            let severity = numeric & 0x7
            let letters = ["W", "S", "E", "I", "F", "?", "?", "?"]
            return "%SYSTEM-\(letters[Int(severity)])-UNKNOWN, unknown status code \(code)"
        }
    }

    /// `F$FAO(control, args...)` -- the directives DCL procedures use.
    private func formatFAO(control: String, arguments: [String]) -> String {
        var result = ""
        var argumentIndex = 0
        var index = control.startIndex

        func nextArgument() -> String {
            defer { argumentIndex += 1 }
            return argumentIndex < arguments.count ? arguments[argumentIndex] : ""
        }

        while index < control.endIndex {
            let character = control[index]
            guard character == "!" else {
                result.append(character)
                index = control.index(after: index)
                continue
            }
            index = control.index(after: index)
            guard index < control.endIndex else { break }

            // An optional repeat count.
            var repeatText = ""
            while index < control.endIndex, control[index].isNumber {
                repeatText.append(control[index]); index = control.index(after: index)
            }
            guard index < control.endIndex else { break }

            if control[index] == "/" { result += "\n"; index = control.index(after: index); continue }
            if control[index] == "_" { result += "\t"; index = control.index(after: index); continue }
            if control[index] == "!" { result += "!"; index = control.index(after: index); continue }
            if control[index] == "*" {
                // !*c -- repeat the next character.
                index = control.index(after: index)
                if index < control.endIndex {
                    result += String(repeating: String(control[index]), count: Int(repeatText) ?? 1)
                    index = control.index(after: index)
                }
                continue
            }

            let directive = String(control[index...].prefix(2)).uppercased()
            let width = Int(repeatText)
            var piece = ""
            switch directive {
            case "AS", "AD", "AC", "AF":
                piece = nextArgument()
            case "SL", "SW", "SB":
                piece = String(Int(nextArgument()) ?? 0)
            case "UL", "UW", "UB":
                piece = String(abs(Int(nextArgument()) ?? 0))
            case "XL", "XW", "XB":
                piece = String(Int(nextArgument()) ?? 0, radix: 16).uppercased()
            case "OL", "OW", "OB":
                piece = String(Int(nextArgument()) ?? 0, radix: 8)
            case "ZL", "ZW", "ZB":
                piece = String(format: "%0\(width ?? 8)d", Int(nextArgument()) ?? 0)
            default:
                piece = nextArgument()
            }
            if let width, piece.count < width, !directive.hasPrefix("Z") {
                piece = directive.hasPrefix("A")
                    ? piece + String(repeating: " ", count: width - piece.count)
                    : String(repeating: " ", count: width - piece.count) + piece
            }
            result += piece
            index = control.index(index, offsetBy: min(2, control.distance(from: index,
                                                                          to: control.endIndex)))
        }
        return result
    }

    private static func unquote(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2,
              (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
                || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) else {
            return trimmed
        }
        return String(trimmed.dropFirst().dropLast())
    }

    /// Find and evaluate every supported `F$NAME(args)` in `text`,
    /// leaving unsupported ones untouched for the host to resolve.
    public func expand(in text: String) -> String {
        var result = text
        var searchStart = result.startIndex

        while let dollar = result.range(of: "F$", options: [.caseInsensitive],
                                        range: searchStart..<result.endIndex) {
            // Read the function name.
            var cursor = dollar.upperBound
            var name = "F$"
            while cursor < result.endIndex,
                  result[cursor].isLetter || result[cursor] == "_" {
                name.append(result[cursor])
                cursor = result.index(after: cursor)
            }
            guard cursor < result.endIndex, result[cursor] == "(" else {
                searchStart = cursor
                continue
            }
            // Read the balanced argument list.
            var depth = 0
            var inQuote = false
            var arguments = ""
            var end = cursor
            while end < result.endIndex {
                let character = result[end]
                if character == "\"" { inQuote.toggle() }
                if !inQuote && character == "(" {
                    depth += 1
                    if depth == 1 { end = result.index(after: end); continue }
                }
                if !inQuote && character == ")" {
                    depth -= 1
                    if depth == 0 { break }
                }
                arguments.append(character)
                end = result.index(after: end)
            }
            guard end < result.endIndex else { break }

            let parts = splitArguments(arguments)
            guard let value = evaluate(name: name, arguments: parts) else {
                searchStart = result.index(after: end)
                continue
            }
            let replacementRange = dollar.lowerBound...end
            result.replaceSubrange(replacementRange, with: value)
            searchStart = result.index(dollar.lowerBound, offsetBy: value.count)
            if searchStart > result.endIndex { break }
        }
        return result
    }

    private func splitArguments(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var inQuote = false
        for character in text {
            if character == "\"" { inQuote.toggle(); current.append(character); continue }
            if !inQuote && character == "(" { depth += 1 }
            if !inQuote && character == ")" { depth -= 1 }
            if !inQuote && depth == 0 && character == "," {
                parts.append(current); current = ""
                continue
            }
            current.append(character)
        }
        if !current.isEmpty || !parts.isEmpty { parts.append(current) }
        return parts
    }
}
