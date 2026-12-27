import XCTest

/// Offline presentation journeys. These never instantiate an authenticated client
/// and do not claim transport or streamed-video qualification.
final class VideoFeedFixtureUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
  }

  override func tearDownWithError() throws {
    XCUIDevice.shared.orientation = .portrait
  }

  func testActionsAndCommentsHaveDistinctBehavior() {
    let app = launchFixture()
    let like = app.buttons["videoLike"].firstMatch
    let repost = app.buttons["videoRepost"].firstMatch
    XCTAssertTrue(like.waitForExistence(timeout: 8))
    assertControlsFit(app)
    like.tap()
    XCTAssertTrue(like.wait(for: \.label, toEqual: "Unlike, 124 likes", timeout: 4))
    XCTAssertEqual(repost.label, "Repost, 4 reposts")
    repost.tap()
    XCTAssertTrue(repost.wait(for: \.label, toEqual: "Undo repost, 5 reposts", timeout: 4))
    XCTAssertFalse(app.staticTexts["videoFixtureThread"].exists)
    capture("Vids actions remain on the current page", app: app)
    app.buttons["videoComments"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["videoFixtureThread"].waitForExistence(timeout: 4))
    capture("Comments opens the fixture thread", app: app)
  }

  func testFailurePreservesReactionAndShowsRecoverableError() {
    let app = launchFixture(["--video-fixture-fail-actions"])
    let like = app.buttons["videoLike"].firstMatch
    XCTAssertTrue(like.waitForExistence(timeout: 8))
    like.tap()
    let alert = app.alerts["Action unsuccessful"]
    XCTAssertTrue(alert.waitForExistence(timeout: 4))
    capture("Failed mock reaction", app: app)
    alert.buttons["OK"].tap()
    XCTAssertEqual(like.label, "Like, 123 likes")
    XCTAssertTrue(like.isEnabled)
  }

  func testLargeTextAndRotationKeepControlsReachable() {
    let app = launchFixture(["--video-fixture-accessibility"])
    XCTAssertTrue(app.buttons["videoLike"].firstMatch.waitForExistence(timeout: 8))
    assertControlsFit(app)
    capture("Vids large text portrait", app: app)
    XCUIDevice.shared.orientation = .landscapeLeft
    assertControlsFit(app, afterRotation: true)
    let portrait = app.descendants(matching: .any)["videoFixturePage0"].firstMatch
    XCTAssertTrue(portrait.exists)
    XCTAssertEqual(portrait.label, "Portrait fixture 1")
    capture("Vids large text landscape", app: app)
  }

  func testPlaybackRetryRemainsSeparateFromShortLandscapeFooter() {
    for accessibility in [false, true] {
      XCUIDevice.shared.orientation = .portrait
      assertPlaybackRetryLayout(accessibility: accessibility)
    }
  }

  private func assertPlaybackRetryLayout(accessibility: Bool) {
    let arguments = ["--video-fixture-fail-playback"]
      + (accessibility ? ["--video-fixture-accessibility"] : [])
    let app = launchFixture(arguments)
    let retry = app.buttons["videoPlaybackRetry"].firstMatch
    XCTAssertTrue(retry.waitForExistence(timeout: 8))
    XCUIDevice.shared.orientation = .landscapeLeft
    assertControlsFit(app, afterRotation: true)
    XCTAssertTrue(retry.isHittable)
    let scale = pixelScale(app)
    assertTouchTarget(retry.frame.width, scale: scale, "videoPlaybackRetry width")
    assertTouchTarget(retry.frame.height, scale: scale, "videoPlaybackRetry height")
    XCTAssertTrue(app.frame.contains(retry.frame))
    let title = app.staticTexts["The Vids"].firstMatch
    XCTAssertTrue(title.exists)
    XCTAssertFalse(retry.frame.intersects(title.frame), "Retry must clear the video feed title")
    for identifier in ["videoFixtureAuthor", "videoLike", "videoRepost", "videoComments", "videoProgress"] {
      let footerControl = app.descendants(matching: .any)[identifier].firstMatch
      XCTAssertTrue(footerControl.exists, identifier)
      XCTAssertFalse(retry.frame.intersects(footerControl.frame), identifier)
    }
    capture("Playback retry above landscape footer, accessibility: \(accessibility)", app: app)
    retry.tap()
    XCTAssertTrue(retry.wait(for: \.exists, toEqual: false, timeout: 4))
    assertControlsFit(app)
    let author = app.descendants(matching: .any)["videoFixtureAuthor"].firstMatch
    XCTAssertTrue(app.frame.contains(author.frame))
    capture("Playback recovered with contained footer, accessibility: \(accessibility)", app: app)
    app.terminate()
  }

  private func launchFixture(_ extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["--video-feed-ui-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
    app.launch()
    return app
  }

  private struct ControlGeometry: Equatable {
    let viewport: CGRect
    var controls: [String: CGRect] = [:]
    var tabBar: CGRect?

    init(_ root: XCUIElementSnapshot) {
      viewport = root.frame
      collect(root)
    }

    private mutating func collect(_ node: XCUIElementSnapshot) {
      if node.elementType == .tabBar, tabBar == nil { tabBar = node.frame }
      if ["videoLike", "videoRepost", "videoComments", "videoProgress"].contains(node.identifier),
         controls[node.identifier] == nil {
        controls[node.identifier] = node.frame
      }
      for child in node.children { collect(child) }
    }
  }

  private func assertControlsFit(_ app: XCUIApplication, afterRotation: Bool = false,
                                 file: StaticString = #filePath, line: UInt = #line) {
    var geometry: ControlGeometry?
    if afterRotation {
      // The window rotates before the paged content and system tab bar finish layout.
      // Read one hierarchy per poll so the comparison uses frames from the same instant.
      let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        guard let snapshot = try? app.snapshot() else { return false }
        let next = ControlGeometry(snapshot)
        defer { geometry = next }
        guard next == geometry, next.viewport.width > next.viewport.height,
              next.controls.count == 4, let progress = next.controls["videoProgress"] else { return false }
        if UIDevice.current.userInterfaceIdiom == .phone && next.tabBar == nil { return false }
        if let bar = next.tabBar, bar.minY > next.viewport.midY {
          return progress.maxY <= bar.minY
        }
        return true
      }, object: nil)
      let result = XCTWaiter.wait(for: [settled], timeout: 8)
      XCTAssertEqual(result, .completed, "Landscape controls did not settle: \(String(describing: geometry))",
                     file: file, line: line)
    } else if let snapshot = try? app.snapshot() {
      geometry = ControlGeometry(snapshot)
    }
    guard let geometry else { return XCTFail("Missing video control geometry", file: file, line: line) }
    let scale = pixelScale(app, file: file, line: line)
    for identifier in ["videoLike", "videoRepost", "videoComments", "videoProgress"] {
      guard let frame = geometry.controls[identifier] else {
        return XCTFail("Missing \(identifier)", file: file, line: line)
      }
      if identifier != "videoProgress" {
        XCTAssertTrue(app.buttons[identifier].firstMatch.isHittable, identifier, file: file, line: line)
        assertTouchTarget(frame.width, scale: scale, identifier + " width", file: file, line: line)
      }
      assertTouchTarget(frame.height, scale: scale, identifier + " height", file: file, line: line)
      XCTAssertTrue(geometry.viewport.contains(frame), identifier, file: file, line: line)
    }
    if let bar = geometry.tabBar, bar.minY > geometry.viewport.midY, let progress = geometry.controls["videoProgress"] {
      XCTAssertLessThanOrEqual(progress.maxY, bar.minY, file: file, line: line)
    }
  }

  /// The device's pixels per point: the screen raster's long side over the app's long side.
  private func pixelScale(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> CGFloat {
    let viewport = app.frame
    guard let raster = XCUIScreen.main.screenshot().image.cgImage, max(viewport.width, viewport.height) > 0 else {
      XCTFail("The screen capture has no raster to measure the pixel grid", file: file, line: line)
      return 1
    }
    let scale = (CGFloat(max(raster.width, raster.height)) / max(viewport.width, viewport.height)).rounded()
    XCTAssertGreaterThanOrEqual(scale, 1, file: file, line: line)
    return max(scale, 1)
  }

  /// A touch target is at least 44 pt, counted in whole device pixels. Frames come back as point
  /// doubles: a 44 pt control whose edges sit on thirds of a point reads 43.999999999999986 wide,
  /// which is still 132 pixels on a 3x screen. A control one pixel short still fails.
  private func assertTouchTarget(
    _ length: CGFloat, scale: CGFloat, _ name: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertGreaterThanOrEqual(
      (length * scale).rounded(), 44 * scale, "\(name) is at least 44 pt: \(length) pt at \(scale)x",
      file: file, line: line)
  }

  private func capture(_ name: String, app: XCUIApplication) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
