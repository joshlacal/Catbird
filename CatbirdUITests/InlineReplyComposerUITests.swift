import XCTest

/// Staged native journeys; these must run against the combined inline composer.
@MainActor
final class InlineReplyComposerUITests: XCTestCase {
  private var launchedApp: XCUIApplication?

  override func setUpWithError() throws {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation != .portrait {
      XCUIDevice.shared.orientation = .portrait
    }
  }

  override func tearDownWithError() throws {
    if let app = launchedApp {
      if app.state != .notRunning {
        app.terminate()
      }
      launchedApp = nil
    }
    if XCUIDevice.shared.orientation != .portrait {
      XCUIDevice.shared.orientation = .portrait
    }
  }

  func testPastingAnImageAttachesItToTheReplyWithoutAPlaceholder() throws {
    let app = launch(pasteImage: true)
    let editor = try readyEditor(app)
    editor.typeText("Testing image paste")
    let updated = try waitProbe(app) { ($0["draftImageCount"] as? Int) == 1 }
    XCTAssertEqual(updated["text"] as? String, "Testing image paste")
    XCTAssertEqual(updated["draftText"] as? String, "Testing image paste")
    XCTAssertEqual(updated["parentURI"] as? String, sourceURI)
    try assertAttachedImagePreviewAboveKeyboard(app, screenshotName: "inline-reply-18-pasted-image-short-reply")
  }

  func testPastingAnImageBelowMultilineReplyScrollsPreviewAboveKeyboard() throws {
    let app = launch(pasteImage: true)
    let editor = try readyEditor(app)
    let lines = (1...7).map { "Reply line \($0) with enough text to push attachments down." }.joined(separator: "\n")
    editor.typeText(lines + "\nTesting image paste")
    let updated = try waitProbe(app) { ($0["draftImageCount"] as? Int) == 1 }
    XCTAssertEqual(updated["parentURI"] as? String, sourceURI)
    try assertAttachedImagePreviewAboveKeyboard(app, screenshotName: "inline-reply-19-pasted-image-multiline-reply")
  }

  func testPhotoControlsWithLargeText() throws {
    let app = launch(accessibilityLarge: true, pasteImage: true)
    let editor = try readyEditor(app)
    editor.typeText("Testing image paste")
    let state = try waitProbe(app) { ($0["draftImageCount"] as? Int) == 1 }
    XCTAssertEqual(state["systemCategory"] as? String, "UICTContentSizeCategoryAccessibilityL")
    XCTAssertEqual(state["draftText"] as? String, "Testing image paste")
    try assertAttachedImagePreviewAboveKeyboard(app, screenshotName: "inline-reply-20-pasted-image-large-text")
  }

  private func assertAttachedImagePreviewAboveKeyboard(_ app: XCUIApplication, screenshotName: String) throws {
    let removeButton = app.buttons["Remove Image"].firstMatch
    let addAltButton = app.buttons["Add description"].firstMatch
    XCTAssertTrue(removeButton.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertTrue(addAltButton.waitForExistence(timeout: 8), app.debugDescription)
    try capture(app, screenshotName)

    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.exists, "Software keyboard must stay visible while verifying preview placement")
    let afterScroll = try probe(app)
    XCTAssertEqual(afterScroll["focused"] as? Bool, true, "Reply editor must keep keyboard focus after attachment scroll")
    let region = try XCTUnwrap(unobscuredReadingRegion(app),
                               "Unobscured reading region above accessory bar and keyboard must exist")
    XCTAssertGreaterThanOrEqual(removeButton.frame.minY, region.minY - 1,
                                "Image preview top (\(removeButton.frame)) was scrolled above the reading region (\(region))")
    XCTAssertLessThanOrEqual(addAltButton.frame.maxY, region.maxY + 1,
                             "Image preview bottom (\(addAltButton.frame)) landed behind accessory bar/keyboard (region \(region), keyboard \(keyboard.frame))")
    XCTAssertLessThanOrEqual(addAltButton.frame.maxY, keyboard.frame.minY + 1,
                             "Image preview bottom (\(addAltButton.frame)) landed below keyboard top (\(keyboard.frame.minY))")
    XCTAssertTrue(removeButton.isHittable, "Remove Image control on preview must be hittable above the keyboard")
    XCTAssertTrue(addAltButton.isHittable, "Add description control on preview must be hittable above the keyboard")
    let editButton = app.buttons["Edit Image"].firstMatch
    XCTAssertTrue(editButton.isHittable)
    var controls: [CGRect] = []
    for control in [editButton, removeButton, addAltButton] {
      let frame = control.frame
      XCTAssertGreaterThanOrEqual(frame.width, 44, control.label)
      XCTAssertGreaterThanOrEqual(frame.height, 44, control.label)
      for previous in controls {
        let overlap = previous.intersection(frame)
        XCTAssertTrue(overlap.isEmpty, "Overlapping target for \(control.label)")
      }
      controls.append(frame)
    }
  }

