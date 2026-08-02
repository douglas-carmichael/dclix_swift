import Foundation

/// The SYSGEN parameter set SYSMAN displays and edits.
///
/// The Python keeps six parameters in a dict; this carries the set an
/// OpenVMS system manager actually looks at, each with its current,
/// default, minimum and maximum values so `SHOW PARAMETER/FULL` has
/// something to print and `SET PARAMETER` can range-check.
public final class SysgenParameters {

    public struct Parameter: Codable, Sendable {
        public var name: String
        public var current: Int
        public var `default`: Int
        public var minimum: Int
        public var maximum: Int
        public var unit: String
        public var isDynamic: Bool

        public init(_ name: String, current: Int, default defaultValue: Int,
                    minimum: Int, maximum: Int, unit: String = "", dynamic: Bool = false) {
            self.name = name.uppercased()
            self.current = current
            self.default = defaultValue
            self.minimum = minimum
            self.maximum = maximum
            self.unit = unit
            self.isDynamic = dynamic
        }
    }

    struct Database: Codable {
        var parameters: [String: Parameter] = [:]
        var timezone: String = "UTC"
        var startupFiles: [String: Bool] = [:]
    }

    private let store: JSONStore<Database>

    public init(stateDirectory: URL) {
        self.store = JSONStore(url: stateDirectory.appendingPathComponent("SYSGEN.JSON"),
                               default: { Database() })
        seedIfNeeded()
    }

    private func seedIfNeeded() {
        store.update { database in
            guard database.parameters.isEmpty else { return }
            for parameter in Self.standardParameters {
                database.parameters[parameter.name] = parameter
            }
            database.startupFiles = [
                "SYSTARTUP_VMS.COM": true,
                "SYLOGICALS.COM": true,
                "SYCONFIG.COM": true,
                "LOGIN.COM": true,
                "SYSHUTDWN.COM": true,
                "CLUSTER_CONFIG.COM": false,
            ]
        }
    }

    /// The parameters and their VMS defaults.
    public static let standardParameters: [Parameter] = [
        Parameter("MAXPROCESSCNT", current: 128, default: 128, minimum: 12, maximum: 16_384,
                  unit: "processes"),
        Parameter("BALSETCNT",     current: 256, default: 256, minimum: 4, maximum: 16_382),
        Parameter("GBLPAGES",      current: 32_768, default: 32_768, minimum: 512, maximum: 4_194_304,
                  unit: "pagelets"),
        Parameter("GBLSECTIONS",   current: 256, default: 256, minimum: 20, maximum: 4_095),
        Parameter("GBLPAGFIL",     current: 4_096, default: 4_096, minimum: 128, maximum: 262_144),
        Parameter("VIRTUALPAGECNT", current: 512_000, default: 512_000, minimum: 2_048, maximum: 4_194_304,
                  unit: "pagelets"),
        Parameter("WSMAX",         current: 32_768, default: 32_768, minimum: 512, maximum: 4_194_304,
                  unit: "pagelets"),
        Parameter("PAGEDYN",       current: 1_048_576, default: 1_048_576, minimum: 65_536, maximum: 67_108_864,
                  unit: "bytes"),
        Parameter("NPAGEDYN",      current: 2_097_152, default: 2_097_152, minimum: 131_072, maximum: 134_217_728,
                  unit: "bytes"),
        Parameter("QUANTUM",       current: 20, default: 20, minimum: 2, maximum: 32_767,
                  unit: "10ms", dynamic: true),
        Parameter("PFCDEFAULT",    current: 64, default: 64, minimum: 0, maximum: 127, dynamic: true),
        Parameter("SYSMWCNT",      current: 8_192, default: 8_192, minimum: 256, maximum: 4_194_304,
                  unit: "pagelets"),
        Parameter("LOCKIDTBL",     current: 4_096, default: 4_096, minimum: 32, maximum: 1_048_576,
                  dynamic: true),
        Parameter("RESHASHTBL",    current: 4_096, default: 4_096, minimum: 16, maximum: 65_536),
        Parameter("VOTES",         current: 3, default: 1, minimum: 0, maximum: 127),
        Parameter("EXPECTED_VOTES", current: 10, default: 1, minimum: 1, maximum: 127),
        Parameter("RECNXINTERVAL", current: 20, default: 20, minimum: 1, maximum: 32_767,
                  unit: "seconds", dynamic: true),
        Parameter("SCSNODE",       current: 0, default: 0, minimum: 0, maximum: 0,
                  unit: "(string)"),
        Parameter("TTY_DEFCHAR",   current: 34_112, default: 34_112, minimum: 0, maximum: 2_147_483_647,
                  dynamic: true),
        Parameter("TTY_SCANDELTA", current: 1_000_000, default: 1_000_000, minimum: 10_000,
                  maximum: 10_000_000, unit: "us", dynamic: true),
    ]

