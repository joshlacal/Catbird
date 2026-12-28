import XCTest

@MainActor
final class CommunityNativeExampleUITests: XCTestCase {
  func testExampleOpensLocalImageAndLoadedThreadThenReturns() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--onboarding-intel-ui-fixture", "--intel-offline", "--intel-initial-beat=community-native",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
    ]
    app.launch()

    let elements = app.descendants(matching: .any)
    let title = app.staticTexts["community.title"]
    XCTAssertTrue(title.waitForExistence(timeout: 15))
    let originalTitle = title.label
    XCTAssertFalse(elements["intel.fixture.failure"].exists)
    let post = elements.matching(NSPredicate(format: "label CONTAINS %@", "Swapped harsh recessed cans")).firstMatch
    let photo = elements.matching(NSPredicate(format: "label == %@", "A blue bird perched on a leafy branch"))
      .firstMatch
    reveal(photo, in: app)
    XCTAssertFalse(app.buttons["community.post.0"].exists)
    capture("Community example with image", in: app)
    photo.tap()

    let close = app.buttons["Close image viewer"].firstMatch
    XCTAssertTrue(close.waitForExistence(timeout: 5))
    capture("Community image viewer", in: app)
    close.tap()
    XCTAssertTrue(close.waitForNonExistence(timeout: 5))
    reveal(post, in: app)
    post.tap()

    // The prefilled anchor appears before the thread response. Wait for the actual reveal.
    let thread = app.collectionViews["thread.collectionView"]
    XCTAssertTrue(thread.waitForExistence(timeout: 5))
    let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'revealed'"), object: thread)
    XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 10), .completed)
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    capture("Community thread loaded", in: app)
    app.navigationBars.buttons.element(boundBy: 0).tap()

    XCTAssertTrue(thread.waitForNonExistence(timeout: 5))
    reveal(post, in: app)
    XCTAssertEqual(title.label, originalTitle)
    XCTAssertTrue(photo.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["community.post.0"].exists)
  }

  private func reveal(_ item: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<5 {
      if item.waitForExistence(timeout: 1) {
        if item.isHittable { return }
        if item.frame.midY < app.frame.midY {
          app.swipeDown()
          continue
        }
      }
      app.swipeUp()
    }
    XCTAssertTrue(item.isHittable)
  }

  private func capture(_ name: String, in app: XCUIApplication) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
