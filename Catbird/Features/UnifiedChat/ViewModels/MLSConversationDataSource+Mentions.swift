import Foundation

extension MLSConversationDataSource {
  /// Handles of the people this conversation knows, this account included, built only from
  /// profiles already in memory.
  var mentionRoster: ChatMentionLinking.Roster {
    var roster: ChatMentionLinking.Roster = [:]
    for (did, profile) in enrichedProfilesSnapshot {
      guard let handle = ChatMentionCandidate.normalizedHandle(profile.handle) else { continue }
      roster[handle.lowercased()] = did
    }
    if let own = AppStateManager.shared.lifecycle.appState?.currentUserProfile,
      MLSProfileEnricher.canonicalDID(own.did.didString())
        == MLSProfileEnricher.canonicalDID(currentUserDID),
      let handle = ChatMentionCandidate.normalizedHandle(own.handle.description)
    {
      roster[handle.lowercased()] = MLSProfileEnricher.canonicalDID(currentUserDID)
    }
    return roster
  }

  func linkingMentions(_ adapters: [MLSMessageAdapter]) -> [MLSMessageAdapter] {
    let roster = mentionRoster
    guard !roster.isEmpty else { return adapters }
    return adapters.map { adapter in
      var copy = adapter
      copy.mentionRoster = roster
      return copy
    }
  }

  func linkingMentions(_ adapter: MLSMessageAdapter) -> MLSMessageAdapter {
    var copy = adapter
    copy.mentionRoster = mentionRoster
    return copy
  }
}
