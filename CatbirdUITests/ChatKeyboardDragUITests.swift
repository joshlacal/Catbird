import XCTest

/// Dragging the transcript with the keyboard up: the message box has to stay on
/// the keyboard, whether the keyboard stays, is pulled partway or goes away.
@MainActor
final class ChatKeyboardDragUITests: XCTestCase {
  private struct Drag {
    let name: String
    let start: CGFloat
    let end: CGFloat
  }

  private var app: XCUIApplication!

  override func setUpWithError() throws {
    continueAfterFailure = true
    XCUIDevice.shared.orientation = .portrait
  }

  func testMessageBoxStaysOnTheKeyboardWhileTheTranscriptIsDragged() throws {
    app = XCUIApplication()
    app.launchArguments = [
      "--messages-viewport-validation-fixture", "--messages-motion-fixture", "-defaultComposerLanguage", "en"
    ]
    app.launch()
    let editor = app.textViews["chat.composer.textInput"].firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 12))
    editor.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Requires a real software keyboard")
    assertMessageBoxIsOnTheKeyboard("after the keyboard opened")

    let screen = app.windows.firstMatch.frame
    let keyboardTop = app.keyboards.firstMatch.frame.minY
    let drags = [
      Drag(name: "a drag that stays above the keyboard", start: 200, end: keyboardTop - 120),
      Drag(name: "a drag up", start: keyboardTop - 120, end: 200),
      Drag(name: "a second drag down", start: 200, end: keyboardTop - 90),
      Drag(name: "a drag that pulls the keyboard a little", start: 200, end: keyboardTop + 60),
      Drag(name: "another drag up", start: keyboardTop - 120, end: 200),
      Drag(name: "a drag that pulls the keyboard halfway", start: 200, end: keyboardTop + 150)
    ]
    for drag in drags {
      if !app.keyboards.firstMatch.exists {
        editor.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
      }
      let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
      origin.withOffset(CGVector(dx: screen.midX, dy: drag.start)).press(
        forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: screen.midX, dy: drag.end)),
        withVelocity: 350, thenHoldForDuration: 0.4)
      Thread.sleep(forTimeInterval: 0.8)
      assertMessageBoxIsOnTheKeyboard("after \(drag.name)")
    }
  }

  private func assertMessageBoxIsOnTheKeyboard(_ moment: String, file: StaticString = #filePath, line: UInt = #line) {
    let keyboard = app.keyboards.firstMatch
    let editor = app.textViews["chat.composer.textInput"].firstMatch
    guard keyboard.exists else {
      XCTAssertTrue(editor.isHittable, "The message box is reachable \(moment)", file: file, line: line)
      return
    }
    XCTAssertLessThanOrEqual(
      editor.frame.maxY, keyboard.frame.minY + 1, "The message box is above the keyboard \(moment)", file: file,
      line: line)
    XCTAssertGreaterThan(
      editor.frame.maxY, keyboard.frame.minY - 80, "The message box is next to the keyboard \(moment)", file: file,
      line: line)
  }
}
