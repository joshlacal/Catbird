import XCTest

/// One launch keeps the fixture's ephemeral viewer stable. The homestead page
/// has a single example and the interiors page has different posts.
@MainActor
final class CommunityExampleHideUITests: XCTestCase {
  private func tap(_ button: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<6 {
      if button.waitForExistence(timeout: 1) {
        if button.isHittable { break }
        if button.frame.midY < app.frame.midY {
          app.swipeDown()
          continue
        }
      }
      app.swipeUp()
    }
    XCTAssertTrue(button.isHittable)
    button.tap()
  }

  private func hideOnlyExample(in app: XCUIApplication) {
    let post = app.buttons["community.post.0"]
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    tap(app.buttons["community.hideExample"], in: app)
    XCTAssertTrue(app.staticTexts["community.emptyExamples"].waitForExistence(timeout: 5))
    XCTAssertFalse(post.exists)
  }

  func testUndoReopenThenClearFromAnotherCommunity() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--onboarding-intel-ui-fixture", "--intel-offline", "--intel-initial-beat=directory",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
    ]
    app.launch()

    let homestead = app.buttons["communities.row.6068"]
    let clear = app.buttons["community.clearHidden"]
    let first = app.buttons["community.post.0"]
    XCTAssertTrue(homestead.waitForExistence(timeout: 10))
    tap(homestead, in: app)
    hideOnlyExample(in: app)
    tap(app.buttons["Undo"], in: app)
    XCTAssertTrue(first.waitForExistence(timeout: 5))
    XCTAssertFalse(clear.exists)

    hideOnlyExample(in: app)
    app.navigationBars.buttons.element(boundBy: 0).tap()
    tap(homestead, in: app)
    XCTAssertTrue(app.staticTexts["community.emptyExamples"].waitForExistence(timeout: 5))
    XCTAssertFalse(first.exists)
    XCTAssertFalse(app.buttons["Undo"].exists)

    app.navigationBars.buttons.element(boundBy: 0).tap()
    tap(app.buttons["communities.row.4155"], in: app)
    XCTAssertTrue(first.waitForExistence(timeout: 5))
    tap(clear, in: app)
    tap(app.buttons["Clear list"], in: app)
    XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
    XCTAssertTrue(first.waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    tap(homestead, in: app)
    XCTAssertTrue(first.waitForExistence(timeout: 5))
    XCTAssertFalse(clear.exists)
  }
}
