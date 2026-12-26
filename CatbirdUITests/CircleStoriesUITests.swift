//
//  CircleStoriesUITests.swift
//  CatbirdUITests
//
//  Circle stories over the offline fixtures: posting, the row, the viewer,
//  deleting and each failure.
//

import XCTest

final class CircleStoriesUITests: XCTestCase {
  private var app: XCUIApplication!

  private static let largestText = [
    "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
  ]

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  override func tearDownWithError() throws {
    XCUIDevice.shared.appearance = .light
    app = nil
  }

  // MARK: - Helpers

  private func launch(_ extraArgs: [String] = []) {
    app = XCUIApplication()
    app.launchArguments =
      [
        "--e2e-mode",
        "--run-id=circle-stories-ui",
        "--enable-circles",
        "--circles-server-capable",
        "--e2e-fixture-account",
        "--e2e-encrypted-circles",
        "--e2e-circle-stories",
        "--e2e-story-manual"
      ] + extraArgs
    app.launch()
    openCirclesFeed()
  }

  private func openCirclesFeed() {
    if app.navigationBars["Circles"].waitForExistence(timeout: 3) { return }
    let home = app.tabBars.buttons.matching(
      NSPredicate(format: "identifier == %@ OR label == %@", "tab_home", "Home")
    ).firstMatch
    if home.waitForExistence(timeout: 10) { home.tap() }
    let selector = app.buttons["Feed selector"]
    XCTAssertTrue(selector.waitForExistence(timeout: 10), "Expected the feed selector")
    selector.tap()
    let circles = app.buttons["Circles"]
    XCTAssertTrue(circles.waitForExistence(timeout: 5), "Expected the Circles feed entry")
    if !circles.isHittable { app.swipeUp() }
    circles.tap()
    XCTAssertTrue(app.navigationBars["Circles"].waitForExistence(timeout: 5))
  }

