import CatbirdMLSCore
import Foundation
import Petrel
import Observation

/// A post staged for sharing into a Bluesky or encrypted MLS conversation. Set by
/// the share picker, consumed once by `ConversationView` or `MLSConversationDetailView`
/// when the target conversation opens.
struct PendingChatShare: Identifiable {
  let id = UUID()
  let originSceneID: UUID
  let accountDID: String
  let convoId: String
  /// Strong ref sent as the `app.bsky.embed.record` message embed.
  let postRef: ComAtprotoRepoStrongRef
  /// Preview rendered in the composer's staged-post strip.
  let previewEmbed: ChatSharedPostPreview
  /// Rich post embed payload when sharing into an encrypted MLS conversation.
  var mlsPostEmbed: MLSPostEmbed?

  /// Staging changes only the attachment; typed text and reply context survive.
  func apply(to draft: inout BlueskyConversationDraft) {
    draft.attachedEmbed = previewEmbed
    draft.postRef = postRef
  }

  static func makePreviewEmbed(from post: AppBskyFeedDefs.PostView) -> ChatSharedPostPreview {
    let postText: String
    if let feedPost = post.record.decoded(AppBskyFeedPost.self) {
      postText = feedPost.text
    } else {
      postText = ""
    }

    return ChatSharedPostPreview(
      authorDisplayName: post.author.displayName,
      authorHandle: post.author.handle.description,
      text: postText
    )
  }

  static func makeMLSPostEmbed(from post: AppBskyFeedDefs.PostView) -> MLSPostEmbed {
    let postText: String
    if let feedPost = post.record.decoded(AppBskyFeedPost.self) {
      postText = feedPost.text
    } else {
      postText = ""
    }

    var images: [MLSPostImage]?
    if case let .appBskyEmbedImagesView(imagesView) = post.embed {
      let mapped = imagesView.images.compactMap { img -> MLSPostImage? in
        guard let fullsize = img.fullsize.url, let thumb = img.thumb.url else { return nil }
        return MLSPostImage(thumb: thumb, fullsize: fullsize, alt: img.alt)
      }
      images = mapped.isEmpty ? nil : mapped
    } else if case let .appBskyEmbedGalleryView(galleryView) = post.embed {
      let mapped = galleryView.items.compactMap { item -> MLSPostImage? in
        guard case let .appBskyEmbedGalleryViewImage(image) = item,
              let fullsize = image.fullsize.url,
              let thumb = image.thumbnail.url
        else {
          return nil
        }
        return MLSPostImage(thumb: thumb, fullsize: fullsize, alt: image.alt)
      }
      images = mapped.isEmpty ? nil : mapped
    }

    return MLSPostEmbed(
      uri: post.uri.uriString(),
      cid: post.cid.string,
      authorDid: post.author.did.description,
      authorHandle: post.author.handle.description,
      authorDisplayName: post.author.displayName,
      authorAvatar: post.author.finalAvatarURL(),
      text: postText,
      createdAt: post.indexedAt.date,
      likeCount: post.likeCount,
      replyCount: post.replyCount,
      repostCount: post.repostCount,
      images: images
    )
  }

  func resolvedMLSPostEmbed() -> MLSPostEmbed {
    if let mlsPostEmbed {
      return mlsPostEmbed
    }
    return MLSPostEmbed(
      uri: postRef.uri.uriString(),
      cid: postRef.cid.string,
      authorDid: "",
      authorHandle: previewEmbed.authorHandle ?? "",
      authorDisplayName: previewEmbed.authorDisplayName,
      authorAvatar: nil,
      text: previewEmbed.text,
      createdAt: Date(),
      likeCount: nil,
      replyCount: nil,
      repostCount: nil,
      images: nil
    )
  }
}

/// Scene, account and conversation ownership are explicit. A second window
/// showing the same chat cannot take the first window's pending attachment.
@MainActor
@Observable
final class PendingChatShareStore {
  static let shared = PendingChatShareStore()

  private struct Key: Hashable {
    let sceneID: UUID
    let accountDID: String
    let convoId: String
  }

  private var entries: [Key: PendingChatShare] = [:]
  private(set) var revision = 0

  // periphery:ignore - no caller since the share sheet sends directly; tests cover the readers until they go.
  func stage(_ share: PendingChatShare) {
    guard !share.accountDID.isEmpty, !share.convoId.isEmpty else { return }
    entries[Key(sceneID: share.originSceneID, accountDID: share.accountDID, convoId: share.convoId)] = share
    revision += 1
  }

  func peek(sceneID: UUID, accountDID: String, convoId: String) -> PendingChatShare? {
    entries[Key(sceneID: sceneID, accountDID: accountDID, convoId: convoId)]
  }

  @discardableResult
  func consume(sceneID: UUID, accountDID: String, convoId: String, expectedID: UUID) -> PendingChatShare? {
    let key = Key(sceneID: sceneID, accountDID: accountDID, convoId: convoId)
    guard entries[key]?.id == expectedID else { return nil }
    let share = entries.removeValue(forKey: key)
    revision += 1
    return share
  }

  /// Called when the owning context is invalidated. Other windows and accounts
  /// retain their handoffs; stale confirmations cannot claim the discarded IDs.
  func discard(sceneID: UUID, accountDID: String) {
    let remaining = entries.filter { $0.key.sceneID != sceneID || $0.key.accountDID != accountDID }
    guard remaining.count != entries.count else { return }
    entries = remaining
    revision += 1
  }

}
