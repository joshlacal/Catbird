import XCTest

/// Signing in with a handle, the first thing that someone types in Catbird.
final class SignInUITests: XCTestCase {
  func testTheFieldAndItsHintFitAboveTheKeyboard() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      // The Community Standards count as accepted, so their sheet stays away.
      "-communityStandards.acceptedAgreementVersion", "1000",
      // Tests start the app often, which would turn on Safe Mode, and its bar takes room from the page.
      "-CatbirdLaunchAttemptCount", "0"
    ]
    app.launch()
    let signIn = app.buttons["login.signIn"]
    guard signIn.waitForExistence(timeout: 20) else {
      throw XCTSkip("An account is signed in on this simulator.")
    }
    signIn.tap()

    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    let field = app.textFields.firstMatch
    field.typeText("bird@example.com")
    let hint = app.descendants(matching: .any)["login.emailNotice"].firstMatch
    XCTAssertTrue(hint.waitForExistence(timeout: 5))
    let picture = XCTAttachment(screenshot: app.screenshot())
    picture.name = "Handle step with the keyboard"
    picture.lifetime = .keepAlways
    self.add(picture)
    // The frame leaves out the bar above the keys.
    let keyboardTop = keyboard.frame.minY - 48
    XCTAssertLessThan(field.frame.maxY, keyboardTop)
    XCTAssertLessThan(hint.frame.maxY, keyboardTop)
  }
}
