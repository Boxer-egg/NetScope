import Foundation
import Combine
import CoreLocation

@MainActor
class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    static let refreshIntervalKey = "refreshInterval"
    static let allowOnlineGeoIPKey = "allowOnlineGeoIP"
    static let hasSkippedSetupKey = "hasSkippedSetup"
    static let hideSystemProcessesKey = "hideSystemProcesses"
    static let originOverrideNameKey = "originOverrideName"
    static let originOverrideLatKey = "originOverrideLat"
    static let originOverrideLonKey = "originOverrideLon"
    static let originSourceModeKey = "originSourceMode"

    @Published var refreshInterval: TimeInterval {
        didSet { UserDefaults.standard.set(refreshInterval, forKey: Self.refreshIntervalKey) }
    }

    @Published var allowOnlineGeoIP: Bool {
        didSet {
            UserDefaults.standard.set(allowOnlineGeoIP, forKey: Self.allowOnlineGeoIPKey)
            Task { await GeoDatabase.shared.setAllowOnlineFallback(allowOnlineGeoIP) }
        }
    }

    @Published var hasSkippedSetup: Bool {
        didSet { UserDefaults.standard.set(hasSkippedSetup, forKey: Self.hasSkippedSetupKey) }
    }

    @Published var hideSystemProcesses: Bool {
        didSet { UserDefaults.standard.set(hideSystemProcesses, forKey: Self.hideSystemProcessesKey) }
    }

    @Published private(set) var originOverrideName: String = ""
    @Published private(set) var originOverrideCoordinate: CLLocationCoordinate2D?

    /// "direct" = bypass system proxy to get real broadband IP; "systemProxy" = follow proxy exit
    @Published var originSourceMode: String {
        didSet { UserDefaults.standard.set(originSourceMode, forKey: Self.originSourceModeKey) }
    }

    var originOverrideSignature: String {
        guard let coord = originOverrideCoordinate, !originOverrideName.isEmpty else { return "" }
        return "\(originOverrideName)|\(coord.latitude)|\(coord.longitude)"
    }

    private init() {
        let defaults = UserDefaults.standard
        let interval = defaults.double(forKey: Self.refreshIntervalKey)
        self.refreshInterval = interval > 0 ? interval : 1.0
        self.allowOnlineGeoIP = defaults.object(forKey: Self.allowOnlineGeoIPKey) as? Bool ?? true
        self.hasSkippedSetup = defaults.bool(forKey: Self.hasSkippedSetupKey)
        self.hideSystemProcesses = defaults.bool(forKey: Self.hideSystemProcessesKey)
        self.originSourceMode = defaults.string(forKey: Self.originSourceModeKey) ?? "direct"

        let savedName = defaults.string(forKey: Self.originOverrideNameKey) ?? ""
        let savedLat = defaults.double(forKey: Self.originOverrideLatKey)
        let savedLon = defaults.double(forKey: Self.originOverrideLonKey)
        if !savedName.isEmpty && (savedLat != 0 || savedLon != 0) {
            self.originOverrideName = savedName
            self.originOverrideCoordinate = CLLocationCoordinate2D(latitude: savedLat, longitude: savedLon)
        }
    }

    func setOriginOverride(name: String, coordinate: CLLocationCoordinate2D) {
        originOverrideName = name
        originOverrideCoordinate = coordinate
        let defaults = UserDefaults.standard
        defaults.set(name, forKey: Self.originOverrideNameKey)
        defaults.set(coordinate.latitude, forKey: Self.originOverrideLatKey)
        defaults.set(coordinate.longitude, forKey: Self.originOverrideLonKey)
    }

    func clearOriginOverride() {
        originOverrideName = ""
        originOverrideCoordinate = nil
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.originOverrideNameKey)
        defaults.removeObject(forKey: Self.originOverrideLatKey)
        defaults.removeObject(forKey: Self.originOverrideLonKey)
    }
}
