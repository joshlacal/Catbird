import Foundation
import Testing
@testable import Catbird

@Suite("Push Cleanup Target Matching")
struct PushCleanupTargetTests {
  private let accountA = "did:plc:alice000000000000000000"
  private let accountB = "did:plc:bob00000000000000000000"

  @Test("Unregisters push when client DID matches departing DID")
  func matchingDIDUnregisters() {
    #expect(NotificationManager.shouldUnregisterPush(clientDID: accountA, departingDID: accountA))
  }

  @Test("Skips push unregistration when client has switched to a different account")
  func mismatchedDIDSkipsUnregister() {
    #expect(!NotificationManager.shouldUnregisterPush(clientDID: accountB, departingDID: accountA))
  }

  @Test("Skips push unregistration when client DID is nil and departing DID is known")
  func nilClientDIDWithKnownDepartingDIDSkipsUnregister() {
    #expect(!NotificationManager.shouldUnregisterPush(clientDID: nil, departingDID: accountA))
  }

  @Test("Preserves legacy behavior when departing DID is nil and client DID is non-nil")
  func nilDepartingDIDWithNonNilClientDIDUnregisters() {
    #expect(NotificationManager.shouldUnregisterPush(clientDID: accountA, departingDID: nil))
  }

  @Test("Skips push unregistration when both client DID and departing DID are nil")
  func bothNilSkipsUnregister() {
    #expect(!NotificationManager.shouldUnregisterPush(clientDID: nil, departingDID: nil))
  }

  @Test("Skips push unregistration when client DID is empty")
  func emptyClientDIDSkipsUnregister() {
    #expect(!NotificationManager.shouldUnregisterPush(clientDID: "", departingDID: accountA))
    #expect(!NotificationManager.shouldUnregisterPush(clientDID: "", departingDID: nil))
  }
}
