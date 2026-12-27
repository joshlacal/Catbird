import XCTest

/// Runs against the offline social fixture. The upload test stops at the form.
@MainActor
final class BluemojiUITests: XCTestCase {
  func testPublicFeedAndQuotedStickerRender() {
    let app = open("stickerFeed")
    let images = app.images.matching(identifier: "feed-bluemoji-sticker")
    XCTAssertTrue(images.element(boundBy: 1).waitForExistence(timeout: 25))
    XCTAssertEqual(images.element(boundBy: 0).label, "Waving hand")
    XCTAssertEqual(images.element(boundBy: 1).label, "Rocket launch")
    capture(app, "Bluemoji__feed")
  }

  func testSearchAndSelectInlineOnlyItem() {
    let app = open("bluemoji")
    XCTAssertTrue(app.buttons["bluemoji-item-:wave:"].waitForExistence(timeout: 30))
    capture(app, "Bluemoji__explore")
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("sprout")
    XCTAssertTrue(app.buttons["bluemoji-item-:wave:"].waitForNonExistence(timeout: 5))
    tap(app, "bluemoji-item-:sprout:")
    XCTAssertTrue(app.buttons["bluemoji-insert"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["bluemoji-add-sticker"].exists)
    capture(app, "Bluemoji__search")
  }

  func testEncryptedChatKeepsTheDraftWhenRemovingAStagedSticker() {
    let app = open("chatComposer")
    tap(app, "Add attachment")
    tap(app, "chat.composer.keyboardMenu-bluemoji")
    tap(app, "bluemoji-item-:wave:")
    XCTAssertFalse(app.buttons["bluemoji-insert"].exists)
    tap(app, "bluemoji-add-image")
    let remove = app.buttons["Remove attachment"]
    XCTAssertTrue(remove.waitForExistence(timeout: 15))
    capture(app, "Bluemoji__chat")
    remove.tap()
    XCTAssertTrue(remove.waitForNonExistence(timeout: 8))
    XCTAssertEqual(app.textViews["chat.composer.textInput"].value as? String, "Look what I found")
  }

  func testAnimatedEmojiExplainsWhichFrameWillBeAttached() {
    let app = open("chatComposer")
    tap(app, "Add attachment")
    tap(app, "chat.composer.keyboardMenu-bluemoji")
    tap(app, "bluemoji-item-:bubble:")
    let notice = app.staticTexts["bluemoji-still-notice"]
    XCTAssertTrue(notice.waitForExistence(timeout: 10))
    XCTAssertEqual(notice.label, "Only the first frame will be added.")
    capture(app, "Bluemoji__still")
    tap(app, "bluemoji-add-image")
    XCTAssertTrue(app.buttons["Remove attachment"].waitForExistence(timeout: 15))
    XCTAssertEqual(app.textViews["chat.composer.textInput"].value as? String, "Look what I found")
    capture(app, "Bluemoji__stillStaged")
  }

  func testStickerFilterDoesNotLoseTheUnderlyingPage() {
    let app = open("bluemoji")
    let inline = app.buttons["bluemoji-item-:sprout:"]
    XCTAssertTrue(inline.waitForExistence(timeout: 20))
    let smile = app.buttons["bluemoji-item-:smile:"]
    XCTAssertEqual(smile.value as? String, "Emoji and sticker")
    tap(app, "bluemoji-filter-stickers")
    XCTAssertTrue(inline.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["bluemoji-item-:wave:"].exists)
    XCTAssertEqual(smile.value as? String, "Sticker")
    capture(app, "Bluemoji__stickerGrid")
    tap(app, "bluemoji-filter-stickers")
    XCTAssertTrue(inline.waitForExistence(timeout: 5))
    XCTAssertEqual(smile.value as? String, "Emoji and sticker")
  }

  func testStickerSearchCanContinuePastAnInlineOnlyPage() {
    let app = open("bluemoji")
    tap(app, "bluemoji-filter-stickers")
    let field = app.searchFields.firstMatch
    field.tap()
    field.typeText("garden")
    XCTAssertTrue(app.buttons["bluemoji-next-page"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.staticTexts["No stickers here"].exists)
    tap(app, "bluemoji-next-page")
    XCTAssertTrue(app.buttons["bluemoji-item-:cactus:"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["bluemoji-item-:sprout:"].exists)
    XCTAssertFalse(app.buttons["bluemoji-next-page"].exists)
  }

  func testClearingLargeTextPreviewKeepsTheSecondPage() {
    let app = open("bluemoji", largeText: true)
    tap(app, "bluemoji-filter-stickers")
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText("garden")
    tap(app, "bluemoji-next-page")
    let cactus = app.buttons["bluemoji-item-:cactus:"]
    XCTAssertTrue(cactus.waitForExistence(timeout: 10))
    cactus.tap()
    XCTAssertTrue(app.buttons["bluemoji-add-sticker"].waitForExistence(timeout: 10))
    XCTAssertFalse(cactus.exists)
    tap(app, "Clear selection")
    XCTAssertTrue(cactus.waitForExistence(timeout: 5))
    XCTAssertTrue(cactus.isHittable)
    XCTAssertEqual(field.value as? String, "garden")
    XCTAssertFalse(app.buttons["bluemoji-next-page"].exists)
    XCTAssertFalse(app.buttons["bluemoji-item-:sprout:"].exists)
    capture(app, "Bluemoji__restored")
    cactus.tap()
    XCTAssertTrue(app.buttons["bluemoji-add-sticker"].waitForExistence(timeout: 10))
    field.tap()
    let clear = field.buttons.firstMatch
    XCTAssertTrue(clear.waitForExistence(timeout: 5))
    clear.tap()
    XCTAssertTrue(app.buttons["bluemoji-item-:wave:"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["bluemoji-add-sticker"].exists)
    XCTAssertFalse(app.buttons["Clear selection"].exists)
  }

  func testPublicUploadIsSeparateFromAddingToADraft() {
    let app = open("chatImage")
    tap(app, "My Bluemoji")
    XCTAssertTrue(app.staticTexts["No Bluemoji yet"].waitForExistence(timeout: 10))
    capture(app, "Bluemoji__empty")
    tap(app, "bluemoji-create")
    XCTAssertTrue(app.buttons["bluemoji-choose-image"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["bluemoji-choose-file"].exists)
    XCTAssertTrue(app.textViews["bluemoji-new-alt"].exists)
    let publish = app.buttons["bluemoji-publish"]
    XCTAssertTrue(publish.exists)
    XCTAssertFalse(publish.isEnabled)
    capture(app, "Bluemoji__upload")
  }

  func testCancelKeepsChangesUntilDiscardIsConfirmed() {
    let app = open("chatImage")
    tap(app, "bluemoji-create")
    let field = app.textViews["bluemoji-new-alt"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    let description = "A blue bird on a frosty branch.\nIts feathers are ruffled by the wind."
    field.tap()
    field.typeText(description)
    tap(app, "bluemoji-cancel-creation")
    let prompt = app.alerts["Discard this Bluemoji?"]
    XCTAssertTrue(prompt.waitForExistence(timeout: 10))
    XCTAssertTrue(prompt.buttons["Keep Editing"].isHittable)
    XCTAssertTrue(prompt.buttons["Discard Bluemoji"].isHittable)
    capture(app, "Bluemoji__discard")
    tap(app, "Keep Editing")
    XCTAssertTrue(prompt.waitForNonExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, description)
    XCTAssertFalse(app.buttons["bluemoji-publish"].isEnabled)
    tap(app, "bluemoji-cancel-creation")
    tap(app, "Discard Bluemoji")
    XCTAssertTrue(field.waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.buttons["bluemoji-create"].waitForExistence(timeout: 10))
  }

  func testHiddenPreviewAddressCanBeAddedBack() throws {
    let app = open("linkPreview")
    let editor = app.textViews.firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 20))
    let original = try XCTUnwrap(editor.value as? String)
    XCTAssertTrue(original.contains("https://example.org/walk"))
    let hide = app.buttons["composer-hide-link"]
    XCTAssertTrue(hide.wait(for: \.isHittable, toEqual: true, timeout: 10))
    tap(app, "composer-hide-link")
    XCTAssertTrue(app.buttons["composer-add-link"].wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertEqual(editor.value as? String, "Birds by the river")
    XCTAssertTrue(app.buttons["Remove Link Preview"].exists)
    capture(app, "Bluemoji__hidden-url")
    tap(app, "composer-add-link")
    XCTAssertTrue(app.buttons["composer-hide-link"].waitForExistence(timeout: 10))
    XCTAssertEqual(editor.value as? String, original)
    capture(app, "Bluemoji__restored-url")
    editor.typeText("!")
    XCTAssertEqual(editor.value as? String, original + "!")
  }

  func testInsertAtTheCaretAndKeepTyping() throws {
    let app = open("composer")
    let editor = app.textViews.firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 20))
    let draft = try XCTUnwrap(editor.value as? String)
    XCTAssertTrue(draft.contains("Hello!"))
    editor.tap()
    tap(app, "composer-attachments-menu")
    tap(app, "composer-keyboard-menu-bluemoji")
    tap(app, "bluemoji-item-:sprout:")
    tap(app, "bluemoji-insert")
    XCTAssertTrue(app.buttons["bluemoji-insert"].waitForNonExistence(timeout: 10))
    let inserted = try XCTUnwrap(editor.value as? String)
    XCTAssertEqual(inserted.replacingOccurrences(of: ":sprout:", with: ""), draft)
    XCTAssertTrue(inserted.contains(":sprout:"))
    editor.typeText("!")
    XCTAssertEqual(editor.value as? String, inserted.replacingOccurrences(of: ":sprout:", with: ":sprout:!"))
    XCTAssertTrue(app.staticTexts["Public post"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["composer.audiencePicker"].exists)
    capture(app, "Bluemoji__inline")
  }

}

extension BluemojiUITests {
  func testStickerFailureKeepsInlineAvailableUntilStickerPreviewSucceeds() {
    let app = open("composer", failFirstSticker: true)
    tap(app, "composer-attachments-menu")
    tap(app, "composer-keyboard-menu-bluemoji")
    tap(app, "bluemoji-item-:wave:")
    let sticker = app.buttons["bluemoji-add-sticker"]
    XCTAssertTrue(sticker.waitForExistence(timeout: 10))
    XCTAssertTrue(sticker.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    tap(app, "bluemoji-item-:smile:")
    let retry = app.buttons["bluemoji-retry-sticker"]
    XCTAssertTrue(retry.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["bluemoji-insert"].isEnabled)
    XCTAssertFalse(sticker.exists)
    capture(app, "Bluemoji__retry")
    retry.tap()
    XCTAssertTrue(sticker.waitForExistence(timeout: 10))
    XCTAssertTrue(sticker.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    XCTAssertFalse(retry.exists)
    sticker.tap()
    XCTAssertTrue(app.buttons["bluemoji-remove-sticker"].waitForExistence(timeout: 10))
  }

  func testTappingSameChatTileRetriesItsFailedPreview() {
    let app = open("chatComposer", failFirstSticker: true)
    tap(app, "Add attachment")
    tap(app, "chat.composer.keyboardMenu-bluemoji")
    tap(app, "bluemoji-item-:smile:")
    let retry = app.buttons["bluemoji-retry-image"]
    XCTAssertTrue(retry.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["bluemoji-add-image"].exists)
    capture(app, "Bluemoji__retryChat")
    tap(app, "bluemoji-item-:smile:")
    XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
    tap(app, "bluemoji-add-image")
    XCTAssertTrue(app.buttons["Remove attachment"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.textViews["chat.composer.textInput"].value as? String, "Look what I found")
  }

  func testDifferentInlineAndStickerPreviews() {
    let app = open("composer")
    tap(app, "composer-attachments-menu")
    tap(app, "composer-keyboard-menu-bluemoji")
    tap(app, "bluemoji-item-:smile:")
    let sticker = app.buttons["bluemoji-add-sticker"]
    XCTAssertTrue(sticker.waitForExistence(timeout: 10))
    XCTAssertTrue(sticker.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    let emoji = app.buttons["bluemoji-insert"]
    XCTAssertTrue(emoji.isHittable && sticker.isHittable)
    XCTAssertFalse(emoji.frame.intersects(sticker.frame))
    capture(app, "Bluemoji__both")
    tap(app, "bluemoji-add-sticker")
    XCTAssertTrue(app.buttons["bluemoji-remove-sticker"].waitForExistence(timeout: 10))
    capture(app, "Bluemoji__party")
    tap(app, "composer-attachments-menu")
    tap(app, "composer-keyboard-menu-bluemoji")
    tap(app, "bluemoji-item-:smile:")
    XCTAssertTrue(app.staticTexts["Remove the current attachment to add a sticker."].waitForExistence(timeout: 10))
    XCTAssertTrue(emoji.isHittable)
    XCTAssertFalse(sticker.exists)
    capture(app, "Bluemoji__inlineOnly")
  }

  func testStickerInComposerCanBeRemoved() {
    let app = open("composer")
    let audience = app.buttons["composer.audiencePicker"]
    XCTAssertTrue(audience.waitForExistence(timeout: 20))
    tap(app, "composer-attachments-menu")
    tap(app, "composer-keyboard-menu-bluemoji")
    tap(app, "bluemoji-item-:wave:")
    XCTAssertTrue(app.buttons["bluemoji-insert"].waitForExistence(timeout: 5))
    capture(app, "Bluemoji__selection")
    tap(app, "bluemoji-add-sticker")
    XCTAssertTrue(app.buttons["bluemoji-remove-sticker"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Public post"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Remove Bluemoji and stickers to choose a Circle."].exists)
    XCTAssertFalse(audience.exists)
    capture(app, "Bluemoji__composer")
    tap(app, "composer-attachments-menu")
    tap(app, "composer-keyboard-menu-bluemoji")
    tap(app, "bluemoji-item-:rocket:")
    XCTAssertTrue(app.buttons["bluemoji-insert"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["bluemoji-add-sticker"].exists)
    XCTAssertTrue(app.staticTexts["Remove the current attachment to add a sticker."].exists)
    capture(app, "Bluemoji__protected")
    tap(app, "bluemoji-cancel")
    tap(app, "bluemoji-remove-sticker")
    XCTAssertTrue(app.buttons["bluemoji-remove-sticker"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(audience.waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Public post"].exists)
    capture(app, "Bluemoji__audience")
  }

  func testStoryStickerIsAnUndoableLayer() {
    let app = open("story")
    tap(app, "story.tool.sticker")
    tap(app, "bluemoji-item-:wave:")
    XCTAssertFalse(app.buttons["bluemoji-insert"].exists)
    tap(app, "bluemoji-add-image")
    XCTAssertTrue(app.buttons["story.layer.delete"].waitForExistence(timeout: 10))
    capture(app, "Bluemoji__story")
    tap(app, "story.undo")
    XCTAssertTrue(app.buttons["story.tool.sticker"].waitForExistence(timeout: 10))
  }

  func testLargeTextSelectionRemainsReachable() {
    let app = open("bluemoji", largeText: true)
    tap(app, "bluemoji-item-:wave:")
    let sticker = app.buttons["bluemoji-add-sticker"]
    XCTAssertTrue(sticker.waitForExistence(timeout: 10))
    XCTAssertTrue(sticker.isHittable)
    XCTAssertTrue(app.buttons["bluemoji-insert"].isHittable)
    // Accessibility sizes switch to a dedicated preview. A regular-sized
    // sheet can pass both hit tests above while still showing the results.
    XCTAssertFalse(app.buttons["bluemoji-filter-stickers"].exists)
    XCTAssertGreaterThanOrEqual(sticker.frame.height, 44)
    capture(app, "Bluemoji__large")
    tap(app, "Clear selection")
    XCTAssertTrue(app.buttons["bluemoji-filter-stickers"].waitForExistence(timeout: 10))
  }
}

extension BluemojiUITests {
  fileprivate func open(_ surface: String, largeText: Bool = false, failFirstSticker: Bool = false) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--social-actions-ui-fixture", "-AppleLanguages", "(en)"]
    if failFirstSticker { app.launchArguments.append("--bluemoji-fail-first-sticker") }
    if surface == "composer" { app.launchArguments.append("--social-fixture-circles") }
    if largeText {
      app.launchArguments += [
        "--social-large-text", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"
      ]
    }
    app.launchEnvironment["CATBIRD_POST_PREVIEW"] = surface
    app.launch()
    return app
  }

  fileprivate func capture(_ app: XCUIApplication, _ name: String) {
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = name
    image.lifetime = .keepAlways
    add(image)
  }

  fileprivate func tap(_ app: XCUIApplication, _ identifier: String) {
    let button = app.buttons[identifier].firstMatch
    XCTAssertTrue(button.waitForExistence(timeout: 20), "Missing \(identifier)")
    XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 10), "Disabled \(identifier)")
    button.tap()
  }
}
