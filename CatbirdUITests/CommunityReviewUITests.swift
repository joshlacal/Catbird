import XCTest

/// The offline fixture keeps follow and pin state across presentations and
/// fails its first follow once. These tests assert what the user can observe.
/// The model tests check exact write counts.
@MainActor
final class CommunityReviewUITests: XCTestCase {
  private func launch(_ screen: String) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--onboarding-intel-ui-fixture", "--intel-offline",
      "--intel-initial-beat=\(screen)", "--intel-fail-review-once",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
    ]
    app.launch()
    return app
  }

  private func tap(_ button: XCUIElement, in app: XCUIApplication) {
    XCTAssertTrue(button.waitForExistence(timeout: 10))
    for _ in 0..<5 where !button.isHittable {
      app.swipeUp()
    }
    XCTAssertTrue(button.isHittable)
    XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 5))
    button.tap()
  }

  private func capture(_ name: String, in app: XCUIApplication) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func openEmptyChooser(in app: XCUIApplication) {
    XCTAssertFalse(app.buttons["community.people.profile"].exists)
    tap(app.buttons["community.choose"], in: app)
    assertEmptyChooser(in: app)
  }

  private func assertEmptyChooser(in app: XCUIApplication) {
    let feeds = app.buttons.matching(identifier: "community.review.feed")
    let people = app.buttons.matching(identifier: "community.review.person")
    XCTAssertTrue(feeds.firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(people.element(boundBy: 1).waitForExistence(timeout: 5))
    for choice in feeds.allElementsBoundByIndex + people.allElementsBoundByIndex {
      XCTAssertFalse(choice.isSelected)
      if choice.isHittable {
        choice.assertCommunityHitTarget()
      }
    }
    XCTAssertFalse(app.buttons["community.review.profile"].exists)
    XCTAssertFalse(app.buttons["community.review.preview"].exists)
    XCTAssertFalse(app.buttons["community.review.apply"].exists)
    XCTAssertFalse(app.buttons["community.review.resume"].exists)
  }

  private func selectBoth(in app: XCUIApplication) {
    let feed = app.buttons.matching(identifier: "community.review.feed").firstMatch
    let people = app.buttons.matching(identifier: "community.review.person")
    tap(feed, in: app)
    XCTAssertTrue(feed.wait(for: \.isSelected, toEqual: true, timeout: 5))
    tap(people.firstMatch, in: app)
    XCTAssertTrue(people.firstMatch.wait(for: \.isSelected, toEqual: true, timeout: 5))
    XCTAssertFalse(people.element(boundBy: 1).isSelected)
    XCTAssertFalse(app.buttons["community.review.apply"].exists)
  }

  private func previewBoth(in app: XCUIApplication) {
    let preview = app.buttons["community.review.preview"]
    XCTAssertTrue(preview.wait(for: \.label, toEqual: "Review Choices (2)", timeout: 5))
    tap(preview, in: app)
    XCTAssertTrue(app.buttons["community.review.apply"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["community.review.edit"].exists)
    XCTAssertFalse(app.buttons["community.review.profile"].exists)
    XCTAssertFalse(app.staticTexts["community.review.summary"].exists)
  }

  private func applyWithOneFailure(in app: XCUIApplication) {
    tap(app.buttons["community.review.apply"], in: app)
    let summary = app.staticTexts["community.review.summary"]
    XCTAssertTrue(summary.waitForExistence(timeout: 5))
    XCTAssertTrue(
      summary.wait(for: \.label, toEqual: "1 pin confirmed · 1 item needs attention", timeout: 5)
    )
    XCTAssertEqual(app.buttons.matching(identifier: "community.review.retryPerson").count, 1)
    XCTAssertTrue(app.buttons["Refresh Status"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["community.review.retryFeed"].exists)
    XCTAssertFalse(app.buttons["community.review.apply"].exists)
    XCTAssertFalse(app.buttons["community.review.edit"].exists)
  }

  private func finish(in app: XCUIApplication, wasSaved: Bool) {
    tap(app.buttons["community.review.done"], in: app)
    XCTAssertTrue(app.buttons["community.review.close"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["community.choose"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons["community.save"].isSelected, wasSaved)
  }

  func testSetupChoiceOpensAnEmptyReviewAndCancelKeepsTheCommunity() {
    let app = launch("explorer")
    let next = app.buttons["intel.orbit.continue"]
    let row = app.buttons["intel.card.peek.4155"]
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    XCTAssertFalse(next.exists)
    tap(row, in: app)
    tap(app.buttons["community.select"], in: app)
    tap(app.buttons["intel.peek.done"], in: app)
    tap(next, in: app)
    assertEmptyChooser(in: app)

    let cancel = app.buttons["community.review.close"]
    tap(cancel, in: app)
    XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
    XCTAssertTrue(next.waitForExistence(timeout: 5))
    XCTAssertTrue(row.isSelected)
  }

  func testEditReviewAndRetryOnlyTheFailedFollow() {
    let app = launch("community")
    XCTAssertTrue(app.buttons["community.choose"].waitForExistence(timeout: 10))
    let wasSaved = app.buttons["community.save"].isSelected
    openEmptyChooser(in: app)
    let initialPeople = app.buttons.matching(identifier: "community.review.person").count
    let initialFeeds = app.buttons.matching(identifier: "community.review.feed").count
    selectBoth(in: app)
    previewBoth(in: app)

    tap(app.buttons["community.review.edit"], in: app)
    let feed = app.buttons.matching(identifier: "community.review.feed").firstMatch
    let person = app.buttons.matching(identifier: "community.review.person").firstMatch
    XCTAssertTrue(feed.waitForExistence(timeout: 5))
    XCTAssertTrue(feed.isSelected)
    XCTAssertTrue(person.isSelected)
    tap(person, in: app)
    let preview = app.buttons["community.review.preview"]
    XCTAssertTrue(preview.wait(for: \.label, toEqual: "Review Choices (1)", timeout: 5))
    XCTAssertFalse(person.isSelected)
    tap(person, in: app)
    previewBoth(in: app)

    applyWithOneFailure(in: app)
    capture("partial-success", in: app)
    let retry = app.buttons["community.review.retryPerson"]
    tap(retry, in: app)
    let summary = app.staticTexts["community.review.summary"]
    XCTAssertTrue(summary.wait(for: \.label, toEqual: "1 follow confirmed · 1 pin confirmed", timeout: 5))
    XCTAssertFalse(retry.exists)
    XCTAssertFalse(app.buttons["community.review.retryFeed"].exists)
    capture("follow-retried", in: app)
    finish(in: app, wasSaved: wasSaved)

    // Reopening must show the two confirmed items without offering to add them again.
    tap(app.buttons["community.choose"], in: app)
    XCTAssertTrue(person.waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons.matching(identifier: "community.review.person").count, initialPeople - 1)
    XCTAssertEqual(app.buttons.matching(identifier: "community.review.feed").count, initialFeeds - 1)
    XCTAssertFalse(preview.exists)
    XCTAssertFalse(app.buttons["community.review.apply"].exists)
    capture("review-reopened", in: app)
    tap(app.buttons["community.review.close"], in: app)
  }

  func testCancelFromDirectoryDiscardsChoicesAndLeavesFirstAttemptUntouched() {
    let app = launch("directory")
    let saved = app.buttons["communities.saved.4155"]
    let row = saved.waitForExistence(timeout: 2) ? saved : app.buttons["communities.row.4155"]
    tap(row, in: app)
    XCTAssertTrue(app.buttons["community.choose"].waitForExistence(timeout: 10))
    let wasSaved = app.buttons["community.save"].isSelected
    openEmptyChooser(in: app)
    let people = app.buttons.matching(identifier: "community.review.person").count
    let feeds = app.buttons.matching(identifier: "community.review.feed").count
    selectBoth(in: app)
    previewBoth(in: app)

    let cancel = app.buttons["community.review.close"]
    tap(cancel, in: app)
    XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["community.choose"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons["community.save"].isSelected, wasSaved)
    openEmptyChooser(in: app)
    XCTAssertEqual(app.buttons.matching(identifier: "community.review.person").count, people)
    XCTAssertEqual(app.buttons.matching(identifier: "community.review.feed").count, feeds)

    // The first follow still has to fail, and the first pin must count as new.
    selectBoth(in: app)
    previewBoth(in: app)
    applyWithOneFailure(in: app)
    finish(in: app, wasSaved: wasSaved)
  }
}