  private func element(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: identifier).firstMatch
  }

  private func require(_ identifier: String, timeout: TimeInterval = 10) -> XCUIElement {
    let found = element(identifier)
    XCTAssertTrue(found.waitForExistence(timeout: timeout), "Expected \(identifier)")
    return found
  }

  private func requireGone(_ identifier: String) {
    XCTAssertTrue(
      element(identifier).waitForNonExistence(timeout: 10), "Expected \(identifier) to go away")
  }

  private var closeRing: String { "circles.story.ring.Close Friends" }
  private var bookRing: String { "circles.story.ring.Book Club" }

  /// New Story, one line of text, Next. The controls of the editor are found
  /// by label, because its container identifier covers theirs.
  private func makeStory() {
    require("circles.story.new").tap()
    tapButton("Text")
    let field = app.descendants(matching: .any).matching(
      NSPredicate(
        format: "elementType IN %@",
        [XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue])
    ).firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5), "Expected the story text field")
    field.tap()
    field.typeText("Snow day")
    tapButton("Done")
    tapButton("Next")
  }

  private func tapButton(_ label: String) {
    let button = app.buttons[label].firstMatch
    XCTAssertTrue(button.waitForExistence(timeout: 10), "Expected the \(label) button")
    button.tap()
  }

  private func shot(_ name: String) {
    let screenshot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    if let directory = ProcessInfo.processInfo.environment["STORY_SHOTS"] {
      try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "\(directory)/\(name).png"))
    }
  }

  // MARK: - Posting

  func testPostWatchAndDelete() {
    launch()
    XCTAssertFalse(element(closeRing).exists)
    makeStory()
    requireGone("story.editor")
    require(closeRing).tap()
    _ = require("circles.story.picture")
    require("circles.story.actions").tap()
    let delete = app.buttons["Delete Story"]
    XCTAssertTrue(delete.waitForExistence(timeout: 5))
    delete.tap()
    requireGone("circles.story.close")
    requireGone(closeRing)
  }

  func testLeftOutMembersAreAskedAboutFirst() {
    launch(["--e2e-story-post", "left-out"])
    makeStory()
    _ = require("circles.story.leftOut")
    require("circles.story.cancelPost").tap()
    requireGone("circles.story.leftOut")
    tapButton("Next")
    require("circles.story.postWithout").tap()
    requireGone("story.editor")
    _ = require(closeRing)
  }

  func testFailedPostKeepsTheWork() {
    launch(["--e2e-story-post", "network"])
    makeStory()
    _ = require("circles.story.postFailure")
    require("circles.story.keepEditing").tap()
    XCTAssertTrue(app.buttons["Next"].isEnabled)
    tapButton("Next")
    requireGone("story.editor")
    _ = require(closeRing)
  }

  // MARK: - Watching

  func testViewerStepsThroughAndCloses() {
    launch()
    require(bookRing).tap()
    _ = require("circles.story.picture")
    require("circles.story.next").tap()
    _ = require("circles.story.picture")
    require("circles.story.previous").tap()
    require("circles.story.next").tap()
    require("circles.story.next").tap()
    requireGone("circles.story.close")
    XCTAssertTrue(require(bookRing).label.hasSuffix(", seen"))
  }

  /// The story follows the finger, so a slow swipe closes it as well as a quick one.
  func testSwipeDownCloses() {
    launch()
    for velocity in [XCUIGestureVelocity.slow, .default, .fast] {
      require(bookRing).tap()
      require("circles.story.picture").swipeDown(velocity: velocity)
      requireGone("circles.story.close")
    }
  }

  func testMemberCanReport() {
    launch()
    require(bookRing).tap()
    _ = require("circles.story.picture")
    require("circles.story.actions").tap()
    let report = app.buttons["Report Story"]
    XCTAssertTrue(report.waitForExistence(timeout: 5))
    report.tap()
    XCTAssertTrue(app.navigationBars["Report Story"].waitForExistence(timeout: 5))
  }

  func testHeaderRingOpensTheViewer() {
    launch()
    let manage = app.buttons["Manage All"]
    XCTAssertTrue(manage.waitForExistence(timeout: 10))
    manage.tap()
    let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Book Club")).firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 5))
    book.tap()
    require("circles.story.headerRing").tap()
    _ = require("circles.story.picture")
  }

  private func checkFailure(_ kind: String, says text: String) {
    launch(["--e2e-story-view", kind])
    require(bookRing).tap()
    XCTAssertEqual(require("circles.story.failure").label, text)
    XCTAssertFalse(element("circles.story.retry").exists)
    // A failure never blocks moving on.
    require("circles.story.next").tap()
    _ = require("circles.story.picture")
  }

  func testEndedStory() {
    checkFailure("ended", says: "This story has ended.")
  }

  func testStoryPostedBeforeJoining() {
    checkFailure("joined-later", says: "This story was posted before you could read it.")
  }

  func testUnverifiableStory() {
    checkFailure("unverifiable", says: "This story can’t be verified.")
  }

  func testNetworkErrorCanBeRetried() {
    launch(["--e2e-story-view", "network"])
    require(bookRing).tap()
    require("circles.story.retry").tap()
    _ = require("circles.story.picture")
  }

  // MARK: - App switcher

  /// Pulling Notification Center down leaves the app on screen but not active.
  private func requireCoverWhenInactive() {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0))
      .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.8)))
    XCTAssertTrue(
      element("circles.story.cover").waitForExistence(timeout: 5), "Expected the story to be covered")
    XCUIDevice.shared.press(.home)
    app.activate()
  }

  func testEditorIsCoveredWhenInactive() {
    launch()
    require("circles.story.new").tap()
    _ = require("story.editor")
    XCTAssertFalse(element("circles.story.cover").exists)
    requireCoverWhenInactive()
    requireGone("circles.story.cover")
  }

  // MARK: - Screenshots

  private func captureRowAndViewer(_ suffix: String, extraArgs: [String] = []) {
    launch(["--e2e-story-own"] + extraArgs)
    _ = require(bookRing)
    shot("row-\(suffix)")
    require(bookRing).tap()
    _ = require("circles.story.picture")
    shot("viewer-\(suffix)")
  }

  private func captureFailure(_ suffix: String, extraArgs: [String] = []) {
    launch(["--e2e-story-view", "network"] + extraArgs)
    require(bookRing).tap()
    _ = require("circles.story.retry")
    shot("failure-\(suffix)")
  }

  private func capturePosting(_ suffix: String, extraArgs: [String] = []) {
    launch(["--e2e-story-post", "left-out"] + extraArgs)
    makeStory()
    _ = require("circles.story.postWithout")
    shot("leftout-\(suffix)")
  }

  private func capturePostFailure(_ suffix: String, extraArgs: [String] = []) {
    launch(["--e2e-story-post", "network"] + extraArgs)
    makeStory()
    _ = require("circles.story.postFailure")
    shot("postfailure-\(suffix)")
  }

  func testShotsLight() {
    XCUIDevice.shared.appearance = .light
    captureRowAndViewer("light")
    captureFailure("light")
    capturePosting("light")
    capturePostFailure("light")
  }

  func testShotsDark() {
    XCUIDevice.shared.appearance = .dark
    // The saved theme of the app wins over the system, so it is set too.
    let dark = ["-theme", "dark"]
    captureRowAndViewer("dark", extraArgs: dark)
    captureFailure("dark", extraArgs: dark)
    capturePosting("dark", extraArgs: dark)
    capturePostFailure("dark", extraArgs: dark)
  }

  func testShotsLargestText() {
    XCUIDevice.shared.appearance = .light
    captureRowAndViewer("xxxl", extraArgs: Self.largestText)
    captureFailure("xxxl", extraArgs: Self.largestText)
    capturePosting("xxxl", extraArgs: Self.largestText)
  }
}
