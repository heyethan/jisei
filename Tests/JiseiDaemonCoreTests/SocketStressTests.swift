import XCTest
@testable import JiseiDaemonCore
@testable import JiseiClient
import JiseiShared

final class SocketStressTests: XCTestCase {
    var path = ""
    override func setUp() { path = "/tmp/jisei-st-\(UInt32.random(in: 0...UInt32.max)).sock" }
    override func tearDown() { unlink(path) }

    func connectRaw() -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var a = Frame.address(path)!
        let rc = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        Frame.setTimeouts(fd, seconds: 2)
        if rc != 0 { close(fd); return -1 }
        return fd
    }

    func serve(delay: TimeInterval = 0, _ h: @escaping (Request) -> Response = { _ in Response(ok: true) }) throws -> SocketServer {
        let s = SocketServer(path: path) { r in if delay > 0 { Thread.sleep(forTimeInterval: delay) }; return h(r) }
        try s.start()
        return s
    }

    // heavy use: many clients at once must all get an answer
    func testManyConcurrentClientsAllServed() throws {
        let s = try serve(delay: 0.005); defer { s.stop() }
        let n = 60
        let lock = NSLock(); var failures: [String] = []
        DispatchQueue.concurrentPerform(iterations: n) { i in
            do { if !(try JiseiClient(path: path).send(.status).ok) { lock.lock(); failures.append("\(i): not ok"); lock.unlock() } }
            catch { lock.lock(); failures.append("\(i): \(error)"); lock.unlock() }
        }
        XCTAssertTrue(failures.isEmpty, "\(failures.count) of \(n) concurrent clients failed, e.g. \(failures.first ?? "")")
    }

    // L3: a burst of 200 at once overflowed a backlog of 16 (129 ECONNREFUSED live).
    func testBurstOf200ConcurrentStatusCallsAllServed() throws {
        let s = try serve(); defer { s.stop() }
        let lock = NSLock(); var failures: [String] = []
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            do { _ = try JiseiClient(path: path).send(.status) } catch { lock.lock(); failures.append("\(i): \(error)"); lock.unlock() }
        }
        XCTAssertTrue(failures.isEmpty, "\(failures.count) of 200 failed, e.g. \(failures.first ?? "")")
    }

    // L2: connect failures (daemon not installed) and a daemon that accepts but never answers are different errors, and slow operations get longer.
    func testClientErrorsDistinguishNoDaemonFromNoAnswer() throws {
        XCTAssertThrowsError(try JiseiClient(path: path).send(.status)) { XCTAssertTrue([POSIXErrorCode.ENOENT, .ECONNREFUSED].contains(($0 as? POSIXError)?.code), "\($0)") }
        XCTAssertEqual(JiseiClient.budget(.status), 10)
        for r in [Request.startBlock(entries: ["a"], mode: .blocklist, options: Options(), durationSeconds: 60), .addEntries(["a"]),
                  .previewBlock(entries: ["a"], mode: .blocklist, options: Options(), durationSeconds: 60)] { XCTAssertEqual(JiseiClient.budget(r), 60) }
    }

    // Cheating/DoS persona: a client that sends the length prefix and then drips one byte every few seconds.
    // SO_RCVTIMEO is per read(), so a drip keeps the single-threaded accept loop busy and starves every other client (including emergency exit).
    func testSlowDripClientCannotStarveOthers() throws {
        let s = try serve(); defer { s.stop() }
        let fd = connectRaw()
        try Frame.writeAll(fd, Data([0, 0, 0x10, 0]))   // promises 4096 bytes
        final class Flag: @unchecked Sendable { let l = NSLock(); var on = false; func set() { l.lock(); on = true; l.unlock() }; var isOn: Bool { l.lock(); defer { l.unlock() }; return on } }
        let stopped = Flag()
        let t = Thread {
            for _ in 0..<5 {
                Thread.sleep(forTimeInterval: 3)
                if stopped.isOn { return }
                _ = try? Frame.writeAll(fd, Data([0x20]))
            }
        }
        t.start()
        Thread.sleep(forTimeInterval: 1)
        defer { stopped.set(); close(fd) }
        let t0 = Date()
        let r = try? JiseiClient(path: path).send(.status)
        XCTAssertEqual(r?.ok, true, "a second client was not served after \(Int(Date().timeIntervalSince(t0))) s because one client dripped bytes")
    }

    func testSilentClientDelaysOthersByAtMostTheTimeout() throws {
        let s = try serve(); defer { s.stop() }
        let fd = connectRaw(); defer { close(fd) }
        let t0 = Date()
        XCTAssertTrue(try JiseiClient(path: path).send(.status).ok)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 8)
    }

    // A client sends a valid frame and closes before the reply. SO_NOSIGPIPE cannot be set on such a socket (EINVAL), so the server
    // relies on SIGPIPE being ignored: its reply write must just fail, the process must survive, and the next client must be served.
    func testReplyToVanishedPeerDoesNotKillServer() throws {
        let served = NSLock(); var handled = 0
        let s = try serve(delay: 0.1) { _ in served.lock(); handled += 1; served.unlock(); return Response(ok: true) }
        defer { s.stop() }
        for _ in 0..<5 {
            let c = connectRaw()
            XCTAssertGreaterThanOrEqual(c, 0)
            try Frame.write(c, JSONEncoder().encode(Request.status))
            close(c)   // gone before the 0.1 s handler finishes, so the reply write hits a closed peer
        }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline { served.lock(); let n = handled; served.unlock(); if n >= 5 { break }; Thread.sleep(forTimeInterval: 0.02) }
        Thread.sleep(forTimeInterval: 0.2)   // let the failing replies happen
        XCTAssertTrue(try JiseiClient(path: path).send(.status).ok, "server must keep serving after replying to vanished peers")
    }

    func testStopRemovesSocketAndRestartWorks() throws {
        var s = try serve()
        XCTAssertTrue(try JiseiClient(path: path).send(.status).ok)
        s.stop()
        let deadline = Date().addingTimeInterval(3)
        while FileManager.default.fileExists(atPath: path), Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path), "socket file left behind after stop()")
        s = try serve(); defer { s.stop() }
        XCTAssertTrue(try JiseiClient(path: path).send(.status).ok)
    }

    func testStartOverStaleSocketFileAndTooLongPath() throws {
        try Data("stale".utf8).write(to: URL(fileURLWithPath: path))
        let s = try serve(); defer { s.stop() }
        XCTAssertTrue(try JiseiClient(path: path).send(.status).ok)
        let long = SocketServer(path: "/tmp/" + String(repeating: "x", count: 200)) { _ in Response(ok: true) }
        XCTAssertThrowsError(try long.start())
        XCTAssertThrowsError(try JiseiClient(path: "/tmp/" + String(repeating: "x", count: 200)).send(.status))
    }

    // randomised wire garbage of every shape, interleaved with real requests
    func testGarbageStormThenRealRequests() throws {
        let s = try serve(); defer { s.stop() }
        for seed in UInt64(1)...60 {
            var rng = SeededBytes(seed: seed)
            let fd = connectRaw()
            if fd < 0 { continue }
            switch seed % 5 {
            case 0: try? Frame.writeAll(fd, Data((0..<rng.int(0, 200)).map { _ in rng.byte() }))
            case 1: try? Frame.writeAll(fd, Data([0, 0, 0, UInt8(rng.int(1, 40))]) + Data((0..<rng.int(0, 10)).map { _ in rng.byte() }))
            case 2: try? Frame.writeAll(fd, Data([UInt8(rng.int(0x11, 0xff)), 0, 0, 0]))
            case 3: let b = Data("{\"op\":\"status\",\"x\":\(rng.int(0, 9))}".utf8); try? Frame.write(fd, b)
            default: try? Frame.write(fd, Data(repeating: UInt8(ascii: "["), count: 50_000))
            }
            shutdown(fd, SHUT_WR)
            if let reply = try? Frame.read(fd), let r = try? JSONDecoder().decode(Response.self, from: reply) { XCTAssertFalse(r.ok, "seed \(seed): garbage was accepted") }
            close(fd)
            if seed % 10 == 0 { XCTAssertTrue(try JiseiClient(path: path).send(.status).ok, "seed \(seed)") }
        }
    }
}

struct SeededBytes {
    var g: SplitMix64
    init(seed: UInt64) { g = SplitMix64(seed: seed) }
    mutating func int(_ a: Int, _ b: Int) -> Int { Int.random(in: a...b, using: &g) }
    mutating func byte() -> UInt8 { UInt8.random(in: 0...255, using: &g) }
}
