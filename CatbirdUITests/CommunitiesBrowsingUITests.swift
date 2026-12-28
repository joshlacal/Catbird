import XCTest

/// No account or network is needed. The offline catalog uses two-row pages
/// and returns the same immutable identities when reopening a shortcut.
@MainActor
final class CommunitiesBrowsingUITests: XCTestCase {
  private func launch(
    _ screen: String, theme: String = "light", arguments: [String] = []
  ) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments =
      [
        "--onboarding-intel-ui-fixture", "--intel-offline",
        "--intel-initial-beat=\(screen)", "--intel-theme=\(theme)",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
      ] + arguments
    app.launch()
    return app
  }

  private func tap(_ button: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<6 {
      if button.waitForExistence(timeout: 1), button.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(button.isHittable, "Button unavailable \(button.identifier)")
    button.tap()
  }

  func testSaveReopenAndRemoveWithoutChoosingPeopleOrFeeds() {
    let app = launch("directory")
    let first = app.buttons["communities.row.4155"]
    let saved = app.buttons["communities.saved.4155"]
    if saved.waitForExistence(timeout: 2) {
      saved.tap()
    } else {
      tap(first, in: app)
    }

    let save = app.buttons["community.save"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    if !save.isSelected { save.tap() }
    XCTAssertTrue(save.wait(for: \.isSelected, toEqual: true, timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()

    XCTAssertTrue(saved.waitForExistence(timeout: 5))
    XCTAssertFalse(first.exists)
    saved.tap()
    XCTAssertTrue(save.waitForExistence(timeout: 5))
    XCTAssertTrue(save.isSelected)
    save.tap()
    XCTAssertTrue(save.wait(for: \.isSelected, toEqual: false, timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(first.waitForExistence(timeout: 5))
    XCTAssertFalse(saved.exists)
  }

  func testRetryAppendsToExistingResults() {
    let app = launch("directory", theme: "dim", arguments: ["--intel-fail-page-once"])
    let original = app.buttons["communities.row.6068"]
    XCTAssertTrue(original.waitForExistence(timeout: 10))
    tap(app.buttons["communities.more"], in: app)
    let retry = app.buttons["communities.retryPage"]
    XCTAssertTrue(retry.waitForExistence(timeout: 5))
    XCTAssertTrue(original.exists)
    XCTAssertFalse(app.buttons["communities.row.1639"].exists)
    tap(retry, in: app)
    XCTAssertTrue(app.buttons["communities.row.1639"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["communities.row.1102"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons.matching(identifier: "communities.row.6068").count, 1)
    XCTAssertFalse(retry.exists)
  }

  func testExplanationAndSingleActionExampleAtAccessibilitySize() {
    let app = launch(
      "community", theme: "black",
      arguments: [
        "--intel-full-text-range", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
      ]
    )
    let save = app.buttons["community.save"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    XCTAssertGreaterThanOrEqual(save.frame.height, 44)
    let wasSaved = save.isSelected
    let why = app.buttons["community.why"]
    tap(why, in: app)
    XCTAssertTrue(app.staticTexts["community.explanation"].waitForExistence(timeout: 5))
    tap(app.buttons["community.post.0"], in: app)
    XCTAssertTrue(app.navigationBars["Example post"].waitForExistence(timeout: 5))
    app.buttons["Done"].firstMatch.tap()
    XCTAssertTrue(why.waitForExistence(timeout: 5))
    app.swipeDown()
    XCTAssertEqual(save.isSelected, wasSaved)
  }

  func testMissingCommunityOffersFreshDirectoryInsteadOfSubstitute() {
    let app = launch("missing-community")
    let findAgain = app.buttons["community.findAgain"]
    XCTAssertTrue(findAgain.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["community.save"].exists)
    XCTAssertFalse(app.buttons["community.choose"].exists)
    XCTAssertFalse(app.buttons["community.post.0"].exists)
    findAgain.tap()
    XCTAssertTrue(app.navigationBars["Communities"].waitForExistence(timeout: 5))
  }
}
