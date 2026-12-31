import XCTest

/// Runs on a simulator that UITests/run.sh has filled with sample photos and given photo access.
@MainActor
final class SmokeTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testLaunches() {
        app.launch()
        XCTAssertTrue(app.navigationBars["Swipe to Delete"].waitForExistence(timeout: 30))
        screenshot("01-home")
    }

    /// Saved to the "screenshots" artifact of the CI run: the only way to see the app without a Mac.
    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