  func testLongInlineSourceKeepsEditorAcrossScrollAndRotation() throws {
    let app = launch()
    let editor = try readyEditor(app)
    let initial = try probe(app)
    XCTAssertNotEqual(initial["claim"] as? String, "none")
    XCTAssertEqual(initial["parentURI"] as? String, sourceURI)
    XCTAssertEqual(initial["sourceStartVisible"] as? Bool, false,
                   "The long reply must initially show its editor, rather than the source top")
    try capture(app, "inline-reply-01-initial-editor-keyboard")
    editor.typeText("A typed reply survives reading its original source.")
    let before = try waitProbe(app) { ($0["text"] as? String) == "A typed reply survives reading its original source." }
    assertToolbar(app)
    try capture(app, "inline-reply-02-typed-reply-toolbar")

    let scroll = app.scrollViews["reply-composer-scroll"]
    XCTAssertTrue(scroll.exists)
    try scrollUntil(app, in: scroll, down: true, key: "sourceStartVisible")
    try capture(app, "inline-reply-03-full-source-start")
    try scrollUntil(app, in: scroll, down: false, key: "sourceEndVisible")
    try capture(app, "inline-reply-04-full-source-end")
    try returnToEditor(app, scroll: scroll, step: "after-source")
    try assertSameEditor(app, before: before)
    try capture(app, "inline-reply-05-source-return-editor-selection")

    XCUIDevice.shared.orientation = .landscapeLeft
    try waitOrientation(app, landscape: true)
    try returnToEditor(app, scroll: scroll, step: "landscape")
    try assertSameEditor(app, before: before)
    XCTAssertTrue(app.buttons["composer-close"].isHittable)
    XCTAssertTrue(app.buttons["composer-drafts"].isHittable)
    try capture(app, "inline-reply-06-landscape-editor-selection")
    XCUIDevice.shared.orientation = .portrait
    try waitOrientation(app, landscape: false)
    try returnToEditor(app, scroll: scroll, step: "portrait-again")
    try assertSameEditor(app, before: before)
    try capture(app, "inline-reply-07-portrait-return-editor-selection")
  }

  func testAccessibilityLargeHasSeparateToolbarAndReachableThreadAdd() throws {
    let app = launch(accessibilityLarge: true)
    let editor = try readyEditor(app)
    let metrics = try probe(app)
    XCTAssertEqual(metrics["systemCategory"] as? String, "UICTContentSizeCategoryAccessibilityL",
                   "This journey requires the actual native Accessibility Large category")
    XCTAssertEqual(metrics["fontCategory"] as? String, "accessibilityLarge")
    assertToolbar(app)
    let add = app.buttons["composer-add-thread-post"]
    XCTAssertTrue(add.isHittable)
    XCTAssertGreaterThanOrEqual(add.frame.width, 44)
    XCTAssertGreaterThanOrEqual(add.frame.height, 44)
    XCTAssertLessThanOrEqual(add.frame.maxY, app.keyboards.firstMatch.frame.minY + 2)
    editor.typeText("First reply entry at Accessibility Large.")
    try capture(app, "inline-reply-08-accessibility-large-toolbar-thread-add")
    add.tap()
    let threadEditor = try readyEditor(app)
    threadEditor.typeText("Second local thread entry.")
    _ = try waitProbe(app) { ($0["text"] as? String) == "Second local thread entry." }
    try capture(app, "inline-reply-09-accessibility-large-second-thread-entry")
  }

  func testWhitespaceDismissClearsReplyReferenceBeforeNewPost() throws {
    let app = launch()
    let editor = try readyEditor(app)
    let originalClaim = try probe(app)["claim"] as? String
    editor.typeText(" \n   ")
    _ = try waitProbe(app) { ($0["text"] as? String) == " \n   " }
    app.buttons["composer-close"].tap()
    XCTAssertTrue(app.buttons["inline-reply.new-post"].waitForExistence(timeout: 8))
    let dismissed = try waitProbe(app) {
      ($0["claim"] as? String) == "none" && ($0["hasDraft"] as? Bool) == false
    }
    XCTAssertEqual(dismissed["hasRecovery"] as? Bool, false)
    XCTAssertEqual(dismissed["parentURI"] as? String, "none")
    XCTAssertEqual(dismissed["minimized"] as? Bool, false)
    XCTAssertEqual(dismissed["savedCount"] as? Int, 1,
                   "Empty dismissal must not create a saved library row")
    XCTAssertFalse(app.buttons["inline-reply.resume"].exists)
    try capture(app, "inline-reply-10-whitespace-dismiss-no-reference")

    app.buttons["inline-reply.new-post"].tap()
    _ = try readyEditor(app, title: "Post")
    let fresh = try probe(app)
    XCTAssertNotEqual(fresh["claim"] as? String, originalClaim)
    XCTAssertEqual(fresh["text"] as? String, "")
    XCTAssertEqual(fresh["parentURI"] as? String, "none")
    XCTAssertFalse(app.descendants(matching: .any)["reply-inline-source"].firstMatch.exists)
    try capture(app, "inline-reply-11-fresh-post-no-stale-original")
  }

