import XCTest
@testable import JiseiEngine

final class HostsControllerTests: XCTestCase {
    var url: URL!
    let original = "##\n127.0.0.1\tlocalhost\n# my note\n192.0.2.7\tmine.invalid\n"
    let block = ["0.0.0.0\ta.invalid", "::\ta.invalid", "0.0.0.0\tb.invalid", "::\tb.invalid"]

    override func setUpWithError() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-hosts-\(UUID().uuidString)")
        try original.write(to: url, atomically: true, encoding: .utf8)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: url) }
    func text() throws -> String { try String(contentsOf: url, encoding: .utf8) }

    func testApplyPreservesForeignLines() throws {
        let h = HostsController(path: url)
        try h.apply(block)
        XCTAssertEqual(try text(), original + "# BEGIN JISEI\n" + block.joined(separator: "\n") + "\n# END JISEI\n")
        XCTAssertTrue(h.verify(block))
    }

    func testApplyTwiceReplacesBlock() throws {
        let h = HostsController(path: url)
        try h.apply(block)
        try h.apply(["0.0.0.0\tc.invalid"])
        XCTAssertEqual(try text(), original + "# BEGIN JISEI\n0.0.0.0\tc.invalid\n# END JISEI\n")
    }

    func testRemoveIsIdempotent() throws {
        let h = HostsController(path: url)
        try h.remove()
        XCTAssertEqual(try text(), original)
        try h.apply(block)
        try h.remove(); try h.remove()
        XCTAssertEqual(try text(), original)
        XCTAssertFalse(h.verify(block))
    }

    func testVerifyCatchesDeletedAndEditedLines() throws {
        let h = HostsController(path: url)
        try h.apply(block)
        let full = try text()
        try full.replacingOccurrences(of: "::\tb.invalid\n", with: "").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertFalse(h.verify(block))
        try full.replacingOccurrences(of: "0.0.0.0\ta.invalid", with: "127.0.0.1\ta.invalid").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertFalse(h.verify(block))
        try full.replacingOccurrences(of: "# END JISEI\n", with: "").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertFalse(h.verify(block))
    }

    func testRejectsInjectedLines() {
        XCTAssertThrowsError(try HostsController(path: url).apply(["0.0.0.0\ta.invalid\n1.2.3.4 evil"]))
        XCTAssertThrowsError(try HostsController(path: url).apply(["# END JISEI"]))
    }

    func testMissingFileCreated() throws {
        try FileManager.default.removeItem(at: url)
        let h = HostsController(path: url)
        try h.apply(block)
        XCTAssertTrue(h.verify(block))
    }
}
