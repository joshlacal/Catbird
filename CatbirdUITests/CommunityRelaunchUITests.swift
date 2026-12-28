import XCTest

/// The homestead page has one example and no feed or pack. Each launch
/// creates a new app process, in-memory model container and offline service.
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

  private func openHomestead(in app: XCUIApplication, viewer: UUID, saved: Bool) {
    app.launchArguments = [
      "--onboarding-intel-ui-fixture", "--intel-offline", "--intel-initial-beat=directory",
      "--intel-offline-relaunch=\(viewer.uuidString)", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"
    ]
    app.launch()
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
    button.tap()
  }
}