  func testMeaningfulReplyAutosavesMinimizesAndRestores() throws {
    let app = launch()
    let editor = try readyEditor(app)
    let text = "Meaningful local reply survives autosave and minimize."
    let claim = try probe(app)["claim"] as? String
    editor.typeText(text)
    // Exercise the production 30-second autosave task, without shortening it.
    let saved = try waitProbe(app, timeout: 42) {
      ($0["draftText"] as? String) == text && ($0["persistedText"] as? String) == text
    }
    XCTAssertEqual(saved["persistedParentURI"] as? String, sourceURI)
    XCTAssertEqual(saved["claim"] as? String, claim)
    try capture(app, "inline-reply-12-production-autosave-body-reference")
    dismissNativeSheet(app)
    let minimized = try waitProbe(app) { ($0["minimized"] as? Bool) == true }
    XCTAssertEqual(minimized["claim"] as? String, claim)
    XCTAssertEqual(minimized["persistedText"] as? String, text)
    XCTAssertEqual(minimized["parentURI"] as? String, sourceURI)
    try capture(app, "inline-reply-13-native-minimize-keeps-body-reference")

    let resume = app.buttons["inline-reply.resume"]
    XCTAssertTrue(resume.isHittable)
    resume.tap()
    _ = try readyEditor(app)
    let restored = try waitProbe(app) {
      ($0["text"] as? String) == text && ($0["sourceReads"] as? Int ?? 0) > 0
        && !app.descendants(matching: .any)["reply-source-loading"].firstMatch.exists
    }
    XCTAssertEqual(restored["claim"] as? String, claim)
    XCTAssertEqual(restored["parentURI"] as? String, sourceURI)
    XCTAssertEqual(restored["minimized"] as? Bool, false)
    XCTAssertTrue(app.descendants(matching: .any)["reply-inline-source"].firstMatch.exists)
    try capture(app, "inline-reply-14-restored-local-source-and-typed-reply")
  }

  func testMentionSuggestionsAppearAboveKeyboardInReply() throws {
    let app = launch()
    let editor = try readyEditor(app)
    try assertMentionSuggestions(app, editor: editor, prefix: "Thanks ")
    try capture(app, "inline-reply-15-mention-suggestions-reply")
  }

  func testMentionSuggestionsAppearAboveKeyboardInNewPost() throws {
    let app = launch()
    _ = try readyEditor(app)
    app.buttons["composer-close"].tap()
    XCTAssertTrue(app.buttons["inline-reply.new-post"].waitForExistence(timeout: 8))
    app.buttons["inline-reply.new-post"].tap()
    let editor = try readyEditor(app, title: "Post")
    try assertMentionSuggestions(app, editor: editor, prefix: "Hello ")
    try capture(app, "inline-reply-16-mention-suggestions-new-post")
  }

  func testMentionSuggestionsStayReachableBelowLongText() throws {
    let app = launch()
    let editor = try readyEditor(app)
    let lines = (1...9).map { "Line \($0) of a longer reply." }.joined(separator: "\n")
    try assertMentionSuggestions(app, editor: editor, prefix: lines + "\nThanks ")
    try capture(app, "inline-reply-17-mention-suggestions-long-text")
  }

  /// Types a partial mention, then requires the typeahead request, a reachable
  /// suggestion row above the keyboard, and the completed handle after a tap.
  private func assertMentionSuggestions(_ app: XCUIApplication, editor: XCUIElement,
                                        prefix: String) throws {
    editor.typeText(prefix + "@men")
    let searched = try waitProbe(app, timeout: 10) {
      (($0["typeaheadQueries"] as? [String]) ?? []).contains { $0.hasPrefix("men") }
    }
    XCTAssertEqual(searched["text"] as? String, prefix + "@men")

    let list = app.descendants(matching: .any)["composer-mention-suggestions"].firstMatch
    XCTAssertTrue(list.waitForExistence(timeout: 8),
                  "The typeahead answered, but no suggestion list was shown: \(app.debugDescription)")
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "mention-target.test")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(row.isHittable, "The suggestion row must be reachable while typing")
    let keyboard = app.keyboards.firstMatch
    if keyboard.exists {
      XCTAssertLessThanOrEqual(row.frame.maxY, keyboard.frame.minY + 1,
                               "The suggestion row must sit above the keyboard")
    }

