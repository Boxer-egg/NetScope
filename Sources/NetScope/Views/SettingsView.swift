import SwiftUI
import CoreLocation
import SystemConfiguration

struct SettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var store = AppStore.shared

    @State private var cityInput = ""
    @State private var isGeocoding = false
    @State private var geocodeError: String? = nil

    var body: some View {
        Form {
            Section(header: Text(String(localized: "Monitoring", bundle: .module))) {
                Picker(String(localized: "Refresh Interval", bundle: .module), selection: $settings.refreshInterval) {
                    Text(String(localized: "1 second", bundle: .module)).tag(1.0)
                    Text(String(localized: "2 seconds", bundle: .module)).tag(2.0)
                    Text(String(localized: "5 seconds", bundle: .module)).tag(5.0)
                }
                .onChange(of: settings.refreshInterval) { _ in
                    store.applyRefreshInterval()
                }

                Toggle(String(localized: "Pause Monitoring", bundle: .module), isOn: Binding(
                    get: { store.isPaused },
                    set: { store.setPaused($0) }
                ))

                Toggle(String(localized: "Hide System Processes", bundle: .module), isOn: $settings.hideSystemProcesses)
                Text(String(localized: "Hide connections owned by macOS system processes (daemons, XPC helpers, framework agents).", bundle: .module))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            Section(header: Text(String(localized: "Origin Location", bundle: .module))) {
                Picker(String(localized: "Origin Source", bundle: .module), selection: $settings.originSourceMode) {
                    Text(String(localized: "Direct broadband IP (bypass proxy)", bundle: .module)).tag("direct")
                    Text(String(localized: "Follow proxy exit (system proxy)", bundle: .module)).tag("systemProxy")
                }
                .pickerStyle(.radioGroup)

                if settings.originSourceMode == "direct" && isVirtualRouteActive {
                    Text(String(localized: "A TUN/VPN virtual interface is currently your default route. Direct mode cannot bypass it and may still show the proxy exit location. Use 'Follow network exit' or set a city below.", bundle: .module))
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                }

                if !settings.originOverrideName.isEmpty {
                    Text(String(format: String(localized: "Set manually: %@", bundle: .module), settings.originOverrideName))
                        .font(.system(size: 12, weight: .medium))
                } else {
                    Text(String(localized: "Auto (estimated from broadband public IP)", bundle: .module))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }

                HStack {
                    TextField(String(localized: "City name, e.g. Chifeng / Shanghai", bundle: .module), text: $cityInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { applyCityOrigin() }

                    Button(String(localized: "Set", bundle: .module)) {
                        applyCityOrigin()
                    }
                    .disabled(cityInput.trimmingCharacters(in: .whitespaces).isEmpty || isGeocoding)
                }

                if isGeocoding {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(String(localized: "Locating city…", bundle: .module))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }

                if let error = geocodeError {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                }

                if !settings.originOverrideName.isEmpty {
                    Button(String(localized: "Switch Back to Auto", bundle: .module)) {
                        settings.clearOriginOverride()
                    }
                    .font(.system(size: 11))
                }

                Text(String(localized: "Broadband public-IP geolocation only reaches province-level accuracy for many Chinese ISPs and can point to another province. Setting your city manually gives exact arc origins.", bundle: .module))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            Section(header: Text(String(localized: "Privacy", bundle: .module))) {
                Toggle(String(localized: "Allow Online GeoIP Lookup", bundle: .module), isOn: $settings.allowOnlineGeoIP)
                Text(String(localized: "When enabled, public IP addresses are sent to ip-api.com to resolve locations if the local database is unavailable.", bundle: .module))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            Section(header: Text(String(localized: "Setup", bundle: .module))) {
                Button(String(localized: "Show GeoIP Setup Again…", bundle: .module)) {
                    store.isFirstRun = true
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440, height: 460)
    }

    private var isVirtualRouteActive: Bool {
        guard let store = SCDynamicStoreCreate(nil, "NetScope" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let iface = global["PrimaryInterface"] as? String else {
            return false
        }
        return iface.hasPrefix("utun") || iface.hasPrefix("ipsec") || iface.hasPrefix("ppp")
    }

    private func applyCityOrigin() {
        let query = cityInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !isGeocoding else { return }
        isGeocoding = true
        geocodeError = nil

        CLGeocoder().geocodeAddressString(query) { placemarks, error in
            DispatchQueue.main.async {
                isGeocoding = false
                if let coord = placemarks?.first?.location?.coordinate {
                    settings.setOriginOverride(name: query, coordinate: coord)
                    cityInput = ""
                } else {
                    geocodeError = String(localized: "Could not find that city. Try adding the province, e.g. Inner Mongolia Chifeng.", bundle: .module)
                }
            }
        }
    }
}
