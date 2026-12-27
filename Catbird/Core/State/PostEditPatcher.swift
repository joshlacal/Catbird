import Foundation
import Petrel

/// Pure in-place patcher that replaces stale `PostView` copies matching an edited post's URI
/// whenever the CID differs, preserving surrounding feed, reply, slice, and thread metadata.
enum PostEditPatcher {
  static func patch(
    _ post: AppBskyFeedDefs.PostView,
    with updated: AppBskyFeedDefs.PostView
  ) -> (value: AppBskyFeedDefs.PostView, changed: Bool) {
    guard post.uri == updated.uri, post.cid != updated.cid else {
      return (post, false)
    }
    return (updated, true)
  }

  static func patch(
    _ posts: [AppBskyFeedDefs.PostView],
    with updated: AppBskyFeedDefs.PostView
  ) -> (items: [AppBskyFeedDefs.PostView], changed: Bool) {
    var result = posts
    var changed = false
    for index in result.indices {
      let patched = patch(result[index], with: updated)
      if patched.changed {
        result[index] = patched.value
        changed = true
      }
    }
    return (result, changed)
  }

  static func patch(
    _ reply: AppBskyFeedDefs.ReplyRef,
    with updated: AppBskyFeedDefs.PostView
  ) -> (value: AppBskyFeedDefs.ReplyRef, changed: Bool) {
    var changed = false

    let patchedRoot: AppBskyFeedDefs.ReplyRefRootUnion
    if case .appBskyFeedDefsPostView(let rootPost) = reply.root {
      let result = patch(rootPost, with: updated)
      if result.changed {
        patchedRoot = .appBskyFeedDefsPostView(result.value)
        changed = true
      } else {
        patchedRoot = reply.root
      }
    } else {
      patchedRoot = reply.root
    }

    let patchedParent: AppBskyFeedDefs.ReplyRefParentUnion
    if case .appBskyFeedDefsPostView(let parentPost) = reply.parent {
      let result = patch(parentPost, with: updated)
      if result.changed {
        patchedParent = .appBskyFeedDefsPostView(result.value)
        changed = true
      } else {
        patchedParent = reply.parent
      }
    } else {
      patchedParent = reply.parent
    }

    guard changed else {
      return (reply, false)
    }

    let replacement = AppBskyFeedDefs.ReplyRef(
      root: patchedRoot,
      parent: patchedParent,
      grandparentAuthor: reply.grandparentAuthor
    )
    return (replacement, true)
  }

  static func patch(
    _ feedViewPost: AppBskyFeedDefs.FeedViewPost,
    with updated: AppBskyFeedDefs.PostView
  ) -> (value: AppBskyFeedDefs.FeedViewPost, changed: Bool) {
    let patchedPost = patch(feedViewPost.post, with: updated)
    let patchedReply: (value: AppBskyFeedDefs.ReplyRef?, changed: Bool)
    if let reply = feedViewPost.reply {
      let result = patch(reply, with: updated)
      patchedReply = (result.value, result.changed)
    } else {
      patchedReply = (nil, false)
    }

    guard patchedPost.changed || patchedReply.changed else {
      return (feedViewPost, false)
    }

    let replacement = AppBskyFeedDefs.FeedViewPost(
      post: patchedPost.value,
      reply: patchedReply.value,
      opThreadPostIndex: feedViewPost.opThreadPostIndex,
      opThreadPostCount: feedViewPost.opThreadPostCount,
      reason: feedViewPost.reason,
      feedContext: feedViewPost.feedContext,
      reqId: feedViewPost.reqId,
      extraFields: feedViewPost.extraFields
    )
    return (replacement, true)
  }

  static func patch(
    _ feedViewPosts: [AppBskyFeedDefs.FeedViewPost],
    with updated: AppBskyFeedDefs.PostView
  ) -> (items: [AppBskyFeedDefs.FeedViewPost], changed: Bool) {
    var result = feedViewPosts
    var changed = false
    for index in result.indices {
      let patched = patch(result[index], with: updated)
      if patched.changed {
        result[index] = patched.value
        changed = true
      }
    }
    return (result, changed)
  }

  static func patch(
    _ boxedFeedViewPosts: [EquatableBox<AppBskyFeedDefs.FeedViewPost>],
    with updated: AppBskyFeedDefs.PostView
  ) -> (items: [EquatableBox<AppBskyFeedDefs.FeedViewPost>], changed: Bool) {
    var result = boxedFeedViewPosts
    var changed = false
    for index in result.indices {
      let patched = patch(result[index].value, with: updated)
      if patched.changed {
        result[index] = EquatableBox(patched.value)
        changed = true
      }
    }
    return (result, changed)
  }

