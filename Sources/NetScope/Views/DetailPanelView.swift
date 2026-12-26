import SwiftUI
import AppKit

struct DetailPanelView: View {
    @EnvironmentObject var connectionStore: ConnectionStore
    @EnvironmentObject var tracerouteStore: TracerouteStore
    var onCollapse: (() -> Void)? = nil
    @State private var selectedConnectionID: String? = nil
    @State private var listScope: ConnectionListScope = .all

    var body: some View {
        VStack(spacing: 0) {
            if let onCollapse = onCollapse {
                HStack {
                    Spacer()
                    Button(action: onCollapse) {
                        Image(systemName: "sidebar.trailing")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Hide Panel", bundle: .module))
                    .padding(.top, 8)
                    .padding(.trailing, 10)
                }
            }
            ScrollView {
                VStack(spacing: 0) {
                    // Summary Section
                    SummarySection(scope: $listScope)
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 8)

                    Divider().padding(.horizontal, 12)

                    // Connections State Section
                    ConnectionsStateSection()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)

                    Divider().padding(.horizontal, 12)

                    // Top Processes Section (only in global view)
                    if connectionStore.selectedProcess == nil {
                        TopProcessesSection()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)

                        Divider().padding(.horizontal, 12)
                    }

                    // Top Hosts Section
                    TopHostsSection()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)

                    Divider().padding(.horizontal, 12)

                    // Open Ports Section
                    if connectionStore.openPortCount > 0 {
                        OpenPortsSection(scope: $listScope)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)

                        Divider().padding(.horizontal, 12)
                    }

                    // Connection Detail List
                    ConnectionListSection(
                        selectedConnectionID: $selectedConnectionID,
                        scope: $listScope
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        }
        .onChange(of: connectionStore.selectedProcess) { _ in
            listScope = .all
        }
    }
}

// MARK: - Summary Section

struct SummarySection: View {
    @EnvironmentObject var store: ConnectionStore
    @Binding var scope: ConnectionListScope

    var processCount: Int {
        if store.selectedProcess != nil {
            return 1
        }
        return store.uniqueProcessCount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                AppIconView(processName: store.selectedProcess ?? "All Processes")
                    .frame(width: 28, height: 28)
                    .cornerRadius(6)

                VStack(alignment: .leading, spacing: 2) {
                    Text(store.selectedProcess ?? "Summary")
                        .font(.system(size: 14, weight: .semibold))
                    Text("\(processCount) processes · \(store.filteredHostCount) hosts")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                Spacer()
            }

            HStack(spacing: 8) {
                TrafficCard(
                    label: String(localized: "↓ Received /s", bundle: .module),
                    value: store.intervalRate(store.filteredBytesIn),
                    color: Color(NSColor.systemBlue)
                )
                TrafficCard(
                    label: String(localized: "↑ Sent /s", bundle: .module),
                    value: store.intervalRate(store.filteredBytesOut),
                    color: Color(NSColor.systemRed)
                )
            }

            Text(String(format: String(localized: "Since launch: ↓ %@ · ↑ %@", bundle: .module),
                        formatBytes(store.sessionBytesIn), formatBytes(store.sessionBytesOut)))
                .font(.system(size: 10))
                .foregroundColor(.secondary)

            Divider().opacity(0.5)

            // Communication breakdown (matches map arcs vs non-mapped sockets)
            VStack(alignment: .leading, spacing: 5) {
                Button(action: { scope = scope == .active ? .all : .active }) {
                    HStack(spacing: 4) {
                        Text(String(format: String(localized: "%d active connections", bundle: .module), store.activeCommunicationCount))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(scope == .active ? .accentColor : .primary)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Sockets actively exchanging data (TCP Established, or UDP with a remote endpoint). Closing sockets and listening ports are not counted here. Click to filter the list.", bundle: .module))

                HStack(spacing: 4) {
                    statButton(
                        text: String(format: String(localized: "On map %d", bundle: .module), store.mappedActiveCount),
                        isSelected: scope == .mapped,
                        action: { scope = scope == .mapped ? .all : .mapped }
                    )
                    .help(String(format: String(localized: "Public-IP connections whose location was found (%d). The map merges them by process and city into %d arcs. Click to filter.", bundle: .module), store.mappedActiveCount, store.mapArcCount))

                    Text("·")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)

                    statButton(
                        text: String(format: String(localized: "LAN %d", bundle: .module), store.localActiveCount),
                        isSelected: scope == .localNetwork,
                        action: { scope = scope == .localNetwork ? .all : .localNetwork }
                    )
                    .help(String(localized: "Active connections to local/private addresses (e.g. 192.168.x.x, 10.x.x.x, router, NAS). They have no world-map coordinates and normally never appear on the map. Click to filter.", bundle: .module))

                    Text("·")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)

                    statButton(
                        text: String(format: String(localized: "Other %d", bundle: .module), store.otherActiveCount),
                        isSelected: scope == .other,
                        action: { scope = scope == .other ? .all : .other }
                    )
                    .help(String(localized: "Public-IP connections that currently have no coordinates, so they cannot be drawn on the map yet. Possible reasons:\n• Coordinates are still being looked up (they appear automatically once ready)\n• No local GeoIP database is installed, and online lookup failed or is rate-limited\n• Online GeoIP lookup is disabled in Settings and the local database has no record\nThis only affects map plotting, not the connection itself. Click to inspect these connections.", bundle: .module))
                }

                Text(String(format: String(localized: "%d closing sockets · %d listening ports (not plotted)", bundle: .module), store.nonActiveSocketCount, store.openPortCount))
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .help(String(localized: "Closing sockets (e.g. TimeWait/CloseWait) are finishing shutdown and disappear on their own; listening ports have no remote server. Neither is counted in active connections or drawn on the map.", bundle: .module))
            }
            .padding(.top, 2)
        }
    }

    private func statButton(text: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? .accentColor : .secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let kb = Double(bytes) / 1024.0
        if kb < 1 { return "\(bytes) B" }
        let mb = kb / 1024.0
        if mb < 1 { return String(format: "%.1f KB", kb) }
        let gb = mb / 1024.0
        if gb < 1 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", gb)
    }
}

