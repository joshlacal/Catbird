import XCTest

/// The picker, the plus sign and the floating compose button of the Circles page, over the offline sample account.
final class CirclePageControlsUITests: XCTestCase {
  private var app: XCUIApplication!

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  override func tearDownWithError() throws {
    app = nil
  }

  private func openCirclesPage(_ extraArguments: [String] = []) -> XCUIElement {
    app = XCUIApplication()
    app.launchArguments =
      [
        "--e2e-mode",
        "--run-id=circle-page-controls-ui",
        "--enable-circles",
        "--circles-server-capable",
        "--e2e-fixture-account"
      ] + extraArguments
    app.launch()
    let selector = app.buttons["Feed selector"]
    XCTAssertTrue(selector.waitForExistence(timeout: 20), "Expected the feed selector")
    selector.tap()
    let circles = app.buttons["Circles"]
    XCTAssertTrue(circles.waitForExistence(timeout: 5), "Expected Circles in the drawer")
    circles.tap()
    let bar = app.navigationBars["Circles"]
    XCTAssertTrue(bar.waitForExistence(timeout: 5), "Expected the Circles page")
    return bar
  }

  /// Another test can leave a post behind on the same simulator. The button then opens that post instead of asking.
  private func discardUnfinishedPost(from compose: XCUIElement) {
    guard compose.label == "Resume draft" else { return }
    compose.tap()
    let close = app.buttons["composer-close"]
    XCTAssertTrue(close.waitForExistence(timeout: 10), "Expected the unfinished post")
    close.tap()
    let discard = app.buttons["Discard"]
    XCTAssertTrue(discard.waitForExistence(timeout: 5), "Expected to be asked about the unfinished post")
    discard.tap()
    XCTAssertTrue(close.waitForNonExistence(timeout: 5), "Expected the composer to close")
    XCTAssertEqual(compose.label, "New Circle Post")
  }

  private func keepScreenshot(_ name: String) {
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  /// The bar switches between the posts and the Circles, and the round button asks where a new post goes.
  func testSwitchPageAndComposeInCircle() throws {
    let bar = openCirclesPage()
    let directory = bar.buttons["My Circles"]
    XCTAssertTrue(directory.waitForExistence(timeout: 10), "Expected My Circles in the navigation bar")
    XCTAssertTrue(bar.buttons["Create Circle"].isHittable, "Expected the plus sign in the navigation bar")
    keepScreenshot("Circles page")
    directory.tap()
    let ownCircle = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Owned by you")).firstMatch
    XCTAssertTrue(ownCircle.waitForExistence(timeout: 5), "Expected the list of Circles")
    keepScreenshot("My Circles")

    let compose = app.buttons["circles.compose.fab"]
    XCTAssertTrue(compose.isHittable, "Expected the floating compose button")
    discardUnfinishedPost(from: compose)
    compose.tap()
    let family = app.buttons["Family"]
    XCTAssertTrue(family.waitForExistence(timeout: 5), "Expected the compose button to ask for a Circle")
    family.tap()
    let audience = app.buttons["composer.audiencePicker"]
    XCTAssertTrue(audience.waitForExistence(timeout: 10), "Expected the composer")
    XCTAssertTrue(audience.label.contains("Family"), "Expected the chosen Circle, got \(audience.label)")
  }

  /// Once stories can be posted, the plus sign offers both a Circle and a story.
  func testCreateMenuOffersCircleAndStory() throws {
    let bar = openCirclesPage(["--e2e-encrypted-circles", "--e2e-circle-stories", "--e2e-story-manual"])
    let create = bar.buttons["Create"]
    XCTAssertTrue(create.waitForExistence(timeout: 10), "Expected the Create menu in the navigation bar")
    let stories = app.buttons.matching(NSPredicate(format: "label == %@", "New Story"))
    let storiesOnPage = stories.count
    create.tap()
    let newCircle = app.buttons["New Circle"]
    XCTAssertTrue(newCircle.waitForExistence(timeout: 5), "Expected New Circle in the menu")
    XCTAssertGreaterThan(stories.count, storiesOnPage, "Expected New Story in the menu")
    keepScreenshot("Create menu")
    newCircle.tap()
    XCTAssertTrue(app.navigationBars["New Circle"].waitForExistence(timeout: 5), "Expected the New Circle sheet")
  }
}
