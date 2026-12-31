#if os(iOS)
import UIKit

// MARK: - Feed Row Layout Store

/// Caches `FeedRowLayout`s, including those computed off the main actor ahead of display.
///
/// A layout is only ever served for the exact inputs it was computed from. The key holds every
/// input `FeedRowLayoutEngine` reads: the width, the typography generation, the header strings
/// (display name, handle, time text), the badge symbol, and the content signature, which together
/// with the typography determines the attributed text. A stale entry can therefore never give a
/// cell a frame set that disagrees with what it draws (the gap/overlap bug class).
///
/// Layouts arrive from a row preparation (`insert`), which computed them off the main actor
/// together with their key (`Prepared`); a miss in `layout(for:)` computes one on the calling
/// thread.
@MainActor
final class FeedRowLayoutStore {
  struct Key: Hashable, Sendable {
    let postID: String
    /// The exact requested width. It is not rounded: a layout computed for a neighbouring width
    /// would not match the cell's bounds.
    let width: CGFloat
    let typographyKey: Int
    let displayName: String
    let handle: String
    /// Changes with the clock ("9m", "10m", "1d") and sizes the name and handle.
    let timeText: String
    /// Follows the hide-verification-badges preference and decides whether a badge frame exists.
    let verificationSymbol: String?
    let isAutomated: Bool
    let pronounSize: CGSize?
    let hasReplyIndicator: Bool
      // Follows the reader's languages and the language-label setting; names the line and its
      // language, so "German" and "Translate from German" are different layouts.
      // periphery:ignore - used by synthesized Hashable conformance.
      let languageLineText: [String?]?
    let signature: FeedPostContentSignature
    let maxContentWidth: CGFloat?
    let displayScale: CGFloat
    let hasRepostBanner: Bool
      // A moderation change can remove the preview without changing the serialized post.
      let hasKnownLikers: Bool
    /// Changes with the clock for a quoted post's header time.
    let quoteTimeText: String?
    let quoteIsAutomated: Bool
    /// Whether the row renders a native parent post above the main post.
    let hasParentPost: Bool
    /// Changes with the clock for the parent post's header time.
    let parentTimeText: String?
    /// Follows hide-verification-badges for the parent post.
    let parentVerificationSymbol: String?
    let parentIsAutomated: Bool
    let parentPronounSize: CGSize?
    let parentHasReplyIndicator: Bool
      // periphery:ignore - used by synthesized Hashable conformance.
      let parentLanguageLineText: [String?]?
    /// Changes with the clock for a quoted post embedded inside the parent post.
    let parentQuoteTimeText: String?
    let parentQuoteIsAutomated: Bool
      // periphery:ignore - used by synthesized Hashable conformance.
      let hasPinnedBanner: Bool
      // periphery:ignore - used by synthesized Hashable conformance.
      /// The heights of the row's SwiftUI views, and what else changes a post's layout.
      let extras: [FeedRowSectionExtras]
      // periphery:ignore - used by synthesized Hashable conformance.
      let embedLeafHeights: [CGFloat?]
      // periphery:ignore - used by synthesized Hashable conformance.
      let earlier: [EarlierKey]

