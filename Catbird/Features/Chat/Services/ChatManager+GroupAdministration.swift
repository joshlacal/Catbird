import Foundation
import OSLog
import Petrel

/// Errors from group administration calls, surfaced inline in the settings
/// sheet — the global chat error alert can't present over that sheet.
enum GroupAdminError: LocalizedError {
  case noClient
  case network(code: Int)
  case emptyResponse
  case invalidDID
  case underlying(Error)

  var errorDescription: String? {
    switch self {
    case .noClient:
      return String(
        localized: "You’re not signed in. Sign in and try again.",
        comment: "Group administration error when user is signed out"
      )
    case .network(let code):
      switch code {
      case 401:
        return String(
          localized: "Your session expired. Sign in again.",
          comment: "Group administration error on HTTP 401"
        )
      case 403:
        return String(
          localized: "You don’t have permission to do that.",
          comment: "Group administration error on HTTP 403"
        )
      default:
        return String(
          localized: "Something went wrong. Please try again.",
          comment: "Generic group administration error"
        )
      }
    case .emptyResponse:
      return String(
        localized: "Something went wrong. Please try again.",
        comment: "Generic group administration error"
      )
    case .invalidDID:
      return String(
        localized: "One of the selected accounts couldn’t be found.",
        comment: "Group administration error when a selected member DID is invalid"
      )
    case .underlying(let error):
      return UserFacingError.message(
        for: error,
        action: String(localized: "make this change", comment: "Action phrase when updating group settings fails")
      ) ?? String(
        localized: "Something went wrong. Please try again.",
        comment: "Generic group administration error"
      )
    }
  }
}

private let groupAdminLogger = Logger(subsystem: "blue.catbird", category: "ChatGroupAdmin")

// MARK: - Group Administration (chat.bsky.group.*)

extension ChatManager {
  /// Replaces (or inserts) the cached conversation with a server-returned copy
  /// so open views observing `conversations` refresh immediately.
  @MainActor
  private func applyUpdatedConversation(_ convo: ChatBskyConvoDefs.ConvoView) {
    if let index = conversations.firstIndex(where: { $0.id == convo.id }) {
      conversations[index] = convo
    } else {
      conversations.insert(convo, at: 0)
    }
    updateConversationsByStatus()
  }

  /// Re-fetches a conversation and updates the cache. Used after mutations
  /// whose responses don't carry the full updated ConvoView (join links).
  @MainActor
  func refreshConversation(convoId: String) async {
    if let convo = await getConversation(convoId: convoId) {
      applyUpdatedConversation(convo)
    }
  }

  @MainActor
  func renameGroup(convoId: String, name: String) async throws {
    guard let client else { throw GroupAdminError.noClient }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }

