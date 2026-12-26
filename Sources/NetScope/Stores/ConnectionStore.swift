import Foundation
import Combine
import AppKit

@MainActor
class ConnectionStore: ObservableObject {
    struct RateSample: Equatable {
        let bytesIn: Int64
        let bytesOut: Int64
    }

    @Published var connections: [Connection] = []
    @Published var selectedProcess: String? = nil
    @Published var isLoading = false
    @Published private(set) var rateHistory: [RateSample] = []

    private var connectionMap: [String: Connection] = [:]
    private var processColors: [String: Int] = [:]
    private var colorIndex = 0
    private var queriedIPs: Set<String> = []
    private(set) var hideSystemProcesses = false
    private let rateHistoryLimit = 600

    let processColorsList: [String] = [
        "#58A6FF", "#3FB950", "#F78166", "#D2A8FF",
        "#FFA657", "#79C0FF", "#56D364", "#FF7B72",
        "#E3B341", "#A5D6FF", "#FFA198", "#B1F0D4"
    ]

    // MARK: - Cached aggregates (recomputed once per update)

    private(set) var filteredConnections: [Connection] = []
    private(set) var processConnections: [String: [Connection]] = [:]
    private(set) var filteredBytesIn: Int64 = 0
    private(set) var filteredBytesOut: Int64 = 0
    private(set) var filteredHostCount: Int = 0
    private(set) var filteredStates: [(state: String, count: Int)] = []
    private var nsColorCache: [String: NSColor] = [:]

    // Communication vs open-port vs closing breakdown (over filteredConnections)
    private(set) var activeCommunicationCount: Int = 0
    private(set) var mappedActiveCount: Int = 0
    private(set) var localActiveCount: Int = 0
    private(set) var otherActiveCount: Int = 0
    private(set) var mapArcCount: Int = 0
    private(set) var nonActiveSocketCount: Int = 0
    private(set) var openPorts: [(id: String, processName: String, localPort: Int, proto: String)] = []
    private(set) var openPortCount: Int = 0
    private(set) var processes: [(name: String, pid: Int, count: Int, colorIndex: Int)] = []
    private(set) var processTraffic: [String: (bytesIn: Int64, bytesOut: Int64)] = [:]
    private(set) var uniqueProcessCount: Int = 0
    private(set) var uniqueHostCount: Int = 0
    private(set) var totalBytesIn: Int64 = 0
    private(set) var totalBytesOut: Int64 = 0
    private(set) var connectionsByState: [(state: String, count: Int)] = []
    private(set) var topProcesses: [(name: String, pid: Int, bytesIn: Int64, bytesOut: Int64)] = []
    private(set) var topHosts: [(host: String, bytesIn: Int64, bytesOut: Int64)] = []
    private(set) var sessionBytesIn: Int64 = 0
    private(set) var sessionBytesOut: Int64 = 0

    var totalConnectionCount: Int { connections.count }

