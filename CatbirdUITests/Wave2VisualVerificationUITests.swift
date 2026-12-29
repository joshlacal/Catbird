//
//  Wave2VisualVerificationUITests.swift
//  CatbirdUITests
//
//  Captures genuine simulator visual verification screenshots across:
//  1. Messages tab (`ChatTabView` with `Messages` selected in tab bar)
//  2. MLS encrypted conversation detail (`MLSConversationDetailView` / composer + decrypted message)
//  3. Labyrinth Backup & Device Pairing (`LabyrinthSettingsAndRestoreView`)
//  4. Circles switcher & encrypted Circle feed (`Close Friends`)
//

import XCTest

final class Wave2VisualVerificationUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  private func saveScreenshot(_ app: XCUIApplication, name: String) throws {
    let shot = app.screenshot()
    let attachment = XCTAttachment(screenshot: shot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)

    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    let outDir = docs.appendingPathComponent("wave2_visual_proofs", isDirectory: true)
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    let outURL = outDir.appendingPathComponent("\(name).png")
    try shot.pngRepresentation.write(to: outURL, options: .atomic)
  }

  @MainActor
  func testCaptureMessagesTabAndEncryptedCirclesFeed() throws {
    // 1. Messages tab (`ChatTabView` with populated conversations & no network alert)
    let messagesApp = XCUIApplication()
    messagesApp.launchArguments = [
      "--messages-navigation-ui-fixture",
      "--hide-messages-fixture-controls"
    ]
    messagesApp.launch()
    let messagesNav = messagesApp.navigationBars["Messages"]
    XCTAssertTrue(messagesNav.waitForExistence(timeout: 10), "Expected Messages navigation bar")
    XCTAssertTrue(
      messagesApp.staticTexts["Local Chat Partner"].waitForExistence(timeout: 8),
      "Expected conversation row in Messages tab"
    )
    RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    try saveScreenshot(messagesApp, name: "wave2_01_messages_tab")
    messagesApp.terminate()

    // 2. Home -> Feed selector -> Circles switcher & encrypted Circle feed
    let app = XCUIApplication()
    app.launchArguments = [
      "--e2e-mode",
      "--run-id=wave2-visual-proofs",
      "--enable-circles",
      "--circles-server-capable",
      "--e2e-fixture-account",
      "--e2e-encrypted-circles"
    ]
    app.launch()

    let feedSelector = app.buttons["Feed selector"]
    XCTAssertTrue(feedSelector.waitForExistence(timeout: 10), "Expected Feed selector button")
    feedSelector.tap()
    RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    try saveScreenshot(app, name: "wave2_02_circles_switcher_drawer")

    let circlesButton = app.buttons["Circles"]
    XCTAssertTrue(circlesButton.waitForExistence(timeout: 5), "Expected Circles entry in drawer")
    circlesButton.tap()
    XCTAssertTrue(app.navigationBars["Circles"].waitForExistence(timeout: 6), "Expected Circles navigation bar")
    RunLoop.current.run(until: Date().addingTimeInterval(1.0))
    try saveScreenshot(app, name: "wave2_03_circles_encrypted_feed")
  }

  @MainActor
  private func revealAccountControl(_ control: XCUIElement, in app: XCUIApplication) {
    XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 20))
    // The settings fixture has no authenticated client. Dismiss only its account
    // lookup failure, leaving any unexpected alert in place so the test fails.
    let lookupFailure = app.staticTexts["Couldn’t load your account details. Try again."]
    for _ in 0..<6 {
      if lookupFailure.exists {
        app.buttons["OK"].tap()
        continue
      }
      if control.exists && control.isHittable { return }
      app.swipeUp()
    }
    XCTAssertTrue(control.exists && control.isHittable, "Expected a reachable account control")
  }

  @MainActor
  func testCaptureMLSChatDetailAndLabyrinthSettings() throws {
    // 3. Production `MLSConversationDetailView` (`UnifiedChatView` + resurrected MLS composer + reactions)
    let chatApp = XCUIApplication()
    chatApp.launchArguments = [
      "--messages-navigation-ui-fixture",
      "--hide-messages-fixture-controls",
      "--mls-detail-ui-fixture"
    ]
    chatApp.launch()
    XCTAssertTrue(
      chatApp.navigationBars["Project Labyrinth (E2EE)"].waitForExistence(timeout: 12),
      "Expected MLSConversationDetailView navigation bar"
    )
    RunLoop.current.run(until: Date().addingTimeInterval(1.2))
    try saveScreenshot(chatApp, name: "wave2_04_mls_chat_detail")
    chatApp.terminate()

    // 4. Account Security -> Encrypted Chat Backups (`LabyrinthSettingsAndRestoreView`)
    let settingsApp = XCUIApplication()
    settingsApp.launchArguments = ["--settings-ui-fixture", "--settings-screen=accountSecurity"]
    settingsApp.launch()
    let backupsLink = settingsApp.buttons["account.labyrinthBackup"]
    revealAccountControl(backupsLink, in: settingsApp)
    backupsLink.tap()
    XCTAssertTrue(settingsApp.navigationBars["Encrypted Chat Backups"].waitForExistence(timeout: 10))
    try saveScreenshot(settingsApp, name: "wave2_05_labyrinth_settings_restore")
    settingsApp.terminate()

    // 5. Account Security -> Delete Account (`AccountDeletionSheet`: 5.1.1(v) direct PDS + cloud/local erasure)
    let deleteApp = XCUIApplication()
    deleteApp.launchArguments = ["--settings-ui-fixture", "--settings-screen=accountSecurity"]
    deleteApp.launch()
    let deleteButton = deleteApp.buttons["account.delete"]
    revealAccountControl(deleteButton, in: deleteApp)
    try saveScreenshot(deleteApp, name: "wave2_06_account_delete_entry")
    deleteButton.tap()
    XCTAssertTrue(
      deleteApp.navigationBars["Delete Account"].waitForExistence(timeout: 8),
      "Expected AccountDeletionSheet navigation bar"
    )
    RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    try saveScreenshot(deleteApp, name: "wave2_06_account_deletion_sheet")
  }
}
