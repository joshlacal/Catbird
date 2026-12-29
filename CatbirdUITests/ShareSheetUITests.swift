import XCTest

@MainActor
final class ShareSheetUITests: SocialActionsUITestCase {
  func testTapOpensChatsAndSendsInPlace() {
    let app = launch()
    app.buttons["shareButton"].tap()
    let maya = app.buttons["Maya Okafor, encrypted chat"]
    XCTAssertTrue(maya.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["copyPostLink"].exists)
    XCTAssertTrue(app.buttons["morePostSharing"].exists)
    XCTAssertFalse(app.buttons["postShareSend"].exists)
    attach(app, name: "share-sheet")
    maya.tap()
    let send = app.buttons["postShareSend"]
    XCTAssertTrue(send.waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Sent to Maya Okafor"].exists, "Picking a chat must not send")
    attach(app, name: "share-sheet-selected")
    send.tap()
    XCTAssertTrue(app.staticTexts["Sent to Maya Okafor"].waitForExistence(timeout: 5))
    XCTAssertTrue(send.waitForNonExistence(timeout: 5))
  }

  func testMixedRecipientsUpdatePrivacyNoticeAndDeliveryCount() {
    let app = launch()
    app.buttons["shareButton"].tap()
    let maya = app.buttons["Maya Okafor, encrypted chat"]
    let theo = app.buttons["Theo Lindqvist"]
    let send = app.buttons["postShareSend"]
    let notice = app.descendants(matching: .any)["postShareMixedPrivacy"].firstMatch
    XCTAssertTrue(maya.waitForExistence(timeout: 5))
    maya.tap()
    XCTAssertTrue(send.waitForExistence(timeout: 5))
    XCTAssertFalse(notice.exists)
    theo.tap()
    XCTAssertTrue(notice.waitForExistence(timeout: 5))
    XCTAssertEqual(send.label, "Send to 2 chats")
    attach(app, name: "share-sheet-mixed-recipients")

    app.buttons["Remove Theo Lindqvist"].tap()
    XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
    XCTAssertEqual(send.label, "Send to Maya Okafor, encrypted chat")
    theo.tap()
    XCTAssertTrue(notice.waitForExistence(timeout: 5))
    send.tap()
    XCTAssertTrue(app.staticTexts["Sent to 2 chats"].waitForExistence(timeout: 5))
    XCTAssertTrue(send.waitForNonExistence(timeout: 5))
  }

  func testFailedSendKeepsTheMessageAndCanBeRetried() {
    let app = launch()
    app.buttons["shareButton"].tap()
    let theo = app.buttons["Theo Lindqvist"]
    XCTAssertTrue(theo.waitForExistence(timeout: 5))
    theo.tap()
    let note = app.textFields["postShareNote"]
    XCTAssertTrue(note.waitForExistence(timeout: 5))
    note.tap()
    note.typeText("fail")
    app.buttons["postShareSend"].tap()
    XCTAssertTrue(
      app.descendants(matching: .any)["postShareError"].firstMatch.waitForExistence(timeout: 5))
    attach(app, name: "share-sheet-failed")
    XCTAssertEqual(note.value as? String, "fail")
    note.tap()
    note.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
    app.buttons["postShareSend"].tap()
    XCTAssertTrue(app.staticTexts["Sent to Theo Lindqvist"].waitForExistence(timeout: 5))
  }

  func testSearchFindsSomeoneNew() {
    let app = launch()
    app.buttons["shareButton"].tap()
    let search = app.textFields["Search chats and people"]
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("river")
    let river = app.buttons["River"]
    XCTAssertTrue(river.waitForExistence(timeout: 5))
    attach(app, name: "share-sheet-search")
    river.tap()
    app.buttons["postShareSend"].tap()
    XCTAssertTrue(app.staticTexts["Sent to River"].waitForExistence(timeout: 5))
  }

  func testEncryptedChatsOpenOnlyWhenAsked() {
    let app = launch(extraArguments: ["--share-encrypted-closed"])
    app.buttons["shareButton"].tap()
    let open = app.buttons["postShareShowEncrypted"]
    XCTAssertTrue(open.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Maya Okafor, encrypted chat"].exists)
    attach(app, name: "share-sheet-encrypted-closed")
    open.tap()
    XCTAssertTrue(app.buttons["Maya Okafor, encrypted chat"].waitForExistence(timeout: 5))
  }

  func testSearchShowsEncryptedUnlockAndLoadsInPlace() {
    let app = launch(extraArguments: ["--share-encrypted-closed"])
    app.buttons["shareButton"].tap()
    let search = app.textFields["Search chats and people"]
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("birders")

    let open = app.buttons["postShareShowEncrypted"]
    XCTAssertTrue(open.waitForExistence(timeout: 5))
    let blueskyHeader = app.staticTexts
      .matching(NSPredicate(format: "label CONTAINS %@", "New Bluesky chat"))
      .firstMatch
    XCTAssertTrue(blueskyHeader.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Saturday Birders, encrypted chat"].exists)
    attach(app, name: "share-sheet-search-encrypted-closed")

    open.tap()
    XCTAssertTrue(app.buttons["Saturday Birders, encrypted chat"].waitForExistence(timeout: 5))
    XCTAssertTrue(open.waitForNonExistence(timeout: 5))
    XCTAssertEqual(search.value as? String, "birders")
    attach(app, name: "share-sheet-search-encrypted-unlocked")
  }

  func testShareSheetWithNoChats() {
    let app = launch(extraArguments: ["--share-no-chats"])
    app.buttons["shareButton"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["postShareEmpty"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["copyPostLink"].isHittable)
    attach(app, name: "share-sheet-empty")
  }

  func testBlueskyChatsThatFailedToLoadCanBeReloaded() {
    let app = launch(extraArguments: ["--share-chats-failed"])
    app.buttons["shareButton"].tap()
    let reload = app.buttons["postShareReload"]
    XCTAssertTrue(reload.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Maya Okafor, encrypted chat"].exists)
    attach(app, name: "share-sheet-chats-failed")
    reload.tap()
    XCTAssertTrue(app.buttons["Theo Lindqvist"].waitForExistence(timeout: 5))
    XCTAssertFalse(reload.exists)
  }

  func testCopyLinkFromTheSheetAndFromTouchAndHold() {
    let app = launch()
    let link = app.staticTexts["https://bsky.app/profile/river.test/post/3socialfixture"]
    app.buttons["shareButton"].tap()
    let copy = app.buttons["copyPostLink"]
    XCTAssertTrue(copy.waitForExistence(timeout: 5))
    copy.tap()
    XCTAssertTrue(link.waitForExistence(timeout: 5))
    app.buttons["shareButton"].press(forDuration: 1)
    XCTAssertTrue(app.buttons["copyPostLink"].waitForExistence(timeout: 5))
    attach(app, name: "share-touch-and-hold")
    app.buttons["copyPostLink"].tap()
    XCTAssertTrue(link.waitForExistence(timeout: 5))
  }

  func testNativeMoreCanBeCancelled() {
    let app = launch()
    app.buttons["shareButton"].press(forDuration: 1)
    let more = app.buttons["morePostSharing"]
    XCTAssertTrue(more.waitForExistence(timeout: 5))
    more.tap()
    // The system share service loads its controls after dimming the presenting view.
    let close = app.buttons["Close"].firstMatch
    let ready = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in close.exists && close.isHittable }, object: close)
    guard XCTWaiter.wait(for: [ready], timeout: 20) == .completed else {
      attach(app, name: "native-sharing-not-ready")
      return XCTFail("The native share sheet did not present a usable Close button")
    }
    attach(app, name: "native-sharing")
    close.tap()
    XCTAssertTrue(close.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["shareButton"].wait(for: \.isHittable, toEqual: true, timeout: 5))
  }

  func testShareSheetAtLargeText() {
    // The sheet follows the system text size, not the size the fixture sets on its own content.
    let app = launch(contentSizeCategory: "UICTContentSizeCategoryAccessibilityXL")
    app.buttons["shareButton"].tap()
    let maya = app.buttons["Maya Okafor, encrypted chat"]
    let theo = app.buttons["Theo Lindqvist"]
    XCTAssertTrue(maya.waitForExistence(timeout: 5))
    XCTAssertGreaterThanOrEqual(theo.frame.minY, maya.frame.maxY - 1, "Chats are one per row at large text")
    XCTAssertGreaterThan(maya.frame.width, app.frame.width / 2)
    attach(app, name: "share-sheet-large-text")
    maya.tap()
    XCTAssertTrue(app.buttons["postShareSend"].waitForExistence(timeout: 5))
    attach(app, name: "share-sheet-large-text-selected")
    app.buttons["postShareSend"].tap()
    XCTAssertTrue(app.staticTexts["Sent to Maya Okafor"].waitForExistence(timeout: 5))
  }
}
