import CatbirdShared
import Foundation
import Testing

@Suite("Channel send handoff")
struct SharedChannelSendHandoffTests {
  @Test("SharedChannelSendHandoffStore stages, enforces account isolation, and expires stale handoffs")
  func sharedChannelSendHandoffRoundTripAndIsolation() throws {
    let suite = "blue.catbird.tests.channelHandoff.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let nowMs: Int64 = 1_767_000_000_000
    let handoff = SharedChannelSendHandoff(
      id: "handoff-1",
      accountDID: "did:plc:alice00000000000000000",
      groupDID: "did:plc:group00000000000000000",
      channelSpaceUri: "at:space/did:plc:group00000000000000000/blue.catbird.chat.channels/default",
      conversationID: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
      text: "Check out this link",
      urls: ["https://catbird.blue"],
      reason: .coldCacheDelegationRefresh,
      holderID: "ios-share-ext",
      stagedAtEpochMs: nowMs
    )
    #expect(SharedChannelSendHandoffStore.stage(handoff, in: defaults))
    #expect(
      SharedChannelSendHandoffStore.load(
        forAccountDID: "did:plc:other00000000000000000",
        in: defaults,
        nowEpochMs: nowMs + 1_000
      ) == nil
    )
    #expect(
      SharedChannelSendHandoffStore.load(
        forAccountDID: handoff.accountDID,
        in: defaults,
        nowEpochMs: nowMs + 1_000
      ) == handoff
    )
    #expect(
      SharedChannelSendHandoffStore.load(
        forAccountDID: handoff.accountDID,
        in: defaults,
        nowEpochMs: nowMs + SharedChannelSendHandoff.defaultMaxAgeMs + 1
      ) == nil
    )
  }
}
