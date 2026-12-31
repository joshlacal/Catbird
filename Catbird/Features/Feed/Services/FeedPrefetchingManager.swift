//
//  FeedPrefetchingManager.swift
//  Catbird
//
//  Created by Josh LaCalamito on 1/31/25.
//

import Foundation
import Petrel
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Manages prefetching of feed data for smoother user experience
actor FeedPrefetchingManager {
  // MARK: - Properties

  /// Shared singleton instance
  static let shared = FeedPrefetchingManager()

  /// Avatar size used by feed rows (48pt, AvatarSize.lg)
  private static let feedRowAvatarSize: CGFloat = 48.0

  /// Cached display scale for image request building
  private var cachedDisplayScale: CGFloat?

  @MainActor
  private static func resolveDisplayScale() -> CGFloat {
    #if os(iOS)
      let windowScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      if let activeScene = windowScenes.first(where: { $0.activationState == .foregroundActive }) {
        return max(activeScene.screen.scale, 1.0)
      }
      if let firstScene = windowScenes.first {
        return max(firstScene.screen.scale, 1.0)
      }
      let traitScale = UITraitCollection.current.displayScale
      return traitScale > 0 ? traitScale : 2.0
    #elseif os(macOS)
      return NSScreen.main?.backingScaleFactor ?? 2.0
    #else
      return 2.0
    #endif
  }

  private func currentPrefetchContext() async -> (policy: ModerationPolicy?, scale: CGFloat) {
    let cachedScale = cachedDisplayScale
    let (policy, scale) = await MainActor.run { () -> (ModerationPolicy?, CGFloat) in
      let policy = AppStateManager.shared.lifecycle.appState?.moderationPolicy
      if let cachedScale {
        return (policy, cachedScale)
      }
      return (policy, Self.resolveDisplayScale())
    }
    if cachedDisplayScale == nil {
      cachedDisplayScale = scale
    }
    return (policy, scale)
  }

  nonisolated private func shouldConcealAvatar(
    did: String?,
    labels: [ComAtprotoLabelDefs.Label]?,
    policy: ModerationPolicy?
  ) -> Bool {
    policy?.concealsAvatar(did: did, labels: labels) ?? false
  }

  nonisolated private func isMediaFilteredOrBlurred(
    post: AppBskyFeedDefs.PostView,
    policy: ModerationPolicy?
  ) -> Bool {
    guard let policy else { return false }
    let media = policy.decide(post: post).ui(.contentMedia)
    return media.filter || media.blur
  }
  // Initialize as private for singleton pattern
  private init() {}

  // MARK: - Public Methods

  /// Prefetch additional data for a specific boxed post without copying `FeedViewPost` across actors.
  /// Callers already on `@MainActor` may supply `policy` and `displayScale` to avoid hopping back
  /// onto the main actor for every prefetched row.
  func prefetchPostData(
    postBox: EquatableBox<AppBskyFeedDefs.FeedViewPost>,
    policy: ModerationPolicy? = nil,
    displayScale: CGFloat? = nil
  ) async {
    guard !Task.isCancelled else { return }
    let resolvedPolicy: ModerationPolicy?
    let resolvedScale: CGFloat
    if let policy, let displayScale {
      resolvedPolicy = policy
      resolvedScale = max(displayScale, 1)
    } else {
      let context = await currentPrefetchContext()
      resolvedPolicy = policy ?? context.policy
      resolvedScale = displayScale.map { max($0, 1) } ?? context.scale
    }
    await prefetchAvatarImageOptimized(
      for: postBox.value.post.author, policy: resolvedPolicy, scale: resolvedScale)

    if !isMediaFilteredOrBlurred(post: postBox.value.post, policy: resolvedPolicy),
       let embed = postBox.value.post.embed {
      await prefetchEmbedContentOptimized(embed: embed, policy: resolvedPolicy, scale: resolvedScale)
    }

    if let reply = postBox.value.reply {
      switch reply.parent {
      case .appBskyFeedDefsPostView(let parentPost):
        await prefetchAvatarImageOptimized(
          for: parentPost.author, policy: resolvedPolicy, scale: resolvedScale)
      default:
        break
      }
    }
  }

  func prefetchPostData(
    post: AppBskyFeedDefs.PostView,
    policy: ModerationPolicy? = nil,
    displayScale: CGFloat? = nil
  ) async {
    guard !Task.isCancelled else { return }
    let resolvedPolicy: ModerationPolicy?
    let resolvedScale: CGFloat
    if let policy, let displayScale {
      resolvedPolicy = policy
      resolvedScale = max(displayScale, 1)
    } else {
      let context = await currentPrefetchContext()
      resolvedPolicy = policy ?? context.policy
      resolvedScale = displayScale.map { max($0, 1) } ?? context.scale
    }
    await prefetchAvatarImageOptimized(for: post.author, policy: resolvedPolicy, scale: resolvedScale)
    
    if !isMediaFilteredOrBlurred(post: post, policy: resolvedPolicy),
       let embed = post.embed {
      await prefetchEmbedContentOptimized(embed: embed, policy: resolvedPolicy, scale: resolvedScale)
    }
  }

  // MARK: - Private Helper Methods

  /// Optimized avatar image prefetching with display-size request and moderation gating
  private func prefetchAvatarImageOptimized(
    for profile: AppBskyActorDefs.ProfileViewBasic,
    pointSize: CGFloat = FeedPrefetchingManager.feedRowAvatarSize,
    policy: ModerationPolicy?,
    scale: CGFloat
  ) async {
    guard !Task.isCancelled else { return }
    // P224: Gate on moderation policy so blurred avatars are not downloaded
    if shouldConcealAvatar(did: profile.did.didString(), labels: profile.labels, policy: policy) {
      return
    }

    let rawURL = profile.finalAvatarURL() ?? profile.avatar.flatMap { URL(string: $0.uriString()) }
    guard let rawURL else { return }

    guard let request = ImageRequestFactory.avatar(rawURL, pointSize: pointSize, scale: scale) else {
      return
    }

    // Skip if already decoded in memory cache
    if ImageLoadingManager.shared.pipeline.cache[request] != nil {
      return
    }

    await ImageLoadingManager.shared.startPrefetching(requests: [request])
  }

  /// Extract gallery URLs, capping at prefix(3) for 5+ items since only 2-3 fit on screen
  private func extractGalleryURLs(from galleryView: AppBskyEmbedGallery.View) -> [URL] {
    let items = galleryView.items
    let itemsToPrefetch = items.count <= 4 ? items : Array(items.prefix(3))
    return itemsToPrefetch.compactMap { item -> URL? in
      guard case .appBskyEmbedGalleryViewImage(let image) = item else { return nil }
      return URL(string: image.thumbnail.uriString())
    }
  }

  /// Optimized embed content prefetching with deduplication
  private func prefetchEmbedContentOptimized(
    embed: AppBskyFeedDefs.PostViewEmbedUnion,
    policy: ModerationPolicy?,
    scale: CGFloat
  ) async {
    guard !Task.isCancelled else { return }
    switch embed {
    case .appBskyEmbedImagesView(let imagesView):
      let imageURLs = imagesView.images.compactMap { URL(string: $0.thumb.uriString()) }
      if !imageURLs.isEmpty {
        await ImageLoadingManager.shared.startPrefetching(urls: imageURLs)
      }

    case .appBskyEmbedGalleryView(let galleryView):
      let imageURLs = extractGalleryURLs(from: galleryView)
      if !imageURLs.isEmpty {
        await ImageLoadingManager.shared.startPrefetching(urls: imageURLs)
      }

    case .appBskyEmbedExternalView(let externalView):
      if let thumbURL = externalView.external.thumb.flatMap({ URL(string: $0.uriString()) }) {
        if let request = ImageRequestFactory.image(
          thumbURL,
          pointSize: CGSize(width: 400, height: 210),
          scale: scale,
          contentMode: .aspectFill
        ) {
          if ImageLoadingManager.shared.pipeline.cache[request] == nil {
            await ImageLoadingManager.shared.startPrefetching(requests: [request])
          }
        } else {
          await ImageLoadingManager.shared.startPrefetching(urls: [thumbURL])
        }
      }

    case .appBskyEmbedRecordView(let recordView):
      switch recordView.record {
      case .appBskyEmbedRecordViewRecord(let record):
        await prefetchAvatarImageOptimized(
          for: record.author, pointSize: 20, policy: policy, scale: scale)
      default:
        break
      }

    case .appBskyEmbedRecordWithMediaView(let recordWithMediaView):
      switch recordWithMediaView.media {
      case .appBskyEmbedImagesView(let imagesView):
        let imageURLs = imagesView.images.compactMap { URL(string: $0.thumb.uriString()) }
        if !imageURLs.isEmpty {
          await ImageLoadingManager.shared.startPrefetching(urls: imageURLs)
        }
      case .appBskyEmbedGalleryView(let galleryView):
        let imageURLs = extractGalleryURLs(from: galleryView)
        if !imageURLs.isEmpty {
          await ImageLoadingManager.shared.startPrefetching(urls: imageURLs)
        }
      default:
        break
      }
      if case .appBskyEmbedRecordViewRecord(let record) = recordWithMediaView.record.record {
        await prefetchAvatarImageOptimized(
          for: record.author, pointSize: 20, policy: policy, scale: scale)
      }

    case .appBskyEmbedVideoView(let videoView):
      if let thumbURL = videoView.thumbnail?.url {
        await ImageLoadingManager.shared.startPrefetching(urls: [thumbURL])
      }

    case .unexpected:
      break
    }
  }
}