struct TrafficCard: View {
    let label: String
    let value: String
    let color: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 9))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(color)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(color.opacity(0.08))
        .cornerRadius(6)
    }
}

// MARK: - Connections State Section

struct ConnectionsStateSection: View {
    @EnvironmentObject var store: ConnectionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Connections")
                .font(.system(size: 12, weight: .semibold))

            let states = store.filteredStates
                .filter { $0.state != "Unknown" }

            if states.isEmpty {
                Text(String(localized: "No active connections", bundle: .module))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            } else {
                ForEach(states, id: \.state) { entry in
                    HStack {
                        Circle()
                            .fill(stateColor(entry.state))
                            .frame(width: 6, height: 6)
                        Text(entry.state)
                            .font(.system(size: 11))
                        Spacer()
                        Text("\(entry.count)")
                            .font(.system(size: 11, weight: .medium))
                    }
                }
            }
        }
    }

    private func stateColor(_ state: String) -> Color {
        switch state {
        case "Established": return .green
        case "Listen": return .blue
        case "SynSent", "SynReceived": return .yellow
        case "FinWait1", "FinWait2", "CloseWait", "Closing", "LastAck", "TimeWait": return .orange
        case "Closed": return .gray
        default: return .secondary
        }
    }
}

// MARK: - Open Ports Section

struct OpenPortsSection: View {
    @EnvironmentObject var store: ConnectionStore
    @Binding var scope: ConnectionListScope
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: { withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() } }) {
                HStack {
                    Text(String(format: String(localized: "Open Ports (%d)", bundle: .module), store.openPortCount))
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help(String(localized: "TCP ports this Mac is listening on. They accept incoming connections from your network and are not outbound connections, so they are not plotted on the map.", bundle: .module))

            if isExpanded {
                ForEach(store.openPorts.prefix(30), id: \.id) { port in
                    HStack(spacing: 6) {
                        Circle().fill(Color.blue).frame(width: 5, height: 5)
                        Text(":\(port.localPort)")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .fixedSize()
                        if let service = ServiceNames.serviceName(port: port.localPort, proto: port.proto) {
                            Text(service)
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(port.processName)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        store.selectProcess(port.processName)
                    }
                }
            }
        }
    }
}

// MARK: - Top Processes Section

struct TopProcessesSection: View {
    @EnvironmentObject var store: ConnectionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Top Processes")
                .font(.system(size: 12, weight: .semibold))

