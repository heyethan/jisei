import Foundation

/// 4-byte big-endian length + JSON body over a stream socket. One request per connection.
public enum Frame {
    public static let maxSize = 1 << 20
    public enum Err: Error { case tooLarge, closed, io }

    public static func write(_ fd: Int32, _ data: Data) throws {
        guard data.count <= maxSize else { throw Err.tooLarge }
        var head = UInt32(data.count).bigEndian
        try writeAll(fd, Data(bytes: &head, count: 4) + data)
    }

    public static func read(_ fd: Int32) throws -> Data {
        let head = try readAll(fd, 4)
        let n = head.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard n <= UInt32(maxSize) else { throw Err.tooLarge }
        return try readAll(fd, Int(n))
    }

    public static func writeAll(_ fd: Int32, _ data: Data) throws {
        var off = 0
        try data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            while off < data.count {
                let w = Darwin.write(fd, p.baseAddress! + off, data.count - off)
                if w < 0 { if errno == EINTR { continue }; throw Err.io }
                off += w
            }
        }
    }

    static func readAll(_ fd: Int32, _ n: Int) throws -> Data {
        var buf = [UInt8](repeating: 0, count: n)
        var off = 0
        while off < n {
            let r = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + off, n - off) }
            if r < 0 { if errno == EINTR { continue }; throw Err.io }
            if r == 0 { throw Err.closed }
            off += r
        }
        return Data(buf)
    }

    /// nil when the path does not fit sockaddr_un.
    public static func address(_ path: String) -> sockaddr_un? {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
        return a
    }

    public static func setTimeouts(_ fd: Int32, seconds: Int = 5) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }
}
