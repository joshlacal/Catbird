import CatbirdMLS
import CatbirdMLSCore
import CatbirdMLSTestSupport
import Foundation
import Testing

extension MLSCleanSlateDataSourceAndGateTests {
  /// A solo group holds new messages until somebody joins. Exercise a real local send
  /// so the lifecycle and retry tests inspect a committed row, not a pending bubble.
  @MainActor
  func createGroupWithPeer(
    owner: MLSClientCoordinator,
    peerStore: any PlatformKeyStore, conversationId: String,
    title: String, description: String?
  ) async throws -> ConversationRow {
    let root = try makeTempStorageRoot()
    defer { archiveTempStorageRoot(root) }
    let peerDID = "did:plc:bobconversationbbbbbbbbb"
    let deviceID = UUID().uuidString.lowercased()
    let peer = try await MLSClientCoordinator.open(
      config: CatbirdMlsClientConfig(
        storageRoot: root.path, accountDid: peerDID, deviceId: deviceID,
        homeDsDid: NativeArchiveMockNetwork.dsDid,
        homeDsEndpoint: NativeArchiveMockNetwork.dsEndpoint,
        pdsEndpoint: NativeArchiveMockNetwork.pdsEndpoint(for: peerDID)
      ),
      keystore: peerStore,
      transport: makeMockTransport(network: .shared, accountDid: peerDID, deviceId: deviceID)
    )
    do {
      _ = try await peer.enrollDevice(grantedScopes: MLSAppGroupStorage.requiredSpacesScopes)
      let group = try await owner.createGroup(
        conversationId: conversationId, sequencerDid: NativeArchiveMockNetwork.dsDid,
        memberDids: [peerDID], title: title, description: description
      )
      // The peer accepts, the owner supplies a Welcome, and the peer joins.
      _ = try await peer.sync()
      _ = try await owner.sync()
      _ = try await peer.sync()
      let joined = try await peer.listConversations(limit: 10)
      try #require(joined.first { $0.conversationId == conversationId }?.groupId == group.groupId)
      let members = try await owner.listMembers(conversationId: conversationId)
      try #require(members.contains(peerDID))
      await peer.close()
      return group
    } catch {
      await peer.close()
      throw error
    }
  }
}
