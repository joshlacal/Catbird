#if os(iOS)
import AVFoundation
import Nuke
import OSLog
import Petrel
import SwiftUI
import UIKit

private let coordinatorLogger = Logger(subsystem: "blue.catbird", category: "NativeFeedRow")

// MARK: - Native Feed Row Coordinator

  /// The feed controller's half of native rows: builds what a `NativeFeedPostCell` draws and does for
  /// every post of the feed, prepares rows ahead of display, and hosts the sheets and
/// alerts the rows' menus present. One per feed controller.
///
/// Decisions and prepared rows are computed once per post and kept while the post's content
/// signature and the row settings (moderation policy, fonts, link style, badge preference, theme
/// colours, size class) stay the same. The controller calls `beginSnapshot` before every snapshot it
/// applies, so cells configured between snapshots read the settings that snapshot captured.
///
/// Rows about to scroll in are prepared off the main actor (`prepareRows`): their decisions, the
/// attributed text, header and count strings, layouts and time strings. Configuring a prepared
/// row then only looks these up. What stays on the main actor, and why:
/// - reading the SwiftData post and its decoded entry (`NativeFeedRowSupport.Entry`), since the
///   model belongs to the main actor;
/// - the relative time text, computed again at configuration so a row whose minute ticked over
///   since it was prepared shows the new time (it then gets a layout for the new text);
/// - the action bar's state, which reads live counts, the share origin and the signed-in account;
/// - the header labels' attributed strings: `FeedPostHeaderLineView.configure` builds three short
///   ones from the prepared name, handle and time strings as it fills its labels, which are views
///   and belong to the main actor; they are cheap, and carrying them through the preparation would
///   only move their construction, not the label updates.
///
/// `preparer` holds the preparation queue and batches. `PreparationSource` answers it from this
/// coordinator's snapshot and stores what it prepares.
@MainActor
final class NativeFeedRowCoordinator {
  /// How one post renders.
  enum Decision: Sendable {
    case native(Row)
      /// The stored entry cannot be read, so its row is empty.
      case unreadable
  }

    /// A feed row, with everything that does not change with the clock or the
  /// width already resolved.
  /// Reference type (`final class`, immutable) so passing `Row` across `Decision`, dictionary
  /// lookups, cell dequeue, and `content(for:)` copies an 8-byte pointer instead of multi-KB
  /// `AppBskyFeedDefs.PostView` value structs.
  /// `@unchecked Sendable`: every stored property is immutable and thread-safe once `decide`
  /// builds it, so a row decided off the main actor can be handed to it.
  final class Row: @unchecked Sendable {
    let postID: String
    let postBox: NativeFeedRowPostBox
    var post: AppBskyFeedDefs.PostView { postBox.post }
    let postURIString: String
      /// Pre-validated AppIntents entity identifier string (`AppEntityAnnotationIdentifiers.postURI`)
      /// resolved once off the main actor so cell dequeue never re-scans URI schemes or prefixes.
      let entityURIString: String?
    let authorDIDString: String
    let contentAccessibilityIdentifier: String
    let avatarAccessibilityLabel: String
    let createdAt: Date
    /// Empty when the author's display name is blank (`PostHeaderView` then shows only the handle).
    let displayName: String
    let handle: String
    let nameAttributedText: NSAttributedString
    let handleAttributedText: NSAttributedString
      /// `nil` for a blank display name and when badges are hidden, as on a SwiftUI post.
    let verification: VerificationBadgeKind?
    let isAutomated: Bool
    let pronouns: String?
    let pronounSize: CGSize?
    let replyIndicator: NativeFeedRowReplyIndicatorContent?
      let languageLine: NativeFeedRowLanguageLineContent?
    let text: NSAttributedString
    let signature: FeedPostContentSignature
    /// The post's reply, repost and like counts as the action bar draws them.
    let counts: FeedActionBarCounts
      /// Whether the post has a share link (`PostSharePolicy.publicLink`); its author and URI
    /// do not change with live counts.
    let canCopyLink: Bool
    /// The author's avatar (`finalAvatarURL()`).
    let avatarURL: URL?
    /// Prebuilt Nuke avatar request for `settings.displayScale`, avoiding main-actor URL rewriting
    /// and request construction on every cell dequeue.
    let avatarRequest: ImageRequest?
    /// Optional repost attribution banner resolved off the main actor.
    let repost: NativeFeedRowRepostContent?
    /// Optional native embed payload resolved off the main actor.
    let embed: PreparedEmbed?
    /// Optional parent post resolved off the main actor for 2-post reply context rows.
    let parentPost: PreparedParentPost?
      let extras: FeedRowPreparedExtras?
      /// Whether the row shows a "Pinned" line above the post.
      let isPinned: Bool
      /// What stands above the parent post, from the top of the row.
      let earlier: [FeedRowPreparedEarlier]
      /// The Smart Filter that collapses the row until the reader asks to see it; `nil` for most rows.
      let collapsingRuleID: String?

      /// Whether some part of the row is a SwiftUI view, whose height only the main actor can measure.
      var needsMeasuring: Bool {
        if collapsingRuleID != nil { return true }
        var sections: [any PreparedPostSection] = [self]
        if let parentPost { sections.append(parentPost) }
        for item in earlier {
          guard case .post(let post) = item else { return true }
          sections.append(post)
        }
        return sections.contains { section in
          if case .leaf? = section.embed { return true }
          return section.extras?.hasLeaves == true
        }
      }

    /// Structural reuse pool for `NativeFeedPostCell` so plain cells never retain heavy subtrees.
      var cellArchetype: NativeFeedCellArchetype {
        if parentPost != nil { return .reply }
        switch embed {
        case nil: return .plain
        case .images: return .images
        case .external: return .external
        case .quote, .recordWithMedia, .recordWithExternal: return .quote
        case .video, .recordWithVideo: return .video
        case .galleryCarousel, .recordWithGallery: return .gallery
        case .leaf: return .leaf
        }
      }

      init(
        postID: String,
        postBox: NativeFeedRowPostBox,
        postURIString: String,
        authorDIDString: String,
        contentAccessibilityIdentifier: String,
        avatarAccessibilityLabel: String,
        createdAt: Date,
        displayName: String,
        handle: String,
        nameAttributedText: NSAttributedString,
        handleAttributedText: NSAttributedString,
        verification: VerificationBadgeKind?,
        isAutomated: Bool = false,
        pronouns: String? = nil,
        pronounSize: CGSize? = nil,
        replyIndicator: NativeFeedRowReplyIndicatorContent? = nil,
        languageLine: NativeFeedRowLanguageLineContent? = nil,
        text: NSAttributedString,
        signature: FeedPostContentSignature,
        counts: FeedActionBarCounts,
        canCopyLink: Bool,
        avatarURL: URL?,
        avatarRequest: ImageRequest? = nil,
        repost: NativeFeedRowRepostContent?,
        embed: PreparedEmbed?,
        parentPost: PreparedParentPost?,
        extras: FeedRowPreparedExtras? = nil,
        isPinned: Bool = false,
        earlier: [FeedRowPreparedEarlier] = [],
        collapsingRuleID: String? = nil
      ) {
        self.extras = extras
        self.isPinned = isPinned
        self.earlier = earlier
        self.collapsingRuleID = collapsingRuleID
      self.postID = postID
      self.postBox = postBox
      self.postURIString = postURIString
        self.entityURIString = AppEntityAnnotationIdentifiers.postURI(postURIString)
      self.authorDIDString = authorDIDString
      self.contentAccessibilityIdentifier = contentAccessibilityIdentifier
      self.avatarAccessibilityLabel = avatarAccessibilityLabel
      self.createdAt = createdAt
      self.displayName = displayName
      self.handle = handle
      self.nameAttributedText = nameAttributedText
      self.handleAttributedText = handleAttributedText
      self.verification = verification
      self.isAutomated = isAutomated
      self.pronouns = pronouns
      self.pronounSize = pronounSize
      self.replyIndicator = replyIndicator
        self.languageLine = languageLine
      self.text = text
      self.signature = signature
      self.counts = counts
      self.canCopyLink = canCopyLink
      self.avatarURL = avatarURL
      self.avatarRequest = avatarRequest
      self.repost = repost
      self.embed = embed
      self.parentPost = parentPost
    }

      // periphery:ignore - convenience initializer used by the native row tests.
      convenience init(
        postID: String,
        post: AppBskyFeedDefs.PostView,
        postURIString: String,
        authorDIDString: String,
        contentAccessibilityIdentifier: String,
        avatarAccessibilityLabel: String,
        createdAt: Date,
        displayName: String,
        handle: String,
        nameAttributedText: NSAttributedString,
        handleAttributedText: NSAttributedString,
        verification: VerificationBadgeKind?,
        isAutomated: Bool = false,
        pronouns: String? = nil,
        pronounSize: CGSize? = nil,
        replyIndicator: NativeFeedRowReplyIndicatorContent? = nil,
        languageLine: NativeFeedRowLanguageLineContent? = nil,
        text: NSAttributedString,
        signature: FeedPostContentSignature,
        counts: FeedActionBarCounts,
        canCopyLink: Bool,
        avatarURL: URL?,
        avatarRequest: ImageRequest? = nil,
        repost: NativeFeedRowRepostContent?,
        embed: PreparedEmbed?,
        parentPost: PreparedParentPost?
      ) {
      self.init(
        postID: postID, postBox: NativeFeedRowPostBox(post), postURIString: postURIString,
        authorDIDString: authorDIDString, contentAccessibilityIdentifier: contentAccessibilityIdentifier,
        avatarAccessibilityLabel: avatarAccessibilityLabel, createdAt: createdAt, displayName: displayName,
        handle: handle, nameAttributedText: nameAttributedText, handleAttributedText: handleAttributedText,
        verification: verification, isAutomated: isAutomated, pronouns: pronouns, pronounSize: pronounSize,
          replyIndicator: replyIndicator, languageLine: languageLine, text: text, signature: signature, counts: counts,
        canCopyLink: canCopyLink, avatarURL: avatarURL, avatarRequest: avatarRequest, repost: repost, embed: embed,
        parentPost: parentPost)
    }

    /// Clock-independent parent post payload resolved in `decide`.
    final class PreparedParentPost: @unchecked Sendable {
      let postBox: NativeFeedRowPostBox
      var post: AppBskyFeedDefs.PostView { postBox.post }
      let postURIString: String
      let authorDIDString: String
      let contentAccessibilityIdentifier: String
      let avatarAccessibilityLabel: String
      let createdAt: Date
      let displayName: String
      let handle: String
      let nameAttributedText: NSAttributedString
      let handleAttributedText: NSAttributedString
      let verification: VerificationBadgeKind?
      let isAutomated: Bool
      let pronouns: String?
      let pronounSize: CGSize?
      let replyIndicator: NativeFeedRowReplyIndicatorContent?
        let languageLine: NativeFeedRowLanguageLineContent?
      let text: NSAttributedString
      let counts: FeedActionBarCounts
      let canCopyLink: Bool
      let avatarURL: URL?
      let avatarRequest: ImageRequest?
      let embed: PreparedEmbed?
        let extras: FeedRowPreparedExtras?

        init(
          postBox: NativeFeedRowPostBox,
          postURIString: String,
          authorDIDString: String,
          contentAccessibilityIdentifier: String,
          avatarAccessibilityLabel: String,
          createdAt: Date,
          displayName: String,
          handle: String,
          nameAttributedText: NSAttributedString,
          handleAttributedText: NSAttributedString,
          verification: VerificationBadgeKind?,
          isAutomated: Bool = false,
          pronouns: String? = nil,
          pronounSize: CGSize? = nil,
          replyIndicator: NativeFeedRowReplyIndicatorContent? = nil,
          languageLine: NativeFeedRowLanguageLineContent? = nil,
          text: NSAttributedString,
          counts: FeedActionBarCounts,
          canCopyLink: Bool,
          avatarURL: URL?,
          avatarRequest: ImageRequest? = nil,
          embed: PreparedEmbed?,
          extras: FeedRowPreparedExtras? = nil
        ) {
          self.extras = extras
        self.postBox = postBox
        self.postURIString = postURIString
        self.authorDIDString = authorDIDString
        self.contentAccessibilityIdentifier = contentAccessibilityIdentifier
        self.avatarAccessibilityLabel = avatarAccessibilityLabel
        self.createdAt = createdAt
        self.displayName = displayName
        self.handle = handle
        self.nameAttributedText = nameAttributedText
        self.handleAttributedText = handleAttributedText
        self.verification = verification
        self.isAutomated = isAutomated
        self.pronouns = pronouns
        self.pronounSize = pronounSize
        self.replyIndicator = replyIndicator
          self.languageLine = languageLine
        self.text = text
        self.counts = counts
        self.canCopyLink = canCopyLink
        self.avatarURL = avatarURL
        self.avatarRequest = avatarRequest
        self.embed = embed
      }

        // periphery:ignore - convenience initializer used by the native row tests.
        convenience init(
          post: AppBskyFeedDefs.PostView,
          postURIString: String,
          authorDIDString: String,
          contentAccessibilityIdentifier: String,
          avatarAccessibilityLabel: String,
          createdAt: Date,
          displayName: String,
          handle: String,
          nameAttributedText: NSAttributedString,
          handleAttributedText: NSAttributedString,
          verification: VerificationBadgeKind?,
          isAutomated: Bool = false,
          pronouns: String? = nil,
          pronounSize: CGSize? = nil,
          replyIndicator: NativeFeedRowReplyIndicatorContent? = nil,
          languageLine: NativeFeedRowLanguageLineContent? = nil,
          text: NSAttributedString,
          counts: FeedActionBarCounts,
          canCopyLink: Bool,
          avatarURL: URL?,
          avatarRequest: ImageRequest? = nil,
          embed: PreparedEmbed?
        ) {
        self.init(
          postBox: NativeFeedRowPostBox(post), postURIString: postURIString,
          authorDIDString: authorDIDString, contentAccessibilityIdentifier: contentAccessibilityIdentifier,
          avatarAccessibilityLabel: avatarAccessibilityLabel, createdAt: createdAt, displayName: displayName,
          handle: handle, nameAttributedText: nameAttributedText, handleAttributedText: handleAttributedText,
          verification: verification, isAutomated: isAutomated, pronouns: pronouns, pronounSize: pronounSize,
            replyIndicator: replyIndicator, languageLine: languageLine, text: text, counts: counts,
            canCopyLink: canCopyLink, avatarURL: avatarURL, avatarRequest: avatarRequest, embed: embed)
      }
    }

    /// Clock-independent embed payload resolved in `decide`. Quote relative times are applied when
    /// building layout inputs and cell content.
    enum PreparedEmbed: @unchecked Sendable {
      case images(NativeFeedRowEmbedContent.ImagesContent)
      case external(NativeFeedRowEmbedContent.ExternalContent)
      case quote(PreparedQuote)
      case recordWithMedia(media: NativeFeedRowEmbedContent.ImagesContent, quote: PreparedQuote)
      case video(NativeFeedRowEmbedContent.VideoContent)
      case recordWithVideo(video: NativeFeedRowEmbedContent.VideoContent, quote: PreparedQuote)
      case recordWithExternal(external: NativeFeedRowEmbedContent.ExternalContent, quote: PreparedQuote)
      case galleryCarousel(NativeFeedRowEmbedContent.ImagesContent)
      case recordWithGallery(gallery: NativeFeedRowEmbedContent.ImagesContent, quote: PreparedQuote)
        /// Drawn by `PostEmbed`, the SwiftUI view of the other screens.
        case leaf

        /// The quote the row draws itself, below other media or alone.
        var quote: PreparedQuote? {
          switch self {
          case .quote(let quote), .recordWithMedia(_, let quote), .recordWithVideo(_, let quote),
            .recordWithExternal(_, let quote), .recordWithGallery(_, let quote):
            return quote
          case .images, .external, .video, .galleryCarousel, .leaf:
            return nil
          }
        }

        var quoteIndexedAt: Date? {
          quote?.indexedAt
      }
    }

    struct PreparedQuote: @unchecked Sendable {
      let uri: ATProtocolURI
      let authorDID: String
      let displayName: String
      let handle: String
      let indexedAt: Date
      let verification: VerificationBadgeKind?
      let isAutomated: Bool
      let avatarURL: URL?
      let avatarRequest: ImageRequest?
      let nameAttributedText: NSAttributedString
      let handleAttributedText: NSAttributedString
      let bodyAttributedText: NSAttributedString?
      let images: NativeFeedRowEmbedContent.ImagesContent?
      let external: NativeFeedRowEmbedContent.ExternalContent?
      let video: NativeFeedRowEmbedContent.VideoContent?
        /// A quoted gallery of five or more photos, drawn as a carousel.
        let gallery: NativeFeedRowEmbedContent.ImagesContent?
        let staleQuote: StaleQuoteState?
        let showsStaleQuoteCIDDiff: Bool
    }
  }

  // MARK: - State

    private let navigationPath: Binding<CatbirdNavigationPath>
  private var appState: AppState
  private var sceneContext: SceneNavigationContext
  private var feedInteractionTarget: FeedInteractionTarget?
    /// A preference belongs to an exposure in the current feed, never to an expanded parent.
    var preferenceForRow: (@MainActor (String) -> FeedRowPreference?)?

  let layoutStore: FeedRowLayoutStore
  private let presentationModel = NativeRowPresentationModel()
  private let mediaZoomPresenter = NativeRowMediaZoomPresenter()
  private weak var presentingController: UIViewController?
  private var presentationHost: UIHostingController<AnyView>?

  private var settings: Settings?
  /// The collection view's traits at the last snapshot, to re-resolve settings when they change.
  private var traits: UITraitCollection?
  private var posts: [String: CachedFeedViewPost] = [:]
  private var signatures: [String: FeedPostContentSignature] = [:]
  private var decisions: [String: (signature: FeedPostContentSignature, decision: Decision)] = [:]
    /// One post of a feed row.
    typealias SectionKey = FeedPostTranslator.Key
    /// The link cards that gave way to their site's player, until the reader closes it or the row leaves
    /// the feed.
    private var openPlayers: [SectionKey: URL] = [:]
    /// The GIFs from links that could not be loaded.
    private var failedGifs: [SectionKey: URL] = [:]
    /// The hidden posts the reader chose to show, with the causes they saw then
    /// (`PostModerationPresentation.filterIdentity`).
    private var revealedHiddenPosts: [SectionKey: RevealedPost] = [:]
    private struct RevealedPost: Equatable {
      // periphery:ignore - used by synthesized equality.
      let uri: String
      // periphery:ignore - used by synthesized equality.
      let causes: String?
    }
    /// The rows a Smart Filter collapses that the reader chose to show.
    private var revealedCollapsedRows: Set<String> = []
    /// Posts' words with their custom emoji drawn, once those are loaded.
    private var emojiTexts: [SectionKey: EmojiText] = [:]
    private struct EmojiText {
      let source: NSAttributedString
      var enriched: NSAttributedString?
      let task: Task<Void, Never>
    }
    private let leafHeights = FeedRowLeafHeights()
    /// The last size of the feed's window, which embeds size their media against.
    private var embedViewportSize: CGSize?
    var scenePhase: ScenePhase = .active
    /// The translations rows show in place of their posts' own words.
    private let translator: FeedPostTranslator
    /// The reuse pool each item's cell was last dequeued from.
    private var dequeuedArchetypes: [String: NativeFeedCellArchetype] = [:]
  /// The latest shadow-merged post per URI, from the rows' live-count streams.
  private var mergedPosts: [String: (source: AppBskyFeedDefs.PostView, displayed: AppBskyFeedDefs.PostView)] = [:]
  /// The feed items (post IDs) whose rows recorded live counts or created models for each URI;
  /// both are kept while one of these items is in the snapshot.
  private var rowPostIDsByURI: [String: Set<String>] = [:]
  /// Created the first time a row's menu or action bar needs them, per post URI.
  private var postModels: [String: NativeRowPostModels] = [:]
  /// The width cells actually have when it differs from the collection view's safe-area-inset
  /// width, keyed by collection view width and horizontal safe area (reported through
  /// `NativeFeedRowActions.layoutWidthChanged`).
  private var cellWidths: [WidthKey: CGFloat] = [:]
  private var pendingReconfigure: Set<String> = []
  /// The widths each post has already asked to be reconfigured for under a given collection view
  /// geometry (see `cellWidthChanged`). Tracking a set keeps alternating width reports from looping.
  private var requestedCellWidths: [WidthRequest: Set<CGFloat>] = [:]
  private var settingsObserver: UIKitStateObserver<AppState>?
  private var policyObserver: NSObjectProtocol?
  private var shadowObserverTask: Task<Void, Never>?
  private var pendingImagePrefetchRequests: [ImageRequest] = []
  private var observedFingerprint: SettingsFingerprint?
  /// The inputs the current settings were resolved from.
  private var settingsInputs: SettingsInputs?
  /// How many times the row settings were resolved; settings are rebuilt only when an input changed.
  private(set) var settingsResolutionCount = 0

