import XCTest

/// Verifies UIKit `UIViewController.Transition.zoom` open, paging, and interactive dismissal
/// gestures on native feed rows (single image, multi-image grid, and fullscreen video).
@MainActor
final class NativeFeedRowMediaZoomUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  func testSingleImageOpensAndDismissesInteractively() throws {
    let app = XCUIApplication()
    app.launchArguments = [
      "--feed-perf-fixture", "--feed-perf-content=mixed", "--feed-perf-count=20",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    app.launch()
    defer { app.terminate() }

    let feed = app.collectionViews.firstMatch
    XCTAssertTrue(feed.waitForExistence(timeout: 30), "Feed fixture should load")

    let singleImage = feed.buttons["Image 1 of 1"].firstMatch
    XCTAssertTrue(singleImage.waitForExistence(timeout: 15), "Single image embed should be visible")
    singleImage.tap()

    let closeButton = app.buttons["Close image viewer"].firstMatch
    XCTAssertTrue(closeButton.waitForExistence(timeout: 5), "Image viewer should open")

    // 1) Interactive swipe-down zoom dismissal
    let startDown = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
    let endDown = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
    startDown.press(forDuration: 0.02, thenDragTo: endDown, withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertTrue(
      closeButton.wait(for: \.exists, toEqual: false, timeout: 4),
      "Interactive swipe-down should dismiss the native zoom image viewer"
    )

    // 2) Re-open to verify activeViewerController cleared cleanly, then leading-edge swipe dismiss
    XCTAssertTrue(singleImage.waitForExistence(timeout: 5))
    singleImage.tap()
    XCTAssertTrue(closeButton.waitForExistence(timeout: 5), "Image viewer should re-open cleanly")

    let edgeStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    let edgeEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5))
    edgeStart.press(forDuration: 0.02, thenDragTo: edgeEnd, withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertTrue(
      closeButton.wait(for: \.exists, toEqual: false, timeout: 4),
      "Interactive leading-edge swipe should dismiss the native zoom image viewer"
    )
  }

  func testMultiImageGridPagesAndDismissesInteractively() throws {
    let app = XCUIApplication()
    app.launchArguments = [
      "--feed-perf-fixture", "--feed-perf-content=mixed", "--feed-perf-count=20",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    app.launch()
    defer { app.terminate() }

    let feed = app.collectionViews.firstMatch
    XCTAssertTrue(feed.waitForExistence(timeout: 30))

    // Scroll slightly so Alice Rivera's 2-image post sits near center.
    feed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
      .press(
        forDuration: 0.02,
        thenDragTo: feed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)),
        withVelocity: .default,
        thenHoldForDuration: 0.2
      )

    let multiImages = feed.buttons.matching(NSPredicate(format: "label == 'Synthetic benchmark image'"))
    XCTAssertTrue(multiImages.element(boundBy: 0).waitForExistence(timeout: 10))
    XCTAssertGreaterThanOrEqual(multiImages.count, 2)

    // Tap left image (index 0)
    multiImages.element(boundBy: 0).tap()
    let closeButton = app.buttons["Close image viewer"].firstMatch
    XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["1 of 2"].waitForExistence(timeout: 3), "Viewer should open on image 1 of 2")

    // Page horizontally to image 2 of 2
    let swipeRight = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
    let swipeLeft = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
    swipeRight.press(forDuration: 0.02, thenDragTo: swipeLeft, withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertTrue(app.staticTexts["2 of 2"].waitForExistence(timeout: 4), "Viewer should advance to image 2 of 2")

    // Swipe down interactively to zoom back to slot 1
    let startDown = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
    let endDown = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
    startDown.press(forDuration: 0.02, thenDragTo: endDown, withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertTrue(
      closeButton.wait(for: \.exists, toEqual: false, timeout: 4),
      "Swipe-down after paging should dismiss the multi-image viewer"
    )
  }

  func testVideoEmbedOpensAndDismissesInteractively() throws {
    let app = XCUIApplication()
    app.launchArguments = [
      "--feed-perf-fixture", "--feed-perf-content=videos", "--feed-perf-autoplay",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    app.launch()
    defer { app.terminate() }

    let feed = app.collectionViews.firstMatch
    XCTAssertTrue(feed.waitForExistence(timeout: 30))

    let videoButton = feed.buttons["Video"].firstMatch
    XCTAssertTrue(videoButton.waitForExistence(timeout: 15), "Video embed should be visible")
    videoButton.tap()

    let closeVideo = app.buttons["Close Video"].firstMatch
    XCTAssertTrue(closeVideo.waitForExistence(timeout: 5), "Fullscreen video viewer should open")

    // Swipe down interactively to zoom back into the video card
    let startDown = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
    let endDown = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
    startDown.press(forDuration: 0.02, thenDragTo: endDown, withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertTrue(
      closeVideo.wait(for: \.exists, toEqual: false, timeout: 4),
      "Swipe-down should dismiss the fullscreen video viewer"
    )
  }
}
