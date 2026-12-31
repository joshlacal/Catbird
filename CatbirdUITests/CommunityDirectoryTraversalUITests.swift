import XCTest

@MainActor
final class CommunityDirectoryTraversalUITests: XCTestCase {
  func testReachHundredthCommunityAcrossFourContinuations() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--onboarding-intel-ui-fixture", "--intel-offline", "--intel-initial-beat=directory",
      "--intel-large-directory", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"
    ]
    app.launch()

    func row(_ index: Int) -> XCUIElement { app.buttons["communities.row.\(900_000 + index)"] }
    let more = app.buttons["communities.more"]
    XCTAssertTrue(row(1).waitForExistence(timeout: 10))
    for boundary in [24, 48, 72, 96] {
      for _ in 0..<16 where !more.isHittable { app.swipeUp(velocity: .fast) }
      XCTAssertTrue(more.isHittable)
      XCTAssertTrue(row(boundary).exists)
      if boundary == 48 { XCTAssertTrue(row(48).label.contains("River birds")) }
      more.tap()
      XCTAssertTrue(row(boundary + 1).waitForExistence(timeout: 5))
      if boundary == 48 { XCTAssertTrue(row(49).label.contains("River birds")) }
    }

    let end = app.staticTexts["You’ve reached the end."]
    for _ in 0..<4 where !end.isHittable { app.swipeUp() }
    XCTAssertTrue(end.isHittable)
    XCTAssertFalse(more.exists)
    XCTAssertTrue(row(100).isHittable)
    // TEST_RUNNER_CATBIRD_COMMUNITY_PERF=1 enables the optional XCTest diagnostics.
    let diagnostics = ProcessInfo.processInfo.environment["CATBIRD_COMMUNITY_PERF"] == "1"
    if diagnostics { measureLoadedDirectory(in: app, end: end, last: row(100)) }
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "directory-after-100-rows"
    screenshot.lifetime = .keepAlways
    add(screenshot)

    row(100).tap()
    XCTAssertTrue(app.staticTexts["No examples to show right now."].waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["community.title"].label, "Nature walk 100")
    XCTAssertFalse(app.buttons["community.choose"].exists)
    if diagnostics { recordWarmNavigation(in: app, last: row(100)) }
  }

  private func measureLoadedDirectory(in app: XCUIApplication, end: XCUIElement, last: XCUIElement) {
    // XCTest discards one warm-up. Start each pass at the same end marker and keep
    // accessibility queries, pagination, screenshots and the reset outside the interval.
    let options = XCTMeasureOptions()
    options.iterationCount = 1
    options.invocationOptions = [.manuallyStart, .manuallyStop]
    let metrics: [XCTMetric] = [
      XCTMemoryMetric(application: app), XCTOSSignpostMetric.scrollingAndDecelerationMetric
    ]
    measure(metrics: metrics, options: options) {
      XCTAssertTrue(end.isHittable && last.isHittable)
      startMeasuring()
      app.swipeDown()
      stopMeasuring()
      XCTAssertFalse(end.isHittable, "The measured scroll must leave the end of the directory")
      for _ in 0..<4 where !end.isHittable { app.swipeUp() }
      XCTAssertTrue(end.isHittable && last.isHittable)
    }
  }

  private func recordWarmNavigation(in app: XCUIApplication, last: XCUIElement) {
    let back = app.navigationBars.buttons.firstMatch
    let quiet = app.staticTexts["No examples to show right now."]
    XCTAssertTrue(back.isHittable)
    let returning = ContinuousClock.now
    back.tap()
    XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5))
    let returned = returning.duration(to: .now)
    XCTAssertFalse(quiet.exists)

    let reopening = ContinuousClock.now
    last.tap()
    XCTAssertTrue(quiet.waitForExistence(timeout: 5))
    let reopened = reopening.duration(to: .now)
    XCTAssertEqual(app.staticTexts["community.title"].label, "Nature walk 100")

    #if targetEnvironment(simulator)
      let destination = "iOS simulator"
    #else
      let destination = "device"
    #endif
    let receipt = XCTAttachment(
      string: """
        Offline directory with 100 rows, measured by the UI test runner on \(destination).
        XCTest measured one swipe after one warm-up on the loaded directory.
        Back tap to last row hittable: \(returned)
        Reopen tap to quiet detail: \(reopened)
        Includes XCTest gesture and accessibility overhead. No post or network latency was measured.
        """
    )
    receipt.name = "community-directory-warm-navigation"
    receipt.lifetime = .keepAlways
    add(receipt)
  }
}