  // MARK: - Preparation State

  /// Prepares rows off the main actor ahead of display (`prepareRows`).
  let preparer: NativeFeedRowPreparer
  /// The preparer's view of this coordinator's snapshot (`PreparationSource`).
  private let preparationSource = PreparationSource()
  /// Each native post's time strings as last computed, by preparation or configuration.
  private var rowTimes: [String: NativeFeedRowPreparation.RowTime] = [:]
  /// Each native post's quoted-post time strings as last computed.
  private var quoteRowTimes: [String: NativeFeedRowPreparation.RowTime] = [:]
  /// Each native 2-post reply row's parent-post time strings as last computed.
  private var parentRowTimes: [String: NativeFeedRowPreparation.RowTime] = [:]
  /// Each native 2-post reply row's parent-quoted-post time strings as last computed.
  private var parentQuoteRowTimes: [String: NativeFeedRowPreparation.RowTime] = [:]
    /// The time strings of posts further up a thread, by row, position and whether it is their quote's.
    private var earlierRowTimes: [String: NativeFeedRowPreparation.RowTime] = [:]
  /// Cached attributed header time strings (`"·  3m"`) under the current `settings`.
  private var timeAttributedStrings: [String: NSAttributedString] = [:]
  /// Cached attributed quote-header time strings (`"·  3m"`) under the current `settings`.
  private var quoteTimeAttributedStrings: [String: NSAttributedString] = [:]
  private lazy var sharedOpenPost: (AppBskyFeedDefs.PostView) -> Void = { [weak self] post in
    self?.openPost(post)
  }
  private lazy var sharedOpenPostURI: (ATProtocolURI) -> Void = { [weak self] uri in
    self?.navigationPath.wrappedValue.append(NavigationDestination.post(uri))
  }
    private lazy var sharedOpenStaleQuote: (StaleQuoteState) -> Void = { [weak self] state in
      self?.openStaleQuote(state)
    }
  private lazy var sharedOpenProfile: (String) -> Void = { [weak self] did in
    self?.navigationPath.wrappedValue.append(NavigationDestination.profile(did))
  }
    private lazy var sharedOpenLikes: (String) -> Void = { [weak self] uri in
      self?.navigationPath.wrappedValue.append(NavigationDestination.postLikes(uri))
    }
  private lazy var sharedOpenLink: (URL) -> Void = { [weak self] url in
    self?.openLink(url)
  }
  private lazy var sharedOpenImages: ([AppBskyEmbedImages.ViewImage], Int) -> Void = { [weak self] images, index in
    self?.presentImages(images, initialIndex: index, zoomSource: nil, placeholderImages: [:])
  }
  private lazy var sharedOpenImagesWithZoom: (
    [AppBskyEmbedImages.ViewImage], Int, NativeRowMediaZoomSource?, [String: UIImage]
  ) -> Void = { [weak self] images, index, zoomSource, placeholders in
    self?.presentImages(images, initialIndex: index, zoomSource: zoomSource, placeholderImages: placeholders)
  }
  private lazy var sharedShowAltText: (String) -> Void = { [weak self] altText in
    self?.presentationModel.presentAltText(altText)
  }
  private lazy var sharedOpenFullscreenVideo: (AVPlayer, VideoModel) -> Void = { [weak self] player, model in
    self?.presentFullscreenVideo(player: player, model: model, zoomSource: nil)
  }
  private lazy var sharedOpenFullscreenVideoWithZoom: (
    AVPlayer, VideoModel, NativeRowMediaZoomSource?
  ) -> Void = { [weak self] player, model, zoomSource in
    self?.presentFullscreenVideo(player: player, model: model, zoomSource: zoomSource)
  }
  private lazy var sharedActionBarForRow: (AppBskyFeedDefs.PostView, String) -> FeedActionBarActions = { [weak self] post, postID in
    self?.actionBarActions(for: post, postID: postID) ?? Self.inertActionBarActions
  }
  private lazy var sharedOptionsMenuForRow: (AppBskyFeedDefs.PostView, String, Bool) -> [UIMenuElement] = { [weak self] post, postID, isParentPost in
    self?.optionsMenu(for: post, postID: postID, isParentPost: isParentPost) ?? []
  }
  private lazy var sharedLayoutWidthChangedForRow: (String, CGFloat) -> Void = { [weak self] postID, width in
    self?.cellWidthChanged(postID: postID, to: width)
  }
    private lazy var sharedTranslateForRow: (String, FeedRowSection) -> Void = { [weak self] postID, section in
      self?.toggleTranslation(SectionKey(postID: postID, section: section))
    }
    private lazy var sharedTranslationLanguagesForRow: (String, FeedRowSection) -> [UIMenuElement] = {
      [weak self] postID, section in
      self?.translationLanguageMenu(for: SectionKey(postID: postID, section: section)) ?? []
    }
    private lazy var sharedPlayExternalForRow: (String, FeedRowSection) -> Void = { [weak self] postID, section in
      self?.playExternalMedia(SectionKey(postID: postID, section: section))
    }
    private lazy var sharedLinkedGifFailedForRow: (String, FeedRowSection) -> Void = { [weak self] postID, section in
      let key = SectionKey(postID: postID, section: section)
      guard let self, let url = self.linkedGifURL(for: key), self.failedGifs[key] != url else { return }
      self.failedGifs[key] = url
      self.requestReconfigure(postID: postID)
    }
  private var cachedSharedActions: NativeFeedRowActions?
  /// How many decisions were made on the main actor, because no preparation had made them yet.
  private(set) var mainActorDecisionCount = 0
  /// How the current feed's posts render, for the device's reason distribution.
  let decisionCounter = NativeFeedRowDecisionCounter()

  /// The collection view native rows are laid out in.
  weak var collectionView: UICollectionView?
  /// Asks the controller for a snapshot that reconfigures the posts `takeReconfigureRequest` reports.
  var onNeedsReconfigure: (() -> Void)?
  /// Asks the controller to reconfigure every row because a setting rows read changed.
  var onSettingsChanged: (() -> Void)?

  /// `prepareBatch` prepares each batch of rows; the default runs on a background thread.
  init(
      navigationPath: Binding<CatbirdNavigationPath>,
      appState: AppState,
      sceneContext: SceneNavigationContext,
      translator: FeedPostTranslator? = nil,
      prepareBatch: @escaping NativeFeedRowPreparer.Runner = { await NativeFeedRowPreparation.run($0) }
    ) {
    self.navigationPath = navigationPath
    self.appState = appState
    self.sceneContext = sceneContext
    layoutStore = FeedRowLayoutStore()
      let translator = translator ?? FeedPostTranslator()
      self.translator = translator
    preparer = NativeFeedRowPreparer(run: prepareBatch)
    preparationSource.coordinator = self
    preparer.delegate = preparationSource
      translator.onChange = { [weak self] postID in self?.requestReconfigure(postID: postID) }
  }

  isolated deinit {
    shadowObserverTask?.cancel()
      translator.removeAll()
    postModels.values.forEach { $0.cancel() }
    if let policyObserver { NotificationCenter.default.removeObserver(policyObserver) }
  }

  // MARK: - Environment

  /// Points rows at the account, scene and feed the controller currently shows.
  func update(appState: AppState, sceneContext: SceneNavigationContext, feedInteractionTarget: FeedInteractionTarget?) {
    let accountChanged = appState !== self.appState
    let sceneChanged = sceneContext !== self.sceneContext
    self.appState = appState
    self.sceneContext = sceneContext
    self.feedInteractionTarget = feedInteractionTarget
    if accountChanged {
      resolveSettingsIfNeeded()
      preparer.discardAll()
      pendingImagePrefetchRequests.removeAll(keepingCapacity: true)
      decisionCounter.reset()
      decisions.removeAll()
        forgetReaderChoices { _ in false }
        earlierRowTimes.removeAll()
      rowTimes.removeAll()
      quoteRowTimes.removeAll()
      parentRowTimes.removeAll()
      parentQuoteRowTimes.removeAll()
      timeAttributedStrings.removeAll(keepingCapacity: true)
      quoteTimeAttributedStrings.removeAll(keepingCapacity: true)
      mergedPosts.removeAll()
      rowPostIDsByURI.removeAll()
      postModels.values.forEach { $0.cancel() }
      postModels.removeAll()
      restartShadowObserver()
      startObservingSettings()
    }
    if sceneChanged { cachedSharedActions = nil }
    if accountChanged || sceneChanged { refreshPresentationHost() }
  }

  // MARK: - Snapshots

  /// Captures the posts and row settings of the update about to be evaluated, on every update,
  /// including those that end up applying no snapshot; it therefore only stores what the item
  /// provider reads and rebuilds the settings only when one of their inputs changed. Decisions for
  /// posts whose content or settings changed are recomputed on next use.
  func beginSnapshot(
    posts: [String: CachedFeedViewPost], signatures: [String: FeedPostContentSignature], traits: UITraitCollection
  ) {
    self.traits = traits
    resolveSettingsIfNeeded()
    self.posts = posts
    self.signatures = signatures
    ensureShadowObserverStarted()
    // Only models already requested by a menu/action need reconciliation. Refresh them now,
    // including when an action is suspended waiting for the previous payload's actor hop.
    for (uri, models) in postModels {
      for postID in rowPostIDsByURI[uri, default: []].sorted() {
        guard let cached = posts[postID], let itemBox = try? cached.feedViewPostBox else { continue }
        if itemBox.value.post.uri.uriString() == uri, itemBox.value.post.cid == models.cid {
          let post = itemBox.value.post
          models.refresh(post: post, displayed: displayedPost(uri: uri, fallback: post), appState: appState)
          break
        }
          if let item = cached.displayedSliceItems.first(where: {
            $0.post.uri.uriString() == uri && $0.post.cid == models.cid
          }) {
            models.refresh(
              post: item.post, displayed: displayedPost(uri: uri, fallback: item.post), appState: appState)
            break
          }
        if case .appBskyFeedDefsPostView(let parentPost) = itemBox.value.reply?.parent,
           parentPost.uri.uriString() == uri, parentPost.cid == models.cid {
          models.refresh(post: parentPost, displayed: displayedPost(uri: uri, fallback: parentPost), appState: appState)
          break
        }
      }
    }
  }

    /// Forgets what the reader opened, showed or translated in items that left the feed.
    private func forgetReaderChoices(keeping isKept: (String) -> Bool) {
      openPlayers = openPlayers.filter { isKept($0.key.postID) }
      failedGifs = failedGifs.filter { isKept($0.key.postID) }
      revealedHiddenPosts = revealedHiddenPosts.filter { isKept($0.key.postID) }
      revealedCollapsedRows = revealedCollapsedRows.filter(isKept)
      for (key, text) in emojiTexts where !isKept(key.postID) {
        text.task.cancel()
        emojiTexts[key] = nil
      }
      translator.keep(where: isKept)
    }

  /// Forgets what belonged to posts that left the feed, once a snapshot without them is applied:
  /// their decisions, dequeue records, pending reconfigures, live counts, models and menu target.
  /// Live counts and models are kept by the feed items that recorded them, so neither a cleared
  /// decision cache nor a post that is not decoded affects them.
  func didApplySnapshot() {
    decisions = decisions.filter { posts[$0.key] != nil }
      forgetReaderChoices { posts[$0] != nil }
      earlierRowTimes.removeAll(keepingCapacity: true)
      dequeuedArchetypes = dequeuedArchetypes.filter { posts[$0.key] != nil }
    pendingReconfigure = pendingReconfigure.filter { posts[$0] != nil }
    requestedCellWidths = requestedCellWidths.filter { posts[$0.key.postID] != nil }
    rowTimes = rowTimes.filter { posts[$0.key] != nil }
    quoteRowTimes = quoteRowTimes.filter { posts[$0.key] != nil }
    parentRowTimes = parentRowTimes.filter { posts[$0.key] != nil }
    parentQuoteRowTimes = parentQuoteRowTimes.filter { posts[$0.key] != nil }
    preparer.snapshotDidChange()

    guard !rowPostIDsByURI.isEmpty else { return }
    rowPostIDsByURI = rowPostIDsByURI.compactMapValues { postIDs in
      let remaining = postIDs.filter { posts[$0] != nil }
      return remaining.isEmpty ? nil : remaining
    }
    let uris = Set(rowPostIDsByURI.keys)
    mergedPosts = mergedPosts.filter { uris.contains($0.key) }
    for (uri, models) in postModels where !uris.contains(uri) {
      models.cancel()
      postModels[uri] = nil
    }
    presentationModel.deactivate { uris.contains($0.uri) }
  }

  /// The collection view's traits changed outside a snapshot (a size class or display scale
  /// change). Returns whether the row settings changed, in which case visible rows need new layouts.
  func updateTraits(_ traits: UITraitCollection) -> Bool {
    self.traits = traits
    return resolveSettingsIfNeeded()
  }

  /// How the post with `postID` renders in the current snapshot.
  func decision(forPostID postID: String) -> Decision? {
    guard let cached = posts[postID], let signature = signatures[postID], let settings else { return nil }
    if let entry = decisions[postID], entry.signature == signature { return entry.decision }
    let decision = Self.decide(
      postID: postID, entry: NativeFeedRowSupport.Entry(cached), signature: signature, settings: settings)
    mainActorDecisionCount += 1
    record(decision, forPostID: postID, signature: signature)
    return decision
  }

  private func record(_ decision: Decision, forPostID postID: String, signature: FeedPostContentSignature) {
    decisions[postID] = (signature, decision)
    decisionCounter.record(NativeFeedRowDecisionCounter.Outcome(decision))
  }

  /// The prepared row for `postID`, if it renders natively.
  func nativeRow(forPostID postID: String) -> Row? {
    if case .native(let row)? = decision(forPostID: postID) { return row }
    return nil
  }

  /// Whether `postID` is already decided as `.native` for the current snapshot's signature.
    /// Never decides on the main actor; used by collection view prefetching to skip duplicate
  /// image prefetch work for rows already prefetched by `NativeFeedRowPreparation`.
  func isCachedNativeRow(forPostID postID: String) -> Bool {
      guard let signature = signatures[postID], let entry = decisions[postID],
          entry.signature == signature, case .native = entry.decision else {
      return false
    }
    return true
  }

  /// Returns an HLS `VideoModel` for prewarming if `postID` is already decided as a native row
    /// containing a non-GIF HLS video embed. Never decides on the main actor.
  func cachedVideoModel(forPostID postID: String) -> VideoModel? {
      guard let signature = signatures[postID], let entry = decisions[postID],
          entry.signature == signature, case .native(let row) = entry.decision else {
      return nil
    }
      func extractVideo(from embed: Row.PreparedEmbed?) -> NativeFeedRowEmbedContent.VideoContent? {
        switch embed {
        case .video(let video), .recordWithVideo(let video, _):
          return video
        case .quote(let quote), .recordWithMedia(_, let quote), .recordWithExternal(_, let quote),
          .recordWithGallery(_, let quote):
          return quote.video
        case .images, .external, .galleryCarousel, .leaf, nil:
          return nil
        }
      }
      /// A video in a post that is hidden or behind a gate waits until the reader shows the post.
      func video(in post: (any PreparedPostSection)?) -> NativeFeedRowEmbedContent.VideoContent? {
        guard let post, post.extras?.moderation.hidesRow != true, post.extras?.moderation.concealsBody != true
        else { return nil }
        return extractVideo(from: post.embed)
      }
      let videoContent = video(in: row) ?? video(in: row.parentPost)
      guard let video = videoContent, !video.isGif, let cid = video.cid else { return nil }
    return VideoModel(
      id: video.modelID,
      url: video.playlistURL,
        type: .hlsStream(playlistURL: video.playlistURL, cid: cid, aspectRatio: video.rawAspectRatio),
      aspectRatio: video.aspectRatio,
      thumbnailURL: video.thumbnailURL,
      alt: video.alt)
  }

    // MARK: - What the Reader Does in a Row

    /// "Translate from" or "Show original" was tapped under one of a row's posts, which then shows the
    /// translation or the original in place.
    func toggleTranslation(_ key: SectionKey) {
      guard let post = nativeRow(forPostID: key.postID)?.post(in: key.section),
        let language = post.languageLine?.sourceLanguageCode
      else { return }
      PlatformHaptics.light()
      translator.toggle(
        key, text: post.text.string, sourceLanguageCode: language, target: Locale.current.language)
    }

    /// The languages to try after a translation failed: the ones the post names, or else the common ones.
    func translationLanguageMenu(for key: SectionKey) -> [UIMenuElement] {
      guard let post = nativeRow(forPostID: key.postID)?.post(in: key.section) else { return [] }
      let record = post.postBox.post.record.decoded(AppBskyFeedPost.self)
      let languages = Post.selectableSourceLanguages(
        declared: record?.langs?.map(\.lang) ?? [], target: Locale.current.language)
      return languages.map { language in
        UIAction(title: Post.languageName(for: language, locale: .current)) { [weak self] _ in
          self?.translate(key, from: language)
        }
      }
    }

    func translate(_ key: SectionKey, from language: Locale.Language) {
      guard let post = nativeRow(forPostID: key.postID)?.post(in: key.section) else { return }
      PlatformHaptics.light()
      translator.translate(
        key, text: post.text.string, from: language.minimalIdentifier, target: Locale.current.language)
    }

    /// The line under a post, with the post's translation if the reader asked for one.
    private func languageLine(
      of post: any PreparedPostSection, key: SectionKey, settings: Settings
    ) -> NativeFeedRowLanguageLineContent? {
      guard let line = post.languageLine, let phase = translator.phase(for: key, text: post.text.string) else {
        return post.languageLine
      }
      return line.showing(
        phase, original: post.text.string,
        from: translator.sourceLanguageCode(for: key, text: post.text.string) ?? line.sourceLanguageCode ?? "",
        typography: settings.typography, colors: settings.colors)
    }

    /// A media link's card was tapped: opens the site's player in its place, asks whether to load the
    /// site, or opens the link, as `ExternalEmbedView` does.
    func playExternalMedia(_ key: SectionKey) {
      guard let external = Self.externalContent(of: nativeRow(forPostID: key.postID)?.post(in: key.section)?.embed)
      else { return }
      let url = external.url
      guard let provider = ExternalMediaSite.provider(for: url) else { return openLink(url) }
      switch appState.appSettings.externalMediaConsent(for: provider) {
      case .allow:
        guard appState.appSettings.useWebViewEmbeds, ExternalMediaType.detect(from: url) != nil else {
          return openLink(url)
        }
        openPlayer(key, url: url)
      case .undecided:
        presentationModel.askForExternalMedia(provider) { [weak self] in
          guard let self, self.appState.appSettings.useWebViewEmbeds, ExternalMediaType.detect(from: url) != nil,
            !ExternalMediaSite.isGifHost(url)
          else { return }
          self.openPlayer(key, url: url)
        }
      case .hide:
        openLink(url)
      }
    }

    // periphery:ignore - verified by FeedPostPlayableLinkTests.
    /// The question about a media site that a tap on its link asked.
    var externalMediaQuestion: ExternalMediaConsentRequest? { presentationModel.externalMediaRequest }

    private func openPlayer(_ key: SectionKey, url: URL) {
      guard openPlayers[key] != url else { return }
      openPlayers[key] = url
      requestReconfigure(postID: key.postID)
    }

    /// The link behind the GIF one of a row's posts plays.
    private func linkedGifURL(for key: SectionKey) -> URL? {
      switch nativeRow(forPostID: key.postID)?.post(in: key.section)?.embed {
      case .video(let video), .recordWithVideo(let video, _): video.linkURL
      default: nil
      }
    }

    /// Asks the controller to configure the row again.
    private func requestReconfigure(postID: String) {
      if pendingReconfigure.insert(postID).inserted { onNeedsReconfigure?() }
    }

    private static func externalContent(
      of embed: Row.PreparedEmbed?
    ) -> NativeFeedRowEmbedContent.ExternalContent? {
      switch embed {
      case .external(let external), .recordWithExternal(let external, _): external
      default: nil
      }
    }

    /// The native reuse pool to dequeue the item's cell from. An item keeps the pool it was first dequeued
    /// from: every cell can draw every row, so a post whose embed, parent or moderation changes is redrawn
    /// in the cell already on screen instead of being replaced.
    func dequeueArchetype(forPostID postID: String) -> NativeFeedCellArchetype {
      if let archetype = dequeuedArchetypes[postID] { return archetype }
      let archetype = nativeRow(forPostID: postID)?.cellArchetype ?? .plain
      dequeuedArchetypes[postID] = archetype
      return archetype
  }