    nonisolated init(_ input: FeedRowLayoutInput) {
      postID = input.postID
      width = input.width
      typographyKey = input.typography.generationKey
      displayName = input.displayName
      handle = input.handle
      timeText = input.timeText
      verificationSymbol = input.verificationSymbol
      isAutomated = input.isAutomated
      pronounSize = input.pronounSize
      hasReplyIndicator = input.hasReplyIndicator
        languageLineText = input.languageLine?.layoutKey
      signature = input.contentSignature
      maxContentWidth = input.maxContentWidth
      displayScale = input.displayScale
      hasRepostBanner = input.hasRepostBanner
        hasKnownLikers = input.hasKnownLikers
      quoteTimeText = input.embed?.quoteTimeText
      quoteIsAutomated = input.embed?.quoteIsAutomated ?? false
      hasParentPost = input.parentPost != nil
      parentTimeText = input.parentPost?.timeText
      parentVerificationSymbol = input.parentPost?.verificationSymbol
      parentIsAutomated = input.parentPost?.isAutomated ?? false
      parentPronounSize = input.parentPost?.pronounSize
      parentHasReplyIndicator = input.parentPost?.hasReplyIndicator ?? false
        parentLanguageLineText = input.parentPost?.languageLine?.layoutKey
      parentQuoteTimeText = input.parentPost?.embed?.quoteTimeText
      parentQuoteIsAutomated = input.parentPost?.embed?.quoteIsAutomated ?? false
        hasPinnedBanner = input.hasPinnedBanner
        extras = [input.extras] + (input.parentPost.map { [$0.extras] } ?? [])
        embedLeafHeights = [input.embed?.leafHeight, input.parentPost?.embed?.leafHeight]
        earlier = input.earlier.map(EarlierKey.init)
    }
  }

    /// What can change about a post or notice further up the thread while the row's content stays the same.
    struct EarlierKey: Hashable, Sendable {
      // periphery:ignore - used by synthesized Hashable conformance.
      let texts: [String?]
      // periphery:ignore - used by synthesized Hashable conformance.
      let heights: [CGFloat?]
      // periphery:ignore - used by synthesized Hashable conformance.
      let extras: FeedRowSectionExtras?
      // periphery:ignore - used by synthesized Hashable conformance.
      let quoteIsAutomated: Bool

      nonisolated init(_ item: FeedRowLayoutInput.EarlierInput) {
        switch item {
        case .post(let post, let spacing):
          texts =
            [post.timeText, post.verificationSymbol, post.embed?.quoteTimeText] + (post.languageLine?.layoutKey ?? [])
          heights = [spacing, post.embed?.leafHeight, post.pronounSize?.width]
          extras = post.extras
          quoteIsAutomated = post.embed?.quoteIsAutomated ?? false
        case .notice(let height, let spacing):
          texts = []
          heights = [spacing, height]
          extras = nil
          quoteIsAutomated = false
        }
      }
    }

  /// A layout computed on any thread, with the key of the input it was computed from.
  struct Prepared: Sendable {
    let key: Key
    let layout: FeedRowLayout

    nonisolated init(_ input: FeedRowLayoutInput) {
      key = Key(input)
      layout = FeedRowLayoutEngine.layout(input)
    }
  }

  /// `nonisolated` so `init`'s default argument, evaluated outside the main actor, can read it.
  nonisolated static let defaultCapacity = 2048

  private var layouts: [Key: FeedRowLayout] = [:]
  private let capacity: Int

  var cachedCount: Int { layouts.count }
  /// How many layouts `layout(for:)` computed on the calling thread because none was cached.
  private(set) var computedOnCallCount = 0

  init(capacity: Int = FeedRowLayoutStore.defaultCapacity) {
    self.capacity = max(1, capacity)
  }

  /// The cached layout for `input`, or one computed now on the calling thread.
  func layout(for input: FeedRowLayoutInput) -> FeedRowLayout {
    let key = Key(input)
    if let cached = layouts[key] { return cached }
    // A miss: the row was not prepared ahead, so its text is laid out on the calling thread.
    let interval = PerformanceSignposts.beginInterval("FeedRowLayoutOnDemand")
    let layout = FeedRowLayoutEngine.layout(input)
    PerformanceSignposts.endInterval("FeedRowLayoutOnDemand", interval)
    computedOnCallCount += 1
    store(layout, for: key)
    return layout
  }

  /// Stores a layout a row preparation computed off the main actor.
  func insert(_ prepared: Prepared) {
    store(prepared.layout, for: prepared.key)
  }

  func invalidateAll() { layouts.removeAll(keepingCapacity: true) }

  // MARK: - Storage

  private func store(_ layout: FeedRowLayout, for key: Key) {
    if layouts[key] == nil, layouts.count >= capacity { layouts.removeAll(keepingCapacity: true) }
    layouts[key] = layout
  }
}
#endif
