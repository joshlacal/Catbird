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
    XCTAssertFalse(app.buttons["community.author.why"].exists)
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
    // ThreadViewMainPostView renders selectable UIKit text whose AX text is exposed as value.
    let snippet = "Swapped harsh recessed cans"
    let threadPost = elements.matching(
      NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", snippet, snippet)
    ).firstMatch
    XCTAssertTrue(threadPost.waitForExistence(timeout: 5))
    capture("Community thread loaded", in: app)
    app.navigationBars.buttons.element(boundBy: 0).tap()

    XCTAssertTrue(thread.waitForNonExistence(timeout: 5))
    reveal(post, in: app)
    XCTAssertEqual(title.label, originalTitle)
    XCTAssertTrue(photo.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["community.post.0"].exists)
  }

  func testAuthorExplainsAnOwnExampleAndOpensRecommendationSettings() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--onboarding-intel-ui-fixture", "--intel-offline", "--intel-initial-beat=community-native",
      "--intel-own-example", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
    ]
    app.launch()
    XCTAssertTrue(app.staticTexts["community.title"].waitForExistence(timeout: 15))
    let why = app.buttons["community.author.why"]
    reveal(why, in: app)
    why.assertCommunityHitTarget()
    why.tap()
    let elements = app.descendants(matching: .any)
    let preferences = elements.matching(identifier: "community.author.recommendations").firstMatch
    XCTAssertTrue(preferences.waitForExistence(timeout: 8))
    let description = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "your public Bluesky post"))
    XCTAssertTrue(description.firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(description.firstMatch.label.contains("Interior Design"))
    capture("Community author controls", in: app)

    let correction = elements.matching(identifier: "community.author.correction").firstMatch
    reveal(correction, in: app)
    correction.assertCommunityHitTarget()
    reveal(preferences, in: app)
    preferences.assertCommunityHitTarget()
    preferences.tap()
    XCTAssertTrue(app.navigationBars["Profile Visibility"].waitForExistence(timeout: 8))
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
