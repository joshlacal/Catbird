import XCTest

@MainActor
final class CommunitySetupPaginationUITests: XCTestCase {
  func testPastedLinkShowsGuidanceInsteadOfSearchingOrOfferingRetry() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--onboarding-intel-ui-fixture", "--intel-offline", "--intel-initial-beat=explorer",
      "--intel-search=https://example.test/cozy", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
    ]
    app.launch()

    let guidance = app.staticTexts["Search by community name or topic. Leave out links, handles and search operators."]
    XCTAssertTrue(guidance.waitForExistence(timeout: 10))
    // The fixture would otherwise return its "cozy" match for this URL.
    XCTAssertFalse(app.buttons["intel.card.peek.1102"].exists)
    XCTAssertFalse(app.buttons["Try Again"].exists)
    XCTAssertFalse(app.buttons["intel.explorer.more"].exists)
  }

  func testFeaturedOverlapAndFailedContinuationDoNotSelectAnything() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--onboarding-intel-ui-fixture", "--intel-offline", "--intel-initial-beat=explorer",
      "--intel-paged-setup", "--intel-fail-page-once", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
    ]
    app.launch()

    let first = app.buttons["intel.card.peek.4155"]
    let more = app.buttons["intel.explorer.more"]
    let retry = app.buttons["intel.explorer.retryPage"]
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["intel.card.peek.1639"].exists)

    // The first list page duplicates both Featured rows but has a next cursor.
    tap(more, in: app)
    XCTAssertTrue(app.staticTexts["No new communities on this page."].waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons.matching(identifier: "intel.card.peek.4155").count, 1)
    tap(more, in: app)
    XCTAssertTrue(retry.waitForExistence(timeout: 5))
    XCTAssertTrue(first.exists)
    XCTAssertFalse(app.buttons["intel.card.peek.1639"].exists)

    tap(retry, in: app)
    XCTAssertTrue(app.buttons["intel.card.peek.1639"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["intel.card.peek.1102"].waitForExistence(timeout: 5))
    XCTAssertFalse(more.exists)
    XCTAssertFalse(retry.exists)
    XCTAssertFalse(app.buttons["intel.orbit.continue"].exists)
    XCTAssertFalse(app.buttons["community.review.apply"].exists)
  }

  func testMissingRelatedAndDirectPreviewsReturnToTheSameSetup() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--onboarding-intel-ui-fixture", "--intel-offline", "--intel-initial-beat=explorer",
      "--intel-large-directory", "--intel-missing-preview=900002",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
    ]
    app.launch()

    let first = app.buttons["intel.card.peek.900001"]
    let missing = app.buttons["intel.card.peek.900002"]
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    tap(first, in: app)
    let choose = app.buttons["community.select"]
    tap(choose, in: app)
    XCTAssertTrue(choose.wait(for: \.isSelected, toEqual: true, timeout: 5))

    for (index, entry) in [app.buttons["community.related.900002"], missing].enumerated() {
      tap(entry, in: app)
      let back = app.buttons["community.returnToSetup"]
      XCTAssertTrue(back.waitForExistence(timeout: 5))
      XCTAssertFalse(app.buttons["community.findAgain"].exists)
      back.assertCommunityHitTarget()
      if index == 0 {
        let snapshot = XCTAttachment(screenshot: app.screenshot())
        snapshot.name = "Community missing in setup"
        snapshot.lifetime = .keepAlways
        add(snapshot)
      }
      back.tap()

      XCTAssertTrue(back.waitForNonExistence(timeout: 5))
      XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 5))
      XCTAssertTrue(first.isSelected)
      XCTAssertFalse(missing.isSelected)
      XCTAssertTrue(app.buttons["intel.orbit.continue"].exists)
    }
  }

  private func tap(_ button: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<4 {
      if button.waitForExistence(timeout: 1), button.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(button.isHittable)
    button.tap()
  }
}
