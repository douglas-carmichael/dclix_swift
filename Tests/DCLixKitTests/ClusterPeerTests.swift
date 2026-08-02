import XCTest
@testable import DCLixKit

/// The cluster display is driven by the host's peer transport -- the same
/// Bonjour / TCP link the apps use to talk to each other and to the
/// headless ClusterDaemon. These tests stand in for that transport and
/// check that what `SHOW CLUSTER` and the DECforms panel report is what
/// the peers actually said.
@MainActor
final class ClusterPeerTests: XCTestCase {

    /// A host whose peer list can be rewritten between calls, the way
    /// `PeerNetwork.peers` changes as daemons come and go.
    final class PeerHost: DCLixHost {
        let inner: InMemoryDCLixHost
        var peers: [DCLixClusterPeer] = []

        init(inner: InMemoryDCLixHost) { self.inner = inner }

        var dclixUserName: String { inner.dclixUserName }
        var dclixNodeName: String { inner.dclixNodeName }
        var dclixStateDirectory: URL { inner.dclixStateDirectory }
        func dclixReadFile(named name: String) -> String? { inner.dclixReadFile(named: name) }
        @discardableResult
        func dclixWriteFile(named name: String, body: String) -> Bool {
            inner.dclixWriteFile(named: name, body: body)
        }
        @discardableResult
        func dclixDeleteFile(named name: String) -> Bool { inner.dclixDeleteFile(named: name) }
        func dclixListFiles() -> [DCLixFileEntry] { inner.dclixListFiles() }
        func dclixClusterPeers() -> [DCLixClusterPeer] { peers }
    }

    private var host: PeerHost!
    private var cluster: ClusterManager!
    private var stateDirectory: URL!