    do {
      let input = ChatBskyGroupEditGroup.Input(convoId: convoId, name: trimmed)
      let (responseCode, response) = try await client.chat.bsky.group.editGroup(input: input)
      guard responseCode >= 200 && responseCode < 300 else {
        throw GroupAdminError.network(code: responseCode)
      }
      guard let convo = response?.convo else { throw GroupAdminError.emptyResponse }
      applyUpdatedConversation(convo)
      groupAdminLogger.debug("Renamed group \(convoId)")
    } catch let error as GroupAdminError {
      throw error
    } catch {
      groupAdminLogger.error("renameGroup(\(convoId)) failed: \(error.localizedDescription)")
      throw GroupAdminError.underlying(error)
    }
  }

  @MainActor
  func addGroupMembers(convoId: String, memberDIDs: [String]) async throws {
    guard let client else { throw GroupAdminError.noClient }
    guard !memberDIDs.isEmpty else { return }

    let members: [DID]
    do {
      members = try memberDIDs.map { try DID(didString: $0) }
    } catch {
      throw GroupAdminError.invalidDID
    }

    do {
      let input = ChatBskyGroupAddMembers.Input(convoId: convoId, members: members)
      let (responseCode, response) = try await client.chat.bsky.group.addMembers(input: input)
      guard responseCode >= 200 && responseCode < 300 else {
        throw GroupAdminError.network(code: responseCode)
      }
      guard let convo = response?.convo else { throw GroupAdminError.emptyResponse }
      applyUpdatedConversation(convo)
      groupAdminLogger.debug("Added \(members.count) member(s) to group \(convoId)")
    } catch let error as GroupAdminError {
      throw error
    } catch {
      groupAdminLogger.error("addGroupMembers(\(convoId)) failed: \(error.localizedDescription)")
      throw GroupAdminError.underlying(error)
    }
  }

  @MainActor
  func removeGroupMember(convoId: String, memberDID: String) async throws {
    guard let client else { throw GroupAdminError.noClient }

    let member: DID
    do {
      member = try DID(didString: memberDID)
    } catch {
      throw GroupAdminError.invalidDID
    }

    do {
      let input = ChatBskyGroupRemoveMembers.Input(convoId: convoId, members: [member])
      let (responseCode, response) = try await client.chat.bsky.group.removeMembers(input: input)
      guard responseCode >= 200 && responseCode < 300 else {
        throw GroupAdminError.network(code: responseCode)
      }
      guard let convo = response?.convo else { throw GroupAdminError.emptyResponse }
      applyUpdatedConversation(convo)
      groupAdminLogger.debug("Removed member from group \(convoId)")
    } catch let error as GroupAdminError {
      throw error
    } catch {
      groupAdminLogger.error("removeGroupMember(\(convoId)) failed: \(error.localizedDescription)")
      throw GroupAdminError.underlying(error)
    }
  }

  /// Owner-only unlock; the lock direction lives on `lockConversation` in
  /// ChatManager since the leave flow depends on it.
  @MainActor
  func unlockConversation(convoId: String) async throws {
    guard let client else { throw GroupAdminError.noClient }

    do {
      let input = ChatBskyConvoUnlockConvo.Input(convoId: convoId)
      let (responseCode, response) = try await client.chat.bsky.convo.unlockConvo(input: input)
      guard responseCode >= 200 && responseCode < 300 else {
        throw GroupAdminError.network(code: responseCode)
      }
      if let convo = response?.convo {
        applyUpdatedConversation(convo)
      }
      groupAdminLogger.debug("Unlocked group \(convoId)")
    } catch let error as GroupAdminError {
      throw error
    } catch {
      groupAdminLogger.error("unlockConversation(\(convoId)) failed: \(error.localizedDescription)")
      throw GroupAdminError.underlying(error)
    }
  }

  // MARK: Join Links

  /// Enables the group's join link, creating one on first use. The responses
  /// only carry the JoinLinkView, so the cached convo is re-fetched afterward.
  @MainActor
  func enableJoinLink(
    convoId: String, requireApproval: Bool = false, joinRule: ChatBskyGroupDefs.JoinRule = .anyone
  ) async throws -> ChatBskyGroupDefs.JoinLinkView {
    guard let client else { throw GroupAdminError.noClient }

    let hasExistingLink = conversations
      .first(where: { $0.id == convoId })?
      .groupMetadata?.joinLink != nil

    do {
      let joinLink: ChatBskyGroupDefs.JoinLinkView
      if hasExistingLink {
        let input = ChatBskyGroupEnableJoinLink.Input(convoId: convoId)
        let (responseCode, response) = try await client.chat.bsky.group.enableJoinLink(input: input)
        guard responseCode >= 200 && responseCode < 300 else {
          throw GroupAdminError.network(code: responseCode)
        }
        guard let link = response?.joinLink else { throw GroupAdminError.emptyResponse }
        joinLink = link
      } else {
        let input = ChatBskyGroupCreateJoinLink.Input(
          convoId: convoId, requireApproval: requireApproval, joinRule: joinRule)
        let (responseCode, response) = try await client.chat.bsky.group.createJoinLink(input: input)
        guard responseCode >= 200 && responseCode < 300 else {
          throw GroupAdminError.network(code: responseCode)
        }
        guard let link = response?.joinLink else { throw GroupAdminError.emptyResponse }
        joinLink = link
      }
      await refreshConversation(convoId: convoId)
      groupAdminLogger.debug("Enabled join link for group \(convoId)")
      return joinLink
    } catch let error as GroupAdminError {
      throw error
    } catch {
      groupAdminLogger.error("enableJoinLink(\(convoId)) failed: \(error.localizedDescription)")
      throw GroupAdminError.underlying(error)
    }
  }

  @MainActor
  func disableJoinLink(convoId: String) async throws {
    guard let client else { throw GroupAdminError.noClient }

    do {
      let input = ChatBskyGroupDisableJoinLink.Input(convoId: convoId)
      let (responseCode, _) = try await client.chat.bsky.group.disableJoinLink(input: input)
      guard responseCode >= 200 && responseCode < 300 else {
        throw GroupAdminError.network(code: responseCode)
      }
      await refreshConversation(convoId: convoId)
      groupAdminLogger.debug("Disabled join link for group \(convoId)")
    } catch let error as GroupAdminError {
      throw error
    } catch {
      groupAdminLogger.error("disableJoinLink(\(convoId)) failed: \(error.localizedDescription)")
      throw GroupAdminError.underlying(error)
    }
  }

  // MARK: Join Requests

  @MainActor
  func listJoinRequests(convoId: String) async throws -> [ChatBskyGroupDefs.JoinRequestView] {
    guard let client else { throw GroupAdminError.noClient }

    do {
      let requests: [ChatBskyGroupDefs.JoinRequestView] = try await BlueskyChatPages.collect { cursor in
        guard self.client === client else { throw CancellationError() }
        let params = ChatBskyGroupListJoinRequests.Parameters(convoId: convoId, limit: 100, cursor: cursor)
        let (code, response) = try await client.chat.bsky.group.listJoinRequests(input: params)
        guard self.client === client else { throw CancellationError() }
        guard (200..<300).contains(code), let response else { throw GroupAdminError.network(code: code) }
        return (response.requests, response.cursor)
      }
      var seen = Set<String>()
      return requests.filter { seen.insert($0.requestedBy.did.didString()).inserted }
    } catch let error as GroupAdminError {
      throw error
    } catch {
      groupAdminLogger.error("listJoinRequests(\(convoId)) failed: \(error.localizedDescription)")
      throw GroupAdminError.underlying(error)
    }
  }

  @MainActor
  func approveJoinRequest(convoId: String, memberDID: String) async throws {
    guard let client else { throw GroupAdminError.noClient }

    let member: DID
    do {
      member = try DID(didString: memberDID)
    } catch {
      throw GroupAdminError.invalidDID
    }

    do {
      let input = ChatBskyGroupApproveJoinRequest.Input(convoId: convoId, member: member)
      let (responseCode, response) = try await client.chat.bsky.group.approveJoinRequest(input: input)
      guard responseCode >= 200 && responseCode < 300 else {
        throw GroupAdminError.network(code: responseCode)
      }
      if let convo = response?.convo {
        applyUpdatedConversation(convo)
      }
      groupAdminLogger.debug("Approved join request for group \(convoId)")
    } catch let error as GroupAdminError {
      throw error
    } catch {
      groupAdminLogger.error("approveJoinRequest(\(convoId)) failed: \(error.localizedDescription)")
      throw GroupAdminError.underlying(error)
    }
  }

  @MainActor
  func rejectJoinRequest(convoId: String, memberDID: String) async throws {
    guard let client else { throw GroupAdminError.noClient }

    let member: DID
    do {
      member = try DID(didString: memberDID)
    } catch {
      throw GroupAdminError.invalidDID
    }

    do {
      let input = ChatBskyGroupRejectJoinRequest.Input(convoId: convoId, member: member)
      let (responseCode, _) = try await client.chat.bsky.group.rejectJoinRequest(input: input)
      guard responseCode >= 200 && responseCode < 300 else {
        throw GroupAdminError.network(code: responseCode)
      }
      await refreshConversation(convoId: convoId)
      groupAdminLogger.debug("Rejected join request for group \(convoId)")
    } catch let error as GroupAdminError {
      throw error
    } catch {
      groupAdminLogger.error("rejectJoinRequest(\(convoId)) failed: \(error.localizedDescription)")
      throw GroupAdminError.underlying(error)
    }
  }

  /// Best-effort: clears the unread badge on the owner's join request list.
  @MainActor
  func markJoinRequestsRead(convoId: String) async {
    guard let client else { return }
    do {
      let input = ChatBskyGroupUpdateJoinRequestsRead.Input(convoId: convoId)
      let (responseCode, _) = try await client.chat.bsky.group.updateJoinRequestsRead(input: input)
      if responseCode >= 200 && responseCode < 300 {
        await refreshBlueskyUnreadCounts()
        await refreshConversation(convoId: convoId)
      }
    } catch {
      groupAdminLogger.warning("markJoinRequestsRead(\(convoId)) failed: \(error.localizedDescription)")
    }
  }
}

