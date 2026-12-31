import CoreGraphics
import Foundation
import XCTest

/// Counters read from the offline Settings fixture.
extension SettingsRedesignFixtureUITests {
  struct CaptureGeometry: Equatable {
    let window: CGRect
    let probeWidth: Double, probeHeight: Double
    let deviceOrientation: Int, sceneID: String, systemCategory: String, fontCategory: String
    let windowStyle: Int
    var record: [String: Any] {
      [
        "window": [
          "x": Double(window.minX), "y": Double(window.minY),
          "width": Double(window.width), "height": Double(window.height)
        ],
        "probeWidth": probeWidth, "probeHeight": probeHeight,
        "deviceOrientationRawValue": deviceOrientation, "sceneID": sceneID,
        "systemTextCategory": systemCategory, "fontManagerTextCategory": fontCategory,
        "nativeWindowStyle": windowStyle
      ]
    }
  }

  struct Transport: Decodable { let refusedRequests: Int, attemptedWrites: Int, unexpectedRequests: Int }
  struct FeedLoad: Decodable {
    let editorID: String, editorChanged: Bool, sceneID: String
    let entries: Int, refusals: Int, notCurrentAccountRefusals: Int, readEntries: Int, finishedAttempts: Int
    let lastEnteredAttempt: UInt64, lastRefusedAttempt: UInt64, lastFinishedAttempt: UInt64
    let lastRefusalReason: String, lastFinishedRefusalReason: String
  }
  struct Sample: Decodable {
    let ready: Bool, sampleCount: Int, noAuthenticatedHost: Bool
    let draftTestingConfigurationApplied: Bool, currentDraftAbsent: Bool
    let editingDefaultsSuite: String, persistenceState: String, canEditLocalSettings: Bool
    let sceneID: String
    let localFetchCalls: Int, localSaveCalls: Int, fakeSupportPurchaseAttempts: Int
    let maxTextSize: String, globalOrGroupDefaultsChangedKeys: [String]
    let transport: Transport
    let feedLoad: FeedLoad
    let systemTextCategory: String, fontManagerTextCategory: String, nativeWindowStyle: Int
    let nativeWindowWidth: Double, nativeWindowHeight: Double
  }

  func assertIsolation(_ sample: Sample, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(sample.noAuthenticatedHost, file: file, line: line)
    XCTAssertTrue(sample.draftTestingConfigurationApplied && sample.currentDraftAbsent, file: file, line: line)
    XCTAssertTrue(sample.editingDefaultsSuite.hasPrefix("settings.native.fixture."), file: file, line: line)
    XCTAssertEqual(sample.transport.attemptedWrites, 0, file: file, line: line)
    XCTAssertEqual(sample.transport.unexpectedRequests, 0, file: file, line: line)
    XCTAssertEqual(sample.fakeSupportPurchaseAttempts, 0, file: file, line: line)
    XCTAssertTrue(sample.globalOrGroupDefaultsChangedKeys.isEmpty, file: file, line: line)
    XCTAssertFalse(sample.feedLoad.editorChanged, file: file, line: line)
    // Scoped default changes are expected AppSettings behavior within Root's
    // disposable domains; this is not a zero-defaults-write assertion.
  }
  func dismissOfflineAccountAlertIfPresent(in app: XCUIApplication) {
    // The offline fixture has no authenticated session for fetching the account details.
    let alert = app.alerts["Something Went Wrong"].firstMatch
    guard alert.waitForExistence(timeout: 2) else { return }
    let message = NSPredicate(format: "label CONTAINS %@", "load your account details")
    XCTAssertTrue(alert.staticTexts.containing(message).firstMatch.exists)
    alert.buttons["OK"].tap()
  }
}