  static func patch(
    _ sliceItem: FeedSliceItem,
    with updated: AppBskyFeedDefs.PostView
  ) -> (value: FeedSliceItem, changed: Bool) {
    let patchedPost = patch(sliceItem.post, with: updated)
    guard patchedPost.changed else {
      return (sliceItem, false)
    }
    let updatedRecord = updated.record.decoded(AppBskyFeedPost.self) ?? sliceItem.record
    let replacement = FeedSliceItem(
      post: patchedPost.value,
      record: updatedRecord,
      parentAuthor: sliceItem.parentAuthor
    )
    return (replacement, true)
  }

  static func patch(
    _ sliceItems: [FeedSliceItem],
    with updated: AppBskyFeedDefs.PostView
  ) -> (items: [FeedSliceItem], changed: Bool) {
    var result = sliceItems
    var changed = false
    for index in result.indices {
      let patched = patch(result[index], with: updated)
      if patched.changed {
        result[index] = patched.value
        changed = true
      }
    }
    return (result, changed)
  }

  static func patch(
    _ item: AppBskyUnspeccedGetPostThreadV2.ThreadItem,
    with updated: AppBskyFeedDefs.PostView
  ) -> (value: AppBskyUnspeccedGetPostThreadV2.ThreadItem, changed: Bool) {
    guard case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = item.value else {
      return (item, false)
    }
    let patchedPost = patch(itemPost.post, with: updated)
    guard patchedPost.changed else {
      return (item, false)
    }
    let patchedItemPost = AppBskyUnspeccedDefs.ThreadItemPost(
      post: patchedPost.value,
      moreParents: itemPost.moreParents,
      moreReplies: itemPost.moreReplies,
      opThread: itemPost.opThread,
      opThreadPostIndex: itemPost.opThreadPostIndex,
      opThreadPostCount: itemPost.opThreadPostCount,
      hiddenByThreadgate: itemPost.hiddenByThreadgate,
      mutedByViewer: itemPost.mutedByViewer,
      extraFields: itemPost.extraFields
    )
    let replacement = AppBskyUnspeccedGetPostThreadV2.ThreadItem(
      uri: item.uri,
      depth: item.depth,
      value: .appBskyUnspeccedDefsThreadItemPost(patchedItemPost)
    )
    return (replacement, true)
  }

  static func patch(
    _ items: [AppBskyUnspeccedGetPostThreadV2.ThreadItem],
    with updated: AppBskyFeedDefs.PostView
  ) -> (items: [AppBskyUnspeccedGetPostThreadV2.ThreadItem], changed: Bool) {
    var result = items
    var changed = false
    for index in result.indices {
      let patched = patch(result[index], with: updated)
      if patched.changed {
        result[index] = patched.value
        changed = true
      }
    }
    return (result, changed)
  }

  static func patch(
    _ item: AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem,
    with updated: AppBskyFeedDefs.PostView
  ) -> (value: AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem, changed: Bool) {
    guard case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = item.value else {
      return (item, false)
    }
    let patchedPost = patch(itemPost.post, with: updated)
    guard patchedPost.changed else {
      return (item, false)
    }
    let patchedItemPost = AppBskyUnspeccedDefs.ThreadItemPost(
      post: patchedPost.value,
      moreParents: itemPost.moreParents,
      moreReplies: itemPost.moreReplies,
      opThread: itemPost.opThread,
      opThreadPostIndex: itemPost.opThreadPostIndex,
      opThreadPostCount: itemPost.opThreadPostCount,
      hiddenByThreadgate: itemPost.hiddenByThreadgate,
      mutedByViewer: itemPost.mutedByViewer,
      extraFields: itemPost.extraFields
    )
    let replacement = AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem(
      uri: item.uri,
      depth: item.depth,
      value: .appBskyUnspeccedDefsThreadItemPost(patchedItemPost)
    )
    return (replacement, true)
  }

  static func patch(
    _ items: [AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem],
    with updated: AppBskyFeedDefs.PostView
  ) -> (items: [AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem], changed: Bool) {
    var result = items
    var changed = false
    for index in result.indices {
      let patched = patch(result[index], with: updated)
      if patched.changed {
        result[index] = patched.value
        changed = true
      }
    }
    return (result, changed)
  }
}