    // MARK: -- access

    public func all() -> [Parameter] {
        store.load().parameters.values.sorted { $0.name < $1.name }
    }

    public func parameter(_ name: String) -> Parameter? {
        store.load().parameters[name.uppercased()]
    }

    public var timezone: String { store.load().timezone }

    public func startupFiles() -> [(name: String, enabled: Bool)] {
        store.load().startupFiles
            .map { (name: $0.key, enabled: $0.value) }
            .sorted { $0.name < $1.name }
    }

    // MARK: -- mutation

    @discardableResult
    public func set(_ name: String, to value: Int) -> DCLixStatus {
        let key = name.uppercased()
        return store.update { database in
            guard var parameter = database.parameters[key] else {
                // SYSMAN happily creates site-specific parameters.
                database.parameters[key] = Parameter(key, current: value, default: value,
                                                     minimum: Int.min, maximum: Int.max)
                return DCLixStatus.info("SYSMAN", "PARCREATED",
                                        "parameter \(key) created with value \(value)",
                                        fr: "paramètre \(key) créé avec la valeur \(value)")
            }
            guard value >= parameter.minimum, value <= parameter.maximum else {
                return DCLixStatus.error("SYSMAN", "RANGE",
                                         "value \(value) out of range for \(key) "
                                         + "(\(parameter.minimum)..\(parameter.maximum))",
                                         fr: "valeur \(value) hors limites pour \(key) "
                                         + "(\(parameter.minimum)..\(parameter.maximum))")
            }
            parameter.current = value
            database.parameters[key] = parameter
            let suffix = parameter.isDynamic ? ""
                : t("sysgen.rebootneeded",
                    " -- reboot required for the change to take effect",
                    " -- redémarrage nécessaire pour appliquer la modification")
            return DCLixStatus.info("SYSMAN", "PARSET",
                                    "parameter \(key) set to \(value)\(suffix)",
                                    fr: "paramètre \(key) réglé à \(value)\(suffix)")
        }
    }

    @discardableResult
    public func setTimezone(_ zone: String) -> DCLixStatus {
        let name = zone.uppercased()
        return store.update { database in
            database.timezone = name
            return DCLixStatus.info("SYSMAN", "TZSET", "timezone set to \(name)",
                                    fr: "fuseau horaire réglé sur \(name)")
        }
    }

    @discardableResult
    public func setStartupFile(_ name: String, enabled: Bool) -> DCLixStatus {
        let file = name.uppercased()
        return store.update { database in
            database.startupFiles[file] = enabled
            let state = enabled
                ? t("word.enabled", "enabled", "activé")
                : t("word.disabled", "disabled", "désactivé")
            return DCLixStatus.info("SYSMAN", "STARTUP",
                                    "startup file \(file) \(state)",
                                    fr: "fichier de démarrage \(file) \(state)")
        }
    }

    @discardableResult
    public func useDefaults() -> DCLixStatus {
        store.update { database in
            for (name, var parameter) in database.parameters {
                parameter.current = parameter.default
                database.parameters[name] = parameter
            }
            return DCLixStatus.info("SYSMAN", "DEFAULTS",
                                    "all parameters reset to their defaults",
                                    fr: "tous les paramètres réinitialisés à leur valeur par défaut")
        }
    }
}
