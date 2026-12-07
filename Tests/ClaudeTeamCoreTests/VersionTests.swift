import XCTest
@testable import ClaudeTeamCore

final class VersionTests: XCTestCase {
    func testVersion() {
        XCTAssertEqual(ClaudeTeamCore.version, "0.1.0")
    }
}
