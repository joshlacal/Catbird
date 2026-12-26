import XCTest

/// Exporting the system log from Settings, which people do to send it with a problem report.
final class SystemLogExportUITests: XCTestCase {
  func testTheFirstExportHoldsTheLog() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-fixture", "--settings-screen=systemLogs", "-CatbirdLaunchAttemptCount", "0"
    ]
    app.launch()
    let entries = app.staticTexts.matching(
      NSPredicate(format: "label ENDSWITH ' entries' AND NOT label BEGINSWITH '0 '")
    ).firstMatch
    XCTAssertTrue(entries.waitForExistence(timeout: 30))

    app.buttons["More"].firstMatch.tap()
    let export = app.buttons["Export"].firstMatch
    XCTAssertTrue(export.waitForExistence(timeout: 5))
    export.tap()
    XCTAssertTrue(app.navigationBars["Export Logs"].waitForExistence(timeout: 5))
    // Only the exported text has the level in brackets behind the time.
    let log = app.staticTexts.matching(
      NSPredicate(format: "label CONTAINS '] [Notice] [' OR label CONTAINS '] [Info] ['")
    ).firstMatch
    XCTAssertTrue(log.waitForExistence(timeout: 5), "The export is empty")
  }
}
