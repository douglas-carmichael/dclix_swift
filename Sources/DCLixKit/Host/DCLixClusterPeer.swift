import Foundation

/// One peer as the host's own transport sees it.
///
/// A host discovers peers over Bonjour and exchange a newline-delimited JSON protocol
/// with each other and with the headless **ClusterDaemon**. That protocol
/// already carries everything an OpenVMS cluster display needs: a peer id
/// and label from `hello`, live CPU / memory / I/O / lock rates and a
/// process count from `stats`, and the objects each node owns from `state`.
///
/// This is the shape the host hands over. DCLixKit does no networking of
/// its own -- it reads what the app's `PeerNetwork` already has, so the
/// cluster the operator sees in `SHOW CLUSTER` is the cluster that is
/// really there.
public struct DCLixClusterPeer: Sendable, Equatable {

    /// The wire peer id (a UUID string). Stable for the life of a node,
    /// and the key `peerStats` is indexed by.
    public var id: String
    /// The Bonjour label, e.g. `SIMPCC1` from a cluster daemon started
    /// with `--nodes 2`, or a Mac's local name for a peer running the app.
    public var displayName: String
    /// Host:port, for the SHOW CLUSTER/CONNECTIONS detail.
    public var address: String
    /// True for the node this session is running on.
    public var isLocal: Bool
    /// Quorum weight. Real VMS gives full members votes and satellites
    /// one; most peer meshes are flat, so a host that doesn't care
    /// can leave the defaults.
    public var votes: Int
    /// FULL for a node running the whole app, SATELLITE for a headless
    /// daemon node.
    public var isFullMember: Bool

    // -- live figures from the `.stats` message ---------------------------

    public var cpuBusyPercent: Double?
    public var memoryUsedPercent: Double?
    public var bufferedIORate: Double?
    public var directIORate: Double?
    public var lockRate: Double?
    public var processCount: Int?
    /// When the peer sampled them. Nil means no stats have arrived yet.
    public var sampledAt: Date?

    /// What this node owns -- cab or vehicle labels. Shown as the node's
    /// "jobs", which is what a VMS cluster display puts there.
    public var ownedObjects: [String]

    public init(id: String,
                displayName: String,
                address: String = "",
                isLocal: Bool = false,
                votes: Int = 1,
                isFullMember: Bool = false,
                cpuBusyPercent: Double? = nil,
                memoryUsedPercent: Double? = nil,
                bufferedIORate: Double? = nil,
                directIORate: Double? = nil,
                lockRate: Double? = nil,
                processCount: Int? = nil,
                sampledAt: Date? = nil,
                ownedObjects: [String] = []) {
        self.id = id
        self.displayName = displayName
        self.address = address
        self.isLocal = isLocal
        self.votes = votes
        self.isFullMember = isFullMember
        self.cpuBusyPercent = cpuBusyPercent
        self.memoryUsedPercent = memoryUsedPercent
        self.bufferedIORate = bufferedIORate
        self.directIORate = directIORate
        self.lockRate = lockRate
        self.processCount = processCount
        self.sampledAt = sampledAt
        self.ownedObjects = ownedObjects
    }

    /// The OpenVMS node name for this peer: 1-6 upper-case alphanumerics
    /// starting with a letter (the SCSNODE rule), derived from the Bonjour
    /// label the same way the engines derive their own node name from the
    /// Mac's host name.
    ///
    /// The six-character limit is the reason this isn't a plain truncation.
    /// `clusterd --nodes 2` publishes `SIMPCC1` and `SIMPCC2`, and
    /// cutting those to six characters would give both the name `SIMPCC`
    /// -- two daemon nodes collapsing into one row, with the votes of one.
    /// So a trailing node number is kept and the alphabetic stem gives way
    /// instead: `SIMPCC1` -> `SIMPC1`, `SIMPCC2` -> `SIMPC2`. That is also
    /// how real shops name cluster members (stem + node number), and it is
    /// what the engines' own `makeNodeName` produces.
    public var vmsNodeName: String {
        let alphanumeric = displayName.uppercased().filter { $0.isLetter || $0.isNumber }
        guard !alphanumeric.isEmpty else { return "NODE" + String(id.prefix(2)).uppercased() }

        // SCSNODE must start with a letter.
        var name = alphanumeric
        if let first = name.first, !first.isLetter { name = "N" + name }
        guard name.count > 6 else { return name }

        // Keep any trailing node number; shorten the stem to make room.
        let digits = String(name.reversed().prefix { $0.isNumber }.reversed())
        let stem = String(name.dropLast(digits.count))
        guard !digits.isEmpty, digits.count < 6, !stem.isEmpty else {
            return String(name.prefix(6))
        }
        return String(stem.prefix(6 - digits.count)) + digits
    }

    /// True when a `.stats` snapshot has arrived recently enough to trust.
    /// The daemon broadcasts every five seconds, so three missed rounds
    /// means the figures are stale even though the connection is up.
    public func hasFreshStats(within window: TimeInterval = 16) -> Bool {
        guard let sampledAt else { return false }
        return Date().timeIntervalSince(sampledAt) <= window
    }
}

public extension DCLixHost {
    /// The peers the host's transport currently sees, including the local
    /// node. Returning an empty array (the default) leaves the cluster
    /// display on its seeded demo membership, which is what a host with no
    /// peer network wants.
    func dclixClusterPeers() -> [DCLixClusterPeer] { [] }
}
