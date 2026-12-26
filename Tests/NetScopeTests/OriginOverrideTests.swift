import XCTest
import CoreLocation
@testable import NetScope

@MainActor
final class OriginOverrideTests: XCTestCase {

    func testManualOriginOverrideRoundtrip() {
        let settings = SettingsStore.shared
        defer { settings.clearOriginOverride() }

        let chifeng = CLLocationCoordinate2D(latitude: 42.257, longitude: 118.888)
        settings.setOriginOverride(name: "赤峰", coordinate: chifeng)

        XCTAssertEqual(settings.originOverrideName, "赤峰")
        XCTAssertEqual(settings.originOverrideCoordinate?.latitude, 42.257)
        XCTAssertEqual(settings.originOverrideCoordinate?.longitude, 118.888)
        XCTAssertFalse(settings.originOverrideSignature.isEmpty)

        settings.clearOriginOverride()
        XCTAssertTrue(settings.originOverrideName.isEmpty)
        XCTAssertNil(settings.originOverrideCoordinate)
        XCTAssertTrue(settings.originOverrideSignature.isEmpty)
    }
}