  /// Whether any native row has a pending reconfigure request.
  var hasPendingReconfigure: Bool { !pendingReconfigure.isEmpty }

  /// Whether a native row asked to be reconfigured since the last snapshot; clears the request.
  func takeReconfigureRequest(postID: String) -> Bool {
    pendingReconfigure.remove(postID) != nil
  }

  // MARK: - Row Content

  /// Horizontal safe-area inset that `UICollectionViewListCell` subtracts from each cell's
  /// `contentView` width.
  private var horizontalSafeAreaInset: CGFloat {
    guard let insets = collectionView?.safeAreaInsets else { return 0 }
    return max(0, insets.left) + max(0, insets.right)
  }

  /// The width native rows are laid out at for a collection view of `boundsWidth`.
  func layoutWidth(forBoundsWidth boundsWidth: CGFloat, horizontalSafeArea: CGFloat? = nil) -> CGFloat {
    let inset = max(0, horizontalSafeArea ?? horizontalSafeAreaInset)
    let key = WidthKey(boundsWidth: boundsWidth, horizontalSafeArea: inset)
    let expectedWidth = max(0, boundsWidth - inset)
    return cellWidths[key] ?? expectedWidth
  }

  var typography: FeedRowTypography? { settings?.typography }

  /// What a native cell shows for `row` at `width`. For a prepared row this only looks up what the
  /// preparation computed; the time text is computed again, so a minute that ticked over since
  /// shows (with a layout for the new text).
  func content(for row: Row, width: CGFloat) -> NativeFeedRowContent? {
    guard let settings else { return nil }
      preparer.markConfigured(postID: row.postID, signature: row.signature, width: width)
      if let ruleID = row.collapsingRuleID, !revealedCollapsedRows.contains(row.postID) {
        return collapsedContent(for: row, ruleID: ruleID, width: width, settings: settings)
      }

      var sections: [FeedRowSection: ResolvedSection] = [:]
      sections[.main] = resolve(row, as: .main, in: row, width: width, settings: settings)
      if let parent = row.parentPost {
        sections[.parent] = resolve(parent, as: .parent, in: row, width: width, settings: settings)
      }
      var notices: [FeedRowSection: (leaf: FeedRowLeafContent, height: CGFloat)] = [:]
      for (position, item) in row.earlier.enumerated() {
        let section = FeedRowSection.earlier(position)
        if case .post(let post) = item {
          sections[section] = resolve(post, as: section, in: row, width: width, settings: settings)
        } else {
          notices[section] = notice(item, section: section, in: row, width: width, settings: settings)
        }
      }
      guard let main = sections[.main] else { return nil }

    let layout = layoutStore.layout(
        for: Self.layoutInput(
          for: row, width: width, timeText: main.time.text, sections: sections.mapValues(\.layout),
          noticeHeights: notices.mapValues(\.height), settings: settings))
    let mainBar = resolvedActionBarState(
      for: row.postBox, postURIString: row.postURIString, canCopyLink: row.canCopyLink, settings: settings)
      let timeAttr = attributedTime(
        main.time.text, in: &timeAttributedStrings, attributes: settings.timeHeaderAttributes)
      var content = NativeFeedRowContent(
        postBox: row.postBox, postID: row.postID, hasAppliedShadow: mainBar.hasShadow,
        layout: layout, text: main.text, displayName: row.displayName, handle: row.handle,
        timeText: main.time.text, timeAccessibilityLabel: main.time.accessibilityLabel,
        verification: row.verification, isAutomated: row.isAutomated,
        actionBarState: mainBar.state,
        metadataColor: settings.colors.metadata, actionBarCounts: row.counts, avatarURL: row.avatarURL,
        repost: row.repost, pronouns: row.pronouns, replyIndicator: row.replyIndicator,
        languageLine: main.languageLine,
        embed: main.embed, cardColors: settings.colors.cardColors,
        largerAltTextBadges: settings.largerAltTextBadges, autoplayVideos: settings.autoplayVideos,
        isSmartFilterPending: row.signature.isSmartFilterPending,
        parentPost: row.parentPost.flatMap { parent in
          sections[.parent].map { parentContent(parent, resolved: $0, settings: settings) }
        },
        presentation: .init(
          authorDID: row.authorDIDString, contentAccessibilityIdentifier: row.contentAccessibilityIdentifier,
          avatarAccessibilityLabel: row.avatarAccessibilityLabel, nameAttributedText: row.nameAttributedText,
          handleAttributedText: row.handleAttributedText, timeAttributedText: timeAttr,
          avatarRequest: row.avatarRequest, avatarRequestScale: settings.displayScale))
      content.extras = main.extras
      if row.isPinned { content.pinned = .pinned(attributes: settings.bannerAttributes) }
      content.earlier = row.earlier.enumerated().compactMap { position, item in
        let section = FeedRowSection.earlier(position)
        if case .post(let post) = item {
          return sections[section].map { .post(parentContent(post, resolved: $0, settings: settings)) }
        }
        return notices[section].map { .notice($0.leaf) }
      }
      return content
    }

    /// What a cell shows for a post above the row's own.
    private func parentContent(
      _ parent: Row.PreparedParentPost, resolved: ResolvedSection, settings: Settings
    ) -> NativeFeedRowContent.ParentPostContent {
      let bar = resolvedActionBarState(
        for: parent.postBox, postURIString: parent.postURIString, canCopyLink: parent.canCopyLink,
        settings: settings)
      var content = NativeFeedRowContent.ParentPostContent(
        postBox: parent.postBox,
        hasAppliedShadow: bar.hasShadow,
        text: resolved.text,
        displayName: parent.displayName,
        handle: parent.handle,
        timeText: resolved.time.text,
        timeAccessibilityLabel: resolved.time.accessibilityLabel,
        verification: parent.verification,
        isAutomated: parent.isAutomated,
        pronouns: parent.pronouns,
        replyIndicator: parent.replyIndicator,
        languageLine: resolved.languageLine,
        actionBarState: bar.state,
        actionBarCounts: parent.counts,
        avatarURL: parent.avatarURL,
        embed: resolved.embed,
        presentation: .init(
          authorDID: parent.authorDIDString,
          contentAccessibilityIdentifier: parent.contentAccessibilityIdentifier,
          avatarAccessibilityLabel: parent.avatarAccessibilityLabel,
          nameAttributedText: parent.nameAttributedText,
          handleAttributedText: parent.handleAttributedText,
          timeAttributedText: attributedTime(
            resolved.time.text, in: &timeAttributedStrings, attributes: settings.timeHeaderAttributes),
          avatarRequest: parent.avatarRequest,
          avatarRequestScale: settings.displayScale))
      content.extras = resolved.extras
      return content
    }

    // MARK: - Resolving Sections

    /// One post of a row as it stands now: its times, and what the reader did with it.
    private struct ResolvedSection {
      let time: NativeFeedRowPreparation.RowTime
      let text: NSAttributedString
      let languageLine: NativeFeedRowLanguageLineContent?
      let embed: NativeFeedRowEmbedContent?
      let extras: NativeFeedRowSectionExtras
      let layout: SectionLayoutState
    }

    /// What `layoutInput` needs to know about a post beyond the prepared row.
    struct SectionLayoutState: @unchecked Sendable {
      var timeText: String
      var quoteTimeText: String?
      var text: NSAttributedString?
      var languageLine: NativeFeedRowLanguageLineContent?
      var extras = FeedRowSectionExtras()
      /// The height of the SwiftUI view that stands in place of the post's embed.
      var embedLeafHeight: CGFloat?
      /// Whether that view stands in place of the post's media only, above the quote.
      var embedLeafKeepsQuote = false
    }

    private func resolve(
      _ post: any PreparedPostSection, as section: FeedRowSection, in row: Row, width: CGFloat, settings: Settings
    ) -> ResolvedSection {
      let key = SectionKey(postID: row.postID, section: section)
      let time = currentTime(for: post, section: section, in: row)
      let quoteTime = post.embed?.quoteIndexedAt.map { currentQuoteTime(for: key, indexedAt: $0) }
      let line = languageLine(of: post, key: key, settings: settings)
      var extras = NativeFeedRowSectionExtras()
      // A blocked or unreadable post stands behind a stand-in avatar, which is nobody's.
      extras.isLive = post.extras?.card == nil && post.postBox.post.author.status?.isLiveNow == true
      var layout = SectionLayoutState(
        timeText: time.text, quoteTimeText: quoteTime?.text, languageLine: line,
        extras: Self.layoutExtras(post.extras))
      var text = line?.translatedText ?? post.text
      if let prepared = post.extras {
        extras.readingTime = prepared.readingTime
        extras.concealsAvatar = prepared.moderation.concealsAvatar
        if prepared.hasCustomEmoji, line?.translatedText == nil, let enriched = emojiText(for: post, key: key) {
          text = enriched
          layout.extras.hasInlineEmoji = true
        }
        for (slot, view) in leaves(of: post, extras: prepared, key: key, row: row, layout: &layout.extras) {
          let (leaf, height) = measured(view, as: key.leaf(slot), row: row, width: width, settings: settings)
          extras.leaves[slot] = leaf
          layout.extras.leafHeights[slot] = height
        }
      }
      layout.text = text

      var embed: NativeFeedRowEmbedContent?
      // A hidden post keeps nothing of its embed: its place shows the hidden row.
      if !layout.extras.concealsBody, layout.extras.leafHeights[.post] == nil, let prepared = post.embed {
        if let shown = embedLeaf(prepared, of: post, key: key, row: row) {
          let (leaf, height) = measured(
            shown.view, as: key.leaf(.embed, variant: shown.variant), row: row, width: width, settings: settings)
          let quote = shown.keepsQuote ? prepared.quote : nil
          embed = .leaf(leaf, quote: quote.map { resolvedQuote($0, time: quoteTime, settings: settings) })
          layout.embedLeafHeight = height
          layout.embedLeafKeepsQuote = shown.keepsQuote
        } else {
          embed = resolveEmbedContent(prepared, quoteTime: quoteTime, settings: settings)
        }
      }
      return ResolvedSection(
        time: time, text: text, languageLine: line, embed: embed, extras: extras, layout: layout)
    }

    /// The SwiftUI views `post` shows now, apart from its embed.
    private func leaves(
      of post: any PreparedPostSection, extras: FeedRowPreparedExtras, key: SectionKey, row: Row,
      layout: inout FeedRowSectionExtras
    ) -> [FeedRowLeafSlot: AnyView] {
      guard extras.hasLeaves else { return [:] }
      let factory = leafFactory(for: row)
      let moderation = extras.moderation
      var views: [FeedRowLeafSlot: AnyView] = [:]
      if moderation.hidesRow {
        let revealed = RevealedPost(uri: post.postURIString, causes: moderation.filterIdentity)
        guard revealedHiddenPosts[key] == revealed else {
          return [
            .post: factory.hiddenPost(moderation) { [weak self] in
              self?.revealedHiddenPosts[key] = revealed
              self?.requestReconfigure(postID: key.postID)
            }
          ]
        }
        views[.banner] = factory.revealedPostBar(moderation) { [weak self] in
          self?.revealedHiddenPosts[key] = nil
          self?.requestReconfigure(postID: key.postID)
        }
      }
      if let card = extras.card {
        views[.card] = factory.card(card, post: post.postBox.post)
        return views
      }
      if let topic = extras.topic { views[.topic] = factory.topic(topic) }
      if moderation.concealsBody {
        let subject = post.postURIString
        let accountDID = appState.userDID
        let isRevealed = isBodyRevealed(moderation.body, subject: subject, postID: key.postID)
        layout.concealsBody = !isRevealed
        views[.gate] = factory.gateBar(moderation.body, isRevealed: isRevealed) {
          ModerationRevealStore.shared.setRevealed(
            !isRevealed, ui: moderation.body, gate: .body, subject: subject, accountDID: accountDID)
        }
      }
      if !moderation.chips.isEmpty, !layout.concealsBody { views[.labels] = factory.labels(moderation.chips) }
      return views
    }

    /// A SwiftUI view in place of an embed: what tells it from another one in the same place, and whether
    /// the row still draws the embed's quote below it.
    private struct EmbedLeaf {
      let view: AnyView
      let variant: String
      let keepsQuote: Bool
    }

    /// The SwiftUI view that stands in place of `embed` now, if one does.
    private func embedLeaf(
      _ embed: Row.PreparedEmbed, of post: any PreparedPostSection, key: SectionKey, row: Row
    ) -> EmbedLeaf? {
      switch embed {
      case .leaf:
        let view = leafFactory(for: row).embed(
          of: post.postBox.post, media: post.extras?.moderation.media ?? .empty, createdAt: post.createdAt)
        return EmbedLeaf(view: view, variant: "", keepsQuote: false)
      case .external(let external), .recordWithExternal(let external, _):
        guard openPlayers[key] == external.url, let type = ExternalMediaType.detect(from: external.url),
          appState.appSettings.useWebViewEmbeds,
          appState.appSettings.externalMediaConsent(for: type.provider) == .allow
        else { return nil }
        let view = leafFactory(for: row).player(for: external, type: type) { [weak self] in
          self?.openPlayers[key] = nil
          self?.requestReconfigure(postID: key.postID)
        }
        return EmbedLeaf(view: view, variant: "player", keepsQuote: true)
      case .video(let video), .recordWithVideo(let video, _):
        guard let url = video.linkURL, failedGifs[key] == url else { return nil }
        let view = leafFactory(for: row).failedGif(url: url) { [weak self] in
          self?.failedGifs[key] = nil
          self?.requestReconfigure(postID: key.postID)
        }
        return EmbedLeaf(view: view, variant: "failedGif", keepsQuote: true)
      default:
        return nil
      }
    }

    private func leafFactory(for row: Row) -> FeedRowLeafFactory {
      FeedRowLeafFactory(
        appState: appState, sceneContext: sceneContext, navigationPath: navigationPath,
        feedInteractionTarget: feedInteractionTarget, viewportSize: currentEmbedViewportSize(), scenePhase: scenePhase,
        rowID: row.postID)
    }

    /// The feed's window size. While the feed is in no window the last size stands, so rows keep theirs.
    private func currentEmbedViewportSize() -> CGSize? {
      if let size = collectionView?.window?.bounds.size, size.width > 0, size.height > 0 { embedViewportSize = size }
      return embedViewportSize
    }

    /// `view` for a place in the row, with the height it takes there.
    private func measured(
      _ view: AnyView, as leafID: FeedRowLeafID, row: Row, width: CGFloat, settings: Settings
    ) -> (leaf: FeedRowLeafContent, height: CGFloat) {
      let viewport = currentEmbedViewportSize() ?? .zero
      let heightKey = FeedRowLeafHeights.Key(
        id: leafID,
        width: FeedRowLayoutEngine.leafWidth(leafID.slot, rowWidth: width, maxContentWidth: settings.maxContentWidth),
        signature: row.signature, revealGeneration: ModerationRevealStore.shared.generation,
        viewportWidth: viewport.width, viewportHeight: viewport.height)
      let laidOut = leafHeights.height(of: view, key: heightKey, traits: traits)
      let leaf = FeedRowLeafContent(id: leafID, view: view) { [weak self] height in
        guard let self else { return }
        let shown = self.leafHeights.record(height, for: heightKey, scale: settings.displayScale)
        if abs(shown - laidOut) > 0.5 { self.requestReconfigure(postID: leafID.postID) }
      } onRelease: { [weak self] in
        self?.leafHeights.release(heightKey)
      }
      return (leaf, laidOut)
    }

    private func notice(
      _ item: FeedRowPreparedEarlier, section: FeedRowSection, in row: Row, width: CGFloat, settings: Settings
    ) -> (leaf: FeedRowLeafContent, height: CGFloat)? {
      let factory = leafFactory(for: row)
      let view: AnyView
      switch item {
      case .post:
        return nil
      case .hiddenPosts(let count, let root):
        view = factory.hiddenPosts(count: count, root: root?.post)
      case .unavailable(let parent):
        view = factory.unavailableParent(parent)
      }
      return measured(
        view, as: FeedRowLeafID(postID: row.postID, section: section, slot: .post), row: row, width: width,
        settings: settings)
    }

    /// The row a Smart Filter collapses, until the reader asks to see the post.
    private func collapsedContent(
      for row: Row, ruleID: String, width: CGFloat, settings: Settings
    ) -> NativeFeedRowContent {
      let postID = row.postID
      let view = leafFactory(for: row).collapsedCard(ruleID: ruleID, author: row.postBox.post.author) { [weak self] in
        self?.revealedCollapsedRows.insert(postID)
        self?.requestReconfigure(postID: postID)
      }
      let (leaf, height) = measured(
        view, as: FeedRowLeafID(postID: postID, section: .main, slot: .post, variant: "collapsed-\(ruleID)"),
        row: row, width: width, settings: settings)
      var input = FeedRowLayoutInput(
        postID: postID, width: width, typography: settings.typography, displayName: "", handle: "", timeText: "",
        verificationSymbol: nil, text: NSAttributedString(), contentSignature: row.signature,
        maxContentWidth: settings.maxContentWidth, displayScale: settings.displayScale)
      input.extras.leafHeights[.post] = height
      let bar = resolvedActionBarState(
        for: row.postBox, postURIString: row.postURIString, canCopyLink: row.canCopyLink, settings: settings)
      var content = NativeFeedRowContent(
        postBox: NativeFeedRowPostBox(row.postBox.post), postID: postID, layout: layoutStore.layout(for: input),
        text: NSAttributedString(),
        displayName: row.displayName, handle: row.handle, timeText: "", timeAccessibilityLabel: "",
        verification: nil, actionBarState: bar.state, metadataColor: settings.colors.metadata,
        actionBarCounts: row.counts, avatarURL: nil, cardColors: settings.colors.cardColors)
      content.extras.leaves[.post] = leaf
      return content
    }

    /// Whether the reader opened the gate over a post's words, here or on another screen. The row is
    /// configured again when that changes.
    private func isBodyRevealed(_ moderation: ModerationUI, subject: String, postID: String) -> Bool {
      let accountDID = appState.userDID
      return withObservationTracking {
        ModerationRevealStore.shared.isRevealed(moderation, gate: .body, subject: subject, accountDID: accountDID)
      } onChange: { [weak self] in
        Task { @MainActor [weak self] in self?.requestReconfigure(postID: postID) }
      }
    }

    // MARK: - Custom Emoji

    /// The post's words with their custom emoji drawn, or `nil` until those are loaded.
    private func emojiText(for post: any PreparedPostSection, key: SectionKey) -> NSAttributedString? {
      if let known = emojiTexts[key], known.source === post.text { return known.enriched }
      emojiTexts[key]?.task.cancel()
      let source = post.text
      guard let record = post.postBox.post.record.decoded(AppBskyFeedPost.self), let facets = record.facets else {
        return nil
      }
      let renderer = appState.bluemojiRenderer
      let allowAdult = appState.moderationPolicy.adultContentEnabled
      let task = Task { [weak self] in
        let drawn = await renderer.enrich(
          AttributedString(record.text), text: record.text, facets: facets, allowAdult: allowAdult)
        guard !Task.isCancelled, let self, self.emojiTexts[key]?.source === source,
          let enriched = FeedPostEmojiText.applying(drawn, to: source, facets: facets)
        else { return }
        self.emojiTexts[key]?.enriched = enriched
        self.requestReconfigure(postID: key.postID)
      }
      emojiTexts[key] = EmojiText(source: source, enriched: nil, task: task)
      return nil
    }

  private func resolveEmbedContent(
    _ preparedEmbed: Row.PreparedEmbed,
    quoteTime: NativeFeedRowPreparation.RowTime?,
    settings: Settings
    ) -> NativeFeedRowEmbedContent? {
      func resolved(_ quote: Row.PreparedQuote) -> NativeFeedRowEmbedContent.QuoteContent {
        resolvedQuote(quote, time: quoteTime, settings: settings)
      }
      return switch preparedEmbed {
      case .images(let images): .images(images)
      case .external(let external): .external(external)
      case .quote(let quote): .quote(resolved(quote))
      case .recordWithMedia(let media, let quote): .recordWithMedia(media: media, quote: resolved(quote))
      case .video(let video): .video(video)
      case .recordWithVideo(let video, let quote): .recordWithVideo(video: video, quote: resolved(quote))
      case .recordWithExternal(let external, let quote):
        .recordWithExternal(external: external, quote: resolved(quote))
      case .galleryCarousel(let gallery): .galleryCarousel(gallery)
      case .recordWithGallery(let gallery, let quote): .recordWithGallery(gallery: gallery, quote: resolved(quote))
      case .leaf: nil
      }
    }