    row.tap()
    _ = try waitProbe(app) { ($0["text"] as? String) == prefix + "@mention-target.test " }
    let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: list)
    // Each existence check can take several seconds on a busy CI simulator.
    XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 15), .completed, "The list must close after a pick")
  }

  private let sourceURI = "at://did:plc:inlinereplyfixtureauthor/app.bsky.feed.post/inline-source"

  private func launch(accessibilityLarge: Bool = false, pasteImage: Bool = false) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["--inline-reply-ui-fixture", "--support-tip-storekit-test",
                           "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                           "-defaultComposerLanguage", "en",
                           "-UIPreferredContentSizeCategoryName",
                           accessibilityLarge ? "UICTContentSizeCategoryAccessibilityL" : "UICTContentSizeCategoryL"]
    if pasteImage { app.launchArguments.append("--inline-reply-test-image-paste") }
    app.launch()
    launchedApp = app
    let open = app.buttons["inline-reply.open"]
    XCTAssertTrue(open.waitForExistence(timeout: 12), app.debugDescription)
    open.tap()
    return app
  }

  private func readyEditor(_ app: XCUIApplication, title: String = "Reply") throws -> XCUIElement {
    XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10), app.debugDescription)
    let editor = app.textViews["inline-reply.editor"].firstMatch
    // The editor takes focus as it appears, so on a fresh simulator this wait
    // covers the first software keyboard load, when one snapshot takes seconds.
    XCTAssertTrue(editor.waitForExistence(timeout: 30), app.debugDescription)
    _ = try waitProbe(app) { ($0["focused"] as? Bool) == true }
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    let quickPath = app.otherElements["UIContinuousPathIntroductionView"]
    if quickPath.exists {
      let proceed = quickPath.buttons["Continue"]
      XCTAssertEqual(quickPath.buttons.matching(identifier: "Continue").count, 1)
      proceed.tap()
    }
    XCTAssertTrue(app.keyboards.keys.matching(NSPredicate(format: "label ==[c] %@", "q"))
      .firstMatch.waitForExistence(timeout: 5),
                  "Typing requires actual alphabetic keys after keyboard onboarding")
    XCTAssertTrue(editor.isHittable, "Initial source positioning must leave the native editor reachable")
    return editor
  }

  private func probeElement(_ app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)["inline-reply.probe"].firstMatch
  }

  private func decodeProbe(_ element: XCUIElement) -> [String: Any]? {
    try? JSONSerialization.jsonObject(with: Data(element.label.utf8)) as? [String: Any]
  }

  private func probe(
    _ app: XCUIApplication,
    element: XCUIElement? = nil,
    waitForExistence: Bool = true
  ) throws -> [String: Any] {
    let target = element ?? probeElement(app)
    if waitForExistence {
      XCTAssertTrue(target.waitForExistence(timeout: 5))
    }
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(target.label.utf8)) as? [String: Any])
  }

  /// The default allows for hosted CI runners, where one accessibility snapshot
  /// takes seconds; a passing wait still returns as soon as the predicate holds.
  private func waitProbe(_ app: XCUIApplication, timeout: TimeInterval = 30,
                         predicate: @escaping ([String: Any]) -> Bool) throws -> [String: Any] {
    let element = probeElement(app)
    XCTAssertTrue(element.waitForExistence(timeout: 5))
    var matched: [String: Any]?
    let ready = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        guard let data = self.decodeProbe(element), predicate(data) else { return false }
        matched = data
        return true
      }, object: element)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed, element.label)
    if let matched { return matched }
    return try probe(app, element: element, waitForExistence: false)
  }

  private func assertSameEditor(_ app: XCUIApplication, before: [String: Any]) throws {
    let after = try probe(app)
    for key in ["identity", "text", "claim"] {
      XCTAssertEqual(after[key] as? String, before[key] as? String, key)
    }
    for key in ["selectionStart", "selectionLength"] {
      XCTAssertEqual(after[key] as? Int, before[key] as? Int, key)
    }
  }

  private func assertToolbar(_ app: XCUIApplication) {
    let close = app.buttons["composer-close"]
    let drafts = app.buttons["composer-drafts"]
    for button in [close, drafts] {
      XCTAssertTrue(button.isHittable)
      XCTAssertGreaterThanOrEqual(button.frame.width, 44, button.identifier)
      XCTAssertGreaterThanOrEqual(button.frame.height, 44, button.identifier)
    }
    XCTAssertFalse(close.frame.intersects(drafts.frame))
    XCTAssertGreaterThanOrEqual(abs(close.frame.midX - drafts.frame.midX), 44)
  }

  private func scrollUntil(_ app: XCUIApplication, in scroll: XCUIElement,
                           down: Bool, key: String) throws {
    for _ in 0..<36 {
      let current = try probe(app)
      if current[key] as? Bool == true, rectsVisible(app, probe: current, key: key == "sourceStartVisible" ? "sourceStartGlyphFrames" : "sourceEndGlyphFrames") { return }
      dragSource(app, scroll: scroll, down: down)
    }
    XCTFail("The inline source marker did not enter the actual clipped viewport: \(key)")
  }

  private func dragSource(_ app: XCUIApplication, scroll: XCUIElement, down: Bool) {
    let contact = dragContact(app, scroll: scroll)
    // Step within the unobscured band (above the footer), a third of it at a
    // time, and hold before release so no fling carries content past a marker
    // whose visible window is narrower than one half-viewport drag.
    let startY = contact.band.minY + contact.band.height * (down ? 0.33 : 0.67)
    let endY = contact.band.minY + contact.band.height * (down ? 0.67 : 0.33)
    drag(app, x: contact.x, from: startY, to: endY)
  }

  /// The outer-scroll gutter to touch, and the unobscured band to drag within.
  private func dragContact(_ app: XCUIApplication, scroll: XCUIElement) -> (x: CGFloat, band: CGRect) {
    var viewport = scroll.frame.intersection(app.windows.firstMatch.frame)
    let barBottom = app.navigationBars["Reply"].frame.maxY
    let keyboardTop = app.keyboards.firstMatch.frame.minY
    // The keyboard strip ends at the keys; app scroll views above it are not accessories.
    let accessories = app.scrollViews.allElementsBoundByIndex.filter {
      $0.identifier != "reply-composer-scroll" && abs($0.frame.maxY - keyboardTop) <= 1
        && $0.frame.minY >= barBottom && $0.frame.width > viewport.width / 2
    }
    let lower = accessories.map { $0.frame.minY }.min() ?? keyboardTop
    viewport = viewport.intersection(CGRect(x: viewport.minX, y: barBottom,
      width: viewport.width, height: max(0, lower - barBottom)))
    XCTAssertGreaterThan(viewport.height, 0)
    // Contact the measured outer-scroll gutter, not the editor's own pan recognizer.
    let editorFrame = app.textViews["inline-reply.editor"].firstMatch.frame
    XCTAssertGreaterThan(editorFrame.width, 0)
    let gutterStart = max(viewport.minX, editorFrame.maxX)
    XCTAssertGreaterThan(viewport.maxX - gutterStart, 0)
    return ((gutterStart + viewport.maxX) / 2, unobscuredReadingRegion(app) ?? viewport)
  }

  private func drag(_ app: XCUIApplication, x: CGFloat, from startY: CGFloat, to endY: CGFloat) {
    let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
    origin.withOffset(CGVector(dx: x, dy: startY))
      .press(forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: x, dy: endY)),
             withVelocity: .slow, thenHoldForDuration: 0.3)
  }

  // Exact production AX controls independently bound the region above the sibling footer.
  // A zero adjustedContentInset cannot admit text behind these controls.
  private func unobscuredReadingRegion(_ app: XCUIApplication) -> CGRect? {
    let window = app.windows.firstMatch.frame
    let bar = app.navigationBars["Reply"]
    let keyboard = app.keyboards.firstMatch
    let add = app.buttons["Attachments and Post Settings"]
    let thread = app.buttons["composer-add-thread-post"]
    guard bar.exists, keyboard.exists, add.exists, thread.exists else { return nil }
    let chips = app.buttons.matching(NSPredicate(format: "label == %@", "Remove Language English"))
      .allElementsBoundByIndex.map { $0.frame }.filter { !$0.isEmpty && $0.intersects(window) }
    if window.height > window.width && chips.isEmpty { return nil }
    let footerFrames = chips + [add.frame, thread.frame]
    guard footerFrames.allSatisfy({ !$0.isEmpty && $0.intersects(window) }) else { return nil }
    let top = max(window.minY, bar.frame.maxY)
    let bottom = min(keyboard.frame.minY, footerFrames.map { $0.minY }.min()!)
    guard bottom > top else { return nil }
    return CGRect(x: window.minX, y: top, width: window.width, height: bottom - top)
  }

  private func rectsVisible(_ app: XCUIApplication, probe: [String: Any], key: String,
                            includeCaret: Bool = false) -> Bool {
    guard let viewport = unobscuredReadingRegion(app), let encoded = probe[key] as? [String],
          !encoded.isEmpty else { return false }
    var frames = encoded.map { NSCoder.cgRect(for: $0) }
    if includeCaret {
      guard let caret = probe["editorCaretFrame"] as? String, caret != "none" else { return false }
      frames.append(NSCoder.cgRect(for: caret))
    }
    return frames.allSatisfy { !$0.isEmpty && !$0.isNull && !$0.isInfinite && viewport.contains($0) }
  }

  /// Why a return to the editor stopped, so a red run says whether production layout,
  /// visibility measurement or gesture progress was at fault.
  private enum EditorReturnFailure: String {
    case readingRegionUnavailable = "measurement: the reading region above the footer and keyboard could not be built from accessibility frames"
    case productionMeasurementUnavailable = "measurement: the native probe reported no editor frame or no clipped reading viewport"
    case checksDisagreeAtTarget = "measurement: the editor sits at its target, but the visibility or hit checks still fail"
    case regionsDisagree = "measurement: the accessibility reading region and the native viewport do not overlap enough to hold the reply text"
    case regionTooShort = "layout: the reading region is shorter than the reply text and caret"
    case scrollLimit = "layout: the composer scroll reached its limit before the editor reached the reading region"
    case gestureStalled = "gesture: drags in the outer-scroll gutter did not move the content"
    case budgetExhausted = "gesture: the content moved, but the editor never settled inside the reading region"
  }

  /// Scrolls back to the existing reply editor by native drags until its whole text, its caret and
  /// its hit point are in view, by the same three checks as before: the native probe's clipped
  /// viewport, the independent accessibility reading region, and `isHittable`.
  /// Each step measures how far the text must move to sit just below the top of both regions,
  /// drags that far in the outer-scroll gutter, then measures how far it actually moved. On failure
  /// it attaches every step and names whether layout, measurement or the gesture stopped it.
  private func returnToEditor(_ app: XCUIApplication, scroll: XCUIElement, step: String,
                              file: StaticString = #filePath, line: UInt = #line) throws {
    let editor = app.textViews["inline-reply.editor"].firstMatch
    var trace: [[String: Any]] = []
    var slop: CGFloat = 0
    var stalls = 0
    var regionMisses = 0
    var readsAtTarget = 0
    var current = try settledProbe(app)

    func fail(_ reason: EditorReturnFailure, _ detail: String, last entry: [String: Any]) {
      trace.append(entry)
      let report: [String: Any] = ["step": step, "failure": reason.rawValue, "detail": detail, "trace": trace]
      let attachment: XCTAttachment
      if JSONSerialization.isValidJSONObject(report),
         let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted]) {
        attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
      } else {
        attachment = XCTAttachment(string: String(describing: report))
      }
      attachment.name = "return-to-editor-\(step)-trace"
      attachment.lifetime = .keepAlways
      add(attachment)
      let screen = XCTAttachment(screenshot: app.screenshot())
      screen.name = "return-to-editor-\(step)-failure"
      screen.lifetime = .keepAlways
      add(screen)
      XCTFail("Could not return to the existing reply editor by native scrolling (\(step)): "
        + "\(reason.rawValue). \(detail)", file: file, line: line)
    }

    for attempt in 0..<24 {
      let region = unobscuredReadingRegion(app)
      let viewport = probeRect(current, "editorReadingViewport")
      let editorFrame = probeRect(current, "editorFrame")
      let glyphs = (current["editorGlyphFrames"] as? [String] ?? []).map { NSCoder.cgRect(for: $0) }
      let caret = probeRect(current, "editorCaretFrame")
      let hittable = editor.isHittable
      let production = current["editorTextAndCaretVisible"] as? Bool == true
      var entry: [String: Any] = [
        "attempt": attempt,
        "windowWidth": current["windowWidth"] ?? NSNull(),
        "windowHeight": current["windowHeight"] ?? NSNull(),
        "interfaceOrientation": current["interfaceOrientation"] ?? NSNull(),
        "focused": current["focused"] ?? NSNull(),
        "axReadingRegion": encodedRect(region),
        "axEditorFrame": editor.exists ? NSCoder.string(for: editor.frame) : "missing",
        "probeReadingViewport": current["editorReadingViewport"] ?? NSNull(),
        "probeEditorFrame": current["editorFrame"] ?? NSNull(),
        "probeGlyphFrames": current["editorGlyphFrames"] ?? [String](),
        "probeCaretFrame": current["editorCaretFrame"] ?? "none",
        "probeScrollAncestors": current["editorScrollInsets"] ?? [[String: Any]](),
        "editorHittable": hittable,
        "productionTextAndCaretVisible": production,
        "glyphsInAXRegion": region.map { area in !glyphs.isEmpty && glyphs.allSatisfy { area.contains($0) } } ?? false,
        "caretInAXRegion": region.flatMap { area in caret.map { area.contains($0) } } ?? false,
      ]
      if hittable, production,
         rectsVisible(app, probe: current, key: "editorGlyphFrames", includeCaret: true) { return }

      guard let region else {
        regionMisses += 1
        guard regionMisses >= 3 else {
          trace.append(entry)
          Thread.sleep(forTimeInterval: 1)
          current = try settledProbe(app)
          continue
        }
        fail(.readingRegionUnavailable, readingRegionInputs(app), last: entry)
        return
      }
      regionMisses = 0
      guard let viewport, let editorFrame, let caret, !glyphs.isEmpty else {
        fail(.productionMeasurementUnavailable,
             "Probe viewport \(encodedRect(viewport)), editor \(encodedRect(editorFrame)), "
               + "caret \(encodedRect(caret)), \(glyphs.count) glyph frames.", last: entry)
        return
      }
      // Aim the text just below the top of both regions, so the editor's hit point,
      // which sits at its middle, stays above the footer in the short landscape region.
      let reading = region.intersection(viewport)
      let text = glyphs.reduce(caret) { $0.union($1) }
      entry["readingIntersection"] = encodedRect(reading)
      entry["textBlock"] = NSCoder.string(for: text)
      guard !reading.isNull, reading.height >= text.height else {
        let separatelyFit = region.height >= text.height && viewport.height >= text.height
        fail(separatelyFit ? .regionsDisagree : .regionTooShort,
             "Reading intersection \(encodedRect(reading)) cannot hold text block \(NSCoder.string(for: text)).",
             last: entry)
        return
      }
      let margin = min(4, (reading.height - text.height) / 2)
      let needed = reading.minY + margin - text.minY
      entry["requestedContentDelta"] = Double(needed)
      if abs(needed) <= 2 {
        readsAtTarget += 1
        guard readsAtTarget >= 2 else {
          trace.append(entry)
          Thread.sleep(forTimeInterval: 0.5)
          current = try settledProbe(app)
          continue
        }
        fail(.checksDisagreeAtTarget,
             "hittable \(hittable), production visible \(production), independent glyphs+caret "
               + "\(rectsVisible(app, probe: current, key: "editorGlyphFrames", includeCaret: true)); "
               + "AX region \(NSCoder.string(for: region)), probe viewport \(NSCoder.string(for: viewport)), "
               + "AX editor \(editor.exists ? NSCoder.string(for: editor.frame) : "missing"), "
               + "probe editor \(NSCoder.string(for: editorFrame)).",
             last: entry)
        return
      }
      readsAtTarget = 0

      // Positive moves the content (and the finger) down, revealing what is above.
      let contact = dragContact(app, scroll: scroll)
      let direction: CGFloat = needed > 0 ? 1 : -1
      let travel = min(abs(needed) + slop, contact.band.height * 0.8)
      let startY = contact.band.midY - direction * travel / 2
      let endY = startY + direction * travel
      drag(app, x: contact.x, from: startY, to: endY)
      let next = try settledProbe(app)
      let moved = (probeRect(next, "editorFrame")?.minY ?? editorFrame.minY) - editorFrame.minY
      entry["drag"] = ["x": Double(contact.x), "fromY": Double(startY), "toY": Double(endY),
                       "band": NSCoder.string(for: contact.band), "slopAllowance": Double(slop)] as [String: Any]
      entry["observedContentDelta"] = Double(moved)
      if abs(moved) < 1 {
        stalls += 1
        if let limits = outerScrollLimits(next) {
          entry["outerScroll"] = ["offsetY": Double(limits.offset), "minOffsetY": Double(limits.min),
                                  "maxOffsetY": Double(limits.max)]
          let atLimit = direction > 0 ? limits.offset <= limits.min + 1 : limits.offset >= limits.max - 1
          if atLimit {
            fail(.scrollLimit, "Needed \(needed) pt; outer scroll offset \(limits.offset) within "
              + "\(limits.min)...\(limits.max).", last: entry)
            return
          }
        }
        if stalls >= 3 {
          fail(.gestureStalled, "Three drags, the last of \(travel) pt, moved the editor \(moved) pt; "
            + "needed \(needed) pt.", last: entry)
          return
        }
        // A drag shorter than the pan's starting slop never moves the content; lengthen the next one.
        slop = min(slop + 12, 24)
      } else {
        stalls = 0
        // UIKit keeps the pan's starting slop; carry the shortfall into the next drag.
        if (moved > 0) == (direction > 0) { slop = min(max(0, travel - abs(moved)), 24) }
      }
      trace.append(entry)
      current = next
    }
    fail(.budgetExhausted, "24 measured drags did not satisfy the visibility and hit checks.",
         last: ["attempt": 24, "productionTextAndCaretVisible": current["editorTextAndCaretVisible"] ?? NSNull()])
  }

  /// Reads the probe until two reads a refresh apart agree on the editor's frame and viewport,
  /// so no measurement comes from the middle of a drag or a rotation.
  private func settledProbe(_ app: XCUIApplication) throws -> [String: Any] {
    let element = probeElement(app)
    XCTAssertTrue(element.waitForExistence(timeout: 5))
    var previous = try probe(app, element: element, waitForExistence: false)
    for _ in 0..<6 {
      Thread.sleep(forTimeInterval: 0.25)
      let current = try probe(app, element: element, waitForExistence: false)
      if (current["editorFrame"] as? String) == (previous["editorFrame"] as? String),
         (current["editorReadingViewport"] as? String) == (previous["editorReadingViewport"] as? String) {
        return current
      }
      previous = current
    }
    return previous
  }

  private func probeRect(_ probe: [String: Any], _ key: String) -> CGRect? {
    guard let encoded = probe[key] as? String, encoded != "none" else { return nil }
    let rect = NSCoder.cgRect(for: encoded)
    guard !rect.isNull, !rect.isInfinite, rect.origin.x.isFinite, rect.origin.y.isFinite,
          rect.width > 0 || rect.height > 0 else { return nil }
    return rect
  }

  private func encodedRect(_ rect: CGRect?) -> String {
    guard let rect, !rect.isNull, !rect.isInfinite else { return "unavailable" }
    return NSCoder.string(for: rect)
  }

  /// The composer scroll's content offset and its limits, from the probe's scroll ancestors.
  private func outerScrollLimits(_ probe: [String: Any]) -> (offset: CGFloat, min: CGFloat, max: CGFloat)? {
    for ancestor in probe["editorScrollInsets"] as? [[String: Any]] ?? [] {
      guard let bounds = (ancestor["bounds"] as? String).map({ NSCoder.cgRect(for: $0) }),
            let size = (ancestor["contentSize"] as? String).map({ NSCoder.cgSize(for: $0) }),
            let top = ancestor["adjustedTop"] as? Double, let bottom = ancestor["adjustedBottom"] as? Double,
            size.height > bounds.height else { continue }
      let lowest = -CGFloat(top)
      return (bounds.minY, lowest, max(lowest, size.height + CGFloat(bottom) - bounds.height))
    }
    return nil
  }

  /// Which accessibility frames the reading region needs, for a failure message.
  private func readingRegionInputs(_ app: XCUIApplication) -> String {
    let window = app.windows.firstMatch.frame
    let chips = app.buttons.matching(NSPredicate(format: "label == %@", "Remove Language English"))
      .allElementsBoundByIndex.map { NSCoder.string(for: $0.frame) }
    let parts = [("navigation bar", app.navigationBars["Reply"]), ("keyboard", app.keyboards.firstMatch),
                 ("attachments button", app.buttons["Attachments and Post Settings"]),
                 ("thread add button", app.buttons["composer-add-thread-post"])]
      .map { "\($0.0) \($0.1.exists ? NSCoder.string(for: $0.1.frame) : "missing")" }
    return "Window \(NSCoder.string(for: window)); " + parts.joined(separator: "; ")
      + "; language chips \(chips)."
  }

  private func dismissNativeSheet(_ app: XCUIApplication) {
    for _ in 0..<3 {
      if app.buttons["inline-reply.resume"].exists { return }
      let bar = app.navigationBars["Reply"]
      let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      let end = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
      start.press(forDuration: 0.1, thenDragTo: end)
    }
    XCTAssertTrue(app.buttons["inline-reply.resume"].waitForExistence(timeout: 8),
                  "A native sheet dismissal must minimize the meaningful reply")
  }

  private func waitOrientation(_ app: XCUIApplication, landscape: Bool) throws {
    let window = app.windows.firstMatch
    let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      (window.frame.width > window.frame.height) == landscape
    }, object: window)
    XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 8), .completed)
    _ = try waitProbe(app) {
      guard let width = $0["windowWidth"] as? Double, let height = $0["windowHeight"] as? Double else { return false }
      return (width > height) == landscape
    }
  }

  /// Waits for three probe reads in a row to agree, then captures the screen.
  /// The budget counts reads, not seconds: one read takes well under a second
  /// locally and has taken 7 s on a hosted CI runner, where a seconds budget ran
  /// out between reads of a screen that had already settled.
  private func capture(_ app: XCUIApplication, _ name: String) throws {
    let element = probeElement(app)
    XCTAssertTrue(element.waitForExistence(timeout: 5))
    let window = app.windows.firstMatch
    var previous: [String: Any]?
    var previousFrame: CGRect?
    var stableSamples = 0
    for _ in 0..<24 {
      let started = Date()
      let current = try probe(app, element: element, waitForExistence: false)
      let currentFrame = window.frame
      let keys = ["identity", "text", "claim", "editorFrame", "editorReadingViewport"]
      let same = previousFrame == currentFrame
        && (previous?["interfaceOrientation"] as? Int) == (current["interfaceOrientation"] as? Int)
        && keys.allSatisfy {
        (previous?[$0] as? String) == (current[$0] as? String)
      }
      stableSamples = same ? stableSamples + 1 : 0
      previous = current
      previousFrame = currentFrame
      if stableSamples >= 2 { break }
      // Keep reads at least a second apart, so agreement means the screen held still.
      let spare = 1 - Date().timeIntervalSince(started)
      if spare > 0 { Thread.sleep(forTimeInterval: spare) }
    }
    XCTAssertGreaterThanOrEqual(stableSamples, 2, "The composer never settled: \(previous ?? [:])")
    let before = try XCTUnwrap(previous)
    let frame = try XCTUnwrap(previousFrame)
    let orientation = XCUIDevice.shared.orientation
    let appImage = app.screenshot()
    let screenshot = XCTAttachment(screenshot: appImage)
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
    // XCUIScreen observes the actual device screen independently of app capture.
    // Preserve both original images; dimension checks alone do not prove readable pixels.
    let screen = XCUIScreen.main.screenshot()
    let deviceImage = XCTAttachment(screenshot: screen)
    deviceImage.name = name + "-device-screen"
    deviceImage.lifetime = .keepAlways
    add(deviceImage)
    let afterLabel = element.label
    let after = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(afterLabel.utf8)) as? [String: Any])
    XCTAssertEqual(window.frame, frame)
    XCTAssertEqual(XCUIDevice.shared.orientation, orientation)
    for key in ["identity", "text", "claim", "editorReadingViewport"] {
      XCTAssertEqual(before[key] as? String, after[key] as? String, "Capture state changed: " + key)
    }
    let width = try XCTUnwrap(after["windowWidth"] as? Double)
    let height = try XCTUnwrap(after["windowHeight"] as? Double)
    XCTAssertEqual(Double(frame.width), width, accuracy: 1)
    XCTAssertEqual(Double(frame.height), height, accuracy: 1)
    let sceneOrientation = try XCTUnwrap(after["interfaceOrientation"] as? Int)
    XCTAssertTrue((1...4).contains(sceneOrientation), "Native scene orientation must be known")
    XCTAssertEqual(before["interfaceOrientation"] as? Int, sceneOrientation)
    XCTAssertEqual(sceneOrientation == 3 || sceneOrientation == 4, width > height)
    let pixels = try XCTUnwrap(screen.image.cgImage)
    let swapsAxes = [.left, .right, .leftMirrored, .rightMirrored].contains(screen.image.imageOrientation)
    let displayWidth = swapsAxes ? pixels.height : pixels.width
    let displayHeight = swapsAxes ? pixels.width : pixels.height
    XCTAssertEqual(displayWidth > displayHeight, width > height,
                   "Actual device-screen raster orientation must match current native geometry")
    XCTAssertEqual(Double(displayWidth) / Double(displayHeight), width / height, accuracy: 0.01)
    let appPixels = try XCTUnwrap(appImage.image.cgImage)
    let metadata: [String: Any] = ["windowFrame": NSCoder.string(for: frame),
      "nativeDeviceOrientation": orientation.rawValue,
      "appPixelWidth": appPixels.width, "appPixelHeight": appPixels.height,
      "appImageOrientation": appImage.image.imageOrientation.rawValue,
      "screenPixelWidth": pixels.width, "screenPixelHeight": pixels.height,
      "screenImageOrientation": screen.image.imageOrientation.rawValue,
      "screenDeclaredDisplayWidth": displayWidth, "screenDeclaredDisplayHeight": displayHeight,
      "probeBefore": before, "probeAfter": after,
      "axUnobscuredReadingRegion": unobscuredReadingRegion(app).map { NSCoder.string(for: $0) } ?? "unavailable",
      "pixelContentRequiresIndependentVisualReview": true]
    let captureState = XCTAttachment(data: try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys]),
                                     uniformTypeIdentifier: "public.json")
    captureState.name = name + "-capture-geometry"
    captureState.lifetime = .keepAlways
    add(captureState)
    let tree = XCTAttachment(string: app.debugDescription)
    tree.name = "\(name)-accessibility"
    tree.lifetime = .keepAlways
    add(tree)
    let oracle = XCTAttachment(string: afterLabel)
    oracle.name = "\(name)-native-probe"
    oracle.lifetime = .keepAlways
    add(oracle)
  }
}
