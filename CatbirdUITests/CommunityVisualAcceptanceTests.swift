import XCTest

/// Run on a signed-out phone and tablet. Each launch uses a fresh offline account.
/// Contrast and motion are Catbird settings. Reduce Transparency requires a separate OS check.
@MainActor
final class CommunityVisualAcceptanceTests: XCTestCase {
  private func launch(
    _ screen: String, theme: String, accent: String, flags: [String] = [], largestText: Bool = false
  ) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments =
      [
        "--onboarding-intel-ui-fixture", "--intel-offline", "--intel-initial-beat=\(screen)",
        "--intel-theme=\(theme)", "--intel-accent=\(accent)",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        "-UIPreferredContentSizeCategoryName",
        largestText ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"
      ] + flags
    if largestText { app.launchArguments.append("--intel-full-text-range") }
    app.launch()
    return app
  }

  private func capture(_ name: String, in app: XCUIApplication) {
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "\(name)-\(Int(app.frame.width))x\(Int(app.frame.height))pt"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  private func reveal(_ button: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<6 {
      if button.waitForExistence(timeout: 2), button.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(button.isHittable)
    XCTAssertGreaterThanOrEqual(button.frame.height, 44)
    XCTAssertGreaterThanOrEqual(button.frame.width, 44)
  }

  private func checkSeparate(_ first: XCUIElement, _ second: XCUIElement) {
    XCTAssertTrue(first.exists && second.exists)
    XCTAssertFalse(first.frame.intersects(second.frame), "\(first.identifier) overlaps \(second.identifier)")
  }

  func testDirectory() {
    let app = launch("directory", theme: "light", accent: "default")
    let first = app.buttons["communities.row.4155"]
    let second = app.buttons["communities.row.6068"]
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    reveal(first, in: app)
    reveal(second, in: app)
    capture("directory-light-default", in: app)
    checkSeparate(first, second)
    XCTAssertFalse(app.buttons["communities.saved.4155"].exists)
  }

  func testRetryBelowExistingResults() {
    let app = launch("directory", theme: "dim", accent: "twilight", flags: ["--intel-fail-page-once"])
    let more = app.buttons["communities.more"]
    let retry = app.buttons["communities.retryPage"]
    XCTAssertTrue(app.buttons["communities.row.6068"].waitForExistence(timeout: 10))
    reveal(more, in: app)
    more.tap()
    reveal(retry, in: app)
    capture("retry-dim-twilight", in: app)
    checkSeparate(app.buttons["communities.row.6068"], retry)
    XCTAssertFalse(app.buttons["communities.row.1639"].exists)
  }

  func testRightToLeftDetail() {
    let app = launch("community", theme: "light", accent: "lavender", flags: ["--intel-rtl"])
    let save = app.buttons["community.save"]
    let choose = app.buttons["community.choose"]
    XCTAssertTrue(choose.waitForExistence(timeout: 10))
    reveal(save, in: app)
    reveal(choose, in: app)
    capture("detail-light-lavender-rtl", in: app)
    checkSeparate(save, choose)
    // Narrow devices can vertically stack the actions even at the default text size.
    if save.frame.maxY > choose.frame.minY {
      XCTAssertGreaterThanOrEqual(save.frame.minX, choose.frame.maxX)
    }
  }

  func testDetailStacksActionsAtLargestTextSize() {
    let app = launch("community", theme: "black", accent: "sunrise", largestText: true)
    let save = app.buttons["community.save"]
    let choose = app.buttons["community.choose"]
    XCTAssertTrue(choose.waitForExistence(timeout: 10))
    reveal(save, in: app)
    reveal(choose, in: app)
    capture("detail-black-sunrise-ax5", in: app)
    XCTAssertLessThanOrEqual(save.frame.maxY, choose.frame.minY)
  }

  func testUnselectedOffersWithIncreasedContrast() {
    let app = launch("community", theme: "dim", accent: "aurora", flags: ["--intel-increase-contrast"])
    let choose = app.buttons["community.choose"]
    XCTAssertTrue(choose.waitForExistence(timeout: 10))
    reveal(choose, in: app)
    choose.tap()
    let feed = app.buttons.matching(identifier: "community.review.feed").firstMatch
    let person = app.buttons.matching(identifier: "community.review.person").firstMatch
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    reveal(feed, in: app)
    reveal(person, in: app)
    capture("offers-dim-aurora-increased-contrast", in: app)
    checkSeparate(feed, person)
    XCTAssertFalse(feed.isSelected || person.isSelected)
    XCTAssertFalse(app.buttons["community.review.preview"].exists)
    XCTAssertFalse(app.buttons["community.review.apply"].exists)
  }

  func testReviewBeforeApplyingWithReducedMotion() {
    let app = launch("community", theme: "black", accent: "dusk", flags: ["--intel-reduce-motion"])
    let choose = app.buttons["community.choose"]
    XCTAssertTrue(choose.waitForExistence(timeout: 10))
    reveal(choose, in: app)
    choose.tap()
    let feed = app.buttons.matching(identifier: "community.review.feed").firstMatch
    reveal(feed, in: app)
    feed.tap()
    let preview = app.buttons["community.review.preview"]
    reveal(preview, in: app)
    XCTAssertEqual(preview.label, "Review Choices (1)")
    preview.tap()
    let apply = app.buttons["community.review.apply"]
    let edit = app.buttons["community.review.edit"]
    reveal(apply, in: app)
    reveal(edit, in: app)
    capture("review-black-dusk-reduced-motion", in: app)
    checkSeparate(apply, edit)
    XCTAssertFalse(app.staticTexts["community.review.summary"].exists)
  }

  func testMissingCommunity() {
    let app = launch("missing-community", theme: "light", accent: "midnight")
    let freshSearch = app.buttons["community.findAgain"]
    XCTAssertTrue(freshSearch.waitForExistence(timeout: 10))
    reveal(freshSearch, in: app)
    capture("missing-light-midnight", in: app)
    XCTAssertFalse(app.buttons["community.save"].exists)
    XCTAssertFalse(app.buttons["community.choose"].exists)
  }
}