    private func resolvedQuote(
      _ quote: Row.PreparedQuote, time: NativeFeedRowPreparation.RowTime?, settings: Settings
    ) -> NativeFeedRowEmbedContent.QuoteContent {
      let time = time ?? NativeFeedRowPreparation.RowTime(createdAt: quote.indexedAt)
      let attributed = attributedTime(
        time.text, in: &quoteTimeAttributedStrings, attributes: settings.quoteTimeHeaderAttributes)
      return Self.resolvedQuoteContent(
        quote, time: time, timeAttributedText: attributed, scale: settings.displayScale)
    }

  private func attributedTime(
    _ timeText: String,
    in cache: inout [String: NSAttributedString],
    attributes: [NSAttributedString.Key: Any]
  ) -> NSAttributedString {
    if let cached = cache[timeText] { return cached }
    if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
    let created = NSAttributedString(string: "·  " + timeText, attributes: attributes)
    cache[timeText] = created
    return created
  }

  private static func resolvedQuoteContent(
    _ quote: Row.PreparedQuote,
    time: NativeFeedRowPreparation.RowTime,
    timeAttributedText: NSAttributedString,
    scale: CGFloat
  ) -> NativeFeedRowEmbedContent.QuoteContent {
    NativeFeedRowEmbedContent.QuoteContent(
      uri: quote.uri,
      authorDID: quote.authorDID,
      displayName: quote.displayName,
      handle: quote.handle,
      timeText: time.text,
      timeAccessibilityLabel: time.accessibilityLabel,
      verification: quote.verification,
      isAutomated: quote.isAutomated,
      avatarURL: quote.avatarURL,
      avatarRequest: quote.avatarRequest,
      avatarRequestScale: scale,
      nameAttributedText: quote.nameAttributedText,
      handleAttributedText: quote.handleAttributedText,
      timeAttributedText: timeAttributedText,
      bodyAttributedText: quote.bodyAttributedText,
      images: quote.images,
      external: quote.external,
        video: quote.video,
        gallery: quote.gallery,
        staleQuote: quote.staleQuote,
        showsStaleQuoteCIDDiff: quote.showsStaleQuoteCIDDiff)
  }

    /// The time strings of one of the row's posts now: the last ones computed for it while they still
    /// hold, new ones otherwise.
    private func currentTime(
      for post: any PreparedPostSection, section: FeedRowSection, in row: Row
    ) -> NativeFeedRowPreparation.RowTime {
      let edited = post.postBox.post.editedAt != nil
      let known: NativeFeedRowPreparation.RowTime? =
        switch section {
        case .main: rowTimes[row.postID]
        case .parent: parentRowTimes[row.postID]
        default: earlierRowTimes["\(row.postID)#\(section.index)"]
        }
      if let known, known.edited == edited, known.isStillValid(for: post.createdAt) { return known }
      let time = NativeFeedRowPreparation.RowTime(createdAt: post.createdAt, edited: edited)
      switch section {
      case .main: rowTimes[row.postID] = time
      case .parent: parentRowTimes[row.postID] = time
      default: earlierRowTimes["\(row.postID)#\(section.index)"] = time
      }
      return time
    }

    private func currentQuoteTime(for key: SectionKey, indexedAt: Date) -> NativeFeedRowPreparation.RowTime {
      let earlierKey = "\(key.postID)#\(key.section.index)-quote"
      let known: NativeFeedRowPreparation.RowTime? =
        switch key.section {
        case .main: quoteRowTimes[key.postID]
        case .parent: parentQuoteRowTimes[key.postID]
        default: earlierRowTimes[earlierKey]
        }
      if let known, known.isStillValid(for: indexedAt) { return known }
      let time = NativeFeedRowPreparation.RowTime(createdAt: indexedAt)
      switch key.section {
      case .main: quoteRowTimes[key.postID] = time
      case .parent: parentQuoteRowTimes[key.postID] = time
      default: earlierRowTimes[earlierKey] = time
      }
      return time
    }

    private nonisolated static func layoutExtras(_ extras: FeedRowPreparedExtras?) -> FeedRowSectionExtras {
      FeedRowSectionExtras(readingTimeSize: extras?.readingTime?.size())
    }

    /// `sections` holds what the main actor resolved for the row's posts, and is empty for a row prepared
    /// off it, which shows no SwiftUI view and nothing the reader changed.
    nonisolated static func layoutInput(
      for row: Row, width: CGFloat, timeText: String, quoteTimeText: String? = nil,
      parentTimeText: String? = nil, parentQuoteTimeText: String? = nil,
      sections: [FeedRowSection: SectionLayoutState] = [:], noticeHeights: [FeedRowSection: CGFloat] = [:],
      settings: Settings
    ) -> FeedRowLayoutInput {
      let mainState =
        sections[.main]
        ?? SectionLayoutState(
          timeText: timeText, quoteTimeText: quoteTimeText, extras: layoutExtras(row.extras))
      let line = (mainState.languageLine ?? row.languageLine)?.layoutInput
      let parentInput = row.parentPost.map {
        parentLayoutInput(
          $0,
          state: sections[.parent]
            ?? SectionLayoutState(
              timeText: parentTimeText ?? shortTimeAgoString(from: $0.createdAt), quoteTimeText: parentQuoteTimeText,
              extras: layoutExtras($0.extras)),
          settings: settings)
      }
      var input = FeedRowLayoutInput(
        postID: row.postID, width: width, typography: settings.typography, displayName: row.displayName,
        handle: row.handle, timeText: timeText, verificationSymbol: row.verification?.symbolName,
        isAutomated: row.isAutomated, text: mainState.text ?? row.text,
        contentSignature: row.signature, maxContentWidth: settings.maxContentWidth,
        displayScale: settings.displayScale, pronounSize: row.pronounSize,
        hasReplyIndicator: row.replyIndicator != nil, languageLine: line,
        hasRepostBanner: row.repost != nil,
        embed: embedLayoutInput(row.embed, state: mainState, settings: settings), parentPost: parentInput,
        hasKnownLikers: row.postBox.knownLikers != nil && mainState.extras.leafHeights[.post] == nil
          && mainState.extras.leafHeights[.card] == nil)
      input.extras = mainState.extras
      input.hasPinnedBanner = row.isPinned
      input.earlier = row.earlier.enumerated().map { position, item in
        let section = FeedRowSection.earlier(position)
        switch item {
        case .post(let post):
          let state =
            sections[section]
            ?? SectionLayoutState(
              timeText: shortTimeAgoString(from: post.createdAt), extras: layoutExtras(post.extras))
          // The way to a thread's hidden posts follows its first post without a gap.
          var isBeforeHiddenPosts = false
          if position + 1 < row.earlier.count, case .hiddenPosts = row.earlier[position + 1] {
            isBeforeHiddenPosts = true
          }
          return .post(
            parentLayoutInput(post, state: state, settings: settings),
            spacingBelow: isBeforeHiddenPosts ? 0 : FeedRowMetrics.parentPostBottom)
        case .hiddenPosts:
          return .notice(height: noticeHeights[section] ?? 0, spacingBelow: 0)
        case .unavailable:
          return .notice(height: noticeHeights[section] ?? 0)
        }
      }
      return input
    }

    private nonisolated static func parentLayoutInput(
      _ parent: Row.PreparedParentPost, state: SectionLayoutState, settings: Settings
    ) -> FeedRowLayoutInput.ParentPostInput {
      var input = FeedRowLayoutInput.ParentPostInput(
        displayName: parent.displayName, handle: parent.handle, timeText: state.timeText,
        verificationSymbol: parent.verification?.symbolName, isAutomated: parent.isAutomated,
        pronounSize: parent.pronounSize, hasReplyIndicator: parent.replyIndicator != nil,
        languageLine: (state.languageLine ?? parent.languageLine)?.layoutInput, text: state.text ?? parent.text,
        embed: embedLayoutInput(parent.embed, state: state, settings: settings))
      input.extras = state.extras
      return input
    }

    private nonisolated static func embedLayoutInput(
      _ embed: Row.PreparedEmbed?, state: SectionLayoutState, settings: Settings
    ) -> FeedRowEmbedLayoutInput? {
      guard let embed else { return nil }
      let carouselHeight =
        settings.maxContentWidth != nil
        ? FeedPostGalleryCarouselView.regularCarouselHeight
        : FeedPostGalleryCarouselView.compactCarouselHeight
      if let height = state.embedLeafHeight {
        let quote = state.embedLeafKeepsQuote ? embed.quote : nil
        return .leaf(
          height: height,
          quote: quote.map {
            quoteLayoutInput($0, quoteTimeText: state.quoteTimeText, carouselHeight: carouselHeight)
          })
      }
      return embedLayoutInput(
        embed, quoteTimeText: state.quoteTimeText, carouselHeight: carouselHeight,
        linkedGifMaximumHeight: settings.linkedGifMaximumHeight)
    }

  private nonisolated static func externalLayoutInput(
    _ external: NativeFeedRowEmbedContent.ExternalContent
  ) -> FeedRowEmbedLayoutInput.ExternalInput {
    FeedRowEmbedLayoutInput.ExternalInput(
      hasThumbnail: external.thumbURL != nil,
      authorityText: external.authorityAttributedText,
      titleText: external.titleAttributedText,
        descriptionText: external.descriptionAttributedText,
        playText: external.playAttributedText)
  }

    private nonisolated static func quoteLayoutInput(
      _ quote: Row.PreparedQuote,
      quoteTimeText: String?,
      carouselHeight: CGFloat
    ) -> FeedRowEmbedLayoutInput.QuoteInput {
      let qTime = quoteTimeText ?? shortTimeAgoString(from: quote.indexedAt)
      return .init(
        displayName: quote.displayName,
        handle: quote.handle,
        timeText: qTime,
        verificationSymbol: quote.verification?.symbolName,
        isAutomated: quote.isAutomated,
        text: quote.bodyAttributedText,
        mediaAspectRatio: quote.images?.aspectRatio,
        mediaCount: quote.images?.images.count ?? 0,
        external: quote.external.map(externalLayoutInput),
        videoAspectRatio: quote.video?.aspectRatio,
        galleryHeight: quote.gallery == nil ? nil : carouselHeight,
        hasStaleQuote: quote.staleQuote != nil,
        showsStaleQuoteCIDDiff: quote.showsStaleQuoteCIDDiff)
    }

    private nonisolated static func embedLayoutInput(
      _ prepared: Row.PreparedEmbed,
      quoteTimeText: String?,
      carouselHeight: CGFloat,
      linkedGifMaximumHeight: CGFloat
    ) -> FeedRowEmbedLayoutInput {
      switch prepared {
      case .images(let images):
        return .images(aspectRatio: images.aspectRatio, count: images.images.count)
      case .external(let external):
        return .external(externalLayoutInput(external))
      case .quote(let quote):
        return .quote(quoteLayoutInput(quote, quoteTimeText: quoteTimeText, carouselHeight: carouselHeight))
      case .recordWithMedia(let media, let quote):
        return .recordWithMedia(
          mediaAspectRatio: media.aspectRatio,
          mediaCount: media.images.count,
          quote: quoteLayoutInput(quote, quoteTimeText: quoteTimeText, carouselHeight: carouselHeight))
      case .video(let video):
        return .video(
          aspectRatio: video.aspectRatio,
          maximumHeight: video.linkedGif == nil ? nil : linkedGifMaximumHeight)
      case .recordWithVideo(let video, let quote):
        return .recordWithVideo(
          videoAspectRatio: video.aspectRatio,
          maximumHeight: video.linkedGif == nil ? nil : linkedGifMaximumHeight,
          quote: quoteLayoutInput(quote, quoteTimeText: quoteTimeText, carouselHeight: carouselHeight))
      case .recordWithExternal(let external, let quote):
        return .recordWithExternal(
          external: externalLayoutInput(external),
          quote: quoteLayoutInput(quote, quoteTimeText: quoteTimeText, carouselHeight: carouselHeight))
      case .galleryCarousel:
        return .galleryCarousel(height: carouselHeight)
      case .recordWithGallery(_, let quote):
        return .recordWithGallery(
          galleryHeight: carouselHeight,
          quote: quoteLayoutInput(quote, quoteTimeText: quoteTimeText, carouselHeight: carouselHeight))
      case .leaf:
        return .leaf(height: 0)
      }
    }

  /// Builds the action bar state for `postBox`, borrowing its stored `PostView` in place on the
  /// common unshadowed path instead of copying the multi-KB struct by value.
  private func resolvedActionBarState(
    for postBox: NativeFeedRowPostBox,
    postURIString: String,
    canCopyLink: Bool,
    settings: Settings
  ) -> (state: FeedActionBarState, hasShadow: Bool) {
    if let shadow = appState.postShadowManager.getShadow(forUri: postURIString), shadow.hasModifications {
      let merged = appState.postShadowManager.mergeShadow(post: postBox.post)
      return (
        actionBarState(for: merged, postURIString: postURIString, canCopyLink: canCopyLink, settings: settings),
        true
      )
    }
    return (
      FeedActionBarState(
        postURI: postURIString, replyCount: postBox.post.replyCount ?? 0,
        isReplyDisabled: postBox.post.viewer?.replyDisabled ?? false, repostCount: postBox.post.repostCount ?? 0,
        isReposted: postBox.post.viewer?.repost != nil, isQuoteDisabled: postBox.post.viewer?.embeddingDisabled ?? false,
        likeCount: postBox.post.likeCount ?? 0, isLiked: postBox.post.viewer?.like != nil,
        isShareEnabled: isValidShareOrigin, canSendViaChat: appState.isAuthenticated,
          canCopyLink: canCopyLink, reduceMotion: settings.reduceMotion, fonts: settings.actionBarFonts,
          hasMultipleAccounts: MultiAccountPostActionCoordinator.hasMultipleAuthenticatedAccounts()),
      false
    )
  }

  /// The action bar's state for `post`, the row's post or its shadow-merged copy (same author and
  /// URI, so the row's share link applies).
  private func actionBarState(
    for post: AppBskyFeedDefs.PostView,
    postURIString: String,
    canCopyLink: Bool,
    settings: Settings
  ) -> FeedActionBarState {
    FeedActionBarState(
      postURI: postURIString, replyCount: post.replyCount ?? 0,
      isReplyDisabled: post.viewer?.replyDisabled ?? false, repostCount: post.repostCount ?? 0,
      isReposted: post.viewer?.repost != nil, isQuoteDisabled: post.viewer?.embeddingDisabled ?? false,
      likeCount: post.likeCount ?? 0, isLiked: post.viewer?.like != nil, isShareEnabled: isValidShareOrigin,
      canSendViaChat: appState.isAuthenticated, canCopyLink: canCopyLink,
        reduceMotion: settings.reduceMotion, fonts: settings.actionBarFonts,
        hasMultipleAccounts: MultiAccountPostActionCoordinator.hasMultipleAuthenticatedAccounts())
  }

  // MARK: - Preparation

  /// Prepares the rows of `postIDs` off the main actor for a collection view `boundsWidth` wide:
  /// decisions, attributed text, header and count strings, layouts and time strings, so the cells
  /// that show them only look them up. Posts already prepared for their content, the current
  /// settings and this width are skipped. The main actor never waits for the work: a cell
  /// configured before its row is prepared builds the row itself, and the preparation's result for
  /// it is then not needed.
  func prepareRows(forPostIDs postIDs: [String], boundsWidth: CGFloat) {
    guard settings != nil, boundsWidth > 0 else { return }
    preparer.prepare(postIDs, width: layoutWidth(forBoundsWidth: boundsWidth))
  }

  /// The controller shows another feed: preparation stops, what was prepared is forgotten and the
  /// decision counts start over. Cached decisions and layouts stay; they are keyed by everything
  /// they depend on.
  func feedDidReset() {
    shadowObserverTask?.cancel()
    shadowObserverTask = nil
    preparer.discardAll()
    pendingImagePrefetchRequests.removeAll(keepingCapacity: true)
    decisionCounter.reset()
  }

  /// Drops every cached layout and what was prepared; fonts, text size or the width changed.
  func invalidateLayouts(includingCellWidths: Bool = false) {
    preparer.discardAll()
    layoutStore.invalidateAll()
      leafHeights.removeAll()
    if includingCellWidths {
      cellWidths.removeAll()
      requestedCellWidths.removeAll()
    }
  }

  /// A native cell is sized to a width its layout was not computed for. Records the width cells
  /// have, so every later layout (prepared or configured) uses it, and asks once per post and width
  /// for a reconfigure of the item. A reconfigure that applies a layout for the reported width ends
  /// the exchange; a post reporting any width it already requested under the same collection view
  /// geometry is ignored, so mismatched or alternating reports cannot cause a reconfigure loop.
  private func cellWidthChanged(postID: String, to width: CGFloat) {
    guard let boundsWidth = collectionView?.bounds.width, boundsWidth > 0, width > 0 else { return }
    let horizontalSafeArea = horizontalSafeAreaInset
    let expectedWidth = max(0, boundsWidth - horizontalSafeArea)
    let key = WidthKey(boundsWidth: boundsWidth, horizontalSafeArea: horizontalSafeArea)
    cellWidths[key] = abs(width - expectedWidth) < 0.01 ? nil : width
    let request = WidthRequest(postID: postID, boundsWidth: boundsWidth, horizontalSafeArea: horizontalSafeArea)
    guard requestedCellWidths[request, default: []].insert(width).inserted else { return }
    if pendingReconfigure.insert(postID).inserted { onNeedsReconfigure?() }
  }

  // MARK: - Actions

  /// Shared actions value reused across every native cell dequeue (zero per-row closure
  /// allocations). Relies on `NativeFeedRowContent.postID` being populated by `content(for:width:)`.
  func sharedActions() -> NativeFeedRowActions {
    if let cachedSharedActions { return cachedSharedActions }
    let built = NativeFeedRowActions(
      openPost: sharedOpenPost,
      openPostURI: sharedOpenPostURI,
        openStaleQuote: sharedOpenStaleQuote,
      openProfile: sharedOpenProfile,
        openLikes: sharedOpenLikes,
      openLink: sharedOpenLink,
      openImages: sharedOpenImages,
      openImagesWithZoom: sharedOpenImagesWithZoom,
      showAltText: sharedShowAltText,
      openFullscreenVideo: sharedOpenFullscreenVideo,
      openFullscreenVideoWithZoom: sharedOpenFullscreenVideoWithZoom,
      actionBar: { _ in Self.inertActionBarActions },
      optionsMenu: { _ in [] },
      layoutWidthChanged: { _, _ in },
      actionBarForRow: sharedActionBarForRow,
      optionsMenuForRow: sharedOptionsMenuForRow,
      layoutWidthChangedForRow: sharedLayoutWidthChangedForRow,
        translateForRow: sharedTranslateForRow,
        translationLanguagesForRow: sharedTranslationLanguagesForRow,
        playExternalForRow: sharedPlayExternalForRow,
        linkedGifFailedForRow: sharedLinkedGifFailedForRow,
      linkPreviewBrowser: sceneContext.urlHandler)
    cachedSharedActions = built
    return built
  }

  func actions(for row: Row) -> NativeFeedRowActions {
    let postID = row.postID
    let mainPostURI = row.postURIString
    return NativeFeedRowActions(
      openPost: sharedOpenPost,
      openPostURI: sharedOpenPostURI,
        openStaleQuote: sharedOpenStaleQuote,
      openProfile: sharedOpenProfile,
        openLikes: sharedOpenLikes,
      openLink: sharedOpenLink,
      openImages: sharedOpenImages,
      openImagesWithZoom: sharedOpenImagesWithZoom,
      showAltText: sharedShowAltText,
      openFullscreenVideo: sharedOpenFullscreenVideo,
      openFullscreenVideoWithZoom: sharedOpenFullscreenVideoWithZoom,
      actionBar: { [weak self] post in
        self?.actionBarActions(for: post, postID: postID) ?? Self.inertActionBarActions
      },
      optionsMenu: { [weak self] post in
        self?.optionsMenu(for: post, postID: postID, isParentPost: post.uri.uriString() != mainPostURI) ?? []
      },
      layoutWidthChanged: { [weak self] _, width in self?.cellWidthChanged(postID: postID, to: width) },
        translateForRow: sharedTranslateForRow,
        translationLanguagesForRow: sharedTranslationLanguagesForRow,
        playExternalForRow: sharedPlayExternalForRow,
        linkedGifFailedForRow: sharedLinkedGifFailedForRow,
      linkPreviewBrowser: sceneContext.urlHandler)
  }

  private func openPost(_ post: AppBskyFeedDefs.PostView) {
    ThreadManager.storePrefillPost(post, userDID: appState.userDID)
    navigationPath.wrappedValue.append(NavigationDestination.post(post.uri))
  }

