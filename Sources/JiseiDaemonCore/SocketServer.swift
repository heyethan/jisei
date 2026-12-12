import Foundation
import JiseiShared

/// Unix stream socket, one framed JSON request per connection. Any local user may connect (a block is
/// something anyone may start; nothing can shorten one); the peer uid is logged for the record.
public final class SocketServer {
    private let path: String
    private let handler: (Request) -> Response
    private let log: (String) -> Void
    private var fd: Int32 = -1
    private let stopLock = NSLock()
    private var stopped = false

    public init(path: String, log: @escaping (String) -> Void = { _ in }, handler: @escaping (Request) -> Response) {
        self.path = path; self.log = log; self.handler = handler
    }

    public func start() throws {
        guard var addr = Frame.address(path) else { throw POSIXError(.ENAMETOOLONG) }
        signal(SIGPIPE, SIG_IGN)   // SO_NOSIGPIPE can fail on a vanished peer's socket; a dead client must never kill us
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard rc == 0, chmod(path, 0o666) == 0, listen(fd, SOMAXCONN) == 0 else { let e = errno; close(fd); throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EIO) }
        let lfd = fd
        Thread.detachNewThread { [self] in loop(lfd) }
    }

    public func stop() {
        stopLock.lock(); stopped = true; stopLock.unlock()
    }

    private var isStopped: Bool { stopLock.lock(); defer { stopLock.unlock() }; return stopped }

    private func loop(_ lfd: Int32) {
        // ponytail: one connection at a time; a 5 s socket timeout bounds a stalled client. Add threads if it ever matters.
        while !isStopped {
            var p = pollfd(fd: lfd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 200) > 0 else { continue }
            let c = accept(lfd, nil, nil)
            guard c >= 0 else { continue }
            serve(c)
            close(c)
        }
        close(lfd)
        unlink(path)
    }

    private func serve(_ c: Int32) {
        Frame.setTimeouts(c)
        var uid: uid_t = 0, gid: gid_t = 0
        _ = getpeereid(c, &uid, &gid)
        let response: Response
        do {
            let req = try JSONDecoder().decode(Request.self, from: Frame.read(c))
            log("request \(req) from uid \(uid)")
            response = handler(req)
        } catch {
            log("bad request from uid \(uid): \(error)")
            response = .fail("bad request")
        }
        if let data = try? JSONEncoder().encode(response) { try? Frame.write(c, data) }
    }
}