    override func setUp() {
        super.setUp()
        stateDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("dclixkit-peers-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        host = PeerHost(inner: InMemoryDCLixHost(user: "OPERATOR", node: "VMSSIM",
                                                 stateDirectory: stateDirectory))
        cluster = ClusterManager(host: host)
    }

    override func tearDown() {
        DCLixStrings.reset()
        try? FileManager.default.removeItem(at: stateDirectory)
        super.tearDown()
    }

    /// What a two-node cluster daemon publishes, plus the
    /// local app node.
    private func daemonPeers(withStats: Bool = true) -> [DCLixClusterPeer] {
        let now = Date()
        return [
            DCLixClusterPeer(id: "local-uuid", displayName: "VMSSIM", address: "127.0.0.1:5100",
                             isLocal: true, votes: 3, isFullMember: true,
                             cpuBusyPercent: withStats ? 12.5 : nil,
                             memoryUsedPercent: withStats ? 44.0 : nil,
                             bufferedIORate: withStats ? 120 : nil,
                             directIORate: withStats ? 40 : nil,
                             lockRate: withStats ? 9 : nil,
                             processCount: withStats ? 410 : nil,
                             sampledAt: withStats ? now : nil,
                             ownedObjects: ["101", "102"]),
            DCLixClusterPeer(id: "daemon-1-uuid", displayName: "SIMPCC1", address: "127.0.0.1:5101",
                             votes: 1,
                             cpuBusyPercent: withStats ? 61.0 : nil,
                             memoryUsedPercent: withStats ? 30.0 : nil,
                             bufferedIORate: withStats ? 300 : nil,
                             directIORate: withStats ? 90 : nil,
                             lockRate: withStats ? 21 : nil,
                             processCount: withStats ? 88 : nil,
                             sampledAt: withStats ? now : nil,
                             ownedObjects: ["201", "202"]),
            DCLixClusterPeer(id: "daemon-2-uuid", displayName: "SIMPCC2", address: "127.0.0.1:5102",
                             votes: 1,
                             cpuBusyPercent: withStats ? 5.0 : nil,
                             memoryUsedPercent: withStats ? 18.0 : nil,
                             bufferedIORate: withStats ? 110 : nil,
                             directIORate: withStats ? 25 : nil,
                             lockRate: withStats ? 4 : nil,
                             processCount: withStats ? 84 : nil,
                             sampledAt: withStats ? now : nil,
                             ownedObjects: ["301"]),
        ]
    }

    // MARK: -- membership

    func testDaemonNodesJoinTheCluster() {
        // Before any peer, the seeded demo cluster is what's shown.
        XCTAssertFalse(cluster.hasLivePeers)
        XCTAssertTrue(cluster.nodes().contains { $0.name == "ALPHA01" })

        host.peers = daemonPeers()
        let names = cluster.nodes().map(\.name).sorted()
        XCTAssertEqual(names, ["SIMPC1", "SIMPC2", "VMSSIM"],
                       "the live peers replace the seeded demo membership")
        XCTAssertTrue(cluster.hasLivePeers)
        XCTAssertTrue(cluster.nodes().allSatisfy(\.isLivePeer))
    }

    /// SCSNODE allows six characters, so a seven-character daemon label
    /// has to lose part of its stem rather than its node number --
    /// otherwise SIMPCC1 and SIMPCC2 would both become SIMPCC and two
    /// daemon nodes would collapse into one row.
    func testBonjourLabelBecomesAVMSNodeName() {
        XCTAssertEqual(DCLixClusterPeer(id: "a", displayName: "SIMPCC1").vmsNodeName, "SIMPC1")
        XCTAssertEqual(DCLixClusterPeer(id: "b", displayName: "SIMPCC2").vmsNodeName, "SIMPC2")
        XCTAssertNotEqual(DCLixClusterPeer(id: "a", displayName: "SIMPCC1").vmsNodeName,
                          DCLixClusterPeer(id: "b", displayName: "SIMPCC2").vmsNodeName)
        XCTAssertEqual(DCLixClusterPeer(id: "a", displayName: "VMSSIM").vmsNodeName, "VMSSIM")
        XCTAssertEqual(DCLixClusterPeer(id: "a", displayName: "Denis's iMac").vmsNodeName, "DENISS")
        XCTAssertEqual(DCLixClusterPeer(id: "a", displayName: "4-Cantons").vmsNodeName, "N4CANT")
        XCTAssertEqual(DCLixClusterPeer(id: "a", displayName: "").vmsNodeName.hasPrefix("NODE"), true)
    }

    func testQuorumFollowsTheLivePeers() {
        host.peers = daemonPeers()
        XCTAssertEqual(cluster.expectedVotes, 5, "3 + 1 + 1")
        XCTAssertEqual(cluster.quorum, 3)
        XCTAssertTrue(cluster.hasQuorum)

        // One daemon node stops.
        host.peers = Array(daemonPeers().dropLast())
        XCTAssertEqual(cluster.expectedVotes, 4)
        XCTAssertEqual(cluster.node(named: "SIMPC2")?.state, .failed,
                       "a peer that goes away is FAILED, not removed")
        XCTAssertTrue(cluster.hasQuorum)

        // Both stop: the local node alone still carries quorum.
        host.peers = [daemonPeers()[0]]
        XCTAssertEqual(cluster.expectedVotes, 3)
        XCTAssertEqual(cluster.node(named: "SIMPC1")?.state, .failed)
    }

    func testAFailedPeerRejoinsWithItsIdentity() {
        host.peers = daemonPeers()
        XCTAssertEqual(cluster.node(named: "SIMPC1")?.peerId, "daemon-1-uuid")

        host.peers = [daemonPeers()[0]]
        XCTAssertEqual(cluster.node(named: "SIMPC1")?.state, .failed)

        host.peers = daemonPeers()
        let rejoined = cluster.node(named: "SIMPC1")
        XCTAssertEqual(rejoined?.state, .member)
        XCTAssertEqual(rejoined?.peerId, "daemon-1-uuid", "same node, not a duplicate")
        XCTAssertEqual(cluster.nodes().filter { $0.name == "SIMPC1" }.count, 1)
    }

    // MARK: -- the stats the daemon broadcasts

    func testLiveStatisticsReachTheNodeRecord() {
        host.peers = daemonPeers()
        let node = cluster.node(named: "SIMPC1")
        XCTAssertEqual(node?.cpuBusyPercent, 61.0)
        XCTAssertEqual(node?.memoryUsedPercent, 30.0)
        XCTAssertEqual(node?.bufferedIORate, 300)
        XCTAssertEqual(node?.directIORate, 90)
        XCTAssertEqual(node?.lockRate, 21)
        XCTAssertEqual(node?.processCount, 88)
        XCTAssertTrue(node?.hasFreshStats == true)
        XCTAssertEqual(node?.jobs, ["201", "202"], "the objects it owns are its jobs")
    }

    func testStaleStatisticsAreFlagged() {
        var peers = daemonPeers()
        peers[1].sampledAt = Date().addingTimeInterval(-120)
        host.peers = peers
        XCTAssertFalse(cluster.node(named: "SIMPC1")?.hasFreshStats == true)
        XCTAssertTrue(cluster.formatNode("SIMPC1").contains("No recent statistics"))
    }

    // MARK: -- reports

    func testSummaryReportsTheLiveCluster() {
        host.peers = daemonPeers()
        let report = cluster.formatSummary()
        XCTAssertTrue(report.contains("SIMPC1"))
        XCTAssertTrue(report.contains("SIMPC2"))
        XCTAssertFalse(report.contains("ALPHA01"), "the seeded demo members are gone")
        XCTAssertTrue(report.contains("peer transport"))
        // The default SHOW CLUSTER view is the VSI SYSTEMS / MEMBERS box:
        // node, software, status and votes -- no load columns, exactly as
        // the real utility (and a host's own SHOW CLUSTER) draws it.
        XCTAssertTrue(report.contains("View of Cluster from system ID"))
        XCTAssertTrue(report.contains("MEMBERS"))
        XCTAssertFalse(report.contains("61.0%"), "load figures belong to the CPU class")
    }

    /// The load figures the real utility shows once the CPU / MEMORY
    /// classes are added -- kept out of the default view.
    func testLoadReportCarriesTheBroadcastFigures() {
        host.peers = daemonPeers()
        let load = cluster.formatLoad()
        XCTAssertTrue(load.contains("61.0%"), "SIMPC1's CPU load")
        XCTAssertTrue(load.contains("30.0%"), "and its memory use")
        XCTAssertTrue(load.contains("300.0/s"), "buffered I/O rate")
        XCTAssertTrue(load.contains("88"), "process count")
    }

    func testNodeDetailShowsWhatThePeerSaid() {
        host.peers = daemonPeers()
        let detail = cluster.formatNode("SIMPC1")
        XCTAssertTrue(detail.contains("daemon-1"), "the peer id, truncated")
        XCTAssertTrue(detail.contains("127.0.0.1:5101"))
        XCTAssertTrue(detail.contains("61.0%"))
        XCTAssertTrue(detail.contains("88"), "the process count")
        XCTAssertTrue(detail.contains("live peer"))
    }

    func testTrafficAndLocksAggregateTheLiveRates() {
        host.peers = daemonPeers()
        let traffic = cluster.formatTraffic()
        // 120 + 300 + 110 buffered I/O per second across the three members.
        XCTAssertTrue(traffic.contains("530"), traffic)
        let locks = cluster.formatLocks()
        XCTAssertTrue(locks.contains("34.0/s"), "9 + 21 + 4")
        XCTAssertTrue(locks.contains("3 live node(s)"))
    }

    func testConnectionsUseTheRealTransport() {
        host.peers = daemonPeers()
        let connections = cluster.formatConnections()
        XCTAssertTrue(connections.contains("SIMPC1"))
        XCTAssertFalse(connections.contains("CI / LAN"),
                       "a Bonjour peer is reached over the LAN, never a CI")
    }

    // MARK: -- the DECforms panel

    func testPanelTracksPeersComingAndGoing() {
        host.peers = daemonPeers()
        let form = ClusterForm(host: host, cluster: cluster)

        var frame = form.render(width: 78)
        XCTAssertTrue(frame.contains("SIMPC1"))
        XCTAssertTrue(frame.contains("3 live"))

        // A daemon node stops between repaints; the panel notices without
        // being told, because items() reconciles on every render.
        host.peers = Array(daemonPeers().dropLast())
        frame = form.render(width: 78)
        XCTAssertTrue(frame.contains("FAILED"))
        XCTAssertTrue(frame.contains("2 live"))

        // Every row stays exactly 78 columns.
        for row in Self.rows(of: frame) {
            XCTAssertEqual(row.count, 78, "row is \(row.count) columns: \(row)")
        }
    }

    func testPanelDetailShowsTheDaemonFigures() {
        host.peers = daemonPeers()
        let form = ClusterForm(host: host, cluster: cluster)
        _ = form.handle(keys: Array("SIMPC1").map { DECFormsKey.character($0) })
        XCTAssertEqual(form.selectedItem?.key, "SIMPC1")
        let detail = form.selectedItem?.detail.joined(separator: "\n") ?? ""
        XCTAssertTrue(detail.contains("61.0%"))
        XCTAssertTrue(detail.contains("201 202"), "the objects it owns")
        XCTAssertTrue(detail.contains("127.0.0.1:5101"))
    }

    func testPF2RescansAndPF4DropsOnlyAFailedNode() {
        host.peers = daemonPeers()
        let form = ClusterForm(host: host, cluster: cluster)
        _ = form.render(width: 78)

        // PF2 re-reads the transport.
        _ = form.handle(keys: [.function(2)])
        XCTAssertTrue(form.render(width: 78).contains("re-read"))

        // PF4 on a live member is refused...
        _ = form.handle(keys: [.clearField])
        _ = form.handle(keys: Array("SIMPC1").map { DECFormsKey.character($0) })
        _ = form.handle(keys: [.function(4)])
        XCTAssertTrue(form.render(width: 78).contains("STILLMEMBER"))
        XCTAssertNotNil(cluster.node(named: "SIMPC1"))

        // ...and allowed once the peer has gone.
        host.peers = [daemonPeers()[0]]
        _ = form.render(width: 78)
        _ = form.handle(keys: [.function(4)])
        XCTAssertEqual(cluster.node(named: "SIMPC1")?.state, .removed)
    }

    // MARK: -- no transport at all

    func testWithoutPeersTheSeededClusterStands() {
        // A host with no peer network (the REPL, a unit test) keeps the
        // demo membership so SHOW CLUSTER still has something to show.
        XCTAssertEqual(host.dclixClusterPeers().count, 0)
        XCTAssertTrue(cluster.nodes().count >= 2)
        XCTAssertTrue(cluster.hasQuorum)
        XCTAssertFalse(cluster.hasLivePeers)
        XCTAssertTrue(cluster.formatSummary().contains("ALPHA01"))
    }

    private static func rows(of rendered: String) -> [String] {
        rendered
            .replacingOccurrences(of: "\u{1B}[7m", with: "")
            .replacingOccurrences(of: "\u{1B}[27m", with: "")
            .replacingOccurrences(of: "\u{1B}[0m", with: "")
            .components(separatedBy: "\u{1B}[")
            .compactMap { chunk in
                guard let cup = chunk.firstIndex(of: "H") else { return nil }
                let body = String(chunk[chunk.index(after: cup)...])
                return body.isEmpty ? nil : body
            }
            .filter { $0.contains("│") || $0.contains("─") }
    }
}
