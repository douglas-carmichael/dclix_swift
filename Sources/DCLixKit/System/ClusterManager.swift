import Foundation

/// The simulated OpenVMS cluster -- translated from
/// `commands/cluster_manager.py`.
///
/// A host app discovers *real* peers over Bonjour.
/// This is the complementary VMS-side view: named nodes with votes, a
/// quorum calculation, the distributed lock manager and the interconnect
/// statistics that `SHOW CLUSTER` reports. A host that wants the two to
/// agree calls `syncMembers(_:)` from its peer callbacks, and the cluster
/// report then shows live peers alongside the seeded ones.
///
/// One difference from the Python: remote-node figures are derived
/// deterministically from the node name rather than `random.uniform`, so
/// a display doesn't jitter between two consecutive SHOW commands.
public final class ClusterManager {

    public enum NodeState: String, Codable, Sendable {
        case member  = "MEMBER"
        case failed  = "FAILED"
        case removed = "REMOVED"
        case joining = "JOINING"
    }

    public enum NodeKind: String, Codable, Sendable {
        case full      = "FULL"
        case satellite = "SATELLITE"
    }

    public struct Node: Codable, Sendable {
        public var name: String
        public var votes: Int
        public var kind: NodeKind
        public var state: NodeState
        public var isLocal: Bool
        public var cpus: Int
        public var memoryMB: Int
        public var bootTime: Date
        public var jobs: [String]

        // -- live-peer fields ---------------------------------------------
        //
        // Set for a node that came from the host's transport (another app
        // instance, or a ClusterDaemon node). A nil `peerId` marks a
        // seeded demo member, which retires as soon as real peers appear.

        /// The wire peer id, and the key `peerStats` is indexed by.
        public var peerId: String?
        /// host:port, shown by SHOW CLUSTER/CONNECTIONS.
        public var address: String?
        /// The most recent `.stats` broadcast from this node.
        public var cpuBusyPercent: Double?
        public var memoryUsedPercent: Double?
        public var bufferedIORate: Double?
        public var directIORate: Double?
        public var lockRate: Double?
        public var processCount: Int?
        public var statsSampledAt: Date?
        /// When the peer was last seen on the wire at all.
        public var lastSeen: Date?

        public init(name: String, votes: Int, kind: NodeKind,
                    state: NodeState = .member, isLocal: Bool = false,
                    cpus: Int, memoryMB: Int, bootTime: Date, jobs: [String] = [],
                    peerId: String? = nil, address: String? = nil) {
            self.name = name.uppercased()
            self.votes = votes
            self.kind = kind
            self.state = state
            self.isLocal = isLocal
            self.cpus = cpus
            self.memoryMB = memoryMB
            self.bootTime = bootTime
            self.jobs = jobs
            self.peerId = peerId
            self.address = address
        }

        public var uptime: TimeInterval { Date().timeIntervalSince(bootTime) }

        /// True for a node the host's transport is actually talking to.
        public var isLivePeer: Bool { peerId != nil }

        /// True when a `.stats` snapshot arrived recently enough to trust
        /// (the daemon broadcasts every five seconds).
        public var hasFreshStats: Bool {
            guard let statsSampledAt else { return false }
            return Date().timeIntervalSince(statsSampledAt) <= 16
        }
    }

    public struct Lock: Codable, Sendable {
        public var resource: String
        public var holder: String
        public var mode: String          // EX CR CW PR PW NL
        public var status: String        // GRANTED / WAITING
        public var waiting: [String]
    }

    struct Database: Codable {
        var clusterName: String = "DCLIX_CLUSTER"
        var nodes: [String: Node] = [:]
        var locks: [String: Lock] = [:]
        var events: [Event] = []
    }

    public struct Event: Codable, Sendable {
        public var time: Date
        public var source: String
        public var message: String
    }

    private let store: JSONStore<Database>
    private unowned let host: DCLixHost
    public let localNode: String

    public init(host: DCLixHost) {
        self.host = host
        self.localNode = host.dclixNodeName.uppercased()
        self.store = JSONStore(url: host.dclixStateDirectory
                                    .appendingPathComponent("cluster", isDirectory: true)
                                    .appendingPathComponent("CLUSTER_STATE.JSON"),
                               default: { Database() })
        seedIfNeeded()
    }

