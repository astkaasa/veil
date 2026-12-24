import XCTest

final class RunnerTests: XCTestCase {
  func testDesktopIdentity() {
    XCTAssertEqual(Bundle.main.bundleIdentifier, "app.lume.veil")
    XCTAssertNotNil(Bundle.main.url(forResource: "AppIcon", withExtension: "icns"))
  }
}
