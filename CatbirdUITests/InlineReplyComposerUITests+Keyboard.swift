import XCTest

extension InlineReplyComposerUITests {
  static let keyboardSuppressionArguments: [String] = [
    "-DidShowContinuousPathIntroduction", "YES",
    "-DidShowGestureKeyboardIntroduction", "YES",
    "-KeyboardDidShowProductivityTutorial", "YES",
    "-KeyboardDidShowGenmojiTip", "YES",
    "-UIKeyboardDidShowInternationalInfoIntroduction", "YES",
    "-KeyboardContinuousPathEnabled", "NO",
    "-KeyboardPrediction", "NO",
    "-KeyboardShowPredictionBar", "NO",
    "-KeyboardAutocorrection", "NO"
  ]

  func applyKeyboardLaunchArguments(to app: XCUIApplication, pasteImage: Bool) {
    app.launchArguments += Self.keyboardSuppressionArguments
    if pasteImage {
      app.launchArguments.append("--inline-reply-test-image-paste")
    }
  }

  // XCTest can expose the keyboard and all its keys before the keyboard slides
  // onscreen. Typing during that interval tests a full-height editor by mistake.
  func waitForVisibleKeyboard(_ app: XCUIApplication) {
    let keyboard = app.keyboards.firstMatch
    let key = keyboard.keys.matching(NSPredicate(format: "label ==[c] %@", "q")).firstMatch
    let ready = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        guard keyboard.exists, key.exists else { return false }
        let window = app.windows.firstMatch.frame
        let frame = keyboard.frame
        return !frame.isEmpty && frame.minY > window.minY && frame.maxY <= window.maxY + 1
          && frame.contains(key.frame) && key.isHittable
      },
      object: keyboard
    )
    XCTAssertEqual(
      XCTWaiter.wait(for: [ready], timeout: 45), .completed,
      "Expected a visible software keyboard with hittable alphabetic keys"
    )
  }
}