            if store.topProcesses.isEmpty {
                Text(String(localized: "No active connections", bundle: .module))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            ForEach(store.topProcesses.prefix(5), id: \.name) { proc in
                HStack(spacing: 8) {
                    AppIconView(processName: proc.name)
                        .frame(width: 20, height: 20)
                        .cornerRadius(4)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(proc.name)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Text(formatBytes(proc.bytesIn) + " ↓")
                            Text("·")
                            Text(formatBytes(proc.bytesOut) + " ↑")
                        }
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    }

                    Spacer()
                }
            }
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let kb = Double(bytes) / 1024.0
        if kb < 1 { return "\(bytes) B" }
        let mb = kb / 1024.0
        if mb < 1 { return String(format: "%.0f KB", kb) }
        let gb = mb / 1024.0
        if gb < 1 { return String(format: "%.1f MB", mb) }
        return String(format: "%.1f GB", gb)
    }
}

// MARK: - Top Hosts Section

struct TopHostsSection: View {
    @EnvironmentObject var store: ConnectionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Top Hosts")
                .font(.system(size: 12, weight: .semibold))

            if store.topHosts.isEmpty {
                Text(String(localized: "No active connections", bundle: .module))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            ForEach(store.topHosts.prefix(5), id: \.host) { host in
                HStack {
                    Text(host.host)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer()
                    Text(formatBytes(host.bytesIn + host.bytesOut))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .contextMenu {
                    Button(String(localized: "Copy IP", bundle: .module)) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(host.host, forType: .string)
                    }
                }
            }
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let kb = Double(bytes) / 1024.0
        if kb < 1 { return "\(bytes) B" }
        let mb = kb / 1024.0
        if mb < 1 { return String(format: "%.0f KB", kb) }
        let gb = mb / 1024.0
        if gb < 1 { return String(format: "%.1f MB", mb) }
        return String(format: "%.1f GB", gb)
    }
}

// MARK: - Connection List Section

enum ConnectionSortOrder: String, CaseIterable {
    case traffic, host, port, state

    var displayName: String {
        switch self {
        case .traffic: return String(localized: "Sort: Traffic", bundle: .module)
        case .host: return String(localized: "Sort: Host", bundle: .module)
        case .port: return String(localized: "Sort: Port", bundle: .module)
        case .state: return String(localized: "Sort: State", bundle: .module)
        }
    }
}

struct ConnectionListSection: View {
    @Binding var selectedConnectionID: String?
    @Binding var scope: ConnectionListScope
    @EnvironmentObject var store: ConnectionStore
    @EnvironmentObject var tracerouteStore: TracerouteStore
    @State private var sortOrder: ConnectionSortOrder = .traffic
    @State private var exportError: String? = nil

    var scopedConnections: [Connection] {
        store.connections(forScope: scope)
    }

    var sortedConnections: [Connection] {
        let conns = scopedConnections
        switch sortOrder {
        case .traffic:
            return conns.sorted { $0.bytesIn + $0.bytesOut > $1.bytesIn + $1.bytesOut }
        case .host:
            return conns.sorted { $0.remoteIP < $1.remoteIP }
        case .port:
            return conns.sorted { $0.remotePort < $1.remotePort }
        case .state:
            return conns.sorted { $0.state < $1.state }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Connections Detail")
                    .font(.system(size: 12, weight: .semibold))

                Spacer()

                Menu {
                    ForEach(ConnectionSortOrder.allCases, id: \.self) { order in
                        Button(order.displayName) { sortOrder = order }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 10))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 20)
                .help(String(localized: "Sort connections", bundle: .module))

                Button(action: exportCSV) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .help(String(localized: "Export connections as CSV", bundle: .module))
                .disabled(scopedConnections.isEmpty)
            }

            if scope != .all {
                HStack(spacing: 4) {
                    Text(String(format: String(localized: "Filter: %@ (%d)", bundle: .module), scope.displayName, scopedConnections.count))
                        .font(.system(size: 10))
                        .foregroundColor(.accentColor)
                        .lineLimit(1)
                    Spacer()
                    Button(action: { scope = .all }) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Clear filter", bundle: .module))
                }
            }

