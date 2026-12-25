import XCTest

/// Launches the social actions fixture and keeps screenshots of it.
@MainActor
class SocialActionsUITestCase: XCTestCase {
  func launch(
    largeText: Bool = false, contentSizeCategory: String? = nil, extraArguments: [String] = []
  ) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["--social-actions-ui-fixture"] + extraArguments
    if largeText { app.launchArguments.append("--social-large-text") }
    if let contentSizeCategory {
      app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSizeCategory]
    }
    app.launch()
    XCTAssertTrue(app.buttons["shareButton"].waitForExistence(timeout: 15))
    return app
  }

  func attach(_ app: XCUIApplication, name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
