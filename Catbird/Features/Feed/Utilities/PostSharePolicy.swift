import Foundation
import Petrel

/// Which chats a post may be sent to, and which posts have a public link.
enum PostSharePolicy {
  /// Whether this account can send to a Bluesky chat now: accepted, unlocked, and not blocked either way.
  static func canSend(to conversation: ChatBskyConvoDefs.ConvoView, account: String) -> Bool {
    guard !conversation.id.isEmpty, conversation.status == .accepted, !conversation.isLockedForSending,
      conversation.members.contains(where: { $0.did.didString() == account })
    else { return false }
    guard !conversation.isGroupConversation else { return true }
    guard let peer = conversation.directDisplayMember(currentUserDID: account),
      peer.did.didString() != account
    else { return false }
    return peer.chatDisabled != true && peer.viewer?.blockedBy != true
      && peer.viewer?.blocking == nil && peer.viewer?.blockingByList == nil
  }

  /// Whether this chat is a request from the other person that hasn't been answered. Sending there would accept it.
  static func isUnansweredRequest(_ conversation: ChatBskyConvoDefs.ConvoView, account: String) -> Bool {
    guard conversation.status == .request else { return false }
    switch conversation.lastMessage {
    case .chatBskyConvoDefsMessageView(let message): return message.sender.did.didString() != account
    case .chatBskyConvoDefsDeletedMessageView(let message): return message.sender.did.didString() != account
    default: return false
    }
  }

  /// Links and chat embeds are limited to public post records.
  static func isPublicPost(_ post: AppBskyFeedDefs.PostView) -> Bool {
    post.uri.spaceRef == nil && post.uri.collectionNSID == AppBskyFeedPost.typeNSID
  }

  static func publicLink(for post: AppBskyFeedDefs.PostView) -> URL? {
    guard isPublicPost(post) else { return nil }
    return ActionButtonViewModel.shareURL(for: post)
  }
}