/// Cursors are scoped to a single endpoint, filter and account. A repeated
/// cursor is an incomplete response, never permission to loop indefinitely.
enum BlueskyChatPages {
  @MainActor
  static func collect<Item>(
    fetch: @MainActor (String?) async throws -> ([Item], String?)
  ) async throws -> [Item] {
    var cursor: String?
    var seen = Set<String>()
    var result: [Item] = []
    repeat {
      try Task.checkCancellation()
      let (items, next) = try await fetch(cursor)
      try Task.checkCancellation()
      result.append(contentsOf: items)
      guard let next, !next.isEmpty else { break }
      guard seen.insert(next).inserted else { throw GroupAdminError.emptyResponse }
      cursor = next
    } while true
    return result
  }
}

/// Outgoing requests are owned by the current user. They must never appear
/// among incoming requests eligible for accept, block or bulk decline.
struct BlueskyRequestSnapshot {
  var incoming: [ChatBskyConvoDefs.ConvoView] = []
  var outgoing: [ChatBskyGroupDefs.JoinRequestConvoView] = []

  init(_ items: [ChatBskyConvoListConvoRequests.OutputRequestsUnion]) {
    var incomingIDs = Set<String>()
    var outgoingIDs = Set<String>()
    for item in items {
      switch item {
      case .chatBskyConvoDefsConvoView(let convo):
        if incomingIDs.insert(convo.id).inserted { incoming.append(convo) }
      case .chatBskyGroupDefsJoinRequestConvoView(let request):
        if outgoingIDs.insert(request.convoId).inserted { outgoing.append(request) }
      case .unexpected:
        continue
      }
    }
  }

  /// Requests alone light up the tab, without adding their count to the
  /// number of accepted conversations that need attention.
  static func badge(for counts: ChatBskyConvoGetUnreadCounts.Output) -> Int {
    counts.unreadAcceptedConvos > 0 ? counts.unreadAcceptedConvos : (counts.unreadRequestConvos > 0 ? 1 : 0)
  }
}