  private func openLink(_ url: URL) {
    switch sceneContext.urlHandler.outcome(for: url) {
    case .openInSystem: UIApplication.shared.open(url)
    case .handled, .discarded: break
    }
  }

  private var isValidShareOrigin: Bool {
    !sceneContext.isInvalidated && sceneContext.accountDID == appState.userDID
  }

    /// The handlers `ActionButtonsView.actionBarActions` builds for a SwiftUI post.
    private func actionBarActions(for post: AppBskyFeedDefs.PostView, postID: String) -> FeedActionBarActions {
      let uri = post.uri.uriString()
      return FeedActionBarActions(
        reply: { [weak self] in
          guard let self, self.isValidShareOrigin else { return }
          let displayed = self.displayedPost(uri: uri, fallback: post)
          self.appState.feedFeedbackManager.trackReply(postURI: displayed.uri, target: self.feedInteractionTarget)
          self.sceneContext.presentPostComposer(initialText: nil, parentPost: displayed, quotedPost: nil)
        },
        toggleRepost: { [weak self] in
          self?.toggleRepost(for: post, postID: postID)
        },
        quote: { [weak self] in
          guard let self, self.isValidShareOrigin else { return }
          let displayed = self.displayedPost(uri: uri, fallback: post)
          self.appState.feedFeedbackManager.trackQuote(postURI: displayed.uri, target: self.feedInteractionTarget)
          self.sceneContext.presentPostComposer(initialText: nil, parentPost: nil, quotedPost: displayed)
        },
        toggleLike: { [weak self] in
          self?.toggleLike(for: post, postID: postID)
        },
        likeAsAccount: { [weak self] in self?.presentCrossAccountAction(for: post, uri: uri, kind: .like) },
        repostAsAccount: { [weak self] in self?.presentCrossAccountAction(for: post, uri: uri, kind: .repost) },
        sendViaChat: { [weak self] in
          guard let self, self.isValidShareOrigin else { return }
          self.presentationModel.share(
            self.displayedPost(uri: uri, fallback: post),
            destination: PostShareDestination(kind: .chat, sceneContext: self.sceneContext))
        },
        copyLink: { [weak self] in
          guard let self, self.isValidShareOrigin, let url = PostSharePolicy.publicLink(for: post) else { return }
          PostShareDestination.copyLink(url, appState: self.appState)
        },
        canShareImage: { [weak self] in
          guard let self, self.isValidShareOrigin else { return false }
          return PostImagePolicy.canShare(self.displayedPost(uri: uri, fallback: post), appState: self.appState)
        },
        shareImage: { [weak self] in
          guard let self, self.isValidShareOrigin else { return }
          self.presentationModel.share(
            self.displayedPost(uri: uri, fallback: post),
            destination: PostShareDestination(kind: .image, sceneContext: self.sceneContext))
        },
        moreSharing: { [weak self] in
          guard let self, self.isValidShareOrigin else { return }
          self.presentationModel.share(
            self.displayedPost(uri: uri, fallback: post),
            destination: PostShareDestination(kind: .native, sceneContext: self.sceneContext))
        })
    }

    private func presentCrossAccountAction(
      for post: AppBskyFeedDefs.PostView,
      uri: String,
      kind: CrossAccountPostActionKind
    ) {
      guard isValidShareOrigin else { return }
      let displayed = displayedPost(uri: uri, fallback: post)
      presentationModel.presentCrossAccountAction(for: displayed, kind: kind)
    }

    private func toggleLike(for post: AppBskyFeedDefs.PostView, postID: String) {
      let models = self.postModels(for: post, postID: postID)
      CatbirdFeedback.play(models.postViewModel.isLiked ? .unlike : .like)
      let target = self.feedInteractionTarget
      Task { [weak self] in
        await models.reconciled()
        let wasLiked = models.postViewModel.isLiked
        do {
          try await models.actionViewModel.toggleLike(feedInteractionTarget: target)
        } catch {
          coordinatorLogger.error("Error toggling like: \(error.localizedDescription, privacy: .public)")
          self?.showFailureToast(
            for: error,
            action: wasLiked
              ? String(
                localized: "remove your like", comment: "Action phrase for error message when unliking a post fails")
              : String(localized: "like this post", comment: "Action phrase for error message when liking a post fails")
          )
        }
      }
    }

    private func toggleRepost(for post: AppBskyFeedDefs.PostView, postID: String) {
      let models = self.postModels(for: post, postID: postID)
      CatbirdFeedback.play(models.postViewModel.isReposted ? .unrepost : .repost)
      let target = self.feedInteractionTarget
      Task { [weak self] in
        await models.reconciled()
        let wasReposted = models.postViewModel.isReposted
        do {
          try await models.actionViewModel.toggleRepost(feedInteractionTarget: target)
        } catch {
          coordinatorLogger.error("Error toggling repost: \(error.localizedDescription, privacy: .public)")
          self?.showFailureToast(
            for: error,
            action: wasReposted
              ? String(
                localized: "remove your repost", comment: "Action phrase for error message when undoing a repost fails")
              : String(localized: "repost this post", comment: "Action phrase for error message when reposting fails")
          )
        }
      }
    }

  private static let inertActionBarActions = FeedActionBarActions(
    reply: {}, toggleRepost: {}, quote: {}, toggleLike: {}, sendViaChat: {}, copyLink: {}, moreSharing: {})

  private func showFailureToast(for error: Error, action: String) {
    guard let message = UserFacingError.message(for: error, action: action) else { return }
    appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
  }

    /// The options menu for `post`. Opening it makes the post's models the ones the presentation
    /// host presents for, so the menu's sheets and alerts belong to this post.
    private func optionsMenu(
      for post: AppBskyFeedDefs.PostView, postID: String, isParentPost: Bool = false
    ) -> [UIMenuElement] {
      let models = postModels(for: post, postID: postID, isParentPost: isParentPost)
      presentationModel.activate(models)
      let preference = isParentPost ? nil : preferenceForMenu(post, postID: postID)
      let context = PostOptionsMenuContext(
        postState: models.postState, contextMenuViewModel: models.contextMenuViewModel,
        viewModel: models.postViewModel, appState: appState, feedPreference: preference,
        visibilityContext: .public,
        sceneContext: sceneContext)
      return PostOptionsMenuBuilder.elements(post: models.postState.currentPost, context: context)
    }

    private func preferenceForMenu(_ post: AppBskyFeedDefs.PostView, postID: String) -> FeedRowPreference? {
      guard isValidShareOrigin, !appState.isAccountSwitchSuspended, feedInteractionTarget != nil,
        let current = try? posts[postID]?.feedViewPost, current.post.uri == post.uri, current.post.cid == post.cid,
        let preference = preferenceForRow?(postID), preference.matches(post, in: appState)
      else { return nil }
      return preference
    }

  private func liveDisplayedPost(
    for source: AppBskyFeedDefs.PostView, uri: String
  ) -> AppBskyFeedDefs.PostView {
    if let shadow = appState.postShadowManager.getShadow(forUri: uri), shadow.hasModifications {
      return appState.postShadowManager.mergeShadow(post: source)
    }
    return source
  }

  private func displayedPost(uri: String, fallback: AppBskyFeedDefs.PostView) -> AppBskyFeedDefs.PostView {
    liveDisplayedPost(for: fallback, uri: uri)
  }

  /// The models of the post a row shows, created on first use from the latest raw snapshot
  /// payload (never the shadow-merged copy; see `NativeRowPostModels`), and
  /// replaced when the post's record changed (a new CID) while nothing is presented for it.
  func postModels(
    for post: AppBskyFeedDefs.PostView, postID: String, isParentPost: Bool = false
  ) -> NativeRowPostModels {
    // A cell callback may have captured the previous viewer state with the same URI/CID.
    let (post, isParentInSnapshot) = authoritativePost(forPostID: postID, fallback: post)
    let resolvedIsParent = isParentPost || isParentInSnapshot
    let uri = post.uri.uriString()
    rowPostIDsByURI[uri, default: []].insert(postID)
    if let existing = postModels[uri] {
      if existing.cid == post.cid {
        existing.refresh(
          post: post, displayed: displayedPost(uri: uri, fallback: post),
          appState: appState, allowsThreadSummary: resolvedIsParent)
        return existing
      }
      if existing.postState.hasPresentation { return existing }
    }
    postModels[uri]?.cancel()
    let created = NativeRowPostModels(
      post: post, displayed: displayedPost(uri: uri, fallback: post), appState: appState,
      allowsThreadSummary: resolvedIsParent)
    postModels[uri] = created
    return created
  }

  private func authoritativePost(
    forPostID postID: String, fallback: AppBskyFeedDefs.PostView
  ) -> (post: AppBskyFeedDefs.PostView, isParentPost: Bool) {
    guard let cached = posts[postID], let currentBox = try? cached.feedViewPostBox else {
      return (fallback, false)
    }
      // Every post of a thread row has its thread in view, so each may offer the thread's summary.
      if let item = cached.displayedSliceItems.first(where: { $0.post.uri == fallback.uri }) {
        return (item.post, true)
      }
    if currentBox.value.post.uri == fallback.uri { return (currentBox.value.post, false) }
    if case .appBskyFeedDefsPostView(let parentPost) = currentBox.value.reply?.parent,
       parentPost.uri == fallback.uri {
      return (parentPost, true)
    }
    return (fallback, false)
  }

  /// The models created for the post at `uri`, if any.
  func existingPostModels(forURI uri: String) -> NativeRowPostModels? {
    postModels[uri]
  }

  /// The models whose sheets and alerts the presentation host shows: the post whose menu opened last.
  var activeMenuModels: NativeRowPostModels? { presentationModel.active }

  // MARK: - Live Counts

  private func ensureShadowObserverStarted() {
    guard shadowObserverTask == nil else { return }
    restartShadowObserver()
  }

  private func restartShadowObserver() {
    shadowObserverTask?.cancel()
    let manager = appState.postShadowManager
    shadowObserverTask = Task { [weak self] in
      let stream = await manager.allShadowUpdates()
      for await (uri, shadow) in stream {
        guard !Task.isCancelled, let self else { break }
        self.applyCoordinatedShadowUpdate(uri: uri, shadow: shadow)
      }
    }
  }

  /// A cell dequeued early may have missed an engagement update while it was off screen.
  func refreshActionBars(for cell: NativeFeedPostCell) {
    let manager = appState.postShadowManager
      for uri in cell.shownPostURIs { refreshActionBar(for: cell, uri: uri, manager: manager) }
  }

  private func refreshActionBar(
    for cell: NativeFeedPostCell, uri: String, manager: PostShadowManager
  ) {
    if let shadow = manager.getShadow(forUri: uri), shadow.hasModifications {
      guard let box = cell.postBoxForShadowUpdate(uri: uri) else { return }
      cell.applyShadowUpdate(uri: uri, merged: manager.mergeShadow(post: box.post), hasShadow: true)
    } else if cell.hasAppliedShadow(forURI: uri) {
      guard let box = cell.postBoxForShadowUpdate(uri: uri) else { return }
      cell.applyShadowUpdate(uri: uri, merged: box.post, hasShadow: false)
    }
  }

  private func applyCoordinatedShadowUpdate(uri: String, shadow: PostShadow?) {
    if uri.isEmpty {
      mergedPosts.removeAll()
      guard let visibleCells = collectionView?.visibleCells else { return }
      for case let cell as NativeFeedPostCell in visibleCells {
          for uri in cell.shownPostURIs where cell.hasAppliedShadow(forURI: uri) {
            guard let box = cell.postBoxForShadowUpdate(uri: uri) else { continue }
            cell.applyShadowUpdate(uri: uri, merged: box.post, hasShadow: false)
          }
      }
      return
    }

    let hasModifications = shadow?.hasModifications == true
    if !hasModifications {
      mergedPosts.removeValue(forKey: uri)
    }

    guard let visibleCells = collectionView?.visibleCells else { return }
    let manager = appState.postShadowManager
    for case let cell as NativeFeedPostCell in visibleCells {
      guard let box = cell.postBoxForShadowUpdate(uri: uri) else { continue }
      let merged = hasModifications ? manager.mergeShadow(post: box.post) : box.post
      if hasModifications {
        mergedPosts[uri] = (box.post, merged)
      }
      cell.applyShadowUpdate(uri: uri, merged: merged, hasShadow: hasModifications)
    }
  }

  /// For each shadow change of a post in `row` (main post or parent post), its shadow-merged copy;
  /// finishes when the shadow stream finishes or the consumer stops listening.
  func shadowUpdates(for row: Row) -> @Sendable (String) async -> AsyncStream<AppBskyFeedDefs.PostView> {
    let manager = appState.postShadowManager
    let mainPost = row.post
      var others = [row.parentPost].compactMap { $0 }
      for case .post(let post) in row.earlier { others.append(post) }
      let otherPosts = Dictionary(
        others.map { ($0.postURIString, $0.postBox) }, uniquingKeysWith: { first, _ in first })
    let postID = row.postID
    return { [weak self] uri in
        let sourcePost = otherPosts[uri]?.post ?? mainPost
      return Self.mergedPosts(
        of: await manager.shadowUpdates(forUri: uri), merge: { await manager.mergeShadow(post: sourcePost) },
        onMerged: { [weak self] merged in
          await self?.record(merged: merged, source: sourcePost, uri: uri, postID: postID) ?? false
        })
    }
  }

