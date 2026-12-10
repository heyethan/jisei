import XCTest
@testable import JiseiEngine

// Hand-written samples in the shape macOS prints; the detector is never run against this Mac here.
final class NetworkBypassDetectorTests: XCTestCase {
    let ncConnected = """
    Available network connection services in the current set (*=enabled):
    * (Disconnected)   8E1B2C3D-0000-4000-8000-000000000001 VPN (com.example.old) "Old VPN"                [VPN:com.example.old]
    * (Connected)      8E1B2C3D-0000-4000-8000-000000000002 VPN (com.example.vpn) "Work VPN"               [VPN:com.example.vpn]
    """
    let ncIdle = """
    Available network connection services in the current set (*=enabled):
    * (Disconnected)   8E1B2C3D-0000-4000-8000-000000000001 VPN (com.example.old) "Old VPN"                [VPN:com.example.old]
    """
    let routeEn0 = """
       route to: default
    destination: default
           mask: default
        gateway: 192.0.2.1
      interface: en0
          flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
    """
    var routeUtun: String { routeEn0.replacingOccurrences(of: "en0", with: "utun4") }
    let netstatScoped = """
    Routing tables

    Internet:
    Destination        Gateway            Flags               Netif Expire
    default            192.0.2.1          UGScg                 en0
    default            link#14            UCSIg               utun4
    127                127.0.0.1          UCS                   lo0
    """
    let netstatTunnel = """
    Internet:
    Destination        Gateway            Flags               Netif Expire
    default            link#14            UCSg                utun4
    default            192.0.2.1          UGScIg                en0
    """
    let proxyOn = """
    <dictionary> {
      ExceptionsList : <array> {
        0 : *.local
      }
      HTTPEnable : 1
      HTTPPort : 8080
      HTTPProxy : proxy.invalid
      HTTPSEnable : 0
      SOCKSEnable : 1
      ProxyAutoConfigEnable : 0
    }
    """
    let proxyOff = """
    <dictionary> {
      HTTPEnable : 0
      HTTPSEnable : 0
      SOCKSEnable : 0
      ProxyAutoConfigEnable : 0
    }
    """

    func testVPNConnected() {
        XCTAssertEqual(NetworkBypassDetector.connectedVPNs(scutilNCList: ncConnected), ["Work VPN"])
        XCTAssertEqual(NetworkBypassDetector.connectedVPNs(scutilNCList: ncIdle), [])
    }
    func testDefaultRoute() {
        XCTAssertEqual(NetworkBypassDetector.defaultRouteInterface(routeGetDefault: routeEn0), "en0")
        XCTAssertEqual(NetworkBypassDetector.defaultRouteInterface(routeGetDefault: routeUtun), "utun4")
        XCTAssertNil(NetworkBypassDetector.defaultRouteInterface(routeGetDefault: ""))
        XCTAssertEqual(NetworkBypassDetector.defaultRouteInterface(netstatInet: netstatScoped), "en0")
        XCTAssertEqual(NetworkBypassDetector.defaultRouteInterface(netstatInet: netstatTunnel), "utun4")
        XCTAssertTrue(NetworkBypassDetector.isTunnel("utun4")); XCTAssertTrue(NetworkBypassDetector.isTunnel("ppp0"))
        XCTAssertTrue(NetworkBypassDetector.isTunnel("ipsec0")); XCTAssertFalse(NetworkBypassDetector.isTunnel("en0"))
    }
    func testProxies() {
        XCTAssertEqual(NetworkBypassDetector.enabledProxies(scutilProxy: proxyOn), ["HTTP", "SOCKS"])
        XCTAssertEqual(NetworkBypassDetector.enabledProxies(scutilProxy: proxyOff), [])
    }

    func testWarningsEndToEndWithFakeRunner() {
        let r = FakeProcessRunner()
        r.result = { [self] path, args in
            if path.hasSuffix("scutil"), args == ["--nc", "list"] { return ProcessResult(stdout: ncConnected) }
            if path.hasSuffix("route") { return ProcessResult(stdout: routeUtun) }
            if path.hasSuffix("scutil"), args == ["--proxy"] { return ProcessResult(stdout: proxyOn) }
            return ProcessResult()
        }
        XCTAssertEqual(NetworkBypassDetector(runner: r).warnings().count, 3)
        let quiet = FakeProcessRunner()
        quiet.result = { [self] path, args in path.hasSuffix("route") ? ProcessResult(stdout: routeEn0) : ProcessResult(stdout: args == ["--proxy"] ? proxyOff : ncIdle) }
        XCTAssertEqual(NetworkBypassDetector(runner: quiet).warnings(), [])
    }
}
