import Foundation
import JiseiShared

public struct JiseiClient {
    public let path: String
    public init(path: String = Paths.socket) { self.path = path }

    /// Budget per request: starting a block or adding entries loads pf rules and resolves names, so they get longer than a status poll.
    static func budget(_ r: Request) -> Int {
        switch r { case .startBlock, .addEntries, .previewBlock: return 60; default: return 10 }
    }

    public func send(_ request: Request) throws -> Response {
        let budget = Self.budget(request)
        guard var addr = Frame.address(path) else { throw POSIXError(.ENAMETOOLONG) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        Frame.setTimeouts(fd, seconds: budget)
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard rc == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED) }
        try Frame.write(fd, JSONEncoder().encode(request))
        return try JSONDecoder().decode(Response.self, from: Frame.read(fd, budget: TimeInterval(budget)))
    }
}