  /// For each element of `source`, the post `merge` returns, after `onMerged` saw it. Finishes when
  /// `source` finishes, and stops listening to `source` when the consumer stops listening.
  nonisolated static func mergedPosts<Element: Sendable>(
    of source: AsyncStream<Element>, merge: @escaping @Sendable () async -> AppBskyFeedDefs.PostView,
    onMerged: @escaping @Sendable (AppBskyFeedDefs.PostView) async -> Bool
  ) -> AsyncStream<AppBskyFeedDefs.PostView> {
    AsyncStream { continuation in
      let task = Task {
        for await _ in source {
          guard !Task.isCancelled else { break }
          let merged = await merge()
          guard !Task.isCancelled else { break }
          guard await onMerged(merged) else { break }
          continuation.yield(merged)
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// The latest shadow-merged copy a row's live stream delivered for the post at `uri`.
  func mergedPost(forURI uri: String) -> AppBskyFeedDefs.PostView? {
    mergedPosts[uri]?.displayed
  }

  private func record(
    merged: AppBskyFeedDefs.PostView, source: AppBskyFeedDefs.PostView, uri: String, postID: String
  ) -> Bool {
    guard let cached = posts[postID], let itemBox = try? cached.feedViewPostBox else { return false }
    let matchesMain = itemBox.value.post == source
      var matchesParent = cached.displayedSliceItems.contains { $0.post == source }
      if !matchesParent, case .appBskyFeedDefsPostView(let parentPost) = itemBox.value.reply?.parent {
        matchesParent = parentPost == source
      }
    guard matchesMain || matchesParent else { return false }
    rowPostIDsByURI[uri, default: []].insert(postID)
    mergedPosts[uri] = (source, merged)
    return true
  }

  // MARK: - Presentation Host

  /// Adds the invisible view that presents native rows' sheets and alerts to `controller`, and
  /// retains a weak reference to `controller` for direct UIKit zoom media presentation.
  func installPresentationHost(in controller: UIViewController) {
    presentingController = controller
    guard presentationHost == nil else { return }
    let host = UIHostingController(rootView: presentationRootView())
    host.view.backgroundColor = .clear
    host.view.isUserInteractionEnabled = false
    host.view.accessibilityElementsHidden = true
    host.view.isAccessibilityElement = false
    host.view.frame = .zero
    host.view.autoresizingMask = []
    controller.addChild(host)
    controller.view.insertSubview(host.view, at: 0)
    host.didMove(toParent: controller)
    presentationHost = host
  }

  /// Exposed for unit tests inspecting active UIKit zoom media presentations.
  var activeMediaViewerControllerForTesting: UIViewController? {
    mediaZoomPresenter.activeViewerController
  }

  private func presentImages(
    _ images: [AppBskyEmbedImages.ViewImage],
    initialIndex: Int,
    zoomSource: NativeRowMediaZoomSource?,
    placeholderImages: [String: UIImage]
  ) {
    if let controller = presentingController,
       mediaZoomPresenter.presentImages(
         images,
         initialIndex: initialIndex,
         zoomSource: zoomSource,
         placeholderImages: placeholderImages,
         from: controller,
         appState: appState,
         sceneContext: sceneContext
       ) {
      return
    }
    presentationModel.presentImages(images, initialIndex: initialIndex)
  }

  private func presentFullscreenVideo(
    player: AVPlayer,
    model: VideoModel,
    zoomSource: NativeRowMediaZoomSource?
  ) {
    if let controller = presentingController,
       mediaZoomPresenter.presentFullscreenVideo(
         player: player,
         model: model,
         zoomSource: zoomSource,
         from: controller,
         appState: appState,
         sceneContext: sceneContext
       ) {
      return
    }
    presentationModel.presentFullscreenVideo(player: player, model: model)
  }

  private func refreshPresentationHost() {
    presentationHost?.rootView = presentationRootView()
  }

  private func presentationRootView() -> AnyView {
    AnyView(
        NativeRowPresentationHost(model: presentationModel, translator: translator)
        .trackingModerationPolicy(of: appState)
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
        .environment(\.fontManager, appState.fontManager))
  }

  // MARK: - Settings Observation

  /// Reconfigures every row when a setting native rows read changes: the moderation policy, the
  /// badge preference, link style, languages, reading time, motion, contrast, bold text and the font
  /// settings (`FontManager.generation`).
  func startObservingSettings() {
    settingsObserver?.stopObserving()
    observedFingerprint = SettingsFingerprint(appState: appState)
    settingsObserver = UIKitStateObserver(
      observing: appState, tracking: { _ = SettingsFingerprint(appState: $0) }
    ) { [weak self] appState in
      guard let self else { return }
      let fingerprint = SettingsFingerprint(appState: appState)
      guard fingerprint != self.observedFingerprint else { return }
      let autoplayChanged = fingerprint.autoplayVideos != self.observedFingerprint?.autoplayVideos
      self.observedFingerprint = fingerprint
      if autoplayChanged {
        VideoCoordinator.shared.autoplayPreferenceDidChange()
      }
      self.settingsDidChange()
    }
    if policyObserver == nil {
      // `FeedModel` only re-filters the posts on a policy change. A post that stays in the feed but
        // gains a label must show it.
      policyObserver = NotificationCenter.default.addObserver(
        forName: .moderationPolicyDidChange, object: nil, queue: .main
      ) { [weak self] notification in
        let accountDID = notification.userInfo?["accountDID"] as? String
        MainActor.assumeIsolated {
          guard let self, accountDID == nil || accountDID == self.appState.userDID else { return }
          self.settingsDidChange()
        }
      }
    }
  }

  /// Re-resolves the settings now, so cells configured before the next snapshot already use them,
  /// drops every decision, layout and preparation that depended on the old ones, and asks for a
  /// reconfigure.
  private func settingsDidChange() {
    resolveSettingsIfNeeded()
    preparer.discardAll()
    decisions.removeAll(keepingCapacity: true)
    timeAttributedStrings.removeAll(keepingCapacity: true)
    quoteTimeAttributedStrings.removeAll(keepingCapacity: true)
    layoutStore.invalidateAll()
      leafHeights.removeAll()
    onSettingsChanged?()
  }

  /// Rebuilds the settings when one of their inputs changed since they were last resolved, and
  /// returns whether the settings changed.
  @discardableResult
  private func resolveSettingsIfNeeded() -> Bool {
    guard let traits else { return false }
      let inputs = SettingsInputs(
        appState: appState, traits: traits, linkedGifMaximumHeight: currentLinkedGifMaximumHeight())
    guard inputs != settingsInputs || settings == nil else { return false }
    settingsInputs = inputs
      let resolved = Settings.resolve(
        appState: appState, traits: traits, linkedGifMaximumHeight: inputs.linkedGifMaximumHeight)
    settingsResolutionCount += 1
    guard resolved != settings else { return false }
    settings = resolved
    preparer.discardAll()
    decisions.removeAll(keepingCapacity: true)
    timeAttributedStrings.removeAll(keepingCapacity: true)
    quoteTimeAttributedStrings.removeAll(keepingCapacity: true)
      leafHeights.removeAll()
    return true
  }

    /// The height `ExternalEmbedView` gives a GIF in this window. While the feed is in none, the last
    /// height stands, so rows keep their size.
    private func currentLinkedGifMaximumHeight() -> CGFloat {
      if let height = collectionView?.window?.bounds.height, height > 0 {
        return ContainerLayoutMetrics.externalMediaHeight(viewportHeight: height)
      }
      return settingsInputs?.linkedGifMaximumHeight
        ?? ContainerLayoutMetrics.externalMediaHeight(viewportHeight: 0)
    }

  // MARK: - Deciding

  /// How the post renders under `settings`, with everything its native row draws. A pure function
  /// of its arguments, run on the main actor or by a preparation.
  nonisolated static func decide(
    postID: String, entry: NativeFeedRowSupport.Entry, signature: FeedPostContentSignature, settings: Settings
  ) -> Decision {
      guard let item = entry.item else { return .unreadable }
      let posts = preparePosts(of: entry, item: item, postID: postID, settings: settings)
      let mainPrepared = posts.main
      let isPinned: Bool
      if case .appBskyFeedDefsReasonPin? = item.reason {
        isPinned = true
      } else {
        isPinned = item.post.viewer?.pinned == true
      }

    return .native(Row(
      postID: postID, postBox: mainPrepared.postBox, postURIString: mainPrepared.postURIString,
      authorDIDString: mainPrepared.authorDIDString,
      contentAccessibilityIdentifier: mainPrepared.contentAccessibilityIdentifier,
      avatarAccessibilityLabel: mainPrepared.avatarAccessibilityLabel,
      createdAt: mainPrepared.createdAt, displayName: mainPrepared.displayName,
      handle: mainPrepared.handle, nameAttributedText: mainPrepared.nameAttributedText,
      handleAttributedText: mainPrepared.handleAttributedText,
      verification: mainPrepared.verification, isAutomated: mainPrepared.isAutomated,
      pronouns: mainPrepared.pronouns, pronounSize: mainPrepared.pronounSize,
          replyIndicator: mainPrepared.replyIndicator, languageLine: mainPrepared.languageLine,
          text: mainPrepared.text, signature: signature,
      counts: mainPrepared.counts, canCopyLink: mainPrepared.canCopyLink,
      avatarURL: mainPrepared.avatarURL, avatarRequest: mainPrepared.avatarRequest,
          repost: prepareRepost(item.reason, settings: settings), embed: mainPrepared.embed,
          parentPost: posts.parent, extras: mainPrepared.extras, isPinned: isPinned, earlier: posts.earlier,
          collapsingRuleID: entry.collapsingRuleID))
  }

    /// The row's own post, the one right above it and what stands above both.
    private struct PreparedPosts {
      let main: Row.PreparedParentPost
      var parent: Row.PreparedParentPost?
      var earlier: [FeedRowPreparedEarlier] = []
    }

    private nonisolated static func preparePosts(
      of entry: NativeFeedRowSupport.Entry, item: AppBskyFeedDefs.FeedViewPost, postID: String, settings: Settings
    ) -> PreparedPosts {
      if let last = entry.slice.last {
        return prepareThread(entry, last: last, item: item, postID: postID, settings: settings)
      }
      var repostedParentAuthor: AppBskyActorDefs.ProfileViewBasic?
      if case .appBskyFeedDefsReasonRepost = item.reason,
        case .appBskyFeedDefsPostView(let parentPost) = item.reply?.parent
      {
        repostedParentAuthor = parentPost.author
      }
      var posts = PreparedPosts(
        main: preparePost(
          item.post, postID: postID, replyTarget: repostedParentAuthor, isMain: true, settings: settings))
      guard item.reason == nil, let reply = item.reply else { return posts }
      switch reply.parent {
      case .appBskyFeedDefsPostView(let parentPost):
        posts.parent = preparePost(
          parentPost, postID: "\(postID)-parent", replyTarget: reply.grandparentAuthor, settings: settings)
      case .appBskyFeedDefsNotFoundPost(let missing):
        posts.earlier = [.unavailable(.notFound(missing.uri))]
      case .appBskyFeedDefsBlockedPost(let blocked):
        posts.earlier = [.unavailable(.blocked(blocked))]
      case .unexpected:
        posts.earlier = [.unavailable(.unknown)]
      }
      return posts
    }

    /// Mirrors FeedExpandedThread and FeedCollapsedThread: only the first of a collapsed thread's last
    /// two posts says whom it answers, since the post it answers is left out.
    private nonisolated static func prepareThread(
      _ entry: NativeFeedRowSupport.Entry, last: FeedRowSlicePost, item: AppBskyFeedDefs.FeedViewPost, postID: String,
      settings: Settings
    ) -> PreparedPosts {
      let isCollapsed = entry.hiddenPostCount != nil
      let above = entry.slice.dropLast().enumerated().map { position, item in
        preparePost(
          item.postBox.post, postID: "\(postID)-parent\(position)",
          replyTarget: isCollapsed && position > 0 ? item.parentAuthor?.value : nil, settings: settings)
      }
      var posts = PreparedPosts(
        main: preparePost(last.postBox.post, postID: postID, isMain: true, settings: settings),
        parent: above.last, earlier: above.dropLast().map { .post($0) })
      if let count = entry.hiddenPostCount {
        var root: NativeFeedRowPostBox?
        if case .appBskyFeedDefsPostView(let rootPost)? = item.reply?.root { root = NativeFeedRowPostBox(rootPost) }
        posts.earlier.append(.hiddenPosts(count: count, root: root))
      }
      return posts
    }

    /// The "Reposted by" line above a reposted post.
    private nonisolated static func prepareRepost(
      _ reason: AppBskyFeedDefs.FeedViewPostReasonUnion?, settings: Settings
    ) -> NativeFeedRowRepostContent? {
      guard case .appBskyFeedDefsReasonRepost(let repost)? = reason else { return nil }
      let reposter = repost.by
      let name = reposter.displayName ?? reposter.handle.description
      let verification = VerificationBadge.kind(
        for: reposter.verification, did: reposter.did, hideBadges: settings.hideBadges)
      let text = String(
        localized: "Reposted by \(name)",
        comment: "Repost attribution header — variable is the reposter's display name or handle")
      let accessibilityLabel = verification.map {
        String(
          localized: "Reposted by \(name), \($0.accessibilityLabel)",
          comment: "Accessibility label for repost attribution with verification badge")
      }
      return NativeFeedRowRepostContent(
        reposterDID: reposter.did.didString(), reposterName: name, verification: verification,
        accessibilityLabel: accessibilityLabel ?? text, text: text,
        attributedText: NSAttributedString(string: text, attributes: settings.bannerAttributes))
    }

    private nonisolated static func preparePost(
      _ post: AppBskyFeedDefs.PostView,
      postID: String,
      replyTarget: AppBskyActorDefs.ProfileViewBasic? = nil,
      isMain: Bool = false,
      settings: Settings
    ) -> Row.PreparedParentPost {
      let moderation = PostModerationPresentation.make(
        post: post, policy: settings.policy, surface: .contentList, listFilterExemptDID: nil)
      guard let feedPost = post.record.decoded(AppBskyFeedPost.self) else {
        return prepareCard(
          .unreadable, for: post, author: PlaceholderAuthors.deleted ?? post.author, settings: settings)
      }
      if let blocked = blockedCard(for: post) {
        return prepareCard(.blocked(blocked), for: post, author: blockedAuthor(of: post), settings: settings)
      }
      let knownLikers =
        isMain && !moderation.concealsBody
        ? PostKnownLikers(post.viewer?.knownLikers, policy: settings.policy) : nil
    let author = post.author
    let handleBase = author.handle.description
    let handle = "@\(handleBase)"
    let name = author.displayName ?? handleBase
    let isBlank = !name.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) })
    let resolvedDisplayName = isBlank ? "" : name
    let resolvedPronouns: String? = (!isBlank && !(author.pronouns ?? "").isEmpty) ? author.pronouns : nil
    let resolvedPronounSize = resolvedPronouns.flatMap { settings.typography.secondary.pronounSize($0) }
    let link = settings.colors.linkPresentation(for: settings.linkStyle)
    let text = FeedPostTextBuilder.build(
      post: feedPost, typography: settings.typography, linkStyle: link.style,
      textColor: settings.colors.text, linkColor: link.color)
    let postURIString = post.uri.uriString()
    let authorDIDString = author.did.didString()
    let avatarName = author.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? handle
    let avatarAccessibilityLabel = String(
      localized: "\(avatarName), view profile",
      comment: "VoiceOver label for a post author's avatar button — variable is the author's display name or handle."
    )
    let nameAttributedText = NSAttributedString(
      string: resolvedDisplayName, attributes: settings.typography.nameHeaderAttributes)
    let handleAttributedText = NSAttributedString(
      string: handle, attributes: settings.handleHeaderAttributes)
    let replyIndicator = replyTarget.map { prepareReplyIndicator(for: $0, settings: settings) }
      let preparedEmbed = prepareEmbed(
        of: post, moderation: moderation, postID: postID, postDate: feedPost.createdAt.date, settings: settings)
      // The photo of an avatar moderation conceals is not even requested.
      let avatarURL = moderation.concealsAvatar ? nil : author.finalAvatarURL()
    let avatarRequest = ImageRequestFactory.avatar(
      avatarURL, pointSize: FeedRowMetrics.avatarSize, scale: max(settings.displayScale, 1))
    return Row.PreparedParentPost(
        postBox: NativeFeedRowPostBox(post, knownLikers: knownLikers),
      postURIString: postURIString,
      authorDIDString: authorDIDString,
      contentAccessibilityIdentifier: "post.\(postURIString)",
      avatarAccessibilityLabel: avatarAccessibilityLabel,
      createdAt: feedPost.createdAt.date,
      displayName: resolvedDisplayName,
      handle: handle,
      nameAttributedText: nameAttributedText,
      handleAttributedText: handleAttributedText,
      verification: isBlank
        ? nil : VerificationBadge.kind(for: author.verification, did: author.did, hideBadges: settings.hideBadges),
      isAutomated: AutomationBadge.isSelfDeclared(labels: author.labels, authorDID: author.did),
      pronouns: resolvedPronouns, pronounSize: resolvedPronounSize,
      replyIndicator: replyIndicator,
        languageLine: prepareLanguageLine(for: feedPost, settings: settings),
      text: text,
      counts: FeedActionBarCounts(
        replyCount: post.replyCount ?? 0, repostCount: post.repostCount ?? 0, likeCount: post.likeCount ?? 0,
        fonts: settings.actionBarFonts),
        canCopyLink: PostSharePolicy.publicLink(for: post) != nil,
      avatarURL: avatarURL,
      avatarRequest: avatarRequest,
        embed: preparedEmbed,
        extras: prepareExtras(of: feedPost, moderation: moderation, settings: settings))
  }

    private nonisolated static func prepareExtras(
      of feedPost: AppBskyFeedPost, moderation: PostModerationPresentation, settings: Settings
    ) -> FeedRowPreparedExtras? {
      var extras = FeedRowPreparedExtras()
      let showsModeration =
        moderation.hidesRow || moderation.concealsBody || moderation.concealsMedia || moderation.concealsAvatar
        || moderation.media.filter || !moderation.chips.isEmpty
      if showsModeration { extras.moderation = moderation }
      extras.topic = feedPost.displayTopicValue
      if settings.support.showReadingTimeEstimates, let minutes = PostReadingTime.minutes(for: feedPost.text) {
        extras.readingTime = NSAttributedString(
          string: String(
            localized: "\(minutes) min read",
            comment: "Estimated reading time badge on a post — variable is the number of minutes"),
          attributes: [
            .font: settings.typography.languageLabel, .kern: settings.typography.kerning,
            .foregroundColor: settings.colors.metadata
          ])
      }
      extras.hasCustomEmoji = NativeFeedRowSupport.hasCustomFacet(feedPost)
      let isPlain =
        !showsModeration && extras.topic == nil && extras.readingTime == nil && !extras.hasCustomEmoji
      return isPlain ? nil : extras
    }

    /// The blocked-content card's payload when the author blocked the reader, as
    /// `PostView.detectPostError` builds it. The reader's own blocks never show it in a feed.
    private nonisolated static func blockedCard(
      for post: AppBskyFeedDefs.PostView
    ) -> AppBskyFeedDefs.BlockedPost? {
      guard let viewer = post.author.viewer, viewer.blockedBy == true else { return nil }
      return AppBskyFeedDefs.BlockedPost(
        uri: post.uri, blocked: true, author: AppBskyFeedDefs.BlockedAuthor(did: post.author.did, viewer: viewer))
    }

    private nonisolated static func blockedAuthor(
      of post: AppBskyFeedDefs.PostView
    ) -> AppBskyActorDefs.ProfileViewBasic {
      AppBskyActorDefs.ProfileViewBasic(
        did: post.author.did, handle: PlaceholderAuthors.blockedHandle ?? post.author.handle, displayName: nil,
        pronouns: nil, avatar: nil, associated: nil, viewer: post.author.viewer, labels: nil, createdAt: nil,
        verification: nil, status: nil, debug: nil)
    }

    /// A post that a card stands in for, beside `author`'s avatar.
    private nonisolated static func prepareCard(
      _ card: FeedRowPreparedExtras.Card, for post: AppBskyFeedDefs.PostView,
      author: AppBskyActorDefs.ProfileViewBasic, settings: Settings
    ) -> Row.PreparedParentPost {
      let uri = post.uri.uriString()
      let handle = "@\(author.handle.description)"
      return Row.PreparedParentPost(
        postBox: NativeFeedRowPostBox(post),
        postURIString: uri,
        authorDIDString: author.did.didString(),
        contentAccessibilityIdentifier: "post.\(uri)",
        avatarAccessibilityLabel: String(
          localized: "\(handle), view profile",
          comment:
            "VoiceOver label for a post author's avatar button — variable is the author's display name or handle."
        ),
        createdAt: post.indexedAt.date,
        displayName: "",
        handle: handle,
        nameAttributedText: NSAttributedString(),
        handleAttributedText: NSAttributedString(),
        verification: nil,
        text: NSAttributedString(),
        counts: FeedActionBarCounts(replyCount: 0, repostCount: 0, likeCount: 0, fonts: settings.actionBarFonts),
        canCopyLink: false,
        avatarURL: nil,
        embed: nil,
        extras: FeedRowPreparedExtras(card: card))
    }

    /// The language name or "Translate from" button under the post's text, worded as in `Post`.
    private nonisolated static func prepareLanguageLine(
      for feedPost: AppBskyFeedPost, settings: Settings
    ) -> NativeFeedRowLanguageLineContent? {
      guard let line = NativeFeedRowSupport.languageLine(for: feedPost, settings: settings.support) else {
        return nil
      }
      let typography = settings.typography
      switch line {
      case .label(let index):
        guard let language = feedPost.langs?[index].lang else { return nil }
        return NativeFeedRowLanguageLineContent(
          text: Post.languageName(for: language, locale: .current), offersTranslation: false,
          typography: typography, color: settings.colors.metadata)
      case .translate(let code):
        let name = Post.languageName(for: Locale.Language(identifier: code), locale: .current)
        return NativeFeedRowLanguageLineContent(
          text: String(localized: "Translate from \(name)"), offersTranslation: true,
          typography: typography, color: settings.colors.accentLink, sourceLanguageCode: code)
      }
    }

  private nonisolated static func prepareReplyIndicator(
    for author: AppBskyActorDefs.ProfileViewBasic,
    settings: Settings
  ) -> NativeFeedRowReplyIndicatorContent {
    let targetHandle = author.handle.description
    let handleToken = "@\(targetHandle)"
    let localized = String(
      localized: "In reply to \(handleToken)",
      comment: "Reply indicator showing who a post replies to — variable is the @handle"
    )
      let attr = NSMutableAttributedString(
        string: localized,
        attributes: [
          .font: settings.typography.secondaryBody,
          .kern: settings.typography.secondaryBodyKerning,
          .foregroundColor: settings.colors.metadata
        ]
      )
    let handleRange = (localized as NSString).range(of: handleToken)
    if handleRange.location != NSNotFound {
      attr.addAttribute(.foregroundColor, value: settings.colors.accentLink, range: handleRange)
    }
    return NativeFeedRowReplyIndicatorContent(
      targetDID: author.did.didString(),
      targetHandle: targetHandle,
      attributedText: attr
    )
  }

    /// The post's embed as the row draws it, or `.leaf` for one it leaves to the SwiftUI view of the other
    /// screens. `nil` for an embed of an unknown kind, which no screen shows.
    private nonisolated static func prepareEmbed(
      of post: AppBskyFeedDefs.PostView, moderation: PostModerationPresentation, postID: String,
      postDate: Date, settings: Settings
    ) -> Row.PreparedEmbed? {
      guard let embed = post.embed else { return nil }
      if case .unexpected = embed { return nil }
      guard
        NativeFeedRowSupport.supportsEmbed(
          embed, moderation: moderation, policy: settings.policy, media: settings.support.externalMedia)
      else { return .leaf }
      return prepareSupportedEmbed(
        embed, parentRecord: post.record, postID: postID, postDate: postDate, settings: settings) ?? .leaf
    }

    private nonisolated static func prepareSupportedEmbed(
      _ embed: AppBskyFeedDefs.PostViewEmbedUnion,
      parentRecord: ATProtocolUnknown?,
      postID: String,
      postDate: Date,
      settings: Settings
    ) -> Row.PreparedEmbed? {
    switch embed {
    case .appBskyEmbedImagesView(let imagesView):
      return .images(prepareImages(imagesView))

    case .appBskyEmbedExternalView(let externalView):
        if let gif = prepareLinkedGif(
          externalView.external, postID: postID, postDate: postDate, settings: settings)
        {
          return .video(gif)
        }
        guard let external = prepareExternal(externalView.external, settings: settings, playsMedia: true) else {
          return nil
        }
      return .external(external)

    case .appBskyEmbedRecordView(let recordView):
      guard case .appBskyEmbedRecordViewRecord(let quoted) = recordView.record,
          let preparedQuote = prepareQuote(
            quoted, parentRecord: parentRecord, postID: postID, postDate: postDate, settings: settings)
        else {
        return nil
      }
      return .quote(preparedQuote)

    case .appBskyEmbedRecordWithMediaView(let rwm):
      guard case .appBskyEmbedRecordViewRecord(let quoted) = rwm.record.record,
          let preparedQuote = prepareQuote(
            quoted, parentRecord: parentRecord, postID: postID, postDate: postDate, settings: settings)
        else {
        return nil
      }
      switch rwm.media {
      case .appBskyEmbedImagesView(let imagesView):
        return .recordWithMedia(media: prepareImages(imagesView), quote: preparedQuote)
      case .appBskyEmbedGalleryView(let galleryView):
        let mapped = prepareGalleryImages(galleryView)
        guard !mapped.isEmpty else { return nil }
        if mapped.count <= 4 {
          let aspectRatio = ViewImageGridView.layoutAspectRatio(for: mapped)
          return .recordWithMedia(
            media: NativeFeedRowEmbedContent.ImagesContent(images: mapped, aspectRatio: aspectRatio),
            quote: preparedQuote)
        }
        return .recordWithGallery(
          gallery: NativeFeedRowEmbedContent.ImagesContent(images: mapped, aspectRatio: 1),
          quote: preparedQuote)
      case .appBskyEmbedVideoView(let videoView):
        guard let video = prepareVideo(videoView, postID: postID, postDate: postDate) else { return nil }
        return .recordWithVideo(video: video, quote: preparedQuote)
      case .appBskyEmbedExternalView(let externalView):
          if let gif = prepareLinkedGif(
            externalView.external, postID: postID, postDate: postDate, settings: settings)
          {
            return .recordWithVideo(video: gif, quote: preparedQuote)
          }
          guard let external = prepareExternal(externalView.external, settings: settings, playsMedia: true) else {
            return nil
          }
        return .recordWithExternal(external: external, quote: preparedQuote)
      default:
        return nil
      }

    case .appBskyEmbedVideoView(let videoView):
      guard let video = prepareVideo(videoView, postID: postID, postDate: postDate) else { return nil }
      return .video(video)

    case .appBskyEmbedGalleryView(let galleryView):
      let mapped = prepareGalleryImages(galleryView)
      guard !mapped.isEmpty else { return nil }
      if mapped.count <= 4 {
        let aspectRatio = ViewImageGridView.layoutAspectRatio(for: mapped)
        return .images(NativeFeedRowEmbedContent.ImagesContent(images: mapped, aspectRatio: aspectRatio))
      }
      return .galleryCarousel(NativeFeedRowEmbedContent.ImagesContent(images: mapped, aspectRatio: 1))

    case .unexpected:
      return nil
    }
  }

  private nonisolated static func prepareGalleryImages(
    _ galleryView: AppBskyEmbedGallery.View
  ) -> [AppBskyEmbedImages.ViewImage] {
    galleryView.items.compactMap { item in
      guard case .appBskyEmbedGalleryViewImage(let img) = item else { return nil }
      return AppBskyEmbedImages.ViewImage(
        thumb: img.thumbnail,
        fullsize: img.fullsize,
        alt: img.alt,
        aspectRatio: img.aspectRatio)
    }
  }

    /// A quoted gallery's photos, as a grid for up to four of them and as a carousel for more.
    private nonisolated static func prepareQuotedGallery(
      _ galleryView: AppBskyEmbedGallery.View
    ) -> (grid: NativeFeedRowEmbedContent.ImagesContent?, carousel: NativeFeedRowEmbedContent.ImagesContent?) {
      let images = prepareGalleryImages(galleryView)
      guard !images.isEmpty else { return (nil, nil) }
      guard images.count <= 4 else {
        return (nil, NativeFeedRowEmbedContent.ImagesContent(images: images, aspectRatio: 1))
      }
      let grid = NativeFeedRowEmbedContent.ImagesContent(
        images: images, aspectRatio: ViewImageGridView.layoutAspectRatio(for: images))
      return (grid, nil)
    }

  private nonisolated static func prepareVideo(
    _ videoView: AppBskyEmbedVideo.View,
    postID: String,
    postDate: Date
  ) -> NativeFeedRowEmbedContent.VideoContent? {
    guard let playlistURL = videoView.playlist.url else { return nil }
    let aspectRatio: CGFloat
    if let ar = videoView.aspectRatio, ar.width > 0, ar.height > 0 {
      aspectRatio = min(max(CGFloat(ar.width) / CGFloat(ar.height), 0.75), 2.0)
    } else {
      aspectRatio = 16.0 / 9.0
    }
    let rawAspectRatio = videoView.aspectRatio.map {
      VideoModel.AspectRatio(width: $0.width, height: $0.height)
    }
    return NativeFeedRowEmbedContent.VideoContent(
      postID: postID,
      modelID: "\(postID)-\(videoView.cid)",
      cid: videoView.cid,
      playlistURL: playlistURL,
      thumbnailURL: videoView.thumbnail?.url,
      aspectRatio: aspectRatio,
      rawAspectRatio: rawAspectRatio,
      alt: videoView.alt,
      isGif: videoView.presentation == "gif",
      postDate: postDate)
  }

    /// The player for a Tenor, Giphy or Klipy link, when the reader lets that site load.
    private nonisolated static func prepareLinkedGif(
      _ external: AppBskyEmbedExternal.ViewExternal,
      postID: String,
      postDate: Date,
      settings: Settings
    ) -> NativeFeedRowEmbedContent.VideoContent? {
      guard let url = external.uri.url ?? URL(string: external.uri.uriString()),
        settings.support.externalMedia.treatment(for: url) == .gif,
        let gif = ExternalGif(url: url)
      else { return nil }
      return NativeFeedRowEmbedContent.VideoContent(
        postID: postID,
        modelID: gif.videoID(postID: postID),
        cid: nil,
        playlistURL: gif.videoURL,
        thumbnailURL: external.thumb?.url,
        aspectRatio: gif.aspectRatio,
        rawAspectRatio: nil,
        alt: nil,
        isGif: true,
        postDate: postDate,
        linkedGif: gif.videoType(uri: external.uri),
        linkURL: url)
    }

  private nonisolated static func prepareImages(
    _ imagesView: AppBskyEmbedImages.View
  ) -> NativeFeedRowEmbedContent.ImagesContent {
    let images = Array(imagesView.images.prefix(4))
    let aspectRatio = ViewImageGridView.layoutAspectRatio(for: images)
    return NativeFeedRowEmbedContent.ImagesContent(images: images, aspectRatio: aspectRatio)
  }

    /// "Play on YouTube", for a link with a player to open.
    private nonisolated static func playLine(
      for treatment: NativeFeedRowSupport.ExternalMediaTreatment, settings: Settings
    ) -> NSAttributedString? {
      guard case .player(let siteName) = treatment else { return nil }
      let attributes: [NSAttributedString.Key: Any] = [
        .font: settings.typography.caption,
        .foregroundColor: settings.colors.accentLink,
        .kern: settings.typography.kerning,
        .paragraphStyle: settings.typography.captionParagraphStyle
      ]
      return NSAttributedString(string: String(localized: "Play on \(siteName)"), attributes: attributes)
    }

    /// `playsMedia` is `false` for a link in a quoted post.
    private nonisolated static func prepareExternal(
      _ external: AppBskyEmbedExternal.ViewExternal,
      settings: Settings,
      playsMedia: Bool = false
    ) -> NativeFeedRowEmbedContent.ExternalContent? {
    guard let url = external.uri.url ?? URL(string: external.uri.uriString()) else { return nil }
    let t = settings.typography
    let authority = external.uri.authority
    let authorityAttrs: [NSAttributedString.Key: Any] = [
      .font: t.caption,
      .foregroundColor: settings.colors.metadata,
      .kern: t.kerning,
      .paragraphStyle: t.captionParagraphStyle
    ]
    let authorityAttr = NSAttributedString(string: authority, attributes: authorityAttrs)

    let titleAttr: NSAttributedString?
    if !external.title.isEmpty {
      let attrs: [NSAttributedString.Key: Any] = [
        .font: t.name,
        .foregroundColor: settings.colors.text,
        .kern: t.kerning,
        .paragraphStyle: t.linkTitleParagraphStyle
      ]
      titleAttr = NSAttributedString(string: external.title, attributes: attrs)
    } else {
      titleAttr = nil
    }

    let descAttr: NSAttributedString?
    if !external.description.isEmpty {
      let attrs: [NSAttributedString.Key: Any] = [
        .font: t.subheadline,
        .foregroundColor: settings.colors.metadata,
        .kern: t.kerning,
        .paragraphStyle: t.linkDescriptionParagraphStyle
      ]
      descAttr = NSAttributedString(string: external.description, attributes: attrs)
    } else {
      descAttr = nil
    }

      let treatment = playsMedia ? settings.support.externalMedia.treatment(for: url) : .link
    return NativeFeedRowEmbedContent.ExternalContent(
      url: url,
      authority: authority,
      thumbURL: external.thumb?.url,
      title: external.title,
      description: external.description,
      authorityAttributedText: authorityAttr,
      titleAttributedText: titleAttr,
        descriptionAttributedText: descAttr,
        playAttributedText: playLine(for: treatment, settings: settings),
        asksToPlay: treatment != .link)
  }

    private nonisolated static func prepareQuote(
      _ quoted: AppBskyEmbedRecord.ViewRecord,
      parentRecord: ATProtocolUnknown?,
      postID: String,
      postDate: Date,
      settings: Settings
    ) -> Row.PreparedQuote? {
    guard let feedPost = quoted.value.decoded(AppBskyFeedPost.self) else {
      return nil
    }
    let author = quoted.author
    let handleBase = author.handle.description
    let handle = "@\(handleBase)"
    let name = author.displayName ?? handleBase
    let isBlank = !name.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) })
    let resolvedDisplayName = isBlank ? "" : name
    let verification = isBlank
      ? nil
      : VerificationBadge.metadataKind(for: author.verification, hideBadges: settings.hideBadges)

    let bodyAttr: NSAttributedString?
    if !feedPost.text.isEmpty {
      let attrs: [NSAttributedString.Key: Any] = [
        .font: settings.typography.body,
        .foregroundColor: settings.colors.text,
        .kern: settings.typography.kerning,
        .paragraphStyle: settings.typography.bodyParagraphStyle
      ]
      bodyAttr = NSAttributedString(string: feedPost.text, attributes: attrs)
    } else {
      bodyAttr = nil
    }

    var nestedImages: NativeFeedRowEmbedContent.ImagesContent?
    var nestedExternal: NativeFeedRowEmbedContent.ExternalContent?
    var nestedVideo: NativeFeedRowEmbedContent.VideoContent?
      var nestedGallery: NativeFeedRowEmbedContent.ImagesContent?
    if let embeds = quoted.embeds, embeds.count == 1 {
      switch embeds[0] {
      case .appBskyEmbedImagesView(let imagesView) where !imagesView.images.isEmpty:
        nestedImages = prepareImages(imagesView)
      case .appBskyEmbedGalleryView(let galleryView):
          (nestedImages, nestedGallery) = prepareQuotedGallery(galleryView)
      case .appBskyEmbedExternalView(let externalView):
        nestedExternal = prepareExternal(externalView.external, settings: settings)
      case .appBskyEmbedVideoView(let videoView):
        nestedVideo = prepareVideo(videoView, postID: "\(postID)-quote", postDate: postDate)
      case .appBskyEmbedRecordWithMediaView(let nestedRWM):
        switch nestedRWM.media {
        case .appBskyEmbedImagesView(let imagesView) where !imagesView.images.isEmpty:
          nestedImages = prepareImages(imagesView)
        case .appBskyEmbedGalleryView(let galleryView):
            (nestedImages, nestedGallery) = prepareQuotedGallery(galleryView)
        case .appBskyEmbedExternalView(let externalView):
          nestedExternal = prepareExternal(externalView.external, settings: settings)
        case .appBskyEmbedVideoView(let videoView):
          nestedVideo = prepareVideo(videoView, postID: "\(postID)-quote", postDate: postDate)
        default:
          break
        }
      default:
        break
      }
    }

    let nameAttributedText = NSAttributedString(
      string: resolvedDisplayName, attributes: settings.quoteNameHeaderAttributes)
    let handleAttributedText = NSAttributedString(
      string: handle, attributes: settings.quoteHandleHeaderAttributes)

    let quoteAvatarURL = author.finalAvatarURL()
    let quoteAvatarRequest = ImageRequestFactory.avatar(
      quoteAvatarURL, pointSize: FeedRowMetrics.quoteAvatarSize, scale: max(settings.displayScale, 1))
      let staleQuote = StaleQuoteChecker.check(parentRecord: parentRecord, recordView: quoted)
    return Row.PreparedQuote(
      uri: quoted.uri,
      authorDID: author.did.didString(),
      displayName: resolvedDisplayName,
      handle: handle,
      indexedAt: quoted.indexedAt.date,
      verification: verification,
      isAutomated: AutomationBadge.isSelfDeclared(labels: author.labels, authorDID: author.did),
      avatarURL: quoteAvatarURL,
      avatarRequest: quoteAvatarRequest,
      nameAttributedText: nameAttributedText,
      handleAttributedText: handleAttributedText,
      bodyAttributedText: bodyAttr,
      images: nestedImages,
      external: nestedExternal,
        video: nestedVideo,
        gallery: nestedGallery,
        staleQuote: staleQuote,
        showsStaleQuoteCIDDiff: staleQuote != nil && settings.atprotoDeveloperMode)
    }

    private func openStaleQuote(_ state: StaleQuoteState) {
      if state.hasRevisionHistory && !appState.appSettings.atprotoDeveloperMode {
        presentationModel.presentRevisionHistory(uri: state.quotedURI)
        return
      }
      sceneContext.presentRecordInspector(
        .record(uri: state.quotedURI, pinnedCID: state.pinnedCID, liveCID: state.liveCID)
      )
  }
}

  // MARK: - Row Sections

  /// One post of a feed row, with everything that does not change with the clock or the width resolved.
  protocol PreparedPostSection: AnyObject, Sendable {
    var postBox: NativeFeedRowPostBox { get }
    var postURIString: String { get }
    var createdAt: Date { get }
    var text: NSAttributedString { get }
    var languageLine: NativeFeedRowLanguageLineContent? { get }
    var embed: NativeFeedRowCoordinator.Row.PreparedEmbed? { get }
    var extras: FeedRowPreparedExtras? { get }
  }

  extension NativeFeedRowCoordinator.Row: PreparedPostSection {
    /// The row's post in `section`, if there is one.
    func post(in section: FeedRowSection) -> (any PreparedPostSection)? {
      if section == .main { return self }
      if section == .parent { return parentPost }
      for (position, item) in earlier.enumerated() where section == .earlier(position) {
        if case .post(let post) = item { return post }
      }
      return nil
    }
  }

  extension NativeFeedRowCoordinator.Row.PreparedParentPost: PreparedPostSection {}

