#if DEBUG
  import CatbirdMLSCore
  import Foundation

  extension WorkspacesUIFixtureData {
    static func applyWave3And4FixtureState(to store: WorkspaceStore) {
      store.channelHistoryVisibilityByConversationID = [
        "ch-general": .rollingDays(rollingDays: 30),
        "ch-announcements": .shared,
        "ch-mods": .fromJoin
      ]
      store.channelEraStateByConversationID = makeWave3EraStates()
      store.channelScrollbackStateByConversationID["ch-announcements"] = WorkspaceChannelScrollbackState(
        lastSource: .indexerWithShardFallback,
        hasMoreArchivePages: true,
        nextBeforeSeq: 10,
        fallbackReason: "Archive indexer gap filled from owner shards",
        rejectedItemCount: 0,
        recoveredEraLinks: 2,
        witnessRecoveredCount: 1,
        loadedArchiveMessageCount: 42,
        isLoading: false
      )
      store.channelAuthOutageByConversationID["ch-announcements"] = ChannelAuthOutageState(
        active: true,
        groupDid: catbirdGroupDID,
        channelSpaceUri: defaultSpaceURI,
        staleGraceExpiresAt: Int64(Date().timeIntervalSince1970 * 1_000) + 12 * 60 * 1_000,
        retryAfterSeconds: nil,
        message: "Group host temporarily unreachable (HTTP 503); Policy B stale-allow grace active"
      )
      store.od1cEnforcementEnabled = true
      store.channelOd1cEnabledByConversationID = [
        "ch-general": true,
        "ch-announcements": true,
        "ch-mods": false
      ]
    }

    private static func makeWave3EraStates() -> [String: ChannelEraStateDto] {
      [
        "ch-general": ChannelEraStateDto(
          conversationId: "ch-general",
          generation: 1,
          eraId: 2,
          openingEpoch: 12,
          historyVisibility: .rollingDays(rollingDays: 30),
          knownEraCount: 2,
          knownModeAEpochCount: 0,
          eraArchiveUnavailable: false
        ),
        "ch-announcements": ChannelEraStateDto(
          conversationId: "ch-announcements",
          generation: 1,
          eraId: 4,
          openingEpoch: 24,
          historyVisibility: .shared,
          knownEraCount: 4,
          knownModeAEpochCount: 0,
          eraArchiveUnavailable: false
        ),
        "ch-mods": ChannelEraStateDto(
          conversationId: "ch-mods",
          generation: 1,
          eraId: 1,
          openingEpoch: 3,
          historyVisibility: .fromJoin,
          knownEraCount: 0,
          knownModeAEpochCount: 6,
          eraArchiveUnavailable: false
        )
      ]
    }
  }
#endif