            if store.isLoading && store.connections.isEmpty {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(String(localized: "Loading connections…", bundle: .module))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            } else if scopedConnections.isEmpty {
                Text(String(localized: "No active connections", bundle: .module))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(sortedConnections) { conn in
                        connectionItem(for: conn)
                    }
                }
            }

            if let error = exportError {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundColor(.red)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("ExportConnections"))) { _ in
            guard !scopedConnections.isEmpty else { return }
            exportCSV()
        }
    }

    @ViewBuilder
    private func connectionItem(for conn: Connection) -> some View {
        VStack(spacing: 0) {
            ConnectionRow(
                connection: conn,
                nsColor: store.nsColorForProcess(conn.processName),
                isExpanded: selectedConnectionID == conn.id
            )
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if selectedConnectionID == conn.id {
                        selectedConnectionID = nil
                    } else {
                        selectedConnectionID = conn.id
                    }
                }
            }
            .contextMenu {
                Button(String(localized: "Copy IP", bundle: .module)) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(conn.remoteIP, forType: .string)
                }
                Button(String(localized: "Copy Address", bundle: .module)) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("\(conn.remoteIP):\(conn.remotePort)", forType: .string)
                }
            }

            if selectedConnectionID == conn.id {
                ConnectionDetailView(connection: conn)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)),
                                            removal: .opacity))

                if tracerouteStore.selectedConnectionID == conn.id {
                    TracerouteView()
                        .environmentObject(tracerouteStore)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)),
                                                removal: .opacity))
                }
            }
        }
    }

    private func exportCSV() {
        exportError = nil
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "netscope-connections.csv"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }

        var lines = ["process,pid,proto,local_port,remote_ip,remote_port,state,bytes_in_interval,bytes_out_interval,country,city,asn"]
        let conns = scopedConnections
        for conn in conns {
            let country = conn.geoInfo?.country ?? ""
            let city = conn.geoInfo?.city ?? ""
            let asn = conn.geoInfo?.asn ?? ""
            let row = [
                Self.csvEscape(conn.processName),
                "\(conn.pid)",
                conn.proto,
                "\(conn.localPort)",
                conn.remoteIP,
                "\(conn.remotePort)",
                conn.state,
                "\(conn.bytesIn)",
                "\(conn.bytesOut)",
                Self.csvEscape(country),
                Self.csvEscape(city),
                Self.csvEscape(asn)
            ].joined(separator: ",")
            lines.append(row)
        }

        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        } catch {
            exportError = String(format: String(localized: "Export failed: %@", bundle: .module), error.localizedDescription)
        }
    }

    private static func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return value
    }
}

// MARK: - Connection Detail (expanded)

struct ConnectionDetailView: View {
    let connection: Connection
    @EnvironmentObject var tracerouteStore: TracerouteStore
    @ObservedObject private var signatures = CodeSignatureService.shared

    private var exePath: String? {
        ProcessIdentityService.shared.executablePath(forPid: connection.pid)
    }

    private var signatureInfo: CodeSignatureInfo? {
        signatures.info(forPath: exePath)
    }

    private var isCheckingSignature: Bool {
        guard let path = exePath else { return false }
        return signatures.checkingPaths.contains(path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            detailRow(String(localized: "Process", bundle: .module), "\(connection.processName) (\(connection.pid))")
            detailRow(String(localized: "Local Port", bundle: .module), "\(connection.localPort)")

            if let path = exePath {
                detailRow(String(localized: "Executable", bundle: .module), path, truncation: .middle)
                    .help(path)

                if let info = signatureInfo {
                    HStack(spacing: 6) {
                        Text(String(localized: "Signature", bundle: .module) + ":")
                            .frame(width: 86, alignment: .trailing)
                        Image(systemName: signatureIconName(info.status))
                            .foregroundColor(signatureColor(info.status))
                        Text(info.statusDescription)
                            .foregroundColor(signatureColor(info.status))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer()
                    }
                    if info.status == .verified || info.status == .adHoc {
                        detailRow(String(localized: "Developer", bundle: .module), info.developer)
                    }
                    if let details = info.details, info.status == .invalid {
                        detailRow(String(localized: "Details", bundle: .module), details)
                    }
                } else if isCheckingSignature {
                    detailRow(String(localized: "Signature", bundle: .module),
                              String(localized: "Checking…", bundle: .module))
                }
            }

            if let geo = connection.geoInfo, let asn = geo.asn, !asn.isEmpty {
                detailRow(String(localized: "ASN", bundle: .module), asn)
            }
            detailRow(String(localized: "First Seen", bundle: .module), Self.timeFormatter.string(from: connection.firstSeen))
            detailRow(String(localized: "Total In / Out", bundle: .module),
                      "\(Self.formatBytes(connection.rawBytesIn)) / \(Self.formatBytes(connection.rawBytesOut))")

            HStack {
                if connection.isOpenPortSocket {
                    Text(String(localized: "Listening on this Mac", bundle: .module))
                        .font(.system(size: 9))
                }
                Spacer()
                if !connection.isOpenPortSocket {
                    Button(String(localized: "Run Traceroute", bundle: .module)) {
                        tracerouteStore.startTraceroute(for: connection)
                    }
                    .controlSize(.small)
                }
            }
            .padding(.top, 2)
        }
        .font(.system(size: 10))
        .padding(.leading, 14)
        .padding(.vertical, 4)
        .foregroundColor(.secondary)
        .onAppear {
            if let path = exePath {
                signatures.requestVerification(forPath: path)
            }
        }
    }

