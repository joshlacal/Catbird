#if os(iOS)
  import Petrel
  import Synchronization
  import UIKit

  // MARK: - Native Post Section Content

  /// Shared view-model adapter over `NativeFeedRowContent` (main post) and
  /// `NativeFeedRowContent.ParentPostContent` (a post above it in a reply or thread row),
  /// retaining `NativeFeedRowPostBox` by reference to avoid copying `AppBskyFeedDefs.PostView`.
  struct NativePostSectionContent {
    let postBox: NativeFeedRowPostBox
    var post: AppBskyFeedDefs.PostView { postBox.post }
    let postID: String?
    let hasAppliedShadow: Bool
    let text: NSAttributedString
    let displayName: String
    let handle: String
    let timeText: String
    let timeAccessibilityLabel: String
    let verification: VerificationBadgeKind?
    let isAutomated: Bool
    let pronouns: String?
    let replyIndicator: NativeFeedRowReplyIndicatorContent?
    let languageLine: NativeFeedRowLanguageLineContent?
    let actionBarState: FeedActionBarState
    let actionBarCounts: FeedActionBarCounts?
    let avatarURL: URL?
    let embed: NativeFeedRowEmbedContent?
    let presentation: NativeFeedRowContent.Presentation?
    let metadataColor: UIColor
    let cardColors: NativeFeedRowCardColors
    let largerAltTextBadges: Bool
    let autoplayVideos: Bool
    let extras: NativeFeedRowSectionExtras

    init(rowContent content: NativeFeedRowContent) {
      self.postBox = content.postBox
      self.postID = content.postID
      self.hasAppliedShadow = content.hasAppliedShadow
      self.text = content.text
      self.displayName = content.displayName
      self.handle = content.handle
      self.timeText = content.timeText
      self.timeAccessibilityLabel = content.timeAccessibilityLabel
      self.verification = content.verification
      self.isAutomated = content.isAutomated
      self.pronouns = content.pronouns
      self.replyIndicator = content.replyIndicator
      self.languageLine = content.languageLine
      self.actionBarState = content.actionBarState
      self.actionBarCounts = content.actionBarCounts
      self.avatarURL = content.avatarURL
      self.embed = content.embed
      self.presentation = content.presentation
      self.metadataColor = content.metadataColor
      self.cardColors = content.cardColors
      self.largerAltTextBadges = content.largerAltTextBadges
      self.autoplayVideos = content.autoplayVideos
      self.extras = content.extras
    }

    init(parentContent content: NativeFeedRowContent.ParentPostContent, from rowContent: NativeFeedRowContent) {
      self.postBox = content.postBox
      self.postID = rowContent.postID
      self.hasAppliedShadow = content.hasAppliedShadow
      self.text = content.text
      self.displayName = content.displayName
      self.handle = content.handle
      self.timeText = content.timeText
      self.timeAccessibilityLabel = content.timeAccessibilityLabel
      self.verification = content.verification
      self.isAutomated = content.isAutomated
      self.pronouns = content.pronouns
      self.replyIndicator = content.replyIndicator
      self.languageLine = content.languageLine
      self.actionBarState = content.actionBarState
      self.actionBarCounts = content.actionBarCounts
      self.avatarURL = content.avatarURL
      self.embed = content.embed
      self.presentation = content.presentation
      self.metadataColor = rowContent.metadataColor
      self.cardColors = rowContent.cardColors
      self.largerAltTextBadges = rowContent.largerAltTextBadges
      self.autoplayVideos = rowContent.autoplayVideos
      self.extras = content.extras
    }
  }

  // MARK: - Configure Context & Embed Flags

  /// Bundled configuration parameters passed to `NativePostSectionController.configure(_:context:)`.
  struct NativePostSectionConfigureContext {
    let layout: FeedRowPostSectionLayout
    let origin: CGPoint
    let typography: FeedRowTypography
    let displayScale: CGFloat
    let actions: NativeFeedRowActions
    let shadowUpdates: (@Sendable (String) async -> AsyncStream<AppBskyFeedDefs.PostView>)?
  }

  /// Active optional embed views configured for the current post.
  struct NativePostEmbedFlags: Equatable {
    var hasImageGrid = false
    var hasExternalEmbed = false
    var hasQuoteCard = false
    var hasVideoEmbed = false
    var hasGalleryCarousel = false
    var hasLeaf = false

    static let none = NativePostEmbedFlags()
  }

  // MARK: - Shadow Observation

  /// Owns the task that applies a post's live counts. A separate `Sendable` object so the task is
  /// also cancelled when the owning cell or section is deallocated: `deinit` is not isolated to the
  /// main actor and cannot read `@MainActor` state.
  final class NativePostShadowObservation: Sendable {
    private let task = Mutex<Task<Void, Never>?>(nil)

    /// Cancels the current task and keeps `new` in its place.
    func replace(with new: Task<Void, Never>?) {
      task.withLock { current in
        current?.cancel()
        current = new
      }
    }

    deinit {
      task.withLock { $0?.cancel() }
    }
  }
#endif
