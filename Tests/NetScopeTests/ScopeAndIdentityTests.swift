import XCTest
@testable import NetScope

@MainActor
final class ScopeAndIdentityTests: XCTestCase {

    func testConnectionClassification() {
        let established = Connection(pid: 10, processName: "A", localPort: 5000, remoteIP: "1.2.3.4", remotePort: 443, proto: "TCP", state: "Established")
        XCTAssertTrue(established.isActiveRemoteConnection)
        XCTAssertFalse(established.isOpenPortSocket)

        let listen = Connection(pid: 10, processName: "A", localPort: 8080, remoteIP: "*", remotePort: 0, proto: "TCP", state: "Listen")
        XCTAssertTrue(listen.isOpenPortSocket)
        XCTAssertFalse(listen.isActiveRemoteConnection)

        let timeWait = Connection(pid: 10, processName: "A", localPort: 5001, remoteIP: "1.2.3.4", remotePort: 443, proto: "TCP", state: "TimeWait")
        XCTAssertFalse(timeWait.isActiveRemoteConnection)
        XCTAssertFalse(timeWait.isOpenPortSocket)

        let udpRemote = Connection(pid: 10, processName: "A", localPort: 4000, remoteIP: "8.8.8.8", remotePort: 53, proto: "UDP", state: "")
        XCTAssertTrue(udpRemote.isActiveRemoteConnection)
    }

    func testCommunicationBreakdownInvariantAndScopes() {
        let store = ConnectionStore()
        var pubMapped = Connection(pid: 11, processName: "App", localPort: 5000, remoteIP: "8.8.8.8", remotePort: 443, proto: "TCP", state: "Established")
        pubMapped.geoInfo = GeoInfo(latitude: 1.0, longitude: 1.0, city: "X", country: "C", countryCode: "C", asn: nil)
        let pubUnresolved = Connection(pid: 11, processName: "App", localPort: 5001, remoteIP: "9.9.9.9", remotePort: 443, proto: "TCP", state: "Established")
        let lanConn = Connection(pid: 11, processName: "App", localPort: 5002, remoteIP: "192.168.1.50", remotePort: 445, proto: "TCP", state: "Established")
        let closing = Connection(pid: 11, processName: "App", localPort: 5003, remoteIP: "1.1.1.1", remotePort: 443, proto: "TCP", state: "CloseWait")
        let listen = Connection(pid: 11, processName: "App", localPort: 8080, remoteIP: "*", remotePort: 0, proto: "TCP", state: "Listen")

        store.update(with: [pubMapped, pubUnresolved, lanConn, closing, listen])

        XCTAssertEqual(store.activeCommunicationCount, 3)
        XCTAssertEqual(store.mappedActiveCount, 1)
        XCTAssertEqual(store.localActiveCount, 1)
        XCTAssertEqual(store.otherActiveCount, 1)
        XCTAssertEqual(store.mappedActiveCount + store.localActiveCount + store.otherActiveCount, store.activeCommunicationCount)
        XCTAssertEqual(store.mapArcCount, 1)
        XCTAssertEqual(store.nonActiveSocketCount, 1)
        XCTAssertEqual(store.openPortCount, 1)

        XCTAssertEqual(store.connections(forScope: .mapped).count, 1)
        XCTAssertEqual(store.connections(forScope: .localNetwork).count, 1)
        XCTAssertEqual(store.connections(forScope: .other).count, 1)
        XCTAssertEqual(store.connections(forScope: .other).first?.remoteIP, "9.9.9.9")
        XCTAssertEqual(store.connections(forScope: .openPorts).count, 1)
        XCTAssertEqual(store.connections(forScope: .nonActive).count, 1)
    }

    func testEnclosingAppBundleFindsOutermostApp() {
        let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        XCTAssertEqual(ProcessIdentityService.enclosingAppBundle(fromExecutablePath: helper), "/Applications/Google Chrome.app")

        let verge = "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo"
        XCTAssertEqual(ProcessIdentityService.enclosingAppBundle(fromExecutablePath: verge), "/Applications/Clash Verge.app")

        XCTAssertNil(ProcessIdentityService.enclosingAppBundle(fromExecutablePath: "/usr/sbin/mDNSResponder"))
    }

    func testProcessIdentityResolvesCurrentProcessPath() {
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        let identity = ProcessIdentityService.shared.identity(forPid: pid, fallbackName: "fallback")
        XCTAssertNotNil(identity?.exePath)
        XCTAssertFalse(identity?.exePath.isEmpty ?? true)

        // Second call hits the cache — must not deadlock (cache-hit path locks once)
        let second = ProcessIdentityService.shared.identity(forPid: pid, fallbackName: "fallback")
        XCTAssertEqual(identity, second)
    }

    func testProcessIdentityConcurrentAccessDoesNotDeadlock() {
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        let expectation = expectation(description: "concurrent identity lookups finish")
        DispatchQueue.global().async {
            for _ in 0..<200 {
                _ = ProcessIdentityService.shared.identity(forPid: pid, fallbackName: "fallback")
            }
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5.0)
    }

    func testAppleBinarySignatureVerified() {
        let info = CodeSignatureService.inspect(path: "/usr/bin/true")
        XCTAssertEqual(info.status, .verified)
        XCTAssertEqual(info.developer, "Apple")
    }

    func testMissingPathSignatureReturnsUnknown() {
        let info = CodeSignatureService.inspect(path: "/nonexistent/this-does-not-exist-binary")
        XCTAssertEqual(info.status, .unknown)
    }
}
