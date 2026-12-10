import XCTest
@testable import JiseiShared

final class VersionTests: XCTestCase {
    func testBundlePrefix() {
        XCTAssertEqual(Jisei.bundlePrefix, "com.ethankd.jisei")
    }
}
