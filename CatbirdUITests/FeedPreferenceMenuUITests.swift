import XCTest

/// Separately selectable offline UI smoke for custom-feed "Show More / Show Less"
/// preferences in the iOS post options menu. Uses a local `URLProtocol` with a
/// synthetic viewer and generator; performs no live network requests or user writes.
@MainActor
final class FeedPreferenceMenuUITests: XCTestCase {
  func testOptionsMenuDeliversShowMoreAndShowLessToLocalGenerator() {
    continueAfterFailure = false
    let app = XCUIApplication()
    defer { app.terminate() }

    launch(app)
    let post = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "Local feed preference proof post."))
      .firstMatch
    XCTAssertTrue(post.waitForExistence(timeout: 15))
    XCTAssertFalse(app.descendants(matching: .any)["feedPref.fixture.failure"].exists)

    let status = app.staticTexts["feedPref.fixture.status"]
    XCTAssertTrue(status.waitForExistence(timeout: 5))
    XCTAssertEqual(status.label, "more=0 less=0 proxy=0 unexpected=0")

    let options = app.buttons["Post Options"].firstMatch
    XCTAssertTrue(options.waitForExistence(timeout: 5))
    options.tap()

    let showMore = app.buttons["Show More Like This"].firstMatch
    let showLess = app.buttons["Show Less Like This"].firstMatch
    XCTAssertTrue(showMore.waitForExistence(timeout: 5))
    XCTAssertTrue(showLess.exists)
    showMore.tap()

    let flush = app.buttons["feedPref.fixture.flush"]
    XCTAssertTrue(flush.waitForExistence(timeout: 5))
    flush.tap()
    XCTAssertTrue(status.wait(for: \.label, toEqual: "more=1 less=0 proxy=1 unexpected=0", timeout: 10))

    options.tap()
    XCTAssertTrue(showLess.waitForExistence(timeout: 5))
    showLess.tap()

    let confirmAlert = app.alerts["Show fewer posts like this?"]
    if confirmAlert.waitForExistence(timeout: 2) {
      let confirmButton = confirmAlert.buttons["Show Less"]
      XCTAssertTrue(confirmButton.waitForExistence(timeout: 3))
      confirmButton.tap()
    }

    flush.tap()
    XCTAssertTrue(status.wait(for: \.label, toEqual: "more=1 less=1 proxy=2 unexpected=0", timeout: 10))
  }

  func testOptionsMenuOmitsPreferencesWhenGeneratorDeclinesInteractions() {
    continueAfterFailure = false
    let app = XCUIApplication()
    defer { app.terminate() }

    launch(app, extraArguments: ["--feed-preference-no-feedback"])
    let post = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "Local feed preference proof post."))
      .firstMatch
    XCTAssertTrue(post.waitForExistence(timeout: 15))
    XCTAssertFalse(app.descendants(matching: .any)["feedPref.fixture.failure"].exists)

    let options = app.buttons["Post Options"].firstMatch
    XCTAssertTrue(options.waitForExistence(timeout: 5))
    options.tap()

    XCTAssertTrue(app.buttons["Bookmark"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Show More Like This"].exists)
    XCTAssertFalse(app.buttons["Show Less Like This"].exists)

    let status = app.staticTexts["feedPref.fixture.status"]
    XCTAssertTrue(status.waitForExistence(timeout: 5))
    XCTAssertEqual(status.label, "more=0 less=0 proxy=0 unexpected=0")
  }

  private func launch(_ app: XCUIApplication, extraArguments: [String] = []) {
    app.launchArguments =
      [
        "--onboarding-intel-ui-fixture",
        "--intel-offline",
        "--intel-initial-beat=feed-preference-menu",
        "-AppleLanguages", "(en)",
        "-AppleLocale", "en_US"
      ] + extraArguments
    app.launch()
  }
}
