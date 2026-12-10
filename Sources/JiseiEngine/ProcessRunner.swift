import Foundation

public struct ProcessResult: Equatable {
    public var stdout: String
    public var stderr: String
    public var exitCode: Int32
    public var timedOut: Bool

    public init(stdout: String = "", stderr: String = "", exitCode: Int32 = 0, timedOut: Bool = false) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
        self.timedOut = timedOut
    }
}

public protocol ProcessRunner {
    /// Throws only if the process cannot be launched. A timeout kills it and sets `timedOut`.
    func run(_ path: String, _ args: [String], timeout: TimeInterval) throws -> ProcessResult
}

public struct SystemProcessRunner: ProcessRunner {
    public init() {}

    public func run(_ path: String, _ args: [String], timeout: TimeInterval) throws -> ProcessResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        try p.run()

        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }

        let timedOut = exited.wait(timeout: .now() + timeout) == .timedOut
        if timedOut {
            p.terminate()
            exited.wait()
        }
        group.wait()
        return ProcessResult(stdout: String(decoding: outData, as: UTF8.self),
                             stderr: String(decoding: errData, as: UTF8.self),
                             exitCode: p.terminationStatus, timedOut: timedOut)
    }
}

/// Records calls; returns `result(path, args)` (default: success, empty output).
public final class FakeProcessRunner: ProcessRunner {
    public private(set) var calls: [(path: String, args: [String])] = []
    public var result: (String, [String]) -> ProcessResult = { _, _ in ProcessResult() }

    public init() {}

    public func run(_ path: String, _ args: [String], timeout: TimeInterval) throws -> ProcessResult {
        calls.append((path, args))
        return result(path, args)
    }
}
