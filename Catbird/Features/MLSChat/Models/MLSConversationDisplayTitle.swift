import CatbirdMLSCore
import Foundation

// MARK: - MLSConversationDisplayTitle

/// The name shown for an encrypted conversation in the chat list, the conversation header
/// and notifications.
///
/// A conversation with exactly one other person is a one-on-one chat. It is always named
/// after that person's current Bluesky profile, so a rename shows up everywhere. A stored
/// title is not used there: two-person chats made by the Bluesky-chat upgrade and by the
/// group composer stored the other person's name as it was when the chat was created, and
/// the other person's device showed its own name as the title.
///
/// A conversation with two or more other people shows its title when one is set, and
/// otherwise the names of the first few people in it.
enum MLSConversationDisplayTitle {
  /// How many names an untitled group lists before stopping.
  static let maximumListedNames = 3

  /// The participants other than `currentUserDID`, one per account, in their original order.
  static func otherParticipants(
    _ participants: [MLSParticipantViewModel],
    currentUserDID: String
  ) -> [MLSParticipantViewModel] {
    var seen = Set<String>()
    var result: [MLSParticipantViewModel] = []
    for participant in participants {
      guard !MLSCredentialBinding.isSameAccount(participant.id, as: currentUserDID) else { continue }
      let root = MLSCredentialBinding.credentialRootDID(participant.id)
      let key = root.isEmpty ? participant.id : root
      guard !key.isEmpty, seen.insert(key).inserted else { continue }
      result.append(participant)
    }
    return result
  }

  /// A person's display name, or their handle when they have no display name.
  static func personName(_ participant: MLSParticipantViewModel) -> String {
    if let displayName = participant.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
       !displayName.isEmpty {
      return displayName
    }
    return participant.handle
  }

  /// Whether the participant's name came from their profile. Before the profile loads, the
  /// handle holds a placeholder made from the DID, which has no dot; a Bluesky handle is a
  /// domain name and always has one.
  static func hasProfileName(_ participant: MLSParticipantViewModel) -> Bool {
    if let displayName = participant.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
       !displayName.isEmpty {
      return true
    }
    let handle = participant.handle
    return handle.contains(".") && !handle.hasPrefix("did:")
  }

  /// Whether a conversation with these participants is a one-on-one chat.
  static func isOneOnOne(_ participants: [MLSParticipantViewModel], currentUserDID: String) -> Bool {
    otherParticipants(participants, currentUserDID: currentUserDID).count == 1
  }

  /// The title to show, or `nil` when neither a title nor anyone else is known yet, so the
  /// caller can use its own placeholder. In a one-on-one chat a stored title is shown only
  /// while the other person's profile has not loaded.
  static func resolve(
    storedTitle: String?,
    participants: [MLSParticipantViewModel],
    currentUserDID: String
  ) -> String? {
    let others = otherParticipants(participants, currentUserDID: currentUserDID)
    let title = storedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasTitle = !(title ?? "").isEmpty
    if others.count == 1, let other = others.first {
      // Until their profile loads, a stored title reads better than a DID placeholder.
      if !hasProfileName(other), hasTitle, let title {
        return title
      }
      return personName(other)
    }
    if hasTitle, let title {
      return title
    }
    guard !others.isEmpty else { return nil }
    return others.prefix(maximumListedNames).map(personName).joined(separator: ", ")
  }
}
