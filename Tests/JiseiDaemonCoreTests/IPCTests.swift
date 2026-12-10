import XCTest
@testable import JiseiDaemonCore
import JiseiClient
import JiseiShared

final class IPCTests: XCTestCase {
    var path = ""
    override func setUp() { path = "/tmp/jisei-\(UInt32.random(in: 0...UInt32.max)).sock" }   // sun_path is short; temp dir paths are too long
    override func tearDown() { unlink(path) }

    func serve(_ h: @escaping (Request) -> Response) throws -> SocketServer {
        let s = SocketServer(path: path, handler: h)
        try s.start()
        return s
    }

    func testRoundTripAndPermissions() throws {
        let s = try serve { req in
            if case .extendBlock(let n) = req { return Response(ok: true, state: "active", remainingSeconds: Double(n)) }
            return .fail("nope")
        }
        defer { s.stop() }
        var st = stat(); XCTAssertEqual(stat(path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o666)
        let c = JiseiClient(path: path)
        XCTAssertEqual(try c.send(.extendBlock(seconds: 77)).remainingSeconds, 77)
        XCTAssertEqual(try c.send(.status).error, "nope")
        let big = Request.addEntries((0..<80_000).map { "host\($0).invalid" })   // > 1 MiB framed request is refused by the client
        XCTAssertThrowsError(try c.send(big))
    }

    func testServerSurvivesGarbageConnections() throws {
        let s = try serve { _ in Response(ok: true) }
        defer { s.stop() }
        for payload in [Data(), Data([0xff, 0xff, 0xff, 0xff]), Data([0, 0, 0, 5]) + Data("{bad}".utf8), Data([0, 0, 0, 200]) + Data("short".utf8),
                        Data((0..<500).map { _ in UInt8.random(in: 0...255) })] {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            var a = Frame.address(path)!
            _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
            Frame.setTimeouts(fd, seconds: 1)
            try? Frame.writeAll(fd, payload)
            shutdown(fd, SHUT_WR)
            _ = try? Frame.read(fd)
            close(fd)
        }
        XCTAssertTrue(try JiseiClient(path: path).send(.status).ok)
    }

    func testFuzzDecoderNeverCrashes() {
        for _ in 0..<3000 {
            let d = Data((0..<Int.random(in: 0...200)).map { _ in UInt8.random(in: 0...255) })
            _ = try? JSONDecoder().decode(Request.self, from: d)
        }
        // mutated valid JSON
        let valid = Array(try! JSONEncoder().encode(Request.startBlock(entries: ["a.invalid"], mode: .blocklist, options: Options(), durationSeconds: 60)))
        for _ in 0..<3000 {
            var m = valid
            for _ in 0..<Int.random(in: 1...4) { m[Int.random(in: 0..<m.count)] = UInt8.random(in: 0...255) }
            _ = try? JSONDecoder().decode(Request.self, from: Data(m))
        }
    }

    func testFuzzFrameReader() {
        for _ in 0..<300 {
            var fds: [Int32] = [0, 0]
            XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
            Frame.setTimeouts(fds[0], seconds: 1)
            let bytes = Data((0..<Int.random(in: 0...64)).map { _ in UInt8.random(in: 0...255) })
            try? Frame.writeAll(fds[1], bytes)
            close(fds[1])
            _ = try? Frame.read(fds[0])        // returns or throws, never traps or hangs
            close(fds[0])
        }
    }

    func testRequestContract() throws {
        func decode(_ json: String) -> Request? { try? JSONDecoder().decode(Request.self, from: Data(json.utf8)) }
        XCTAssertEqual(decode(#"{"op":"status"}"#), .status)
        XCTAssertNil(decode(#"{"op":"status","extra":1}"#), "unknown field")
        XCTAssertNil(decode(#"{"op":"extendBlock","seconds":5,"path":"/etc/passwd"}"#))
        XCTAssertNil(decode(#"{"op":"stopBlock"}"#), "no shorten/stop/remove op exists")
        XCTAssertNil(decode(#"{"op":"startBlock","entries":[],"mode":"blocklist","options":{"allowLocalNetworks":false,"includeCommonSubdomains":false,"rawPf":"pass all"},"durationSeconds":60}"#))
        for r: Request in [.status, .extendBlock(seconds: 5), .addEntries(["x.invalid"]), .requestEmergencyExit, .confirmEmergencyExit(phrase: "p"),
                           .startBlock(entries: ["x.invalid"], mode: .allowlist, options: Options(emergencyDelaySeconds: 90), durationSeconds: 120)] {
            XCTAssertEqual(try JSONDecoder().decode(Request.self, from: JSONEncoder().encode(r)), r)
        }
    }
}
