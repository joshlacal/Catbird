import XCTest

/// Opens an encrypted Circle in each state its member list can be in. Offline:
/// the in-memory fixture supplies the list, the server and the keys.
final class CircleMemberListUITests: XCTestCase {
  private var app = XCUIApplication()

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  @MainActor
  func testSettledListAndHistorySwitch() throws {
    openCloseFriendsManagement(members: "settled")
    let history = app.switches["New members can see earlier posts"]
    XCTAssertTrue(history.waitForExistence(timeout: 8))
    XCTAssertFalse(element("circleManagement.confirmNeeded").exists)
    capture("settled")
  }

  @MainActor
  func testAccountTheOwnerDidNotAdd() throws {
    openCloseFriendsManagement(members: "not-added")
    XCTAssertTrue(app.staticTexts["Not added by you"].waitForExistence(timeout: 8))
    capture("not-added")

    app.buttons["Remove from server list"].tap()
    XCTAssertTrue(app.staticTexts["Not added by you"].waitForNonExistence(timeout: 8))
  }

  @MainActor
  func testAddingBackSomeoneRemovedEarlier() throws {
    openCloseFriendsManagement(members: "relisted")
    let addBack = app.buttons["Add back"]
    XCTAssertTrue(addBack.waitForExistence(timeout: 8))
    capture("relisted")

    addBack.tap()
    let missedPosts = app.switches["circleManagement.includeMissedPosts"]
    XCTAssertTrue(missedPosts.waitForExistence(timeout: 8))
    XCTAssertEqual(missedPosts.value as? String, "0")
    capture("add-back")

    app.navigationBars["Add Members"].buttons["Add"].tap()
    XCTAssertTrue(app.staticTexts["Not added by you"].waitForNonExistence(timeout: 8))
  }

  @MainActor
  func testMissingMemberIsRestored() throws {
    openCloseFriendsManagement(members: "missing")
    let restore = app.buttons["Restore"]
    XCTAssertTrue(restore.waitForExistence(timeout: 8))
    capture("missing")

    restore.tap()
    XCTAssertTrue(restore.waitForNonExistence(timeout: 8))
  }

  @MainActor
  func testUnrecordedKeyIsReplaced() throws {
    openCloseFriendsManagement(members: "rekey")
    let rekey = app.buttons["Re-key now"]
    XCTAssertTrue(rekey.waitForExistence(timeout: 8))
    capture("rekey")

    rekey.tap()
    XCTAssertTrue(rekey.waitForNonExistence(timeout: 8))
  }

  @MainActor
  func testUnverifiableList() throws {
    openCloseFriendsManagement(members: "unverifiable")
    XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 8))
    capture("unverifiable")

    // Larger text pushes this row below the fold of the lazy list.
    let addMembers = app.buttons["Add Members"]
    for _ in 0..<4 where !addMembers.exists { app.swipeUp() }
    XCTAssertFalse(addMembers.isEnabled)
  }

  @MainActor
  func testConfirmingARestoredList() throws {
    openCloseFriendsManagement(members: "confirm-restored")
    let confirm = app.navigationBars["Members"].buttons["Confirm"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 8))
    capture("confirm-restored")

    app.navigationBars["Members"].buttons["Cancel"].tap()
    XCTAssertTrue(element("circleManagement.confirmNeeded").waitForExistence(timeout: 8))
    capture("confirm-needed")

    app.buttons["Check list"].tap()
    XCTAssertTrue(confirm.waitForExistence(timeout: 8))
    confirm.tap()
    XCTAssertTrue(element("circleManagement.confirmNeeded").waitForNonExistence(timeout: 8))
  }

  @MainActor
  func testConfirmingWithoutASavedList() throws {
    openCloseFriendsManagement(members: "confirm-no-list")
    XCTAssertTrue(app.navigationBars["Members"].buttons["Confirm"].waitForExistence(timeout: 8))
    capture("confirm-no-list")
  }

  @MainActor
  func testUnconfirmedCircleCannotBePostedTo() throws {
    launch(members: "confirm-restored")
    let compose = app.buttons["compose.fab"]
    XCTAssertTrue(compose.waitForExistence(timeout: 10))
    compose.tap()
    let picker = app.buttons["composer.audiencePicker"]
    XCTAssertTrue(picker.waitForExistence(timeout: 8))
    picker.tap()
    let closeFriends = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Close Friends'")).firstMatch
    XCTAssertTrue(closeFriends.waitForExistence(timeout: 8))
    XCTAssertFalse(closeFriends.isEnabled)
    capture("posting-picker")
  }

  // MARK: - Helpers

  @MainActor
  private func launch(members: String) {
    app = XCUIApplication()
    app.launchArguments = [
      "--e2e-mode", "--run-id=circle-member-list", "--enable-circles", "--circles-server-capable",
      "--e2e-fixture-account", "--e2e-encrypted-circles", "--e2e-circle-members", members
    ]
    app.launch()
  }

  @MainActor
  private func openCloseFriendsManagement(members: String) {
    launch(members: members)
    let feedSelector = app.buttons["Feed selector"]
    XCTAssertTrue(feedSelector.waitForExistence(timeout: 15))
    feedSelector.tap()
    let circles = app.buttons["Circles"]
    XCTAssertTrue(circles.waitForExistence(timeout: 8))
    circles.tap()
    let closeFriends = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Close Friends'")).firstMatch
    XCTAssertTrue(closeFriends.waitForExistence(timeout: 8))
    // The strip scrolls sideways once larger text pushes this chip off screen.
    for _ in 0..<4 where !app.windows.firstMatch.frame.contains(closeFriends.frame) {
      let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
      let width = app.windows.firstMatch.frame.width
      let start = origin.withOffset(CGVector(dx: width * 0.7, dy: closeFriends.frame.midY))
      let end = origin.withOffset(CGVector(dx: width * 0.3, dy: closeFriends.frame.midY))
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
    }
    closeFriends.tap()
    let actions = app.navigationBars.buttons["Circle actions and settings"]
    XCTAssertTrue(actions.waitForExistence(timeout: 8))
    actions.tap()
    let settings = app.buttons["Circle Settings & Members"]
    XCTAssertTrue(settings.waitForExistence(timeout: 8))
    settings.tap()
  }

  @MainActor
  private func element(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: identifier).firstMatch
  }

  @MainActor
  private func capture(_ name: String) {
    RunLoop.current.run(until: Date().addingTimeInterval(1))
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
