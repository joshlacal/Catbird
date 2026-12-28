import XCTest

/// Each launch creates a new app process, in-memory model container and offline service.
@MainActor
final class CommunityRelaunchUITests: XCTestCase {
  func testPrivateSaveAndHideSurviveRelaunchOnlyForTheirViewer() {
    continueAfterFailure = false
    let viewer = UUID()
    let app = XCUIApplication()
    defer { app.terminate() }

    openHomestead(in: app, viewer: viewer, saved: false)
    let save = app.buttons["community.save"]
    tap(save, in: app)
    XCTAssertTrue(save.wait(for: \.isSelected, toEqual: true, timeout: 5))
    tap(app.buttons["community.hideExample"], in: app)
    assertHidden(in: app)
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(app.buttons["communities.saved.6068"].waitForExistence(timeout: 5))
    terminate(app)

    openHomestead(in: app, viewer: UUID(), saved: false)
    terminate(app)

    openHomestead(in: app, viewer: viewer, saved: true)
    assertHidden(in: app)
    XCTAssertFalse(app.buttons["Undo"].exists)
    tap(app.buttons["community.clearHidden"], in: app)
    tap(app.buttons["Clear list"], in: app)
    XCTAssertTrue(app.buttons["community.post.0"].waitForExistence(timeout: 5))
    let remove = app.buttons["community.save"]
    tap(remove, in: app)
    XCTAssertTrue(remove.wait(for: \.isSelected, toEqual: false, timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(app.buttons["communities.row.6068"].waitForExistence(timeout: 5))
    terminate(app)

    // No launch-time reset. This last process must observe both UI removals.
    openHomestead(in: app, viewer: viewer, saved: false)
  }

  private func launch(_ app: XCUIApplication, viewer: UUID, review: String? = nil) {
    app.launchArguments = [
      "--onboarding-intel-ui-fixture", "--intel-offline", "--intel-initial-beat=directory",
      "--intel-offline-relaunch=\(viewer.uuidString)", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"
    ]
    if let review { app.launchArguments.append("--intel-review-relaunch=\(review)") }
    app.launch()
  }

  private func openHomestead(in app: XCUIApplication, viewer: UUID, saved: Bool) {
    launch(app, viewer: viewer)
    let shortcut = app.buttons["communities.saved.6068"]
    let row = app.buttons["communities.row.6068"]
    let destination = saved ? shortcut : row
    XCTAssertTrue(destination.waitForExistence(timeout: 10))
    XCTAssertFalse((saved ? row : shortcut).exists)
    tap(destination, in: app)
    let button = app.buttons["community.save"]
    XCTAssertTrue(button.waitForExistence(timeout: 5))
    XCTAssertEqual(button.isSelected, saved)
    if !saved {
      XCTAssertTrue(app.buttons["community.post.0"].waitForExistence(timeout: 5))
      XCTAssertFalse(app.buttons["community.clearHidden"].exists)
    }
  }

  private func assertHidden(in app: XCUIApplication) {
    XCTAssertTrue(app.staticTexts["community.emptyExamples"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["community.clearHidden"].exists)
    XCTAssertFalse(app.buttons["community.post.0"].exists)
  }

  private func terminate(_ app: XCUIApplication) {
    app.terminate()
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
  }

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
    XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 5))
    button.tap()
  }

  func testUncertainFollowNeverReplaysAndOnlyExplicitPinRetryWrites() {
    continueAfterFailure = false
    let viewer = UUID()
    let app = XCUIApplication()
    defer {
      if app.state != .notRunning { terminate(app) }
      launch(app, viewer: viewer, review: "clear")
      assertCalls(in: app, follows: 0, pins: 0)
      terminate(app)
    }

    launch(app, viewer: viewer, review: "interrupt")
    assertCalls(in: app, follows: 0, pins: 0)
    openChooser(in: app)
    tap(app.buttons.matching(identifier: "community.review.feed").firstMatch, in: app)
    tap(app.buttons.matching(identifier: "community.review.person").firstMatch, in: app)
    let preview = app.buttons["community.review.preview"]
    XCTAssertTrue(preview.wait(for: \.label, toEqual: "Review Choices (2)", timeout: 5))
    tap(preview, in: app)
    tap(app.buttons["community.review.apply"], in: app)
    let checking = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "Checking follow status")).firstMatch
    XCTAssertTrue(checking.waitForExistence(timeout: 10))
    terminate(app)

    // A stale negative relationship reading cannot grant another public follow.
    resume(in: app, viewer: viewer, phase: "stale", expected: "2 items need attention")
    finishReview(in: app, pins: 0)
    terminate(app)

    resume(in: app, viewer: viewer, phase: "settled", expected: "1 follow confirmed · 1 item needs attention")
    tap(app.buttons["community.review.retryFeed"], in: app)
    let summary = app.staticTexts["community.review.summary"]
    XCTAssertTrue(summary.wait(for: \.label, toEqual: "1 follow confirmed · 1 pin confirmed", timeout: 5))
    XCTAssertFalse(app.buttons["community.review.retryFeed"].exists)
    XCTAssertFalse(app.buttons["community.review.retryPerson"].exists)
    finishReview(in: app, pins: 1)
  }

  private func assertCalls(in app: XCUIApplication, follows: Int, pins: Int) {
    let calls = app.staticTexts["intel.fixture.review.calls"]
    XCTAssertTrue(calls.waitForExistence(timeout: 10))
    XCTAssertTrue(calls.wait(for: \.label, toEqual: "Follow calls \(follows) · Pin calls \(pins)", timeout: 5))
  }

  private func openChooser(in app: XCUIApplication) {
    tap(app.buttons["communities.row.4155"], in: app)
    tap(app.buttons["community.choose"], in: app)
  }

  private func resume(in app: XCUIApplication, viewer: UUID, phase: String, expected: String) {
    launch(app, viewer: viewer, review: phase)
    assertCalls(in: app, follows: 1, pins: 0)
    openChooser(in: app)
    tap(app.buttons["community.review.resume"], in: app)
    let summary = app.staticTexts["community.review.summary"]
    XCTAssertTrue(summary.waitForExistence(timeout: 5))
    XCTAssertTrue(summary.wait(for: \.label, toEqual: expected, timeout: 5))
    XCTAssertTrue(app.buttons["community.review.retryFeed"].exists)
    XCTAssertFalse(app.buttons["community.review.retryPerson"].exists)
    XCTAssertFalse(app.buttons["community.review.apply"].exists)
  }

  private func finishReview(in app: XCUIApplication, pins: Int) {
    tap(app.buttons["community.review.done"], in: app)
    XCTAssertTrue(app.buttons["community.choose"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(app.buttons["communities.row.4155"].waitForExistence(timeout: 5))
    assertCalls(in: app, follows: 1, pins: pins)
  }
}
