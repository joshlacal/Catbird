#if os(iOS)
import AVFoundation
import Nuke
import OSLog
import Petrel
import SwiftUI
import UIKit

private let coordinatorLogger = Logger(subsystem: "blue.catbird", category: "NativeFeedRow")

// MARK: - Native Feed Row Coordinator

/// The feed controller's half of native rows: decides which posts render natively, builds what a
/// `NativeFeedPostCell` draws and does, prepares rows ahead of display, and hosts the sheets and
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
    case hosted(NativeFeedRowSupport.Reason)
  }

  /// A post the native cell supports, with everything that does not change with the clock or the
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
    /// `nil` for a blank display name and when badges are hidden, as on the hosted row.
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
        parentPost: PreparedParentPost?
      ) {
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
          embed: PreparedEmbed?
        ) {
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

      var quoteIndexedAt: Date? {
        switch self {
        case .quote(let quote), .recordWithMedia(_, let quote),
             .recordWithVideo(_, let quote), .recordWithExternal(_, let quote),
             .recordWithGallery(_, let quote):
          return quote.indexedAt
        case .images, .external, .video, .galleryCarousel:
          return nil
        }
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
    /// Something the reader asked for in a native row that only the SwiftUI row does.
    private enum HostedRequest {
      case externalMedia(ExternalMediaRequest)
      /// A GIF that could not be played, for the SwiftUI card to say so and offer another try.
      case failedGif

      var reason: NativeFeedRowSupport.Reason {
        switch self {
        case .externalMedia, .failedGif: .externalMediaRequested
        }
      }
    }
    /// What the reader asked for, by feed item. These items stay hosted, whatever their decision, until
    /// they leave the feed.
    private var hostedRequests: [String: HostedRequest] = [:]
    /// The translations rows show in place of their posts' own words.
    private let translator: FeedPostTranslator
  private enum DequeuedCellKind: Equatable {
    case hosted
    case native(NativeFeedCellArchetype)
  }

  /// Which cell reuse pool each post item was last dequeued from. A reconfigure must dequeue from
  /// the same pool, so items whose kind or native archetype changes are reloaded instead.
  private var dequeuedCellKind: [String: DequeuedCellKind] = [:]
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
    private lazy var sharedTranslateForRow: (String, Bool) -> Void = { [weak self] postID, isParent in
      self?.toggleTranslation(postID: postID, isParent: isParent)
    }
    private lazy var sharedPlayExternalForRow: (String, Bool) -> Void = { [weak self] postID, isParent in
      self?.requestExternalMedia(postID: postID, isParent: isParent)
    }
    private lazy var sharedLinkedGifFailedForRow: (String, Bool) -> Void = { [weak self] postID, _ in
      self?.host(.failedGif, postID: postID)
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
      translator: FeedPostTranslator = FeedPostTranslator(),
      prepareBatch: @escaping NativeFeedRowPreparer.Runner = { await NativeFeedRowPreparation.run($0) }
    ) {
    self.navigationPath = navigationPath
    self.appState = appState
    self.sceneContext = sceneContext
    layoutStore = FeedRowLayoutStore()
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
        hostedRequests.removeAll()
        translator.removeAll()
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
        if cached.threadDisplayMode == "expanded",
           itemBox.value.reason == nil,
           let sliceItems = cached.sliceItems, sliceItems.count == 2,
           sliceItems[0].post.uri.uriString() == uri, sliceItems[0].post.cid == models.cid {
          let sliceParent = sliceItems[0].post
          models.refresh(post: sliceParent, displayed: displayedPost(uri: uri, fallback: sliceParent), appState: appState)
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

  /// Forgets what belonged to posts that left the feed, once a snapshot without them is applied:
  /// their decisions, dequeue records, pending reconfigures, live counts, models and menu target.
  /// Live counts and models are kept by the feed items that recorded them, so neither a cleared
  /// decision cache nor a post that is not decoded affects them.
  func didApplySnapshot() {
    decisions = decisions.filter { posts[$0.key] != nil }
      hostedRequests = hostedRequests.filter { posts[$0.key] != nil }
      translator.keep { posts[$0] != nil }
    dequeuedCellKind = dequeuedCellKind.filter { posts[$0.key] != nil }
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
      if let request = hostedRequests[postID] { return .hosted(request.reason) }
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
  /// Never runs main-actor classification; used by collection view prefetching to skip duplicate
  /// image prefetch work for rows already prefetched by `NativeFeedRowPreparation`.
  func isCachedNativeRow(forPostID postID: String) -> Bool {
      guard hostedRequests[postID] == nil, let signature = signatures[postID], let entry = decisions[postID],
          entry.signature == signature, case .native = entry.decision else {
      return false
    }
    return true
  }

  /// Returns an HLS `VideoModel` for prewarming if `postID` is already decided as a native row
  /// containing a non-GIF HLS video embed. Never runs main-actor classification.
  func cachedVideoModel(forPostID postID: String) -> VideoModel? {
      guard hostedRequests[postID] == nil, let signature = signatures[postID], let entry = decisions[postID],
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
      case .images, .external, .galleryCarousel, nil:
        return nil
      }
    }
    let videoContent = extractVideo(from: row.embed) ?? extractVideo(from: row.parentPost?.embed)
      guard let video = videoContent, !video.isGif, let cid = video.cid else { return nil }
    return VideoModel(
      id: video.modelID,
      url: video.playlistURL,
        type: .hlsStream(playlistURL: video.playlistURL, cid: cid, aspectRatio: video.rawAspectRatio),
      aspectRatio: video.aspectRatio,
      thumbnailURL: video.thumbnailURL,
      alt: video.alt)
  }

    // MARK: - Requests for the SwiftUI Row

    /// "Translate from" or "Show original" was tapped under the item's post, or under the parent post
    /// its row shows. The row then shows the translation or the original in place.
    func toggleTranslation(postID: String, isParent: Bool) {
      guard let row = nativeRow(forPostID: postID),
        let text = isParent ? row.parentPost?.text : row.text,
        let line = isParent ? row.parentPost?.languageLine : row.languageLine,
        let language = line.sourceLanguageCode
      else { return }
      PlatformHaptics.light()
      translator.toggle(
        FeedPostTranslator.Key(postID: postID, isParent: isParent), text: text.string,
        sourceLanguageCode: language, target: Locale.current.language)
    }

    /// The line under a post, with the post's translation if the reader asked for one.
    private func languageLine(
      _ line: NativeFeedRowLanguageLineContent?, text: NSAttributedString, postID: String, isParent: Bool,
      settings: Settings
    ) -> NativeFeedRowLanguageLineContent? {
      let key = FeedPostTranslator.Key(postID: postID, isParent: isParent)
      guard let line, let phase = translator.phase(for: key, text: text.string) else { return line }
      return line.showing(phase, original: text.string, typography: settings.typography, colors: settings.colors)
    }

    /// A media link's card was tapped under the item's post, or under the parent post its row shows.
    /// Hands the item to the SwiftUI row, whose card opens the player or asks whether to load it.
    func requestExternalMedia(postID: String, isParent: Bool) {
      guard let row = nativeRow(forPostID: postID),
        let post = nativePost(postID: postID, isParent: isParent),
        let url = Self.externalContent(of: isParent ? row.parentPost?.embed : row.embed)?.url
      else { return }
      host(
        .externalMedia(ExternalMediaRequest(url: url, authorDID: post.author.did.didString())), postID: postID)
    }

    /// The link whose player the item's SwiftUI row opens when it appears, if one was tapped.
    func externalMediaRequest(forPostID postID: String) -> ExternalMediaRequest? {
      guard case .externalMedia(let request) = hostedRequests[postID] else { return nil }
      return request
    }

    private func nativePost(postID: String, isParent: Bool) -> AppBskyFeedDefs.PostView? {
      guard let row = nativeRow(forPostID: postID) else { return nil }
      return (isParent ? row.parentPost?.postBox : row.postBox)?.post
    }

    private func host(_ request: HostedRequest, postID: String) {
      hostedRequests[postID] = request
      requestReconfigure(postID: postID)
    }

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

  /// Records which native reuse pool the item was dequeued from.
  func recordDequeue(postID: String, archetype: NativeFeedCellArchetype) {
    dequeuedCellKind[postID] = .native(archetype)
  }

  /// The native reuse pool to dequeue `row` from, recorded for the next reconfigure. A row keeps the
  /// pool it was first dequeued from while it stays native: every native cell can draw every native
  /// row, so a post whose embed or parent changes is redrawn in the cell already on screen instead
  /// of being replaced.
  func dequeueArchetype(for row: Row) -> NativeFeedCellArchetype {
    if case .native(let archetype)? = dequeuedCellKind[row.postID] { return archetype }
    recordDequeue(postID: row.postID, archetype: row.cellArchetype)
    return row.cellArchetype
  }

  /// Records which kind of cell the item was dequeued as.
  func recordDequeue(postID: String, native: Bool) {
    if native {
      let archetype = nativeRow(forPostID: postID)?.cellArchetype ?? .plain
      dequeuedCellKind[postID] = .native(archetype)
    } else {
      dequeuedCellKind[postID] = .hosted
    }
  }

  /// Whether the item moves between the native and the hosted row, in which case it must be
  /// reloaded rather than reconfigured. A native row that only changes shape keeps its cell
  /// (`dequeueArchetype(for:)`).
  func cellKindChanges(postID: String) -> Bool {
    guard let previous = dequeuedCellKind[postID] else { return false }
    return (previous == .hosted) != (nativeRow(forPostID: postID) == nil)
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
    let time = currentTime(for: row)
    let quoteTime = row.embed?.quoteIndexedAt.map { currentQuoteTime(for: row.postID, indexedAt: $0) }
    let parentTime = row.parentPost.map { currentParentTime(for: row.postID, createdAt: $0.createdAt) }
    let parentQuoteTime = row.parentPost?.embed?.quoteIndexedAt.map {
      currentParentQuoteTime(for: row.postID, indexedAt: $0)
    }
      let languageLine = languageLine(
        row.languageLine, text: row.text, postID: row.postID, isParent: false, settings: settings)
      let parentLanguageLine = row.parentPost.flatMap {
        self.languageLine($0.languageLine, text: $0.text, postID: row.postID, isParent: true, settings: settings)
      }
    let layout = layoutStore.layout(
      for: Self.layoutInput(
        for: row, width: width, timeText: time.text, quoteTimeText: quoteTime?.text,
          parentTimeText: parentTime?.text, parentQuoteTimeText: parentQuoteTime?.text,
          languageLine: languageLine, parentLanguageLine: parentLanguageLine, settings: settings))
    preparer.markConfigured(postID: row.postID, signature: row.signature, width: width)
    let mainBar = resolvedActionBarState(
      for: row.postBox, postURIString: row.postURIString, canCopyLink: row.canCopyLink, settings: settings)
    let timeAttr = attributedTime(time.text, in: &timeAttributedStrings, attributes: settings.timeHeaderAttributes)
    let embedContent = row.embed.map { resolveEmbedContent($0, quoteTime: quoteTime, settings: settings) }

    let parentContent: NativeFeedRowContent.ParentPostContent?
    if let parent = row.parentPost, let pTime = parentTime {
      let parentBar = resolvedActionBarState(
        for: parent.postBox, postURIString: parent.postURIString,
        canCopyLink: parent.canCopyLink, settings: settings)
      let pTimeAttr = attributedTime(
        pTime.text, in: &timeAttributedStrings, attributes: settings.timeHeaderAttributes)
      let parentEmbedContent = parent.embed.map {
        resolveEmbedContent($0, quoteTime: parentQuoteTime, settings: settings)
      }
      parentContent = NativeFeedRowContent.ParentPostContent(
        postBox: parent.postBox,
        hasAppliedShadow: parentBar.hasShadow,
          text: parentLanguageLine?.translatedText ?? parent.text,
        displayName: parent.displayName,
        handle: parent.handle,
        timeText: pTime.text,
        timeAccessibilityLabel: pTime.accessibilityLabel,
        verification: parent.verification,
        isAutomated: parent.isAutomated,
        pronouns: parent.pronouns,
        replyIndicator: parent.replyIndicator,
          languageLine: parentLanguageLine,
        actionBarState: parentBar.state,
        actionBarCounts: parent.counts,
        avatarURL: parent.avatarURL,
        embed: parentEmbedContent,
        presentation: .init(
          authorDID: parent.authorDIDString,
          contentAccessibilityIdentifier: parent.contentAccessibilityIdentifier,
          avatarAccessibilityLabel: parent.avatarAccessibilityLabel,
          nameAttributedText: parent.nameAttributedText,
          handleAttributedText: parent.handleAttributedText,
          timeAttributedText: pTimeAttr,
          avatarRequest: parent.avatarRequest,
          avatarRequestScale: settings.displayScale))
    } else {
      parentContent = nil
    }

    return NativeFeedRowContent(
      postBox: row.postBox, postID: row.postID, hasAppliedShadow: mainBar.hasShadow,
        layout: layout, text: languageLine?.translatedText ?? row.text, displayName: row.displayName, handle: row.handle,
      timeText: time.text, timeAccessibilityLabel: time.accessibilityLabel,
      verification: row.verification, isAutomated: row.isAutomated,
      actionBarState: mainBar.state,
      metadataColor: settings.colors.metadata, actionBarCounts: row.counts, avatarURL: row.avatarURL,
      repost: row.repost, pronouns: row.pronouns, replyIndicator: row.replyIndicator,
        languageLine: languageLine,
      embed: embedContent, cardColors: settings.colors.cardColors,
      largerAltTextBadges: settings.largerAltTextBadges, autoplayVideos: settings.autoplayVideos,
      isSmartFilterPending: row.signature.isSmartFilterPending,
      parentPost: parentContent,
      presentation: .init(
        authorDID: row.authorDIDString, contentAccessibilityIdentifier: row.contentAccessibilityIdentifier,
        avatarAccessibilityLabel: row.avatarAccessibilityLabel, nameAttributedText: row.nameAttributedText,
        handleAttributedText: row.handleAttributedText, timeAttributedText: timeAttr,
        avatarRequest: row.avatarRequest, avatarRequestScale: settings.displayScale))
  }

  private func resolveEmbedContent(
    _ preparedEmbed: Row.PreparedEmbed,
    quoteTime: NativeFeedRowPreparation.RowTime?,
    settings: Settings
  ) -> NativeFeedRowEmbedContent {
    switch preparedEmbed {
    case .images(let images):
      return .images(images)
    case .external(let external):
      return .external(external)
    case .quote(let quote):
      let qTime = quoteTime ?? NativeFeedRowPreparation.RowTime(createdAt: quote.indexedAt)
      let qTimeAttr = attributedTime(
        qTime.text, in: &quoteTimeAttributedStrings, attributes: settings.quoteTimeHeaderAttributes)
      return .quote(Self.resolvedQuoteContent(
        quote, time: qTime, timeAttributedText: qTimeAttr, scale: settings.displayScale))
    case .recordWithMedia(let media, let quote):
      let qTime = quoteTime ?? NativeFeedRowPreparation.RowTime(createdAt: quote.indexedAt)
      let qTimeAttr = attributedTime(
        qTime.text, in: &quoteTimeAttributedStrings, attributes: settings.quoteTimeHeaderAttributes)
      return .recordWithMedia(
        media: media,
        quote: Self.resolvedQuoteContent(
          quote, time: qTime, timeAttributedText: qTimeAttr, scale: settings.displayScale))
    case .video(let video):
      return .video(video)
    case .recordWithVideo(let video, let quote):
      let qTime = quoteTime ?? NativeFeedRowPreparation.RowTime(createdAt: quote.indexedAt)
      let qTimeAttr = attributedTime(
        qTime.text, in: &quoteTimeAttributedStrings, attributes: settings.quoteTimeHeaderAttributes)
      return .recordWithVideo(
        video: video,
        quote: Self.resolvedQuoteContent(
          quote, time: qTime, timeAttributedText: qTimeAttr, scale: settings.displayScale))
    case .recordWithExternal(let external, let quote):
      let qTime = quoteTime ?? NativeFeedRowPreparation.RowTime(createdAt: quote.indexedAt)
      let qTimeAttr = attributedTime(
        qTime.text, in: &quoteTimeAttributedStrings, attributes: settings.quoteTimeHeaderAttributes)
      return .recordWithExternal(
        external: external,
        quote: Self.resolvedQuoteContent(
          quote, time: qTime, timeAttributedText: qTimeAttr, scale: settings.displayScale))
    case .galleryCarousel(let gallery):
      return .galleryCarousel(gallery)
    case .recordWithGallery(let gallery, let quote):
      let qTime = quoteTime ?? NativeFeedRowPreparation.RowTime(createdAt: quote.indexedAt)
      let qTimeAttr = attributedTime(
        qTime.text, in: &quoteTimeAttributedStrings, attributes: settings.quoteTimeHeaderAttributes)
      return .recordWithGallery(
        gallery: gallery,
        quote: Self.resolvedQuoteContent(
          quote, time: qTime, timeAttributedText: qTimeAttr, scale: settings.displayScale))
    }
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

  /// The row's time strings now: the last ones computed for it while they still hold, new ones
  /// otherwise.
  private func currentTime(for row: Row) -> NativeFeedRowPreparation.RowTime {
      let edited = row.postBox.post.editedAt != nil
      if let known = rowTimes[row.postID], known.edited == edited, known.isStillValid(for: row.createdAt) {
      return known
    }
      let time = NativeFeedRowPreparation.RowTime(createdAt: row.createdAt, edited: edited)
    rowTimes[row.postID] = time
    return time
  }

  private func currentQuoteTime(for postID: String, indexedAt: Date) -> NativeFeedRowPreparation.RowTime {
    if let known = quoteRowTimes[postID], known.isStillValid(for: indexedAt) {
      return known
    }
    let time = NativeFeedRowPreparation.RowTime(createdAt: indexedAt)
    quoteRowTimes[postID] = time
    return time
  }

  private func currentParentTime(for postID: String, createdAt: Date) -> NativeFeedRowPreparation.RowTime {
    if let known = parentRowTimes[postID], known.isStillValid(for: createdAt) {
      return known
    }
    let time = NativeFeedRowPreparation.RowTime(createdAt: createdAt)
    parentRowTimes[postID] = time
    return time
  }

  private func currentParentQuoteTime(for postID: String, indexedAt: Date) -> NativeFeedRowPreparation.RowTime {
    if let known = parentQuoteRowTimes[postID], known.isStillValid(for: indexedAt) {
      return known
    }
    let time = NativeFeedRowPreparation.RowTime(createdAt: indexedAt)
    parentQuoteRowTimes[postID] = time
    return time
  }

  nonisolated static func layoutInput(
    for row: Row, width: CGFloat, timeText: String, quoteTimeText: String? = nil,
      parentTimeText: String? = nil, parentQuoteTimeText: String? = nil,
      languageLine: NativeFeedRowLanguageLineContent? = nil,
      parentLanguageLine: NativeFeedRowLanguageLineContent? = nil, settings: Settings
  ) -> FeedRowLayoutInput {
      let languageLineInput = (languageLine ?? row.languageLine)?.layoutInput
    let carouselHeight = settings.maxContentWidth != nil
      ? FeedPostGalleryCarouselView.regularCarouselHeight
      : FeedPostGalleryCarouselView.compactCarouselHeight
    let embedInput = row.embed.map {
        Self.embedLayoutInput(
          $0, quoteTimeText: quoteTimeText, carouselHeight: carouselHeight,
          linkedGifMaximumHeight: settings.linkedGifMaximumHeight)
    }
    let parentInput = row.parentPost.map { parent -> FeedRowLayoutInput.ParentPostInput in
        let parentLineInput = (parentLanguageLine ?? parent.languageLine)?.layoutInput
      let pTime = parentTimeText ?? shortTimeAgoString(from: parent.createdAt)
      let pEmbed = parent.embed.map {
          Self.embedLayoutInput(
            $0, quoteTimeText: parentQuoteTimeText, carouselHeight: carouselHeight,
            linkedGifMaximumHeight: settings.linkedGifMaximumHeight)
      }
      return FeedRowLayoutInput.ParentPostInput(
        displayName: parent.displayName,
        handle: parent.handle,
        timeText: pTime,
        verificationSymbol: parent.verification?.symbolName,
        isAutomated: parent.isAutomated,
        pronounSize: parent.pronounSize,
        hasReplyIndicator: parent.replyIndicator != nil,
          languageLine: parentLineInput,
          text: parentLineInput?.translatedText ?? parent.text,
        embed: pEmbed)
    }
    return FeedRowLayoutInput(
      postID: row.postID, width: width, typography: settings.typography, displayName: row.displayName,
      handle: row.handle, timeText: timeText, verificationSymbol: row.verification?.symbolName,
        isAutomated: row.isAutomated, text: languageLineInput?.translatedText ?? row.text,
      contentSignature: row.signature, maxContentWidth: settings.maxContentWidth,
      displayScale: settings.displayScale, pronounSize: row.pronounSize,
        hasReplyIndicator: row.replyIndicator != nil, languageLine: languageLineInput,
        hasRepostBanner: row.repost != nil,
        embed: embedInput, parentPost: parentInput, hasKnownLikers: row.postBox.knownLikers != nil)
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

    /// The handlers `ActionButtonsView.actionBarActions` builds for the hosted row.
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
    let context = PostOptionsMenuContext(
      postState: models.postState, contextMenuViewModel: models.contextMenuViewModel,
      viewModel: models.postViewModel, appState: appState, feedInteractionTarget: feedInteractionTarget,
        visibilityContext: .public,
        sceneContext: sceneContext)
    return PostOptionsMenuBuilder.elements(post: models.postState.currentPost, context: context)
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
    if currentBox.value.post.uri == fallback.uri { return (currentBox.value.post, false) }
    if cached.threadDisplayMode == "expanded",
       currentBox.value.reason == nil,
       let sliceItems = cached.sliceItems, sliceItems.count == 2,
       sliceItems[0].post.uri == fallback.uri {
      return (sliceItems[0].post, true)
    }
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
    if let uri = cell.postURI {
      refreshActionBar(for: cell, uri: uri, manager: manager)
    }
    if let uri = cell.parentPostURI {
      refreshActionBar(for: cell, uri: uri, manager: manager)
    }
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
        if let mainURI = cell.postURI, cell.hasAppliedShadow(forURI: mainURI),
           let mainBox = cell.postBoxForShadowUpdate(uri: mainURI) {
          cell.applyShadowUpdate(uri: mainURI, merged: mainBox.post, hasShadow: false)
        }
        if let parentURI = cell.parentPostURI, cell.hasAppliedShadow(forURI: parentURI),
           let parentBox = cell.postBoxForShadowUpdate(uri: parentURI) {
          cell.applyShadowUpdate(uri: parentURI, merged: parentBox.post, hasShadow: false)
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
    let parentPost = row.parentPost?.post
    let parentURI = row.parentPost?.postURIString
    let postID = row.postID
    return { [weak self] uri in
      let sourcePost = (uri == parentURI ? parentPost : nil) ?? mainPost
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
    let matchesParent: Bool
    if cached.threadDisplayMode == "expanded",
       itemBox.value.reason == nil,
       let sliceItems = cached.sliceItems, sliceItems.count == 2 {
      matchesParent = sliceItems[0].post == source
    } else if case .appBskyFeedDefsPostView(let parentPost) = itemBox.value.reply?.parent {
      matchesParent = parentPost == source
    } else {
      matchesParent = false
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
      // gains a label must move from its native cell to the hosted row (and back).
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
    guard let item = entry.item else { return .hosted(.decodeFailed) }
    let moderation = PostModerationPresentation.make(
      post: item.post, policy: settings.policy, surface: .contentList, listFilterExemptDID: nil)
    if case .hosted(let reason) = NativeFeedRowSupport.classify(
      entry, moderation: moderation, settings: settings.support, policy: settings.policy
    ) {
      return .hosted(reason)
    }
    guard let feedPost = item.post.record.decoded(AppBskyFeedPost.self) else {
      return .hosted(.recordNotPost)
    }
    let repostedParentAuthor: AppBskyActorDefs.ProfileViewBasic?
    if case .appBskyFeedDefsReasonRepost = item.reason,
       case .appBskyFeedDefsPostView(let parentPost) = item.reply?.parent {
      repostedParentAuthor = parentPost.author
    } else {
      repostedParentAuthor = nil
    }
    let mainPrepared = preparePost(
        item.post, postID: postID, feedPost: feedPost, replyTarget: repostedParentAuthor,
        knownLikers: PostKnownLikers(item.post.viewer?.knownLikers, policy: settings.policy), settings: settings)

    let preparedParent: Row.PreparedParentPost?
    if entry.threadDisplayMode == "expanded",
       item.reason == nil,
       let sliceParentBox = entry.twoPostSliceParentBox,
       let parentFeedPost = sliceParentBox.post.record.decoded(AppBskyFeedPost.self) {
      // Mirrors FeedExpandedThread: 2-post consolidated slices omit grandparentAuthor banner.
      preparedParent = preparePost(
        sliceParentBox.post, postID: "\(postID)-parent", feedPost: parentFeedPost, replyTarget: nil, settings: settings)
    } else if item.reason == nil,
       let reply = item.reply,
       case .appBskyFeedDefsPostView(let parentPost) = reply.parent,
       let parentFeedPost = parentPost.record.decoded(AppBskyFeedPost.self) {
      preparedParent = preparePost(
        parentPost, postID: "\(postID)-parent", feedPost: parentFeedPost, replyTarget: reply.grandparentAuthor,
        settings: settings)
    } else {
      preparedParent = nil
    }

    let repostContent: NativeFeedRowRepostContent?
    if case .appBskyFeedDefsReasonRepost(let reasonRepost)? = item.reason {
      let reposter = reasonRepost.by
      let reposterName = reposter.displayName ?? reposter.handle.description
      let reposterVerification = VerificationBadge.kind(
        for: reposter.verification, did: reposter.did, hideBadges: settings.hideBadges)
      let textString = String(
        localized: "Reposted by \(reposterName)",
        comment: "Repost attribution header — variable is the reposter's display name or handle")
      let repostAttributedText = NSAttributedString(
        string: textString,
        attributes: [
          .font: settings.typography.secondaryBody,
          .kern: settings.typography.secondaryBodyKerning,
          .foregroundColor: settings.colors.metadata,
        ])
      let a11yLabel: String
      if let reposterVerification {
        a11yLabel = String(
          localized: "Reposted by \(reposterName), \(reposterVerification.accessibilityLabel)",
          comment: "Accessibility label for repost attribution with verification badge")
      } else {
        a11yLabel = textString
      }
      repostContent = NativeFeedRowRepostContent(
        reposterDID: reposter.did.didString(),
        reposterName: reposterName,
        verification: reposterVerification,
        accessibilityLabel: a11yLabel,
        text: textString,
        attributedText: repostAttributedText)
    } else {
      repostContent = nil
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
      repost: repostContent, embed: mainPrepared.embed,
      parentPost: preparedParent))
  }

    private nonisolated static func preparePost(
      _ post: AppBskyFeedDefs.PostView,
      postID: String,
      feedPost: AppBskyFeedPost,
      replyTarget: AppBskyActorDefs.ProfileViewBasic? = nil,
      knownLikers: PostKnownLikers? = nil,
      settings: Settings
    ) -> Row.PreparedParentPost {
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
    let preparedEmbed = post.embed.flatMap {
        prepareEmbed(
          $0,
          parentRecord: post.record,
          postID: postID,
          postDate: feedPost.createdAt.date,
          settings: settings
        )
    }
    let avatarURL = author.finalAvatarURL()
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
      embed: preparedEmbed)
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

    private nonisolated static func prepareEmbed(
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
        linkedGif: gif.videoType(uri: external.uri))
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

    /// `playsMedia` is `false` for a link in a quoted post, whose media links stay in the SwiftUI row.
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
        opensInHostedRow: treatment != .link)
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
        if coordinator.hostedRequests[postID] != nil { return true }
        guard let entry = coordinator.decisions[postID], entry.signature == signature,
        case .hosted = entry.decision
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

    appendIfUncached(row.avatarRequest ?? ImageRequestFactory.avatar(
      row.avatarURL, pointSize: FeedRowMetrics.avatarSize, scale: safeScale))
    appendEmbedRequests(row.embed, embedLayout: layout.embedLayout)

    if let parent = row.parentPost, let parentLayout = layout.parentPostLayout {
      appendIfUncached(parent.avatarRequest ?? ImageRequestFactory.avatar(
        parent.avatarURL, pointSize: FeedRowMetrics.avatarSize, scale: safeScale))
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
  /// How `FeedPostTextBuilder` draws links so they look as the hosted row's `Text` draws them for
  /// the user's `style`. `applyingPostBodyLinkAccent` colours links `accent` for the colour styles
  /// and clears their colour otherwise, and SwiftUI draws a link run without a colour of its own in
  /// the tint: with highlighting off the hosted row's links are still tinted, and with the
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
          isEnabled: NativeFeedRows.isEnabled,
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

    /// The content size the hosted row's environment has: the trait collection's, which
    /// `FontManager` caps at the app's Dynamic Type limit, or the system's before the collection
    /// view has one.
    @MainActor
    static func contentSize(of traits: UITraitCollection) -> UIContentSizeCategory {
      let category = traits.preferredContentSizeCategory
      return category == .unspecified ? UIApplication.shared.preferredContentSizeCategory : category
    }
  }

  /// The row's text colours, resolved from the theme as the hosted row resolves them: body text in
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
    /// colour: with highlighting off and with the underline-only style the hosted row's links are
    /// still tinted.
    let tintLink: UIColor
    /// Theme-resolved card, border, placeholder, and badge colors for native embed cards.
    let cardColors: NativeFeedRowCardColors

    /// The style and colour that draw links as the hosted row's `Text` does for `style`.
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
    let isEnabled: Bool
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
      isEnabled = NativeFeedRows.isEnabled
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