// MARK: - Preparation Source

extension NativeFeedRowCoordinator {
  /// Answers the preparer from the coordinator's snapshot and stores what it prepares. A separate
  /// object, so these calls are not part of the coordinator's own interface.
  fileprivate final class PreparationSource: NativeFeedRowPreparerDelegate {
    weak var coordinator: NativeFeedRowCoordinator?

    var preparationSettings: Settings? { coordinator?.settings }

    func preparationSignature(forPostID postID: String) -> FeedPostContentSignature? {
      guard let coordinator, coordinator.posts[postID] != nil else { return nil }
      return coordinator.signatures[postID]
    }

    func preparationIsSettled(postID: String, signature: FeedPostContentSignature) -> Bool {
        guard let coordinator else { return false }
        guard let entry = coordinator.decisions[postID], entry.signature == signature,
          case .unreadable = entry.decision
      else { return false }
      return true
    }

    func preparationEntry(
      forPostID postID: String, signature: FeedPostContentSignature
    ) -> NativeFeedRowPreparation.Entry? {
      guard let coordinator, let cached = coordinator.posts[postID] else { return nil }
      if let entry = coordinator.decisions[postID], entry.signature == signature {
        return .decided(postID: postID, signature: signature, decision: entry.decision)
      }
      return .classify(postID: postID, signature: signature, source: NativeFeedRowSupport.Entry(cached))
    }

    func store(_ prepared: NativeFeedRowPreparation.Prepared) {
      coordinator?.store(prepared)
    }

    var shouldPrefetchImages: Bool { coordinator?.collectionView != nil }

    func didFinishStoringPreparedBatch() {
      coordinator?.flushPendingImagePrefetches()
    }
  }

  /// Keeps a prepared post: its decision, layout and time strings, and appends the off-main
  /// layout-sized image requests for Nuke memory-cache warming.
  fileprivate func store(_ prepared: NativeFeedRowPreparation.Prepared) {
    if decisions[prepared.postID]?.signature != prepared.signature {
      record(prepared.decision, forPostID: prepared.postID, signature: prepared.signature)
    }
    if let layout = prepared.layout {
      layoutStore.insert(layout)
      if collectionView != nil, !prepared.prefetchRequests.isEmpty {
        pendingImagePrefetchRequests.append(contentsOf: prepared.prefetchRequests)
      }
    }
    if let time = prepared.time { rowTimes[prepared.postID] = time }
    if let quoteTime = prepared.quoteTime { quoteRowTimes[prepared.postID] = quoteTime }
    if let parentTime = prepared.parentTime { parentRowTimes[prepared.postID] = parentTime }
    if let parentQuoteTime = prepared.parentQuoteTime { parentQuoteRowTimes[prepared.postID] = parentQuoteTime }
  }

  fileprivate func flushPendingImagePrefetches() {
    guard !pendingImagePrefetchRequests.isEmpty else { return }
    let batch = pendingImagePrefetchRequests
    pendingImagePrefetchRequests.removeAll(keepingCapacity: true)
    Task(priority: .utility) {
      await ImageLoadingManager.shared.startPrefetching(requests: batch)
    }
  }

  /// Builds the exact Nuke `ImageRequest`s that `NativeFeedPostCell` and its embed views look up
  /// synchronously on frame 0 (`ImageLoadingManager.cachedImage(for:)`) for `row` at `layout`,
  /// skipping any request already decoded in memory cache.
  nonisolated static func imagePrefetchRequests(
    for row: Row, layout: FeedRowLayout, scale: CGFloat
  ) -> [ImageRequest] {
    let safeScale = max(scale, 1)
    let cache = ImageLoadingManager.shared.pipeline.cache
    var requests: [ImageRequest] = []
    requests.reserveCapacity(6)

    func appendIfUncached(_ request: ImageRequest?) {
      guard let request, cache[request] == nil else { return }
      requests.append(request)
    }

    func appendEmbedRequests(
      _ embed: Row.PreparedEmbed?, embedLayout: FeedRowEmbedLayout?
    ) {
      guard let embed, let embedLayout else { return }
      switch (embed, embedLayout) {
      case (.images(let images), .images(let imagesLayout)):
          appendImageGridRequests(images, slotFrames: imagesLayout.slotFrames)
      case (.external(let external), .external(let extLayout)):
        if extLayout.thumbnailFrame != nil, let thumbURL = external.thumbURL {
          appendIfUncached(ImageRequestFactory.image(
            thumbURL,
            pointSize: CGSize(width: 400, height: 210),
            scale: safeScale,
            contentMode: .aspectFill))
        }
      case (.quote(let quote), .quote(let quoteLayout)):
        appendQuoteRequests(quote, quoteLayout: quoteLayout)
      case (.recordWithMedia(let media, let quote), .recordWithMedia(let mediaLayout, let quoteLayout)):
          appendImageGridRequests(media, slotFrames: mediaLayout.slotFrames)
        appendQuoteRequests(quote, quoteLayout: quoteLayout)
      case (.video(let video), .video(let videoFrame)):
        if let thumbURL = video.thumbnailURL, videoFrame.width > 0, videoFrame.height > 0 {
          let safeSize = CGSize(width: max(1, videoFrame.width), height: max(1, videoFrame.height))
          appendIfUncached(ImageLoadingManager.thumbnailRequest(
            for: thumbURL, targetSize: safeSize, contentMode: .aspectFit))
        }
      case (.recordWithVideo(let video, let quote), .recordWithVideo(let videoFrame, let quoteLayout)):
        if let thumbURL = video.thumbnailURL, videoFrame.width > 0, videoFrame.height > 0 {
          let safeSize = CGSize(width: max(1, videoFrame.width), height: max(1, videoFrame.height))
          appendIfUncached(ImageLoadingManager.thumbnailRequest(
            for: thumbURL, targetSize: safeSize, contentMode: .aspectFit))
        }
        appendQuoteRequests(quote, quoteLayout: quoteLayout)
      case (.recordWithExternal(let external, let quote), .recordWithExternal(let extLayout, let quoteLayout)):
        if extLayout.thumbnailFrame != nil, let thumbURL = external.thumbURL {
          appendIfUncached(ImageRequestFactory.image(
            thumbURL,
            pointSize: CGSize(width: 400, height: 210),
            scale: safeScale,
            contentMode: .aspectFill))
        }
        appendQuoteRequests(quote, quoteLayout: quoteLayout)
      case (.galleryCarousel(let gallery), .galleryCarousel(let galleryFrame)):
          appendGalleryCarouselRequests(gallery, height: galleryFrame.height)
      case (.recordWithGallery(let gallery, let quote), .recordWithGallery(let galleryFrame, let quoteLayout)):
          appendGalleryCarouselRequests(gallery, height: galleryFrame.height)
        appendQuoteRequests(quote, quoteLayout: quoteLayout)
      default:
        break
      }
    }

    func appendGalleryCarouselRequests(
        _ content: NativeFeedRowEmbedContent.ImagesContent, height: CGFloat
    ) {
      guard height > 0 else { return }
        let count = min(4, content.images.count)
        for idx in 0..<count {
          let image = content.images[idx]
          let resolvedURL =
            idx < content.thumbURLs.count
            ? content.thumbURLs[idx]
            : URL(string: image.thumb.uriString())
          guard let thumbURL = resolvedURL else { continue }
        let width = FeedPostGalleryCarouselView.itemWidth(for: image, height: height)
        let safeSize = CGSize(width: max(1, width), height: max(1, height))
        appendIfUncached(ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: safeSize))
      }
    }

