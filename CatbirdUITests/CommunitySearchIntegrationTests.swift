import XCTest

/// Empty and failed searches use the hosted results screen. A successful
/// search places the community matches in the UIKit post collection header.
@MainActor
final class CommunitySearchIntegrationTests: XCTestCase {
  private let title = "Interior Design & Home Architecture"

  func testEmptyPostSearchKeepsMatchingCommunities() {
    verifySearch(screen: "search-empty", status: "No Posts Found")
  }

  func testFailedPostSearchKeepsMatchingCommunities() {
    verifySearch(screen: "search-failure", status: "Search Failed")
  }

  func testPopulatedTopHeaderKeepsMatchesAndPostAcrossBothRoutes() {
    verifySearch(screen: "search-populated", status: "An interior with oak shelves.")
  }

  private func verifySearch(screen: String, status: String) {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--onboarding-intel-ui-fixture", "--intel-offline", "--intel-initial-beat=\(screen)",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
    ]
    app.launch()

    let postStatus: XCUIElement
    if screen == "search-populated" {
      // The same collection must contain the match and the decoded post on
      // first display and after navigating back from each destination.
      let list = app.collectionViews.containing(.button, identifier: "search.communities.match").firstMatch
      postStatus = list.staticTexts[status]
    } else {
      postStatus = app.staticTexts[status]
    }
    let match = app.buttons["search.communities.match"]
    let seeAll = app.buttons["search.communities.all"]
    XCTAssertTrue(postStatus.waitForExistence(timeout: 15))
    XCTAssertFalse(app.descendants(matching: .any)["intel.fixture.failure"].exists)
    XCTAssertTrue(match.waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons.matching(identifier: "search.communities.match").count, 1)
    XCTAssertTrue(match.label.contains(title))
    let disclosure = app.staticTexts["search.communities.disclosure"]
    XCTAssertTrue(disclosure.label.contains("submitted search"))
    XCTAssertTrue(disclosure.label.contains("public follows"))
    XCTAssertTrue(seeAll.exists)
    match.tap()
    verifyDetail(in: app)

    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(postStatus.waitForExistence(timeout: 5))
    XCTAssertTrue(seeAll.waitForExistence(timeout: 5))
    seeAll.tap()
    let filtered = app.buttons["communities.row.4155"]
    XCTAssertTrue(filtered.waitForExistence(timeout: 5))
    XCTAssertTrue(filtered.label.contains(title))
    // The unfiltered first page also contains 6068. Its absence verifies
    // the committed Top query reached the directory through the route.
    XCTAssertFalse(app.buttons["communities.row.6068"].exists)
    XCTAssertFalse(app.buttons["communities.more"].exists)
    filtered.tap()
    verifyDetail(in: app)

    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(filtered.waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(postStatus.waitForExistence(timeout: 5))
    XCTAssertTrue(match.waitForExistence(timeout: 5))
  }

  private func verifyDetail(in app: XCUIApplication) {
    let heading = app.staticTexts["community.title"]
    XCTAssertTrue(heading.waitForExistence(timeout: 5))
    XCTAssertEqual(heading.label, title)
    XCTAssertTrue(app.buttons["community.save"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["community.select"].exists)
    XCTAssertFalse(app.buttons["community.review.apply"].exists)
  }
}