    private func seedIfNeeded() {
        let local = localNode
        let stats = host.dclixMachineStats
        store.update { database in
            guard database.nodes.isEmpty else { return }
            database.nodes[local] = Node(name: local, votes: 3, kind: .full,
                                         isLocal: true,
                                         cpus: stats.logicalCPUs,
                                         memoryMB: Int(stats.memoryTotalBytes / 1_048_576),
                                         bootTime: stats.bootTime)
            // Two more full members and one satellite make a plausible
            // quorum-bearing cluster, as the Python seed does.
            for (index, name) in ["ALPHA01", "ALPHA02", "GAMMA01"].enumerated()
            where name != local {
                let satellite = index >= 2
                database.nodes[name] = Node(
                    name: name,
                    votes: satellite ? 1 : 3,
                    kind: satellite ? .satellite : .full,
                    cpus: Self.derivedCPUs(name),
                    memoryMB: Self.derivedMemoryMB(name),
                    bootTime: Date().addingTimeInterval(-Self.derivedUptime(name)))
            }
            database.events.append(Event(time: Date(), source: local,
                                         message: "Node joined cluster"))
            database.locks = Self.seedLocks(nodes: Array(database.nodes.keys))
        }
    }

    // MARK: -- deterministic pseudo-facts for remote nodes
    //
    // The Python randomises these on every call, so two SHOW CLUSTERs a
    // second apart disagree. Deriving them from the node name keeps a
    // node's identity stable while still looking like a mixed cluster.

