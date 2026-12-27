#if DEBUG && os(iOS) && targetEnvironment(simulator)
  import XCTest

  final class OutboxFixtureUITests: XCTestCase {
    @MainActor
    func testBannerLeavesNavigationAndReviewAccessibleAcrossAccounts() {
      continueAfterFailure = false
      let app = XCUIApplication()
      app.launchArguments = [
        "--outbox-ui-fixture", "--support-tip-storekit-test",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
      ]
      app.launch()
      defer { app.terminate() }

      let review = app.buttons.matching(NSPredicate(format: "label == %@", "Review outbox queue")).firstMatch
      let navigate = app.buttons["outbox.fixture.navigate"]
      XCTAssertTrue(review.waitForExistence(timeout: 15))
      XCTAssertTrue(navigate.waitForExistence(timeout: 5))
      XCTAssertTrue(review.isHittable)
      XCTAssertTrue(navigate.isHittable)
      XCTAssertLessThanOrEqual(review.frame.maxY, navigate.frame.minY + 1)
      let image = XCTAttachment(screenshot: app.screenshot())
      image.name = "Outbox banner above navigation"
      image.lifetime = .keepAlways
      add(image)

      navigate.tap()
      let switchAccount = app.buttons["outbox.fixture.account"]
      XCTAssertTrue(switchAccount.waitForExistence(timeout: 5))
      XCTAssertTrue(app.staticTexts["Queued account"].exists)
      review.tap()
      let firstPost = app.staticTexts["Checking the bird feeders"]
      let secondPost = app.staticTexts["Watching the heron"]
      XCTAssertTrue(firstPost.waitForExistence(timeout: 5))
      XCTAssertTrue(secondPost.exists)
      app.buttons["outbox.fixture.close"].tap()
      XCTAssertTrue(firstPost.waitForNonExistence(timeout: 5))

      switchAccount.tap()
      XCTAssertTrue(app.staticTexts["Empty account"].waitForExistence(timeout: 5))
      XCTAssertTrue(review.waitForNonExistence(timeout: 5))
      XCTAssertFalse(app.descendants(matching: .any)["outbox.root.banner"].firstMatch.exists)
      XCTAssertFalse(firstPost.exists)
      XCTAssertFalse(secondPost.exists)
      switchAccount.tap()
      XCTAssertTrue(app.staticTexts["Queued account"].waitForExistence(timeout: 5))
      XCTAssertTrue(review.waitForExistence(timeout: 5))
      XCTAssertTrue(review.isHittable)
    }
  }
#endif