    private func recomputeFiltered() {
        if let proc = selectedProcess {
            filteredConnections = connections.filter { $0.processName == proc }
        } else {
            filteredConnections = connections
        }

        var inSum: Int64 = 0
        var outSum: Int64 = 0
        var hosts = Set<String>()
        var states: [String: Int] = [:]
        var activeCount = 0
        var mappedCount = 0
        var localCount = 0
        var nonActiveCount = 0
        var arcKeys = Set<String>()
        var portSet: [String: (processName: String, localPort: Int, proto: String)] = [:]

        for conn in filteredConnections {
            inSum += conn.bytesIn
            outSum += conn.bytesOut
            hosts.insert(conn.remoteIP)
            states[conn.state, default: 0] += 1

            if conn.isOpenPortSocket {
                let key = "\(conn.processName)-\(conn.proto)-\(conn.localPort)"
                if portSet[key] == nil {
                    portSet[key] = (conn.processName, conn.localPort, conn.proto)
                }
            } else if conn.isActiveRemoteConnection {
                activeCount += 1
                if conn.isLocalNetworkDestination {
                    localCount += 1
                } else if let geo = conn.geoInfo {
                    mappedCount += 1
                    arcKeys.insert("\(conn.processName)|\(geo.city ?? "")|\(Int(geo.latitude * 10))|\(Int(geo.longitude * 10))")
                }
            } else {
                nonActiveCount += 1
            }
        }

        filteredBytesIn = inSum
        filteredBytesOut = outSum
        filteredHostCount = hosts.count
        filteredStates = states.map { (state: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }

        activeCommunicationCount = activeCount
        mappedActiveCount = mappedCount
        localActiveCount = localCount
        otherActiveCount = activeCount - mappedCount - localCount
        mapArcCount = arcKeys.count
        nonActiveSocketCount = nonActiveCount
        openPortCount = portSet.count
        var portsList: [(id: String, processName: String, localPort: Int, proto: String)] = []
        portsList.reserveCapacity(portSet.count)
        for (key, value) in portSet {
            portsList.append((id: key, processName: value.processName, localPort: value.localPort, proto: value.proto))
        }
        openPorts = portsList.sorted { $0.localPort < $1.localPort }
    }

    func connections(forScope scope: ConnectionListScope) -> [Connection] {
        switch scope {
        case .all:
            return filteredConnections
        case .active:
            return filteredConnections.filter { $0.isActiveRemoteConnection }
        case .mapped:
            return filteredConnections.filter { $0.isActiveRemoteConnection && !$0.isLocalNetworkDestination && $0.geoInfo != nil }
        case .localNetwork:
            return filteredConnections.filter { $0.isActiveRemoteConnection && $0.isLocalNetworkDestination }
        case .other:
            return filteredConnections.filter { $0.isActiveRemoteConnection && !$0.isLocalNetworkDestination && $0.geoInfo == nil }
        case .openPorts:
            return filteredConnections.filter { $0.isOpenPortSocket }
        case .nonActive:
            return filteredConnections.filter { !$0.isActiveRemoteConnection && !$0.isOpenPortSocket }
        }
    }

    /// Converts per-interval byte counts into a true per-second rate string.
    func intervalRate(_ bytes: Int64) -> String {
        let interval = SettingsStore.shared.refreshInterval
        let perSecond = interval > 0 ? Double(bytes) / interval : Double(bytes)
        return Connection.formatRate(Int64(perSecond.rounded()))
    }

    /// Cached NSColor for a process, avoiding per-render hex parsing.
    func nsColorForProcess(_ name: String) -> NSColor {
        if let cached = nsColorCache[name] { return cached }
        let color = NSColor(hex: colorForProcess(name)) ?? .systemBlue
        nsColorCache[name] = color
        return color
    }

    private func recomputeAggregates() {
        var byProcess: [String: (pid: Int, count: Int, bytesIn: Int64, bytesOut: Int64)] = [:]
        var byHost: [String: (bytesIn: Int64, bytesOut: Int64)] = [:]
        var byState: [String: Int] = [:]
        var byProcessConns: [String: [Connection]] = [:]
        var totalIn: Int64 = 0
        var totalOut: Int64 = 0
        var processSet = Set<String>()
        var hostSet = Set<String>()

        for conn in connections {
            processSet.insert(conn.processName)
            hostSet.insert(conn.remoteIP)
            totalIn += conn.bytesIn
            totalOut += conn.bytesOut
            byProcessConns[conn.processName, default: []].append(conn)

            if var entry = byProcess[conn.processName] {
                entry.count += 1
                entry.bytesIn += conn.bytesIn
                entry.bytesOut += conn.bytesOut
                byProcess[conn.processName] = entry
            } else {
                byProcess[conn.processName] = (pid: conn.pid, count: 1, bytesIn: conn.bytesIn, bytesOut: conn.bytesOut)
            }

            if var h = byHost[conn.remoteIP] {
                h.bytesIn += conn.bytesIn
                h.bytesOut += conn.bytesOut
                byHost[conn.remoteIP] = h
            } else {
                byHost[conn.remoteIP] = (conn.bytesIn, conn.bytesOut)
            }

            byState[conn.state, default: 0] += 1
        }

        uniqueProcessCount = processSet.count
        uniqueHostCount = hostSet.count
        totalBytesIn = totalIn
        totalBytesOut = totalOut
        processConnections = byProcessConns

        processes = byProcess.map { (name, v) in
            (name: name, pid: v.pid, count: v.count, colorIndex: processColorIndex(for: name))
        }.sorted { $0.count > $1.count || ($0.count == $1.count && $0.name < $1.name) }

        processTraffic = byProcess.mapValues { (bytesIn: $0.bytesIn, bytesOut: $0.bytesOut) }

        connectionsByState = byState.map { (state: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }

        topProcesses = byProcess.map { (name, v) in
            (name: name, pid: v.pid, bytesIn: v.bytesIn, bytesOut: v.bytesOut)
        }.sorted { $0.bytesIn + $0.bytesOut > $1.bytesIn + $1.bytesOut }

        topHosts = byHost.map { (host: $0.key, bytesIn: $0.value.bytesIn, bytesOut: $0.value.bytesOut) }
            .sorted { $0.bytesIn + $0.bytesOut > $1.bytesIn + $1.bytesOut }
    }

    func reset() {
        connections = []
        connectionMap = [:]
        queriedIPs = []
        selectedProcess = nil
        sessionBytesIn = 0
        sessionBytesOut = 0
        rateHistory = []
        recomputeAggregates()
        recomputeFiltered()
        // Keep processColors and colorIndex to maintain color consistency across switches
    }

    func setHideSystemProcesses(_ flag: Bool) {
        hideSystemProcesses = flag
    }

    func update(with fresh: [Connection]) {
        let now = Date()
        isLoading = false

        var filtered = fresh
        if hideSystemProcesses {
            filtered = filtered.filter { !SystemProcessChecker.isSystemProcess(pid: $0.pid) }
        }
        let resolved = filtered.map { conn -> Connection in
            var c = conn
            if let identity = ProcessIdentityService.shared.identity(forPid: c.pid, fallbackName: c.processName) {
                c.processName = identity.displayName
            }
            return c
        }

        var freshMap = buildSafeMap(from: resolved)
        var added: [Connection] = []

        for (id, mutConn) in freshMap {
            var conn = mutConn
            if let existing = connectionMap[id] {
                conn.firstSeen = existing.firstSeen
                conn.geoInfo = existing.geoInfo
                conn.geoLookupFailed = existing.geoLookupFailed
                conn.lastSeen = now

                // Calculate delta from raw cumulative values
                let deltaIn = conn.rawBytesIn - existing.rawBytesIn
                let deltaOut = conn.rawBytesOut - existing.rawBytesOut
                conn.bytesIn = deltaIn >= 0 ? deltaIn : 0
                conn.bytesOut = deltaOut >= 0 ? deltaOut : 0
                sessionBytesIn += conn.bytesIn
                sessionBytesOut += conn.bytesOut

                if conn.geoInfo == nil, !conn.geoLookupFailed, !queriedIPs.contains(conn.remoteIP) {
                    added.append(conn)
                    queriedIPs.insert(conn.remoteIP)
                }
            } else {
                conn.firstSeen = now
                conn.lastSeen = now
                // First appearance: show the initial raw value as the first interval's traffic
                conn.bytesIn = conn.rawBytesIn
                conn.bytesOut = conn.rawBytesOut
                sessionBytesIn += conn.bytesIn
                sessionBytesOut += conn.bytesOut
                if !queriedIPs.contains(conn.remoteIP) {
                    added.append(conn)
                    queriedIPs.insert(conn.remoteIP)
                }
            }
            freshMap[id] = conn
        }

        connections = Array(freshMap.values)
            .sorted { $0.processName < $1.processName || ($0.processName == $1.processName && $0.id < $1.id) }

        connectionMap = freshMap
        recomputeAggregates()
        recomputeFiltered()

        rateHistory.append(RateSample(bytesIn: totalBytesIn, bytesOut: totalBytesOut))
        if rateHistory.count > rateHistoryLimit {
            rateHistory.removeFirst(rateHistory.count - rateHistoryLimit)
        }

        if queriedIPs.count > 5000 {
            queriedIPs.removeAll(keepingCapacity: true)
        }

        if !added.isEmpty {
            Task { await fetchGeoInfo(for: added) }
        }
    }

    private func buildSafeMap(from conns: [Connection]) -> [String: Connection] {
        var map: [String: Connection] = [:]
        for conn in conns {
            if var existing = map[conn.id] {
                existing.rawBytesIn += conn.rawBytesIn
                existing.rawBytesOut += conn.rawBytesOut
                existing.bytesIn += conn.bytesIn
                existing.bytesOut += conn.bytesOut
                map[conn.id] = existing
            } else {
                map[conn.id] = conn
            }
        }
        return map
    }

    private func fetchGeoInfo(for connections: [Connection]) async {
        // Deduplicate by remoteIP to avoid redundant lookups
        let uniqueIPs = Set(connections.map { $0.remoteIP })
        await withTaskGroup(of: Void.self) { group in
            for ip in uniqueIPs {
                group.addTask {
                    let geo = await GeoDatabase.shared.lookup(ip: ip)
                    await MainActor.run {
                        if let geo = geo {
                            self.updateGeoInfoForIP(ip: ip, geo: geo)
                        } else if !isPrivateIP(ip) {
                            self.markGeoFailedForIP(ip)
                        }
                    }
                }
            }
        }
    }

    private func markGeoFailedForIP(_ ip: String) {
        for (id, var conn) in connectionMap where conn.remoteIP == ip {
            conn.geoLookupFailed = true
            connectionMap[id] = conn
            if let idx = connections.firstIndex(where: { $0.id == id }) {
                connections[idx].geoLookupFailed = true
            }
        }
    }

    private func updateGeoInfoForIP(ip: String, geo: GeoInfo) {
        for (id, var conn) in connectionMap {
            if conn.remoteIP == ip {
                conn.geoInfo = geo
                connectionMap[id] = conn
                if let idx = connections.firstIndex(where: { $0.id == id }) {
                    connections[idx].geoInfo = geo
                }
            }
        }
        recomputeFiltered()
    }

    func colorForProcess(_ name: String) -> String {
        let idx = processColorIndex(for: name)
        return processColorsList[idx % processColorsList.count]
    }

    private func processColorIndex(for name: String) -> Int {
        if let idx = processColors[name] { return idx }
        let idx = colorIndex
        processColors[name] = idx
        colorIndex = (colorIndex + 1) % processColorsList.count
        return idx
    }

    func selectProcess(_ name: String?) {
        selectedProcess = name
        recomputeFiltered()
    }
}

enum ConnectionListScope: String, Equatable {
    case all, active, mapped, localNetwork, other, nonActive, openPorts

    var displayName: String {
        switch self {
        case .all: return String(localized: "All", bundle: .module)
        case .active: return String(localized: "Active", bundle: .module)
        case .mapped: return String(localized: "On map", bundle: .module)
        case .localNetwork: return String(localized: "Local network", bundle: .module)
        case .other: return String(localized: "Other", bundle: .module)
        case .nonActive: return String(localized: "Closing", bundle: .module)
        case .openPorts: return String(localized: "Open ports", bundle: .module)
        }
    }
}