    private func signatureIconName(_ status: SignatureStatus) -> String {
        switch status {
        case .verified: return "checkmark.seal.fill"
        case .adHoc: return "person.badge.shield.checkmark"
        case .unsigned: return "slash.circle"
        case .invalid: return "xmark.octagon.fill"
        case .unknown: return "questionmark.circle"
        }
    }

    private func signatureColor(_ status: SignatureStatus) -> Color {
        switch status {
        case .verified: return .green
        case .adHoc: return .orange
        case .unsigned: return .secondary
        case .invalid: return .red
        case .unknown: return .secondary
        }
    }

    private func detailRow(_ label: String, _ value: String, truncation: Text.TruncationMode = .tail) -> some View {
        HStack(spacing: 6) {
            Text(label + ":")
                .frame(width: 86, alignment: .trailing)
            Text(value)
                .foregroundColor(.primary)
                .lineLimit(1)
                .truncationMode(truncation)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static func formatBytes(_ bytes: Int64) -> String {
        let kb = Double(bytes) / 1024.0
        if kb < 1 { return "\(bytes) B" }
        let mb = kb / 1024.0
        if mb < 1 { return String(format: "%.0f KB", kb) }
        let gb = mb / 1024.0
        if gb < 1 { return String(format: "%.1f MB", mb) }
        return String(format: "%.1f GB", gb)
    }
}

struct ConnectionRow: View {
    let connection: Connection
    let nsColor: NSColor
    let isExpanded: Bool

    @EnvironmentObject var store: ConnectionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(nsColor))
                    .frame(width: 6, height: 6)

                Text(connection.isOpenPortSocket ? "LISTEN :\(connection.localPort)" : connection.remoteIP)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                Spacer()

                if let geo = connection.geoInfo {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(geo.city ?? "") \(geo.country)")
                            .font(.system(size: 11))
                            .foregroundColor(.accentColor)
                            .lineLimit(1)
                        if let asn = geo.asn, !asn.isEmpty {
                            Text(asn)
                                .font(.system(size: 9, weight: .light))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Text(String(format: "%.2f, %.2f", geo.latitude, geo.longitude))
                            .font(.system(size: 9, weight: .light))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                } else if isPrivateIP(connection.remoteIP) {
                    Text("Private / Local")
                        .font(.system(size: 10, weight: .light))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                } else if connection.geoLookupFailed {
                    Text("Location unavailable")
                        .font(.system(size: 10, weight: .light))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    Text("Resolving...")
                        .font(.system(size: 10, weight: .light))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            HStack(spacing: 4) {
                Text(metaLine)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    Image(systemName: "arrow.down")
                    Text(store.intervalRate(connection.bytesIn))
                    Image(systemName: "arrow.up")
                    Text(store.intervalRate(connection.bytesOut))
                }
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.leading, 14)
        }
        .padding(.vertical, 6)
        .background(isExpanded ? Color(nsColor).opacity(0.08) : Color.clear)
        .cornerRadius(4)
    }

    private var metaLine: String {
        var parts: [String] = []
        let port = connection.isOpenPortSocket ? connection.localPort : connection.remotePort
        if let service = ServiceNames.serviceName(port: port, proto: connection.proto) {
            parts.append(":\(port) · \(service)")
        } else {
            parts.append(":\(port)")
        }
        parts.append(connection.proto)
        parts.append(connection.isOpenPortSocket
                     ? String(localized: "Open port", bundle: .module)
                     : connection.state)
        return parts.joined(separator: " • ")
    }
}