    private static func seed(_ name: String) -> UInt64 {
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in Array(name.utf8) {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return hash
    }

    private static func derivedCPUs(_ name: String) -> Int {
        [2, 4, 8, 16, 32][Int(seed(name) % 5)]
    }

    private static func derivedMemoryMB(_ name: String) -> Int {
        [4096, 8192, 16384, 32768, 65536][Int(seed(name) % 5)]
    }

    private static func derivedUptime(_ name: String) -> TimeInterval {
        TimeInterval(seed(name) % (60 * 86_400)) + 3_600
    }

    /// Slowly-varying pseudo utilisation: stable within a minute, so a
    /// repeated SHOW doesn't flicker but a MONITOR still moves.
    private static func derivedCPUPercent(_ name: String) -> Double {
        let minute = UInt64(Date().timeIntervalSince1970 / 60)
        let mixed = seed(name) &+ minute &* 2_654_435_761
        return 10 + Double(mixed % 750) / 10.0
    }

    private static func seedLocks(nodes: [String]) -> [String: Lock] {
        let modes = ["EX", "CR", "CW", "PR", "PW"]
        var locks: [String: Lock] = [:]
        for (index, resource) in ["SYS$DATABASE", "QUEUE_MANAGER",
                                  "RMS$FILE_LOCK", "DISK$SYSDEVICE"].enumerated() {
            guard !nodes.isEmpty else { break }
            locks[resource] = Lock(resource: resource,
                                   holder: nodes[index % nodes.count],
                                   mode: modes[index % modes.count],
                                   status: "GRANTED",
                                   waiting: [])
        }
        return locks
    }

    // MARK: -- membership

    public func nodes() -> [Node] {
        refreshFromPeers()
        return store.load().nodes.values
            .filter { $0.state != .removed }
            .sorted { $0.name < $1.name }
    }

    public func node(named name: String) -> Node? {
        refreshFromPeers()
        return store.load().nodes[name.uppercased()]
    }

    public var expectedVotes: Int {
        nodes().filter { $0.state == .member }.reduce(0) { $0 + $1.votes }
    }

    public var quorum: Int {
        let votes = expectedVotes
        return votes == 0 ? 1 : votes / 2 + 1
    }

    public var hasQuorum: Bool { expectedVotes >= quorum }

    @discardableResult
    public func addNode(_ name: String,
                        votes: Int = 1,
                        kind: NodeKind = .satellite) -> DCLixStatus {
        let node = name.uppercased()
        guard !node.isEmpty, node.count <= 6, node.first?.isLetter == true else {
            return .error("CLUSTER", "INVNODE",
                          "node name must be 1-6 alphanumerics starting with a letter",
                          fr: "le nom de nœud doit compter 1 à 6 caractères alphanumériques et commencer par une lettre")
        }
        return store.update { database in
            if let existing = database.nodes[node], existing.state != .removed {
                return DCLixStatus.warning("CLUSTER", "NODEEXISTS",
                                           "node \(node) is already a cluster member",
                                           fr: "le nœud \(node) est déjà membre du cluster")
            }
            database.nodes[node] = Node(name: node, votes: votes, kind: kind,
                                        cpus: Self.derivedCPUs(node),
                                        memoryMB: Self.derivedMemoryMB(node),
                                        bootTime: Date())
            database.events.append(Event(time: Date(), source: node,
                                         message: "Node added to cluster (votes \(votes))"))
            return DCLixStatus.info("CLUSTER", "NODEADDED",
                                    "node \(node) added to \(database.clusterName)",
                                    fr: "nœud \(node) ajouté à \(database.clusterName)")
        }
    }

    @discardableResult
    public func removeNode(_ name: String) -> DCLixStatus {
        let node = name.uppercased()
        if node == localNode {
            return .fatal("CLUSTER", "NOLOCAL", "cannot remove the local node",
                          fr: "impossible de retirer le nœud local")
        }
        return store.update { database in
            guard database.nodes[node] != nil else {
                return DCLixStatus.error("CLUSTER", "NOSUCHNODE", "node \(node) not found in cluster",
                                  fr: "nœud \(node) absent du cluster")
            }
            database.nodes[node]?.state = .removed
            database.events.append(Event(time: Date(), source: node,
                                         message: "Node removed from cluster"))
            return DCLixStatus.info("CLUSTER", "NODEREMOVED", "node \(node) removed",
                             fr: "nœud \(node) retiré")
        }
    }

    @discardableResult
    public func setNodeState(_ name: String, _ state: NodeState) -> DCLixStatus {
        let node = name.uppercased()
        return store.update { database in
            guard database.nodes[node] != nil else {
                return DCLixStatus.error("CLUSTER", "NOSUCHNODE", "node \(node) not found in cluster",
                                  fr: "nœud \(node) absent du cluster")
            }
            database.nodes[node]?.state = state
            database.events.append(Event(time: Date(), source: node,
                                         message: "State transition to \(state.rawValue)"))
            return DCLixStatus.info("CLUSTER", "STATECHG", "node \(node) is now \(state.rawValue)",
                             fr: "le nœud \(node) est désormais \(state.rawValue)")
        }
    }

    // MARK: -- live membership, driven by the host's transport
    //
    // The apps discover peers over Bonjour and exchange the wire protocol
    // in Networking/Protocol.swift with each other and with the headless
    // ClusterDaemon. `refreshFromPeers()` folds that live view into the
    // node table so SHOW CLUSTER, SHOW CLUSTER/CONNECTIONS and the
    // DECforms panel report the cluster that is actually running:
    //
    //   * a peer that appears joins as a MEMBER, its VMS node name derived
    //     from the Bonjour label (`clusterd --nodes 2` publishes
    //     SIMPCC1 and SIMPCC2, which is exactly what SHOW CLUSTER then
    //     lists);
    //   * its `.stats` broadcast supplies real CPU, memory, I/O and lock
    //     rates and a process count, so the display isn't synthesised;
    //   * the objects it owns become its "jobs";
    //   * a peer that goes away is marked FAILED, not removed -- it rejoins
    //     with the same identity when the daemon comes back;
    //   * and the seeded demo members retire the moment any real peer is
    //     seen, so a live cluster is never padded with phantom nodes.

    /// True once the host has reported at least one live peer.
    public private(set) var hasLivePeers = false

    /// Pull the current peer list from the host and fold it in. Called at
    /// the top of every query and report, so the display is never stale.
    public func refreshFromPeers() {
        let peers = host.dclixClusterPeers()
        guard !peers.isEmpty else { return }
        hasLivePeers = true
        let local = localNode
        let now = Date()

        store.update { database in
            var seen: Set<String> = []

            for peer in peers {
                let name = peer.isLocal ? local : peer.vmsNodeName
                seen.insert(name)

                var node = database.nodes[name] ?? Node(
                    name: name,
                    votes: peer.votes,
                    kind: peer.isFullMember ? .full : .satellite,
                    isLocal: peer.isLocal,
                    cpus: Self.derivedCPUs(name),
                    memoryMB: Self.derivedMemoryMB(name),
                    bootTime: now,
                    peerId: peer.id,
                    address: peer.address)

                if node.state != .member {
                    database.events.append(Event(time: now, source: name,
                                                 message: "Peer reachable, rejoined cluster"))
                }
                if database.nodes[name] == nil {
                    database.events.append(Event(time: now, source: name,
                                                 message: "Peer discovered, joined cluster"))
                }

                node.state = .member
                node.peerId = peer.id
                node.address = peer.address
                node.isLocal = peer.isLocal
                node.votes = peer.votes
                node.kind = peer.isFullMember ? .full : .satellite
                node.jobs = peer.ownedObjects
                node.lastSeen = now
                if peer.sampledAt != nil {
                    node.cpuBusyPercent = peer.cpuBusyPercent
                    node.memoryUsedPercent = peer.memoryUsedPercent
                    node.bufferedIORate = peer.bufferedIORate
                    node.directIORate = peer.directIORate
                    node.lockRate = peer.lockRate
                    node.processCount = peer.processCount
                    node.statsSampledAt = peer.sampledAt
                }
                database.nodes[name] = node
            }

            for (name, node) in database.nodes where !seen.contains(name) {
                if node.isLivePeer {
                    // A peer we were talking to has gone: FAILED, so
                    // quorum reflects the loss and the node rejoins with
                    // the same identity when it returns.
                    if node.state == .member {
                        database.nodes[name]?.state = .failed
                        database.events.append(Event(time: now, source: name,
                                                     message: "Peer lost, marked FAILED"))
                    }
                } else if !node.isLocal, node.state != .removed {
                    // A seeded demo member. Real peers are present, so the
                    // demo cluster steps aside rather than inflating the
                    // vote count with nodes that don't exist.
                    database.nodes[name]?.state = .removed
                    database.events.append(Event(time: now, source: name,
                                                 message: "Seeded member retired -- live cluster in use"))
                }
            }
        }
    }

    /// Name-only reconciliation, for a host that has peer names but no
    /// stats. Equivalent to `refreshFromPeers()` with bare peers.
    public func syncMembers(_ peerNames: [String]) {
        foldIn(peerNames.map { name in
            DCLixClusterPeer(id: "name:\(name)", displayName: name,
                             isLocal: name.uppercased() == localNode,
                             votes: 1, isFullMember: false)
        })
    }

    /// Fold an explicit peer list in -- the seam `syncMembers` and the
    /// tests use so they don't have to go through the host.
    public func foldIn(_ peers: [DCLixClusterPeer]) {
        guard !peers.isEmpty else { return }
        hasLivePeers = true
        let local = localNode
        let now = Date()
        store.update { database in
            var seen: Set<String> = []
            for peer in peers {
                let name = peer.isLocal ? local : peer.vmsNodeName
                seen.insert(name)
                var node = database.nodes[name] ?? Node(
                    name: name, votes: peer.votes,
                    kind: peer.isFullMember ? .full : .satellite,
                    isLocal: peer.isLocal,
                    cpus: Self.derivedCPUs(name),
                    memoryMB: Self.derivedMemoryMB(name),
                    bootTime: now, peerId: peer.id, address: peer.address)
                node.state = .member
                node.peerId = peer.id
                node.address = peer.address
                node.votes = peer.votes
                node.kind = peer.isFullMember ? .full : .satellite
                node.jobs = peer.ownedObjects
                node.lastSeen = now
                if peer.sampledAt != nil {
                    node.cpuBusyPercent = peer.cpuBusyPercent
                    node.memoryUsedPercent = peer.memoryUsedPercent
                    node.bufferedIORate = peer.bufferedIORate
                    node.directIORate = peer.directIORate
                    node.lockRate = peer.lockRate
                    node.processCount = peer.processCount
                    node.statsSampledAt = peer.sampledAt
                }
                database.nodes[name] = node
            }
            for (name, node) in database.nodes where !seen.contains(name) {
                if node.isLivePeer, node.state == .member {
                    database.nodes[name]?.state = .failed
                    database.events.append(Event(time: now, source: name,
                                                 message: "Peer lost, marked FAILED"))
                } else if !node.isLivePeer, !node.isLocal, node.state != .removed {
                    database.nodes[name]?.state = .removed
                }
            }
        }
    }

    // MARK: -- locks

    public func locks() -> [Lock] {
        store.load().locks.values.sorted { $0.resource < $1.resource }
    }

    // MARK: -- reports

    /// `SHOW CLUSTER`.
    ///
    /// The authentic VSI display: the SHOW CLUSTER utility draws a boxed
    /// report with one block per *class*, and the default view is SYSTEMS
    /// (NODE, SOFTWARE, STATUS) beside MEMBERS (VOTES). A host's own
    /// `SHOW CLUSTER` draws the SYSTEMS block in exactly this shape, so
    /// this matches it and adds the MEMBERS block the real utility shows
    /// alongside -- same glyphs, same column order, same header wording.
    public func formatSummary() -> String {
        refreshFromPeers()
        let database = store.load()
        let members = database.nodes.values
            .filter { $0.state != .removed }
            .sorted { $0.name < $1.name }
        let currentVotes = members.filter { $0.state == .member }.reduce(0) { $0 + $1.votes }
        let quorum = currentVotes == 0 ? 1 : currentVotes / 2 + 1
        let software = "VMS \(host.dclixOperatingSystemVersion)"

        // Column widths, then the box that frames them. SYSTEMS carries
        // NODE / SOFTWARE / STATUS; MEMBERS carries VOTES.
        let nodeWidth = 10, softwareWidth = 12, statusWidth = 9
        let systemsWidth = 2 + nodeWidth + softwareWidth + statusWidth
        let membersWidth = 9
        let systemsRule = String(repeating: "─", count: systemsWidth)
        let membersRule = String(repeating: "─", count: membersWidth)

        func systemsCell(_ text: String) -> String {
            "│" + Pad.center(text, systemsWidth) + "│"
        }

        var report = ReportBuilder()
        report.add()
        report.add("              "
                   + t("cluster.viewof", "View of Cluster from system ID",
                       "Vue du cluster depuis l'ID système")
                   + " \(String(format: "%d", abs(Self.seed(localNode).hashValue % 65_536)))"
                   + "  \(t("cluster.f.node", "node:", "nœud :")) \(localNode)"
                   + "   \(VMSTime.stamp(Date()))")
        report.add("┌\(systemsRule)┬\(membersRule)┐")
        report.add(systemsCell(t("cluster.class.systems", "SYSTEMS", "SYSTÈMES"))
                   + Pad.center(t("cluster.class.members", "MEMBERS", "MEMBRES"), membersWidth) + "│")
        report.add("│  " + Pad.cell(t("users.col.node", "NODE", "NŒUD"), nodeWidth)
                   + Pad.cell(t("cluster.col.software", "SOFTWARE", "LOGICIEL"), softwareWidth)
                   + Pad.cell(t("uaf.col.status", "STATUS", "ÉTAT"), statusWidth) + "│"
                   + Pad.center(t("cluster.col.votes", "VOTES", "VOIX"), membersWidth) + "│")
        report.add("├\(systemsRule)┼\(membersRule)┤")

        for node in members {
            let status = node.state == .member
                ? t("cluster.status.member", "MEMBER", "MEMBRE")
                : node.state.rawValue
            let votes = node.state == .member ? String(node.votes) : "-"
            report.add("│  " + Pad.cell(node.name, nodeWidth)
                       + Pad.cell(node.state == .member ? software : "", softwareWidth)
                       + Pad.cell(status, statusWidth) + "│"
                       + Pad.center(votes, membersWidth) + "│")
        }
        report.add("└\(systemsRule)┴\(membersRule)┘")
        report.add()

        // The quorum figures the CLUSTER class reports.
        report.add("  " + Pad.left(t("cluster.f.name", "Cluster name:", "Nom du cluster :"), 20)
                   + database.clusterName)
        report.add("  " + Pad.left(t("cluster.f.expected", "Expected votes:", "Voix attendues :"), 20)
                   + String(currentVotes))
        report.add("  " + Pad.left(t("cluster.f.quorum", "Quorum:", "Quorum :"), 20) + String(quorum))
        report.add("  " + Pad.left(t("cluster.f.status", "Status:", "État :"), 20)
                   + (currentVotes >= quorum
                      ? t("cluster.healthy", "Healthy", "Sain")
                      : t("cluster.degraded", "DEGRADED - quorum at risk", "DÉGRADÉ - quorum menacé")))

        if hasLivePeers {
            let live = members.filter(\.isLivePeer).count
            report.add()
            report.add("  " + t("cluster.livepeers",
                                "\(live) member(s) reported by the peer transport (Bonjour / ClusterDaemon)",
                                "\(live) membre(s) signalé(s) par le transport pair (Bonjour / ClusterDaemon)"))
        }
        return report.text
    }

    /// The per-node load figures the real utility shows once the operator
    /// adds the CPU / MEMORY classes -- kept out of the default view so
    /// that stays byte-comparable with a host's own SHOW CLUSTER.
    public func formatLoad() -> String {
        refreshFromPeers()
        var report = ReportBuilder()
        report.add(Pad.cell(t("users.col.node", "Node", "Nœud"), 12)
                   + Pad.right(t("cluster.f.cpubusy", "CPU busy", "CPU occupé"), 10)
                   + Pad.right(t("cluster.f.memused", "Memory used", "Mémoire util."), 14)
                   + Pad.right(t("cluster.f.iorates", "Buf I/O", "E/S tamp."), 11)
                   + Pad.right(t("acct.col.dirio", "Dir I/O", "E/S dir."), 10)
                   + Pad.right(t("cluster.f.processes", "Processes", "Processus"), 11))
        report.rule(68)
        for node in nodes() where node.state == .member {
            guard node.hasFreshStats else {
                report.add(Pad.cell(node.name, 12)
                           + t("cluster.nostatsshort", "No recent statistics.",
                               "Aucune statistique récente."))
                continue
            }
            report.add(Pad.cell(node.name, 12)
                       + Pad.right(node.cpuBusyPercent.map { String(format: "%.1f%%", $0) } ?? "-", 10)
                       + Pad.right(node.memoryUsedPercent.map { String(format: "%.1f%%", $0) } ?? "-", 14)
                       + Pad.right(node.bufferedIORate.map { String(format: "%.1f/s", $0) } ?? "-", 11)
                       + Pad.right(node.directIORate.map { String(format: "%.1f/s", $0) } ?? "-", 10)
                       + Pad.right(node.processCount.map(String.init) ?? "-", 11))
        }
        return report.text
    }

    /// `SHOW CLUSTER/NODE=name`.
    public func formatNode(_ name: String) -> String {
        let nodeName = name.uppercased()
        guard let node = self.node(named: nodeName) else {
            return DCLixStatus.error("CLUSTER", "NOSUCHNODE",
                                     "node \(nodeName) not found in cluster",
                                     fr: "nœud \(nodeName) absent du cluster").message
        }
        let stats = node.isLocal ? host.dclixMachineStats : nil

        var report = ReportBuilder()
        report.add("\(t("users.col.node", "Node", "Nœud")): \(node.name)")
        report.rule(60, "=")
        report.add("  " + Pad.left(t("cluster.col.type", "Type", "Type") + ":", 19) + node.kind.rawValue)
        report.add("  " + Pad.left(t("cluster.col.state", "State", "État") + ":", 19) + node.state.rawValue)
        report.add("  " + Pad.left(t("cluster.col.votes", "Votes", "Voix") + ":", 19) + String(node.votes))
        report.add("  " + Pad.left("CPUs:", 19) + String(node.cpus))
        report.add("  " + Pad.left(t("cluster.f.memory", "Memory:", "Mémoire :"), 19) + "\(node.memoryMB) MB")
        if let stats {
            let usedMB = Int(stats.memoryUsedBytes / 1_048_576)
            report.add("  " + Pad.left(t("cluster.f.memused", "Memory used:", "Mémoire utilisée :"), 19)
                       + String(format: "%d MB (%.1f%%)", usedMB, stats.memoryPercentUsed))
        } else {
            let usedMB = node.memoryMB * 6 / 10
            report.add("  " + Pad.left(t("cluster.f.memused", "Memory used:", "Mémoire utilisée :"), 19)
                       + String(format: "%d MB (60.0%%)", usedMB))
        }
        report.add("  " + Pad.left(t("cluster.f.boot", "Boot time:", "Démarrage :"), 19) + VMSTime.stamp(node.bootTime))
        report.add("  " + Pad.left(t("cluster.col.uptime", "Uptime", "Disponibilité") + ":", 19)
                   + VMSTime.delta(node.uptime))
        if node.state == .member {
            let usage = node.isLocal ? Self.derivedCPUPercent(localNode) : Self.derivedCPUPercent(node.name)
            report.add("  " + Pad.left(t("cluster.f.cpuusage", "CPU usage:", "Charge CPU :"), 19)
                       + String(format: "%.1f%%", usage))
        }
        if node.isLivePeer {
            report.add()
            report.add("  " + t("cluster.livesection", "Reported by the peer transport:",
                                "Signalé par le transport pair :"))
            report.add("  " + Pad.left(t("cluster.f.peerid", "Peer id:", "Id du pair :"), 19)
                       + (node.peerId.map { String($0.prefix(8)) } ?? "-"))
            if let address = node.address, !address.isEmpty {
                report.add("  " + Pad.left(t("cluster.f.address", "Address:", "Adresse :"), 19) + address)
            }
            if node.hasFreshStats {
                if let cpu = node.cpuBusyPercent {
                    report.add("  " + Pad.left(t("cluster.f.cpubusy", "CPU busy:", "CPU occupé :"), 19)
                               + String(format: "%.1f%%", cpu))
                }
                if let memory = node.memoryUsedPercent {
                    report.add("  " + Pad.left(t("cluster.f.memused", "Memory used:", "Mémoire utilisée :"), 19)
                               + String(format: "%.1f%%", memory))
                }
                if let buffered = node.bufferedIORate, let direct = node.directIORate {
                    report.add("  " + Pad.left(t("cluster.f.iorates", "I/O rates:", "Débits E/S :"), 19)
                               + String(format: "%.1f buf/s, %.1f dir/s", buffered, direct))
                }
                if let locks = node.lockRate {
                    report.add("  " + Pad.left(t("cluster.f.lockrate", "Lock rate:", "Débit verrous :"), 19)
                               + String(format: "%.1f/s", locks))
                }
                if let processes = node.processCount {
                    report.add("  " + Pad.left(t("cluster.f.processes", "Processes:", "Processus :"), 19)
                               + String(processes))
                }
                report.add("  " + Pad.left(t("cluster.f.sampled", "Sampled:", "Échantillonné :"), 19)
                           + (node.statsSampledAt.map(VMSTime.stamp) ?? "-"))
            } else {
                report.add("  " + t("cluster.nostats",
                                    "No recent statistics -- the peer has not broadcast in 16 s.",
                                    "Aucune statistique récente -- pas d'émission depuis 16 s."))
            }
            report.add()
        }
        report.add("  " + Pad.left(t("cluster.f.jobs", "Jobs running:", "Travaux en cours :"), 19)
                   + String(node.jobs.count))
        for job in node.jobs.prefix(5) { report.add("    \(job)") }
        if node.jobs.count > 5 {
            report.add("    " + t("word.andmore", "... and \(node.jobs.count - 5) more",
                                  "... et \(node.jobs.count - 5) de plus"))
        }
        report.add()
        report.add("\(t("cluster.f.localnode", "Local node:", "Nœud local :")) "
                   + (node.isLocal
                      ? t("cluster.localyes", "Yes (live system data)", "Oui (données système réelles)")
                      : (node.isLivePeer
                         ? t("cluster.remotelive", "No (live peer)", "Non (pair actif)")
                         : t("cluster.remoteseeded", "No (seeded member)", "Non (membre initial)"))))
        return report.text
    }

    /// `SHOW CLUSTER/CONNECTIONS`.
    public func formatConnections() -> String {
        refreshFromPeers()
        let members = nodes().filter { $0.state == .member }
        var report = ReportBuilder()
        report.add(t("cluster.interconnect", "Cluster interconnect", "Interconnexion du cluster")
                   + ", \(VMSTime.stamp(Date()))")
        report.add()
        report.add(Pad.cell(t("cluster.col.from", "From", "De"), 10)
                   + Pad.cell(t("cluster.col.to", "To", "Vers"), 10)
                   + Pad.cell(t("cluster.col.path", "Path", "Chemin"), 12)
                   + Pad.cell(t("uaf.col.status", "Status", "État"), 10)
                   + Pad.right(t("cluster.col.sent", "Sent", "Émis"), 12)
                   + Pad.right(t("cluster.col.received", "Received", "Reçus"), 12)
                   + Pad.right(t("cluster.col.errors", "Errors", "Erreurs"), 8))
        report.rule(74)
        for from in members {
            for to in members where to.name != from.name {
                let ci = from.kind == .full && to.kind == .full
                let path = ci ? "CI / LAN" : "LAN"
                let mix = Self.seed(from.name + to.name)
                report.add(Pad.cell(from.name, 10) + Pad.cell(to.name, 10)
                           + Pad.cell(path, 12)
                           + Pad.cell(t("cluster.active", "Active", "Actif"), 10)
                           + Pad.right(String(100_000 + mix % 900_000), 12)
                           + Pad.right(String(100_000 + (mix >> 8) % 900_000), 12)
                           + Pad.right(String(mix % 6), 8))
            }
        }
        if members.count < 2 {
            report.add("  " + t("cluster.singlenode", "(single-node cluster -- no interconnect)",
                                "(cluster mononœud -- pas d'interconnexion)"))
        }
        return report.text
    }

    /// `SHOW CLUSTER/TRAFFIC`.
    public func formatTraffic() -> String {
        var report = ReportBuilder()
        report.add(t("cluster.traffic", "Cluster network traffic at", "Trafic réseau du cluster au")
                   + " \(VMSTime.stamp(Date()))")
        report.add()
        report.add(Pad.cell(t("cluster.col.link", "Link", "Liaison"), 10)
                   + Pad.right("TX pkt/s", 12) + Pad.right("RX pkt/s", 12)
                   + Pad.right(t("cluster.col.errors", "Errors", "Erreurs"), 9)
                   + Pad.right(t("cluster.col.util", "Util %", "Util. %"), 9))
        report.rule(52)
        // With live peers the LAN row carries the aggregate I/O rate the
        // members actually broadcast; the CI row stays simulated because
        // there is no such interconnect on a Bonjour LAN.
        let live = nodes().filter { $0.state == .member && $0.hasFreshStats }
        let minute = UInt64(Date().timeIntervalSince1970 / 60)
        for (name, base) in [("LAN-0", UInt64(500)), ("CI-A", UInt64(200))] {
            let mix = Self.seed(name) &+ minute &* 2_654_435_761
            var tx = base + mix % 1_500
            var rx = base + (mix >> 7) % 1_800
            if name == "LAN-0", !live.isEmpty {
                tx = UInt64(max(0, live.reduce(0.0) { $0 + ($1.bufferedIORate ?? 0) }))
                rx = UInt64(max(0, live.reduce(0.0) { $0 + ($1.directIORate ?? 0) }))
            }
            report.add(Pad.cell(name, 10) + Pad.right(String(tx), 12) + Pad.right(String(rx), 12)
                       + Pad.right(String(mix % 4), 9)
                       + Pad.right(String(5 + mix % 20), 9))
        }
        return report.text
    }

    /// `SHOW CLUSTER/EVENTS`.
    public func formatEvents(limit: Int = 20) -> String {
        let events = store.load().events.suffix(limit)
        var report = ReportBuilder()
        report.add(t("cluster.events", "Recent cluster events:", "Événements récents du cluster :"))
        report.rule(70, "=")
        if events.isEmpty {
            report.add("  " + t("cluster.noevents", "(no events recorded)", "(aucun événement enregistré)"))
        } else {
            for event in events {
                report.add("  \(VMSTime.clock(event.time))  \(Pad.cell(event.source, 12)) - \(event.message)")
            }
        }
        return report.text
    }

    /// `SHOW CLUSTER/LOCKS` -- the distributed lock manager.
    public func formatLocks() -> String {
        let locks = self.locks()
        var report = ReportBuilder()
        report.add(t("cluster.dlm", "Distributed lock manager", "Gestionnaire de verrous distribués")
                   + ", \(VMSTime.stamp(Date()))")
        report.add()
        report.add(Pad.cell(t("cluster.col.resource", "Resource", "Ressource"), 24)
                   + Pad.cell(t("cluster.col.holder", "Holder", "Détenteur"), 12)
                   + Pad.cell(t("cluster.col.mode", "Mode", "Mode"), 6)
                   + Pad.cell(t("uaf.col.status", "Status", "État"), 10)
                   + t("cluster.col.waiting", "Waiting", "En attente"))
        report.rule(70)
        for lock in locks {
            report.add(Pad.cell(lock.resource, 24) + Pad.cell(lock.holder, 12)
                       + Pad.cell(lock.mode, 6) + Pad.cell(lock.status, 10)
                       + (lock.waiting.isEmpty ? "-" : lock.waiting.joined(separator: " ")))
        }
        report.add()
        report.add(t("cluster.locktotal", "Total: \(locks.count) resource(s)",
                     "Total : \(locks.count) ressource(s)"))
        let live = nodes().filter { $0.state == .member && $0.hasFreshStats }
        if !live.isEmpty {
            let rate = live.reduce(0.0) { $0 + ($1.lockRate ?? 0) }
            report.add(t("cluster.lockrate",
                         String(format: "Cluster lock rate: %.1f/s across %d live node(s)",
                                rate, live.count),
                         String(format: "Débit de verrous : %.1f/s sur %d nœud(s) actif(s)",
                                rate, live.count)))
        }
        return report.text
    }

    public func recordEvent(source: String, message: String) {
        store.update { database in
            database.events.append(Event(time: Date(), source: source.uppercased(), message: message))
            if database.events.count > 200 {
                database.events.removeFirst(database.events.count - 200)
            }
        }
    }
}
