//
//  BskyConversationEntity.swift
//  Catbird
//
//  App Intents entity for Bluesky direct-message conversations
//  (chat.bsky.convo). Hand-written: ConvoView's lastMessage is a union, which
//  the lexicon entity generator intentionally doesn't support. Runs entirely
//  against the standalone IntentClientProvider client — the chat service
//  proxy header (bskyChatDID) is applied automatically by the client.
//

import AppIntents
import Foundation
import Petrel

struct BskyConversationEntity: AppEntity {
  static var typeDisplayRepresentation = TypeDisplayRepresentation(
    name: LocalizedStringResource(
      "Bluesky Conversation",
      comment: "App Intents entity type name for a Bluesky direct-message conversation."
    ),
    numericFormat: LocalizedStringResource(
      "\(placeholder: .int) Bluesky conversations",
      comment: "Pluralized count of Bluesky direct-message conversations in Shortcuts."
    )
  )
  static var defaultQuery = BskyConversationQuery()

  let id: String
  let title: String
  let memberHandles: [String]
  let lastMessagePreview: String?
  let unreadCount: Int
  let muted: Bool

  init(from view: ChatBskyConvoDefs.ConvoView, currentUserDID: String?) {
    id = view.id
    let others = view.members.filter { $0.did.didString() != currentUserDID }
    let names = others.map { member in
      if let displayName = member.displayName, !displayName.isEmpty {
        return displayName
      }
      return "@\(member.handle.value)"
    }
    title = names.isEmpty
      ? String(
          localized: "Conversation",
          comment: "Fallback title for a Bluesky direct-message conversation with no other participants."
        )
      : names.joined(separator: ", ")
    memberHandles = others.map { $0.handle.value }
    if case .chatBskyConvoDefsMessageView(let message)? = view.lastMessage {
      lastMessagePreview = message.text.isEmpty ? nil : message.text
    } else {
      lastMessagePreview = nil
    }
    unreadCount = view.unreadCount
    muted = view.muted
  }

  var displayRepresentation: DisplayRepresentation {
    let subtitle: LocalizedStringResource?
    if unreadCount > 0 {
      subtitle = LocalizedStringResource(
        "\(unreadCount) unread",
        comment: "Unread count subtitle for a Bluesky direct-message conversation in Siri and Shortcuts."
      )
    } else if !memberHandles.isEmpty {
      let handles = memberHandles.map { "@\($0)" }.joined(separator: ", ")
      subtitle = LocalizedStringResource(
        "\(handles)",
        comment: "Participant handles subtitle for a Bluesky direct-message conversation in Siri and Shortcuts."
      )
    } else {
      subtitle = nil
    }
    return DisplayRepresentation(
      title: "\(title)",
      subtitle: subtitle
    )
  }
}

struct BskyConversationQuery: EntityQuery, EntityStringQuery {
  init() {}

  /// Resolve conversation identifiers strictly against the active account so
  /// Shortcuts/Siri queries never probe conversations across other signed-in accounts.
  static func candidateAccountDIDs(activeDID: String? = IntentAccountResolver.activeDID()) -> [String] {
    activeDID.map { [$0] } ?? []
  }

  func entities(for identifiers: [String]) async throws -> [BskyConversationEntity] {
    try await AppLockIntentGuard.requireUnlockedForDirectMessages()
    guard let activeDID = Self.candidateAccountDIDs().first else {
      throw IntentError.notSignedIn
    }
    guard !identifiers.isEmpty else { return [] }

    let client = try await IntentClientProvider.shared.client(for: activeDID)
    let currentDID = try await client.getDid()
    var results: [BskyConversationEntity] = []
    for identifier in identifiers {
      let response = try? await client.chat.bsky.convo.getConvo(
        input: ChatBskyConvoGetConvo.Parameters(convoId: identifier))
      if let response, (200..<300).contains(response.responseCode),
        let convo = response.data?.convo
      {
        results.append(BskyConversationEntity(from: convo, currentUserDID: currentDID))
      }
    }
    return results
  }

  func entities(matching string: String) async throws -> [BskyConversationEntity] {
    let all = try await Self.recentConversations(limit: 50)
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return all }
    return all.filter { convo in
      convo.title.localizedCaseInsensitiveContains(trimmed)
        || convo.memberHandles.contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }
  }

  func suggestedEntities() async throws -> [BskyConversationEntity] {
    try await Self.recentConversations(limit: 10)
  }

  static func recentConversations(limit: Int, accountDID: String? = nil) async throws
    -> [BskyConversationEntity]
  {
    try await AppLockIntentGuard.requireUnlockedForDirectMessages()
    let client = try await IntentClientProvider.shared.client(
      for: accountDID ?? IntentAccountResolver.activeDID())
    let currentDID = try await client.getDid()
    let output = try unwrapIntentResponse(
      await client.chat.bsky.convo.listConvos(
        input: ChatBskyConvoListConvos.Parameters(limit: min(max(limit, 1), 100))))
    return output.convos.map { BskyConversationEntity(from: $0, currentUserDID: currentDID) }
  }
}
