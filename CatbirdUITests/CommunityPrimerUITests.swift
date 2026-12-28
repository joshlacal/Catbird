import XCTest

@MainActor
final class CommunityPrimerUITests: XCTestCase {
  private func launch(largeText: Bool = false) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--onboarding-intel-ui-fixture", "--intel-offline", "--intel-initial-beat=avatar",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
    ]
    if largeText {
      app.launchArguments += [
        "--intel-theme=black", "--intel-full-text-range",
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
      ]
    }
    app.launch()
    return app
  }

  private func explore(in app: XCUIApplication) {
    let next = app.buttons["onboarding.primer.primaryCTA"]
    let lookup = app.staticTexts["onboarding.primer.followLookup"]
    XCTAssertTrue(lookup.waitForExistence(timeout: 10))
    XCTAssertTrue(lookup.label.contains("public follows"))
    XCTAssertTrue(lookup.label.contains("IDs"))
    for _ in 0..<8 where !next.isHittable {
      app.swipeUp()
    }
    XCTAssertTrue(next.isHittable)
    XCTAssertGreaterThanOrEqual(next.frame.height, 44)
    XCTAssertLessThanOrEqual(lookup.frame.maxY, next.frame.minY)
    next.tap()
    XCTAssertTrue(app.buttons["onboarding.nav.back"].waitForExistence(timeout: 10))
    XCTAssertTrue(next.waitForNonExistence(timeout: 5))
    XCTAssertFalse(app.buttons["intel.orbit.continue"].exists)
    XCTAssertFalse(app.buttons["community.review.apply"].exists)
  }

  func testBackReturnsToDisclosureAndCanExploreAgain() {
    let app = launch()
    XCTAssertTrue(app.buttons["onboarding.skipToTimeline"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.descendants(matching: .any)["onboarding.inlineAvatarPicker"].exists)
    explore(in: app)
    app.buttons["onboarding.nav.back"].tap()
    explore(in: app)
  }

  func testDisclosureAndNextActionAtAccessibilitySize() {
    let app = launch(largeText: true)
    explore(in: app)
  }
}