    func appendImageGridRequests(
        _ content: NativeFeedRowEmbedContent.ImagesContent, slotFrames: [CGRect]
    ) {
        let count = min(content.images.count, slotFrames.count)
      for idx in 0..<count {
        let size = slotFrames[idx].size
          guard size.width > 0, size.height > 0 else { continue }
          let resolvedURL =
            idx < content.thumbURLs.count
            ? content.thumbURLs[idx]
            : URL(string: content.images[idx].thumb.uriString())
          guard let thumbURL = resolvedURL else { continue }
        let safeSize = CGSize(width: max(1, size.width), height: max(1, size.height))
        appendIfUncached(ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: safeSize))
      }
    }

    func appendQuoteRequests(
      _ quote: Row.PreparedQuote, quoteLayout: FeedRowEmbedLayout.QuoteLayout
    ) {
      appendIfUncached(quote.avatarRequest ?? ImageRequestFactory.avatar(
        quote.avatarURL, pointSize: FeedRowMetrics.quoteAvatarSize, scale: safeScale))
      if let nestedImages = quote.images, let imagesLayout = quoteLayout.imagesLayout {
          appendImageGridRequests(nestedImages, slotFrames: imagesLayout.slotFrames)
      }
        if let nestedGallery = quote.gallery, let galleryFrame = quoteLayout.galleryFrame {
          appendGalleryCarouselRequests(nestedGallery, height: galleryFrame.height)
        }
      if let nestedExternal = quote.external,
         quoteLayout.externalLayout?.thumbnailFrame != nil,
         let thumbURL = nestedExternal.thumbURL {
        appendIfUncached(ImageRequestFactory.image(
          thumbURL,
          pointSize: CGSize(width: 400, height: 210),
          scale: safeScale,
          contentMode: .aspectFill))
      }
      if let nestedVideo = quote.video,
         let thumbURL = nestedVideo.thumbnailURL,
         let videoFrame = quoteLayout.videoFrame,
         videoFrame.width > 0, videoFrame.height > 0 {
        let safeSize = CGSize(width: max(1, videoFrame.width), height: max(1, videoFrame.height))
        appendIfUncached(ImageLoadingManager.thumbnailRequest(
          for: thumbURL, targetSize: safeSize, contentMode: .aspectFit))
      }
    }

      // A covered post has no avatar in its row.
      if !layout.avatarFrame.isEmpty {
        appendIfUncached(
          row.avatarRequest
            ?? ImageRequestFactory.avatar(row.avatarURL, pointSize: FeedRowMetrics.avatarSize, scale: safeScale))
      }
    appendEmbedRequests(row.embed, embedLayout: layout.embedLayout)

    if let parent = row.parentPost, let parentLayout = layout.parentPostLayout {
        if !parentLayout.avatarFrame.isEmpty {
          appendIfUncached(
            parent.avatarRequest
              ?? ImageRequestFactory.avatar(parent.avatarURL, pointSize: FeedRowMetrics.avatarSize, scale: safeScale))
        }
      appendEmbedRequests(parent.embed, embedLayout: parentLayout.embedLayout)
    }

    return requests
  }
}

// MARK: - Width Requests

extension NativeFeedRowCoordinator {
  /// A collection view's width and horizontal safe area, identifying the expected list-cell
  /// `contentView` width.
  fileprivate struct WidthKey: Hashable {
    let boundsWidth: CGFloat
    let horizontalSafeArea: CGFloat
  }

  /// A feed item's report of the width its cell has, under one collection view geometry.
  fileprivate struct WidthRequest: Hashable {
    let postID: String
    let boundsWidth: CGFloat
    let horizontalSafeArea: CGFloat
  }
}

// MARK: - Link Presentation

extension NativeFeedRowCoordinator {
    /// How `FeedPostTextBuilder` draws links so they look as the SwiftUI post's `Text` draws them for
  /// the user's `style`. `applyingPostBodyLinkAccent` colours links `accent` for the colour styles
  /// and clears their colour otherwise, and SwiftUI draws a link run without a colour of its own in
    /// the tint: with highlighting off the SwiftUI post's links are still tinted, and with the
  /// underline-only style they are tinted and underlined.
  nonisolated static func linkPresentation(
    for style: PostLinkPresentationStyle, accent: UIColor, tint: UIColor
  ) -> (style: PostLinkPresentationStyle, color: UIColor) {
    switch style {
    case .color, .both: (style, accent)
    case .disabled: (.color, tint)
    case .underline: (.both, tint)
    }
  }
}

// MARK: - Settings

extension NativeFeedRowCoordinator {
  /// The app state native rows read, captured once per snapshot.
  /// A new input must be read here, compared in `SettingsInputs`, and observed through
  /// `SettingsFingerprint` (or a controller observer), or rows will not follow it.
  /// `@unchecked Sendable`: an immutable value whose fonts and colours are immutable and
  /// thread-safe, so rows can be prepared with it off the main actor.
  struct Settings: Equatable, @unchecked Sendable {
    let support: NativeFeedRowSupport.Settings
    let policy: ModerationPolicy
    let typography: FeedRowTypography
    let linkStyle: PostLinkPresentationStyle
    let hideBadges: Bool
    let largerAltTextBadges: Bool
    let autoplayVideos: Bool
    /// `FeedRowMetrics.regularWidthContent(for:lineSpacingMultiplier:)` unless the horizontal size
    /// class is compact.
    let maxContentWidth: CGFloat?
      /// `ContainerLayoutMetrics.externalMediaHeight(viewportHeight:)` for the feed's window.
      let linkedGifMaximumHeight: CGFloat
    let displayScale: CGFloat
    let colors: RowColors
    let actionBarFonts: FeedActionBarFonts
    let reduceMotion: Bool
      let atprotoDeveloperMode: Bool
    let handleHeaderAttributes: [NSAttributedString.Key: Any]
    let timeHeaderAttributes: [NSAttributedString.Key: Any]
    let quoteNameHeaderAttributes: [NSAttributedString.Key: Any]
    let quoteHandleHeaderAttributes: [NSAttributedString.Key: Any]
    let quoteTimeHeaderAttributes: [NSAttributedString.Key: Any]
      /// "Reposted by" and "Pinned", above a post.
      let bannerAttributes: [NSAttributedString.Key: Any]

      init(
        support: NativeFeedRowSupport.Settings,
        policy: ModerationPolicy,
        typography: FeedRowTypography,
        linkStyle: PostLinkPresentationStyle,
        hideBadges: Bool,
        largerAltTextBadges: Bool = false,
        autoplayVideos: Bool = true,
        maxContentWidth: CGFloat?,
        linkedGifMaximumHeight: CGFloat = 500,
        displayScale: CGFloat,
        colors: RowColors,
        actionBarFonts: FeedActionBarFonts,
        reduceMotion: Bool,
        atprotoDeveloperMode: Bool = false
      ) {
      self.support = support
      self.policy = policy
      self.typography = typography
      self.linkStyle = linkStyle
      self.hideBadges = hideBadges
      self.largerAltTextBadges = largerAltTextBadges
      self.autoplayVideos = autoplayVideos
      self.maxContentWidth = maxContentWidth
        self.linkedGifMaximumHeight = linkedGifMaximumHeight
      self.displayScale = displayScale
      self.colors = colors
      self.actionBarFonts = actionBarFonts
      self.reduceMotion = reduceMotion
        self.atprotoDeveloperMode = atprotoDeveloperMode

        bannerAttributes = [
          .font: typography.secondaryBody, .kern: typography.secondaryBodyKerning,
          .foregroundColor: colors.metadata
        ]

      var handleAttrs: [NSAttributedString.Key: Any] = [
        .font: typography.metadata,
        .kern: typography.kerning,
        .foregroundColor: colors.metadata
      ]
      if let handlePara = typography.handleParagraphStyle {
        handleAttrs[.paragraphStyle] = handlePara
      }
      self.handleHeaderAttributes = handleAttrs

      var timeAttrs: [NSAttributedString.Key: Any] = [
        .font: typography.metadata,
        .kern: CGFloat(0),
        .foregroundColor: colors.metadata
      ]
      if let timePara = typography.timeParagraphStyle {
        timeAttrs[.paragraphStyle] = timePara
      }
      self.timeHeaderAttributes = timeAttrs

      var qNameAttrs: [NSAttributedString.Key: Any] = [
        .font: typography.quoteName,
        .kern: typography.quoteNameExtraTracking,
        .foregroundColor: colors.text,
      ]
      if let qNamePara = typography.quoteNameParagraphStyle {
        qNameAttrs[.paragraphStyle] = qNamePara
      }
      self.quoteNameHeaderAttributes = qNameAttrs

      var qHandleAttrs: [NSAttributedString.Key: Any] = [
        .font: typography.quoteMetadata,
        .kern: typography.kerning + typography.quoteMetadataExtraTracking,
        .foregroundColor: colors.metadata,
      ]
      if let qHandlePara = typography.quoteHandleParagraphStyle {
        qHandleAttrs[.paragraphStyle] = qHandlePara
      }
      self.quoteHandleHeaderAttributes = qHandleAttrs

      var qTimeAttrs: [NSAttributedString.Key: Any] = [
        .font: typography.quoteMetadata,
        .kern: typography.quoteMetadataExtraTracking,
        .foregroundColor: colors.metadata,
      ]
      if let qTimePara = typography.quoteTimeParagraphStyle {
        qTimeAttrs[.paragraphStyle] = qTimePara
      }
      self.quoteTimeHeaderAttributes = qTimeAttrs
    }

    static func == (lhs: Settings, rhs: Settings) -> Bool {
      lhs.support == rhs.support
        && lhs.policy == rhs.policy
        && lhs.typography == rhs.typography
        && lhs.linkStyle == rhs.linkStyle
        && lhs.hideBadges == rhs.hideBadges
        && lhs.largerAltTextBadges == rhs.largerAltTextBadges
        && lhs.autoplayVideos == rhs.autoplayVideos
        && lhs.maxContentWidth == rhs.maxContentWidth
          && lhs.linkedGifMaximumHeight == rhs.linkedGifMaximumHeight
        && lhs.displayScale == rhs.displayScale
        && lhs.colors == rhs.colors
        && lhs.actionBarFonts == rhs.actionBarFonts
        && lhs.reduceMotion == rhs.reduceMotion
          && lhs.atprotoDeveloperMode == rhs.atprotoDeveloperMode
    }

    @MainActor
      static func resolve(
        appState: AppState, traits: UITraitCollection, linkedGifMaximumHeight: CGFloat
      ) -> Settings {
      let appSettings = appState.appSettings
      let fontManager = appState.fontManager
      let legibilityBold = traits.legibilityWeight == .bold
      // `AppFontModifier` bolds for the app's bold-text setting or the system's legibility weight.
      let typography = FeedRowTypography.resolved(
        fontManager: fontManager, boldText: fontManager.effectiveBoldText || legibilityBold,
        contentSize: contentSize(of: traits))
      let maxContentWidth: CGFloat? = traits.horizontalSizeClass == .compact
        ? nil
        : FeedRowMetrics.regularWidthContent(
            for: typography.body.pointSize,
            lineSpacingMultiplier: fontManager.activeTypographySnapshot.lineSpacingMultiplier)
      return Settings(
        support: NativeFeedRowSupport.Settings(
          deviceLanguageCode: Locale.current.language.baseLanguageCode?.lowercased() ?? "en",
          preferredContentLanguages: Set(appSettings.contentLanguages),
          showLanguageIndicators: appSettings.showLanguageIndicators,
            showReadingTimeEstimates: appSettings.showReadingTimeEstimates,
            externalMedia: NativeFeedRowSupport.ExternalMediaSettings(appSettings)),
        policy: appState.moderationPolicy,
        typography: typography,
        linkStyle: PostLinkPresentationStyle.resolve(
          highlightLinks: appSettings.highlightLinks, linkStyle: appSettings.linkStyle),
        hideBadges: appState.preferencesManager.hideVerificationBadges,
        largerAltTextBadges: appSettings.largerAltTextBadges,
        autoplayVideos: appSettings.autoplayVideos,
        maxContentWidth: maxContentWidth,
          linkedGifMaximumHeight: linkedGifMaximumHeight,
        displayScale: traits.displayScale,
        colors: RowColors(
          themeManager: appState.themeManager,
          increaseContrast: appSettings.effectiveIncreaseContrast || traits.accessibilityContrast == .high
        ),
        actionBarFonts: .resolved(fontManager: fontManager, boldText: legibilityBold || appSettings.effectiveBoldText),
          reduceMotion: appSettings.effectiveReduceMotion,
          atprotoDeveloperMode: appSettings.atprotoDeveloperMode)
    }

      /// The content size the SwiftUI post's environment has: the trait collection's, which
    /// `FontManager` caps at the app's Dynamic Type limit, or the system's before the collection
    /// view has one.
    @MainActor
    static func contentSize(of traits: UITraitCollection) -> UIContentSizeCategory {
      let category = traits.preferredContentSizeCategory
      return category == .unspecified ? UIApplication.shared.preferredContentSizeCategory : category
    }
  }

    /// The row's text colours, resolved from the theme as the SwiftUI post resolves them: body text in
  /// the theme's primary text colour, metadata in the theme's secondary text colour. Light and dark
  /// variants are captured, and the trait collection picks one.
  /// `@unchecked Sendable`: an immutable value; its `UIColor`s are immutable and thread-safe.
  struct RowColors: Equatable, @unchecked Sendable {
    let key: Key
    let text: UIColor
    let metadata: UIColor
      /// What says that something failed.
      let danger: UIColor
    /// `applyingPostBodyLinkAccent` colours links `AccentTextColor` for the colour styles.
    let accentLink: UIColor
    /// SwiftUI's `Text` draws a link run with no colour of its own in the tint, the app's accent
      /// colour: with highlighting off and with the underline-only style the SwiftUI post's links are
    /// still tinted.
    let tintLink: UIColor
    /// Theme-resolved card, border, placeholder, and badge colors for native embed cards.
    let cardColors: NativeFeedRowCardColors

      /// The style and colour that draw links as the SwiftUI post's `Text` does for `style`.
    func linkPresentation(for style: PostLinkPresentationStyle) -> (style: PostLinkPresentationStyle, color: UIColor) {
      NativeFeedRowCoordinator.linkPresentation(for: style, accent: accentLink, tint: tintLink)
    }

    struct Key: Equatable {
      let schemeOverride: ColorScheme?
      let darkThemeMode: ThemeManager.DarkThemeMode
      let accentColor: AccentColorOption
      let increaseContrast: Bool
    }

    @MainActor
    init(themeManager: ThemeManager, increaseContrast: Bool) {
      key = Key(
        schemeOverride: themeManager.colorSchemeOverride, darkThemeMode: themeManager.darkThemeMode,
        accentColor: themeManager.currentAccentColor, increaseContrast: increaseContrast)
      func themed(_ style: TextStyle) -> UIColor {
        let light = UIColor(Color.dynamicText(
          themeManager, style: style, currentScheme: .light, increaseContrast: increaseContrast))
        let dark = UIColor(Color.dynamicText(
          themeManager, style: style, currentScheme: .dark, increaseContrast: increaseContrast))
        return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
      }
      text = themed(.primary)
      metadata = themed(.secondary)
      let lightAccentText = UIColor(themeManager.activeAccentText(for: .light))
      let darkAccentText = UIColor(themeManager.activeAccentText(for: .dark))
      accentLink = UIColor { $0.userInterfaceStyle == .dark ? darkAccentText : lightAccentText }
      let lightAccentChrome = UIColor(themeManager.activeAccentChrome(for: .light))
      let darkAccentChrome = UIColor(themeManager.activeAccentChrome(for: .dark))
      tintLink = UIColor { $0.userInterfaceStyle == .dark ? darkAccentChrome : lightAccentChrome }

      let lightTheme = CatbirdThemeColors(
        colorScheme: .light, darkThemeMode: themeManager.darkThemeMode,
        accentOption: themeManager.currentAccentColor, isHighContrast: increaseContrast)
      let darkTheme = CatbirdThemeColors(
        colorScheme: .dark, darkThemeMode: themeManager.darkThemeMode,
        accentOption: themeManager.currentAccentColor, isHighContrast: increaseContrast)
        danger = Self.adaptive(
          light: UIColor(lightTheme.semantic(.danger)), dark: UIColor(darkTheme.semantic(.danger)))
        let cardSurface = Self.adaptive(
          light: UIColor(lightTheme.surface(.card)), dark: UIColor(darkTheme.surface(.card)))

      let borderRole: CatbirdBorderRole = increaseContrast ? .prominent : .subtle
        let cardBorder = Self.adaptive(
          light: UIColor(lightTheme.border(borderRole)), dark: UIColor(darkTheme.border(borderRole)))

        let mediaPlaceholder = Self.adaptive(
          light: UIColor(lightTheme.surface(.grouped)), dark: UIColor(darkTheme.surface(.grouped)))
        let darkElevated = UIColor(darkTheme.surface(.elevated))
        let darkProminentBorder = UIColor(darkTheme.border(.prominent))
      let videoCanvasBg = UIColor(darkTheme.surface(.canvas))

      cardColors = NativeFeedRowCardColors(
          text: text, metadata: metadata, cardSurface: cardSurface, cardBorder: cardBorder,
        cardBorderWidth: increaseContrast ? 1.5 : 1,
        mediaPlaceholder: mediaPlaceholder,
          mediaBadgeBackground: videoCanvasBg.withAlphaComponent(0.72),
          mediaBadgeForeground: UIColor(darkTheme.text(.primary)),
          mediaControlSurface: darkElevated,
          mediaControlBorder: darkProminentBorder,
          usesOpaqueMediaControls: darkTheme.isTrueBlack,
        videoCanvasBackground: videoCanvasBg,
          accentChrome: tintLink,
          elevatedSurface: Self.adaptive(light: UIColor(lightTheme.surface(.elevated)), dark: darkElevated),
          prominentBorder: Self.adaptive(light: UIColor(lightTheme.border(.prominent)), dark: darkProminentBorder)
        ).applyingWarningColors(light: lightTheme, dark: darkTheme, increaseContrast: increaseContrast)
    }

      private static func adaptive(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
      }

    static func == (lhs: RowColors, rhs: RowColors) -> Bool { lhs.key == rhs.key }
  }

  /// Everything `Settings.resolve` reads, in cheap-to-compare form: the settings are rebuilt (fonts,
  /// colours) only when these change. Checked on every feed update, including skipped ones.
  /// Keep in step with `Settings.resolve` and `SettingsFingerprint`.
  fileprivate struct SettingsInputs: Equatable {
    let fingerprint: SettingsFingerprint
    let deviceLanguageCode: String
    let policyGeneration: UInt64
    let policyAccountDID: String?
    let fontManager: ObjectIdentifier
    let fontBoldText: Bool
    let contentSize: UIContentSizeCategory
    let horizontalSizeClass: UIUserInterfaceSizeClass
    let displayScale: CGFloat
      let linkedGifMaximumHeight: CGFloat
    let legibilityWeight: UILegibilityWeight
    let accessibilityContrast: UIAccessibilityContrast
    let colorSchemeOverride: ColorScheme?
    let darkThemeMode: ThemeManager.DarkThemeMode
    let accentColor: AccentColorOption

    @MainActor
      init(appState: AppState, traits: UITraitCollection, linkedGifMaximumHeight: CGFloat) {
      fingerprint = SettingsFingerprint(appState: appState)
      deviceLanguageCode = Locale.current.language.baseLanguageCode?.lowercased() ?? "en"
      policyGeneration = appState.moderationPolicy.generation
      policyAccountDID = appState.moderationPolicy.accountDID
      fontManager = ObjectIdentifier(appState.fontManager)
      fontBoldText = appState.fontManager.effectiveBoldText
      contentSize = Settings.contentSize(of: traits)
      horizontalSizeClass = traits.horizontalSizeClass
      displayScale = traits.displayScale
        self.linkedGifMaximumHeight = linkedGifMaximumHeight
      legibilityWeight = traits.legibilityWeight
      accessibilityContrast = traits.accessibilityContrast
      colorSchemeOverride = appState.themeManager.colorSchemeOverride
      darkThemeMode = appState.themeManager.darkThemeMode
      accentColor = appState.themeManager.currentAccentColor
    }
  }

  /// The app settings `Settings.resolve` reads that can change while the feed is on screen. Dynamic
  /// Type and the theme reach the controller through its trait and theme observers.
  /// Keep in step with `Settings.resolve` and `SettingsInputs`.
  fileprivate struct SettingsFingerprint: Equatable {
    let hideBadges: Bool
    let largerAltTextBadges: Bool
    let autoplayVideos: Bool
    let highlightLinks: Bool
    let linkStyle: String
    let contentLanguages: [String]
    let showLanguageIndicators: Bool
    let showReadingTimeEstimates: Bool
      // periphery:ignore - used by synthesized equality.
      let externalMedia: NativeFeedRowSupport.ExternalMediaSettings
    let reduceMotion: Bool
    let increaseContrast: Bool
    let boldText: Bool
    let isAuthenticated: Bool
    let fontGeneration: Int
      // periphery:ignore - Synthesized SettingsFingerprint equality invalidates rows when developer mode changes.
      let atprotoDeveloperMode: Bool

    @MainActor
    init(appState: AppState) {
      let appSettings = appState.appSettings
      hideBadges = appState.preferencesManager.hideVerificationBadges
      largerAltTextBadges = appSettings.largerAltTextBadges
      autoplayVideos = appSettings.autoplayVideos
      highlightLinks = appSettings.highlightLinks
      linkStyle = appSettings.linkStyle
      contentLanguages = appSettings.contentLanguages
      showLanguageIndicators = appSettings.showLanguageIndicators
      showReadingTimeEstimates = appSettings.showReadingTimeEstimates
        externalMedia = NativeFeedRowSupport.ExternalMediaSettings(appSettings)
      reduceMotion = appSettings.effectiveReduceMotion
      increaseContrast = appSettings.effectiveIncreaseContrast
      boldText = appSettings.effectiveBoldText
      isAuthenticated = appState.isAuthenticated
      fontGeneration = appState.fontManager.generation
        atprotoDeveloperMode = appSettings.atprotoDeveloperMode
    }
  }
}
#endif
