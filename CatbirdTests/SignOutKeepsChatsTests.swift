import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

// MARK: - Sign-out keeps this device's encrypted chats

@Suite("Sign-out keeps this device's encrypted chats")
struct SignOutKeepsChatsTests {
  @MainActor
  @Test("Closing chat for sign-out leaves this device's identity in place")
  func closingForSignOutKeepsDeviceIdentity() async throws {
    let did = "did:plc:signoutkeeps\(UUID().uuidString.prefix(8).lowercased())"
    let hash = try MLSAppGroupStorage.accountDidHash(for: did)
    let defaults = UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier) ?? .standard
    let key = "mlsDeviceId_\(hash)"
    let deviceID = UUID().uuidString.lowercased()
    defaults.set(deviceID, forKey: key)
    defer { defaults.removeObject(forKey: key) }

    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: did, client: client)
    await appState.closeMLSForSignOut()

    #expect(appState.mlsCoordinator == nil)
    #expect(appState.mlsConversations.isEmpty)
    #expect(appState.mlsUnreadCount == 0)
    #expect(AppState.existingMLSDeviceID(for: did, in: defaults) == deviceID)
  }

  @Test("The sign-out message says chats stay and offers erasing them")
  func messageSaysChatsStay() {
    let unknown = SignOutPreflightCoordinator.signOutMessage(for: nil, device: "this iPhone")
    #expect(unknown.contains("stay on this iPhone"))
    #expect(unknown.contains("erase its chats"))

    let approved = SignOutPreflightCoordinator.signOutMessage(
      for: .approved(waiting: [], otherApprovedCount: 1),
      device: "this iPhone"
    )
    #expect(approved.contains("stay on this iPhone"))
    #expect(!approved.contains("removes this device"))
  }

  @Test("Only erasing, not signing out, needs the backup on the sole approved device")
  func soleApprovedDeviceWarnsAboutErasing() {
    let message = SignOutPreflightCoordinator.signOutMessage(
      for: .approved(waiting: [], otherApprovedCount: 0),
      device: "this iPad"
    )
    #expect(message.contains("stay on this iPad"))
    #expect(message.contains("if you erase its chats"))
  }

  @Test("A waiting device keeps its request through sign-out")
  func pendingDeviceKeepsRequest() {
    let message = SignOutPreflightCoordinator.signOutMessage(
      for: .noApprover(holdEndsAt: Date(timeIntervalSince1970: 1_795_000_000))
    )
    #expect(message.contains("keeps its request waiting"))
    #expect(message.contains("starts it over"))
  }

  @Test("A removed device is not told its chats come back")
  func revokedDeviceIsNotPromisedChats() {
    let message = SignOutPreflightCoordinator.signOutMessage(for: .revoked, device: "this Mac")
    #expect(message.contains("removed from encrypted chat"))
    #expect(!message.contains("come back"))
  }
}
