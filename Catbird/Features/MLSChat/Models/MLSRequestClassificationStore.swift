import Foundation

/// What the app already knows about whether an encrypted conversation is an incoming request.
enum MLSRequestClassification: Equatable, Sendable {
  /// Nothing known yet: the request gate must check before showing the conversation.
  case unknown
  /// Known not to be an incoming request waiting for this account's answer (an accepted chat,
  /// or one this account started). The gate shows the conversation at once and re-checks
  /// behind it.
  case notIncomingRequest
}

/// In-memory record of encrypted conversations known not to be incoming requests, so opening
/// one never waits on `listRequests` behind a spinner. Filled by the request gate's own
/// checks, by the conversation data source once it resolves consent, and by chats this
/// account starts. Nothing is persisted; an account's entries go when it signs out.
@MainActor
final class MLSRequestClassificationStore {
  static let shared = MLSRequestClassificationStore()

  private var known: [String: Set<String>] = [:]

  init() {}

  func classification(of conversationID: String, accountDID: String) -> MLSRequestClassification {
    known[accountDID.lowercased()]?.contains(conversationID) == true ? .notIncomingRequest : .unknown
  }

  /// A conversation row with no matching request proves it is not an incoming request only
  /// when the request list itself was read; a failed read proves nothing.
  nonisolated static func provesNotIncoming(requestsLoaded: Bool, hasMatchingRequest: Bool, hasConvo: Bool) -> Bool {
    requestsLoaded && !hasMatchingRequest && hasConvo
  }

  func recordNotIncomingRequest(_ conversationID: String, accountDID: String) {
    guard !conversationID.isEmpty, !accountDID.isEmpty else { return }
    known[accountDID.lowercased(), default: []].insert(conversationID)
  }

  /// A request was found for the conversation; forget anything recorded about it.
  func recordIncomingRequest(_ conversationID: String, accountDID: String) {
    known[accountDID.lowercased()]?.remove(conversationID)
  }

  func removeAll(accountDID: String) {
    known[accountDID.lowercased()] = nil
  }
}
