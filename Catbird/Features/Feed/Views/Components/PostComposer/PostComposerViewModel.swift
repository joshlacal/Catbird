import Foundation
import os
import Petrel
import SwiftUI
import Observation
import PhotosUI

@MainActor @Observable
final class PostComposerViewModel {
  private let logger = Logger(subsystem: "blue.catbird", category: "PostComposerViewModel")
  
  // MARK: - State Management Control
  
   var isUpdatingText: Bool = false
  private var isDraftMode: Bool = false
  
  // MARK: - Post Content Properties
  
  var postText: String = "" {
    didSet {
      if !isUpdatingText {
        syncAttributedTextFromPlainText()
        if !isDraftMode {
          updatePostContent()
          // Avoid saving the transient draft on every keystroke; rely on
          // periodic autosave and onDisappear/minimize instead.
          if autosaveOnEdit { saveDraftIfNeeded() }
        }
      }
    }
  }
  var richAttributedText: NSAttributedString = NSAttributedString()
  var attributedPostText: AttributedString = AttributedString()
  var selectedLanguages: [LanguageCodeContainer] = []
  var poll: CatbirdPollDraft?
  var suggestedLanguage: LanguageCodeContainer?
  var selectedLabels: Set<ComAtprotoLabelDefs.LabelValue> = []
  var outlineTags: [String] = []
  
  // MARK: - Thread Properties
  
  var threadEntries: [ThreadEntry] = [ThreadEntry()]
  var currentThreadIndex: Int = 0
  var isThread: Bool = false
  var isThreadMode: Bool = false
  
  // MARK: - Reply and Quote Properties
  
  var parentPost: AppBskyFeedDefs.PostView? {
    didSet {
      if !isUpdatingText {
        pendingParentPostURI = parentPost?.uri.uriString()
        parentRestorationTask?.cancel()
      }
    }
  }
  var quotedPost: AppBskyFeedDefs.PostView? {
    didSet {
      // Entry switching temporarily clears this property while loading a different entry.
      guard !isUpdatingText, threadEntries.indices.contains(currentThreadIndex) else { return }
      let entryID = threadEntries[currentThreadIndex].id
      quoteRestorationTasks[entryID]?.cancel()
      quoteRestorationTasks[entryID] = nil
      threadEntries[currentThreadIndex].quotedPost = quotedPost
      threadEntries[currentThreadIndex].draftQuotedPostURI = quotedPost?.uri.uriString()
      threadEntries[currentThreadIndex].draftQuotedPostCID = quotedPost?.cid.string
    }
  }
  var replyTo: AppBskyFeedDefs.PostView?
  
  // MARK: - Media Properties
  
  @ObservationIgnored let mediaPreviewLoads = MediaPreviewLoadRegistry()
  var mediaItems: [MediaItem] = []
  var videoItem: MediaItem?
  private(set) var pendingAudioURL: URL?
  private(set) var pendingAudioThreadEntryID: UUID?
  private(set) var isPreparingPendingAudio = false
  var currentEditingMediaId: UUID?
  var isAltTextEditorPresented = false
  var isPhotoEditorPresented = false
  var currentEditingImageIndex: Int?
  var isVideoUploading: Bool = false
  var mediaUploadManager: MediaUploadManager?
  // If non-nil, posting is blocked due to server policy
  var videoUploadBlockedReason: String?
  // Optional machine-readable code for blocked state (e.g., "unconfirmed_email")
  var videoUploadBlockedCode: String?
  var isResendingVerificationEmail: Bool = false
  
  // MARK: - GIF Properties
  
  var selectedGif: TenorGif?
  var isGifSelectionPresented = false
  var showingGifPicker = false
  var searchText: String = ""
  var gifSearchResults: [TenorGif] = []
  var isSearching: Bool = false
  var hasSearched: Bool = false
  
  // MARK: - URL Properties
  
  var detectedURLs: [String] = []
  var urlCards: [String: URLCardResponse] = [:]
  var isLoadingURLCard: Bool = false
  
  // MARK: - URL Embed Selection
  /// The first URL pasted/detected will be used as the embed (if no other embed type is set)
  /// This tracks which URL should be featured as the embed card
  var selectedEmbedURL: String? {
    didSet {
      // Selecting a card starts its thumbnail upload, so submit only awaits it (P176).
      if selectedEmbedURL != oldValue { preUploadThumbnails() }
    }
  }
  
  /// URLs that should be kept as embeds even when removed from text
  /// This allows users to paste a URL, generate preview, then delete the URL text
  var urlsKeptForEmbed: Set<String> = []

  /// Undo state for the most recent pasted URL whose tracking query parameters were stripped.
  var cleanedTrackingLinkUndo: CleanedTrackingLinkUndoState?

  // MARK: - In-Place Posting Account & Reply Permission Preflight

  /// Optional alternate posting account chosen in place without closing the composer.
  /// When nil, posts are published using the active `appState` account.
  var selectedPostingAccount: ComposerPostingAccount?

  /// Live block & threadgate preflight status from `activePostingAccount`'s perspective.
  var replyPermissionState: ReplyPermissionPreflightState = .notApplicable

  @ObservationIgnored var replyPreflightTask: Task<Void, Never>?
  @ObservationIgnored var replyPreflightFetcher: any ReplyPermissionPreflightFetching =
    LiveReplyPermissionPreflightFetcher()
  
  // MARK: - Thumbnail Cache
  
  /// Cache for uploaded thumbnail blobs by URL
  var thumbnailCache: [String: Blob] = [:]
  /// In-flight link-card thumbnail uploads keyed by resolved URL, so submit awaits an upload
  /// that started when the card was selected instead of starting a second one. An entry is
  /// removed when its upload finishes, so a failed upload is tried again.
  @ObservationIgnored var thumbnailUploadTasks: [String: Task<Blob?, Never>] = [:]
  
  // MARK: - Mention Properties
  
  var mentionSuggestions: [AppBskyActorDefs.ProfileViewBasic] = []
  
  var resolvedProfiles: [String: AppBskyActorDefs.ProfileViewBasic] = [:]
  var cursorPosition: Int = 0
  // Cancelable mention search task to avoid stale results flashing after selection
  var mentionSearchTask: Task<Void, Never>? = nil
  // Cancelable URL embed selection task to debounce link card generation
  var urlEmbedSelectionTask: Task<Void, Never>? = nil
  
  // MARK: - Manual Link Facets (legacy inline links)
  /// Editable inline link ranges for the active post or active thread entry.
  var activeLinkFacets: [RichTextFacetUtils.LinkFacet] = []
  /// The same links as they are posted. They are merged into the facets found in the text, so inline
  /// links survive even when the visible text does not contain the raw URL.
  var manualLinkFacets: [AppBskyRichtextFacet] {
    RichTextFacetUtils.createFacets(from: activeLinkFacets, in: postText)
  }

  // Controls whether to autosave the transient draft on each edit.
  // Default: false. We autosave via periodic timer and onDisappear.
  var autosaveOnEdit: Bool = false

  // MARK: - Active RichTextView Reference
  #if os(iOS)
  /// Weak reference to the active UITextView for resetting typing attributes
  /// This is set by the UIKit bridge when the view is created/updated
  /// Can be either RichTextView or LinkEditableTextView depending on composer mode
  weak var activeRichTextView: UITextView?
  #endif

  // MARK: - State Properties
  
  var isPosting: Bool = false
  var alertItem: AlertItem?
  var mediaSourceTracker: Set<String> = []
  var showLabelSelector = false
  var showThreadgateOptions = false
  var interactionSettings: PostInteractionSettingsState = PostInteractionSettingsState() {
    didSet { interactionSettingsRevision += 1 }
  }
  // MARK: - Private Properties
  
  let appState: AppState
  let editingSession: SceneComposerEditingSession?
  private(set) var editingClaim: ComposerDraftClaim?
  private let editingPresentationID = UUID()
  private var serializedEditingContent: EditingContent?
  private var serializedEditingDraft: PostComposerDraft?
  private var submissionRecoveryDraft: PostComposerDraft?

  private var draftRestorationGeneration = UUID()
  var pendingParentPostURI: String?
  /// True when a restored reply's original post couldn't be loaded.
  private(set) var parentRestoreFailed = false
  private var parentRestorationTask: Task<Void, Never>?
  /// Where a restored reply's parent is read. A Circle post is read only through the
  /// Circle the draft was saved for, never a public endpoint.
  private enum ReplyParentSource {
    case network
    case circle(CircleSummary)
    case unreadable
  }
  private var replyParentSource: ReplyParentSource = .network
  /// The thread a restored Circle reply was saved with.
  private var restoredCircleReply: CircleDraftDestination.Reply?
  /// A restored Circle not yet checked against this account's Circles. The check waits
  /// while Circles are unavailable, as they are for a moment at launch and account switch.
  private var unconfirmedCircleDestination: CircleDraftDestination?
  private var circleConfirmationTask: Task<Void, Never>?
  /// How long a restored Circle reply shows as loading while Circles are unknown and no
  /// probe has answered. After that it shows as unavailable, with Try Again.
  @ObservationIgnored var circleCapabilityWaitLimit: Duration = .seconds(10)
  private var circleCapabilityWaitTask: Task<Void, Never>?
  /// The probe started by Try Again on a Circle reply that waited for Circles.
  private var circleCapabilityRetryTask: Task<Void, Never>?
  /// True when a Circle reply's parent shows as unavailable only because Circles are not
  /// known. It is read once they are.
  private var parentRestoreAwaitsCircles = false
  private var quoteRestorationTasks: [UUID: Task<Void, Never>] = [:]
  private var interactionDefaultsTask: Task<Void, Never>?
  private var interactionSettingsRevision = 0
  private struct DraftInteractionSnapshot {
    let settings: PostInteractionSettingsState
    let threadgateAllow: [AppBskyDraftDefs.DraftThreadgateAllowUnion]?
    let postgateEmbeddingRules: [AppBskyDraftDefs.DraftPostgateEmbeddingRulesUnion]?
  }
  private var restoredInteractionSnapshot: DraftInteractionSnapshot?
  
  // MARK: - Debounced Work

  // Each task captures the view model weakly, so a pending debounce never keeps a closed
  // composer, and the photos it holds, alive.
  @ObservationIgnored var textProcessingDebounceTask: Task<Void, Never>?
  @ObservationIgnored var urlCardDebounceTask: Task<Void, Never>?
  @ObservationIgnored var urlCardLoadsInFlight: Set<String> = []

  // MARK: - Draft Image Files

  /// The draft file written for each image attachment's current bytes. Autosaves reuse it
  /// instead of hashing and writing every image again.
  @ObservationIgnored private var draftImageFiles: [UUID: DraftImageFile] = [:]
  /// Draft files this editor created before its composition had a claim (the first save of a
  /// new editor). They join the composition's files once it is claimed.
  @ObservationIgnored private var unclaimedDraftImageFiles: Set<String> = []
  /// Bounded background hydration task launched by `restoreDraftState`.
  @ObservationIgnored private var draftMediaHydrationTask: Task<Void, Never>?
  /// Attachment IDs registered with `mediaPreviewLoads` by the current draft hydration pass.
  @ObservationIgnored private var draftMediaHydrationIDs: Set<UUID> = []
  /// In-flight off-main draft file writes enqueued by non-blocking autosaves for uncached bytes.
  @ObservationIgnored private var pendingDraftImageWriteTasks: [UUID: (revision: UInt64, task: Task<Void, Never>)] = [:]
  /// In-flight off-main existence checks enqueued by non-blocking autosaves for cached draft files.
  @ObservationIgnored private var draftImageExistenceChecks: [UUID: (urlString: String, task: Task<Void, Never>)] = [:]
  
  #if DEBUG
  @ObservationIgnored
  var thumbnailDownloadForTesting: (@Sendable (URL) async throws -> (Data, URLResponse))?
  @ObservationIgnored
  var imageBlobUploadForTesting: (@Sendable (Data, String) async throws -> Blob)?
  @ObservationIgnored
  var mentionSearchForTesting: (@Sendable (String) async throws -> AppBskyActorDefs.ProfileViewBasic?)?
  @ObservationIgnored
  var threadSubmitForTesting: (
    @Sendable (
      _ posts: [String],
      _ facets: [[AppBskyRichtextFacet]],
      _ embeds: [AppBskyFeedPost.AppBskyFeedPostEmbedUnion?]
    ) async throws -> Void
  )?
  #endif

  // MARK: - Constants

  let maxImagesAllowed = 10
  /// Posts with more than this many images promote from app.bsky.embed.images
  /// to app.bsky.embed.gallery; at or below it the legacy images embed is kept
  /// so older clients can still render the post.
  let legacyImagesEmbedMax = 4
  let maxAltTextLength = 1000
  let maxCharacterCount = 300
  
  // MARK: - Computed Properties
  
  /// Rollout gate for attaching new poll drafts in the composer.
  var isPollFeatureEnabled: Bool = CatbirdPollDraft.isFeatureEnabled

  /// Polls belong to the first post. Later thread entries can still include media.
  var isEditingPollPost: Bool { poll != nil && currentThreadIndex == 0 }

  var canAttachPoll: Bool {
    guard isPollFeatureEnabled else { return false }
    return poll == nil && currentThreadIndex == 0 && destination == .public
      && unresolvedCircleAudience == nil && !isReply && !isPosting && !isSubmissionActive
      && !hasAttachedMediaForReplacementPrompt && postingQuoteReference() == nil
      && threadEntries.first?.draftQuotedPostURI == nil && selectedEmbedURL == nil
      && urlsKeptForEmbed.isEmpty
  }

  var canAddMoreMedia: Bool {
    guard !isEditingPollPost else { return false }
    if case .circle = destination, !appState.circleSupportsImages { return false }
    return videoItem == nil && selectedGif == nil && pendingAudioURL == nil && mediaItems.count < maxImagesAllowed
  }

  /// Human-readable reason why photos cannot currently be added, or nil if photos can be added.
  var photosDisabledReason: String? {
    if isEditingPollPost { return String(localized: "Remove the poll to add media.") }
    if case .circle = destination, !appState.circleSupportsImages {
      return String(localized: "Unavailable in this Circle", comment: "Disabled reason for photos when the selected Circle does not support images")
    }
    if videoItem != nil {
      return String(localized: "Remove video to add photos", comment: "Disabled reason for photos when a video is already attached")
    }
    if selectedGif != nil {
      return String(localized: "Remove GIF to add photos", comment: "Disabled reason for photos when a GIF is already attached")
    }
    if pendingAudioURL != nil {
      return String(localized: "Remove audio to add photos", comment: "Disabled reason for photos when an audio recording is pending")
    }
    if mediaItems.count >= maxImagesAllowed {
      return String(localized: "Maximum of \(maxImagesAllowed) photos reached", comment: "Disabled reason for photos when attachment limit is reached")
    }
    return nil
  }

  /// Human-readable reason why video/GIF/audio cannot currently be added, or nil if available.
  func incompatibleSingleMediaReason(for targetName: String) -> String? {
    if isEditingPollPost { return String(localized: "Remove the poll to add media.") }
    if destination != .public {
      return String(localized: "Unavailable in Circles", comment: "Disabled reason for video, GIF, or audio when posting to a Circle")
    }
    if !mediaItems.isEmpty {
      return String(localized: "Remove photos to add \(targetName)", comment: "Disabled reason when photos prevent attaching video, GIF, or audio; variable is target media type")
    }
    if videoItem != nil {
      return String(localized: "Remove video to add \(targetName)", comment: "Disabled reason when a video prevents attaching incompatible media; variable is target media type")
    }
    if selectedGif != nil {
      return String(localized: "Remove GIF to add \(targetName)", comment: "Disabled reason when a GIF prevents attaching incompatible media; variable is target media type")
    }
    if pendingAudioURL != nil {
      return String(localized: "Remove audio to add \(targetName)", comment: "Disabled reason when pending audio prevents attaching incompatible media; variable is target media type")
    }
    return nil
  }

  var hasAttachedMediaForReplacementPrompt: Bool {
    !mediaItems.isEmpty || videoItem != nil || selectedGif != nil || pendingAudioURL != nil
  }
  
  var currentThreadEntry: ThreadEntry {
    get {
      guard threadEntries.indices.contains(currentThreadIndex) else {
        return ThreadEntry()
      }
      return threadEntries[currentThreadIndex]
    }
    set {
      guard threadEntries.indices.contains(currentThreadIndex) else {
        return
      }
      threadEntries[currentThreadIndex] = newValue
    }
  }
  
  var isOverCharacterLimit: Bool {
    return postText.count > maxCharacterCount
  }

  /// The account currently selected to publish this draft (defaults to `appState`'s active account).
  var activePostingAccount: ComposerPostingAccount {
    if let selectedPostingAccount {
      return selectedPostingAccount
    }
    let handle =
      appState.currentUserProfile?.handle.description
      ?? AppStateManager.shared.authentication.availableAccounts.first(
        where: { $0.did == appState.userDID }
      )?.loginHandle
      ?? appState.userDID
    return ComposerPostingAccount(
      did: appState.userDID,
      handle: handle,
      displayName: appState.currentUserProfile?.displayName,
      avatarURL: appState.currentUserProfile?.finalAvatarURL()
    )
  }

  /// True when the user switched the posting account in place to an account other than `appState`.
  var isPostingAsAlternateAccount: Bool {
    guard let selectedPostingAccount else { return false }
    return !selectedPostingAccount.did.isEmpty && selectedPostingAccount.did != appState.userDID
  }

  /// Switches the posting account in place without discarding draft text, facets, or media,
  /// then immediately re-runs block & threadgate preflight from the newly selected account.
  func selectPostingAccountInPlace(_ account: ComposerPostingAccount) {
    let previousDID = activePostingAccount.did
    if account.did == appState.userDID {
      selectedPostingAccount = nil
    } else {
      selectedPostingAccount = account
    }
    if previousDID != activePostingAccount.did {
      // Blobs uploaded for link card thumbnails belong to the uploading repo's PDS.
      thumbnailCache.removeAll()
    }
    runReplyPermissionPreflight()
  }

  /// Evaluates block status and `app.bsky.feed.threadgate` permissions for `parentPost`
  /// from `activePostingAccount`'s perspective.
  func runReplyPermissionPreflight() {
    replyPreflightTask?.cancel()
    replyPreflightTask = nil

    guard isReply, destination == .public else {
      replyPermissionState = .notApplicable
      return
    }

    guard let uriString = parentPost?.uri.uriString() ?? pendingParentPostURI,
      let parentURI = try? ATProtocolURI(uriString: uriString)
    else {
      replyPermissionState = .notApplicable
      return
    }

    let targetAccount = activePostingAccount
    guard !targetAccount.did.isEmpty else {
      replyPermissionState = .notApplicable
      return
    }

    replyPermissionState = .checking(accountHandle: targetAccount.handle)
    let fetcher = replyPreflightFetcher

    replyPreflightTask = Task { [weak self] in
      let state = await fetcher.evaluateReplyPermission(
        parentURI: parentURI,
        as: targetAccount.did,
        accountHandle: targetAccount.handle
      )
      guard !Task.isCancelled, let self, self.activePostingAccount.did == targetAccount.did else {
        return
      }
      self.replyPermissionState = state
      self.replyPreflightTask = nil
    }
  }

  /// Returns the ATProtoClient for `activePostingAccount` (active client for primary,
  /// isolated DID-pinned client for an alternate account).
  func resolveActivePostingClient() async throws -> ATProtoClient {
    if isPostingAsAlternateAccount {
      return try await MultiAccountSessionClientProvider.shared.client(
        for: activePostingAccount.did
      )
    }
    guard let client = appState.atProtoClient else {
      throw AuthError.clientNotInitialized
    }
    return client
  }
  
  // MARK: - Circle Destination and Submission State

  private(set) var destination: CircleDestination = .public
  /// The post submission in flight; guards against duplicate submits and freezes the destination.
  private(set) var activeSubmission: PostSubmission?
  var isReplyLockedToCircle: Bool = false
  var circleService: CircleService?
  /// A restored Circle destination this composer cannot use. Posting stays blocked
  /// until the author picks an audience; the draft never becomes Public on its own.
  private(set) var unresolvedCircleAudience: UnresolvedCircleAudience?
  /// A restored Circle found gone while a post was in flight. It blocks the draft only if
  /// that post fails; one that went through shows the Circle still takes posts, and blocking
  /// then would keep the composer open on the post just published.
  private(set) var circleGoneDuringSubmission: UnresolvedCircleAudience?

  /// True while a post submission is in flight; guards against duplicate submits.
  var isSubmissionActive: Bool { activeSubmission != nil }

  /// A Circle destination waits while Circles are unavailable instead of posting publicly.
  var canPostToDestination: Bool { destination == .public || appState.circlesEnabled }

  /// Threads post only to a Public audience the author chose. A restored audience still
  /// waiting for a choice keeps the single-post composer, where its picker is shown.
  var allowsThreads: Bool { destination == .public && unresolvedCircleAudience == nil }

  var canChangeDestination: Bool {
    guard poll == nil, !threadEntries.contains(where: { $0.topic != nil }) else { return false }
    guard activeSubmission == nil else { return false }
    guard !isReplyLockedToCircle else { return false }
    return true
  }
  
  /// Per encrypted Circle: whether this composer may post there now
  /// (`CircleService.canPostEncrypted`: service support + a locally held key).
  /// Unknown means not yet; the picker evaluates its Circles on appear.
  var encryptedPostingReadiness: [SpaceRef: Bool] = [:]
  /// Own Circles whose member list this account has to confirm before posting.
  var circlesNeedingConfirmation: Set<SpaceRef> = []
  /// Whether the dropped-link-card notice has been shown for this draft.
  var hasShownDroppedLinkCardNotice = false
  /// Replaces the encrypted blob upload in tests.
  var encryptedBlobUploadForTesting: ((Data, String) async throws -> Blob)?

  static var droppedLinkCardMessage: String {
    String(localized: "Link cards aren’t included in encrypted Circle posts", comment: "Notice shown when a link preview card is omitted from an encrypted Circle post")
  }

  /// Public and plaintext Circles always; an encrypted Circle only once it
  /// has been evaluated ready (spec §9: no key, no encrypted posting).
  func canPostToDestination(_ destination: CircleDestination) -> Bool {
    guard case let .circle(circle) = destination, circle.isEncrypted else { return true }
    return encryptedPostingReadiness[circle.uri] == true
  }

  func audienceRowState(for circle: CircleSummary) -> CircleAudienceRowState {
    if canPostToDestination(.circle(circle)) { return .selectable }
    return circlesNeedingConfirmation.contains(circle.uri) ? .memberListNeedsConfirmation : .keysUnavailable
  }

  /// Evaluates the encrypted Circles among `circles` (a local key read each).
  func evaluateEncryptedPostingReadiness(for circles: [CircleSummary]) async {
    let service = circleService ?? appState.circleService
    for circle in circles where circle.isEncrypted {
      await evaluatePosting(to: circle, service: service)
    }
  }

  private func evaluatePosting(to circle: CircleSummary, service: CircleService) async {
    let needsConfirmation = await service.memberListNeedsConfirmation(circle: circle)
    if needsConfirmation {
      circlesNeedingConfirmation.insert(circle.uri)
    } else {
      circlesNeedingConfirmation.remove(circle.uri)
    }
    let hasKey = await service.canPostEncrypted(circle: circle)
    encryptedPostingReadiness[circle.uri] = hasKey && !needsConfirmation
  }

  /// The picker's Refresh: one key refresh, then re-evaluates.
  func refreshEncryptedKeys(circle: CircleSummary) async {
    let service = circleService ?? appState.circleService
    _ = await service.refreshEncryptionKeys(circle: circle)
    await evaluatePosting(to: circle, service: service)
  }

  /// The selected encrypted Circle while it is not ready: the inline
  /// validation message then offers Refresh, which stays reachable when the
  /// picker is locked (a reply locked to the Circle) or disabled.
  var inlineKeyRefreshCircle: CircleSummary? {
    guard case let .circle(circle) = destination, circle.isEncrypted,
          !canPostToDestination(destination) else { return nil }
    return circle
  }

  /// The inline Refresh: one key refresh for the selected Circle, then re-evaluates.
  func refreshDestinationKeys() async {
    guard let circle = inlineKeyRefreshCircle else { return }
    await refreshEncryptedKeys(circle: circle)
  }

  /// Shown inline while a selected link card would be left out of an
  /// encrypted Circle post (the sealed payload carries no embeds).
  var droppedLinkCardNotice: String? {
    guard case let .circle(circle) = destination, circle.isEncrypted,
          let url = selectedEmbedURL, urlCards[url] != nil else { return nil }
    return Self.droppedLinkCardMessage
  }

  func markDroppedLinkCardNoticeShown() {
    if droppedLinkCardNotice != nil { hasShownDroppedLinkCardNotice = true }
  }

  func selectDestination(_ newDestination: CircleDestination) {
    guard canChangeDestination else { return }
    guard canPostToDestination(newDestination) else { return }
    self.destination = newDestination
    self.unresolvedCircleAudience = nil
    // The author's choice ends the check of a restored Circle.
    self.circleConfirmationTask?.cancel()
    self.circleConfirmationTask = nil
    self.unconfirmedCircleDestination = nil
    if case .circle = newDestination {
      // Quotes are unsupported in Circles
      self.quotedPost = nil
      // Thread mode is unsupported in Circles
      if isThreadMode {
        exitThreadMode()
      }
    }
  }
  
  @discardableResult
  func beginSubmission() -> PostSubmission {
    if let active = activeSubmission {
      return active
    }
    submissionRecoveryDraft = ownsEditingDraft ? serializedDraftForCurrentContent() : nil
    let submission = PostSubmission(
      id: UUID(),
      destination: self.destination,
      text: self.postText,
      createdAt: Date()
    )
    self.activeSubmission = submission
    return submission
  }
  
  /// Ends the post in flight. `published` is true only once the post was written.
  func endSubmission(published: Bool = false) {
    self.activeSubmission = nil
    submissionRecoveryDraft = nil
    guard let gone = circleGoneDuringSubmission else { return }
    circleGoneDuringSubmission = nil
    // A failed attempt is not retried against a Circle that is gone.
    guard !published, unresolvedCircleAudience == nil,
          case .circle(let circle) = destination,
          circle.uri.uriString() == gone.saved.spaceURI else { return }
    unresolvedCircleAudience = gone
  }
  
  // MARK: - Initialization
  
  init(
    parentPost: AppBskyFeedDefs.PostView? = nil,
    quotedPost: AppBskyFeedDefs.PostView? = nil,
    destination: CircleDestination = .public,
    appState: AppState,
    circleService: CircleService? = nil,
    editingSession: SceneComposerEditingSession? = nil
  ) {
    logger.info("PostComposerViewModel: Initializing - parentPost: \(parentPost != nil), quotedPost: \(quotedPost != nil)")
    self.parentPost = parentPost
    self.quotedPost = quotedPost
    self.destination = destination
    if parentPost != nil, case .circle = destination {
      self.isReplyLockedToCircle = true
    }
    self.appState = appState
    self.circleService = circleService
    self.editingSession = editingSession

    loadDefaultInteractionSettings()
    if let client = appState.atProtoClient {
      self.mediaUploadManager = MediaUploadManager(client: client)
      logger.debug("PostComposerViewModel: MediaUploadManager initialized")
    } else {
      logger.warning("PostComposerViewModel: No atProtoClient available, MediaUploadManager not initialized")
    }
    
    self.richAttributedText = NSAttributedString(string: postText)
    
    // Initialize thread mode properly
    setupInitialState()
    LiveDraftMediaReferences.register(self)
    
    logger.info("PostComposerViewModel: Initialization complete")
  }
  
  // MARK: - Auto-save Management
  
  /// Starts only the request explicitly supplied by the originating scene.
  /// A missing claim means a new editor, never an implicit resume.
  func startEditing(restoring draft: PostComposerDraft? = nil, claim: ComposerDraftClaim? = nil) throws {
    guard !Task.isCancelled, let editingSession, editingSession.accountDID == appState.userDID else {
      throw editingOwnershipError()
    }
    if let claim {
      guard claim.sceneID == editingSession.sceneID,
            claim.accountDID == editingSession.accountDID,
            editingSession.resume(claim: claim),
            editingSession.claimEditor(editingPresentationID, claim: claim),
            let snapshot = editingSession.snapshot(), snapshot.claim == claim else {
        throw editingOwnershipError()
      }
      // Lease takeover flushes the previous live editor before this read.
      editingClaim = claim
      restoreDraftState(snapshot.draft)
      cacheSerializedDraft(snapshot.draft)
    } else {
      if let draft { restoreDraftState(draft) }
      let body = serializedDraftForCurrentContent()
      let claim = try editingSession.beginNew(draft: body)
      guard editingSession.claimEditor(editingPresentationID, claim: claim) else { throw editingOwnershipError() }
      editingClaim = claim
      for urlString in unclaimedDraftImageFiles {
        editingSession.recordCreatedDraftImageFile(urlString, claim: claim)
      }
      unclaimedDraftImageFiles.removeAll()
      cacheSerializedDraft(body)
    }
    try registerLiveDraftProvider()
  }

  func restoreSavedDraft(_ draft: DraftPostViewModel) throws {
    guard let editingSession else { throw editingOwnershipError() }
    let claim = try editingSession.restoreSaved(draft)
    guard editingSession.claimEditor(editingPresentationID, claim: claim) else { throw editingOwnershipError() }
    editingClaim = claim
    guard let snapshot = editingSession.snapshot(), snapshot.claim == editingClaim else {
      throw editingOwnershipError()
    }
    restoreDraftState(snapshot.draft)
    cacheSerializedDraft(snapshot.draft)
    try registerLiveDraftProvider()
  }

  func replacementForSavedDraft(_ draft: DraftPostViewModel) throws -> PostComposerViewModel {
    guard captureEditingSnapshot() != nil else { throw editingOwnershipError() }
    let replacement = PostComposerViewModel(appState: appState, editingSession: editingSession)
    try replacement.restoreSavedDraft(draft)
    return replacement
  }

  @discardableResult
  func detachEditingDraftForTransfer(_ snapshot: ComposerEditingSnapshot) -> Bool {
    guard ownsEditingDraft, let editingSession, snapshot.claim == editingClaim else { return false }
    return editingSession.detachForTransfer(snapshot)
  }

  var ownsEditingDraft: Bool {
    guard let editingSession, let editingClaim else { return false }
    return editingSession.ownsEditor(editingPresentationID, claim: editingClaim)
      && editingClaim.accountDID == appState.userDID
  }

  /// Flushes the body and captures its ownership before any asynchronous work.
  func captureEditingSnapshot(allowSynchronousImageWrite: Bool = true) -> ComposerEditingSnapshot? {
    guard
      !Task.isCancelled, let editingSession, let editingClaim, ownsEditingDraft,
      editingSession.update(
        serializedDraftForCurrentContent(allowSynchronousImageWrite: allowSynchronousImageWrite),
        claim: editingClaim
      )
    else { return nil }
    return editingSession.snapshot()
  }

  private func cacheSerializedDraft(_ draft: PostComposerDraft) {
    serializedEditingContent = editingContent()
    serializedEditingDraft = draft
  }

  /// Keep identical media references when the editor body has not changed.
  private func serializedDraftForCurrentContent(
    allowSynchronousImageWrite: Bool = true
  ) -> PostComposerDraft {
    let content = editingContent()
    if content == serializedEditingContent, let draft = serializedEditingDraft { return draft }
    let draft = saveDraftState(allowSynchronousImageWrite: allowSynchronousImageWrite)
    if allowSynchronousImageWrite || pendingDraftImageWriteTasks.isEmpty {
      serializedEditingContent = editingContent()
      serializedEditingDraft = draft
    }
    return draft
  }

  private func registerLiveDraftProvider() throws {
    guard let editingSession, let claim = editingClaim,
          editingSession.registerLiveDraftProvider(
            editorID: editingPresentationID, claim: claim,
            provider: { [weak self] in
              // The session validates the exact lease before and after this
              // callback, including teardown from a cancelled lifecycle task.
              guard let self, self.editingClaim == claim else { return nil }
              if self.isSubmissionActive, let frozen = self.submissionRecoveryDraft {
                return frozen
              }
              return self.serializedDraftForCurrentContent()
            }
          ) else { throw editingOwnershipError() }
  }

  // periphery:ignore - called by DraftImageFileCleanupTests and PostComposerSceneEditingTests.
  @discardableResult
  func unregisterLiveDraftProvider() -> Bool {
    guard let editingSession, let editingClaim else { return false }
    return editingSession.unregisterLiveDraftProvider(editorID: editingPresentationID, claim: editingClaim)
  }

  func saveDraftIfNeeded(claim expectedClaim: ComposerDraftClaim? = nil) {
    guard !Task.isCancelled, !isSubmissionActive,
          expectedClaim == nil || expectedClaim == editingClaim,
          ownsEditingDraft else { return }
    _ = captureEditingSnapshot(allowSynchronousImageWrite: false)
  }

  var hasMeaningfulDraftContent: Bool {
    if poll != nil { return true }
    // SwiftUI reads this during layout. Inspect live state without serializing
    // media or writing the active thread entry back into observable state.
    if !postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !mediaItems.isEmpty || videoItem != nil || selectedGif != nil
      || quotedPost != nil || !outlineTags.isEmpty || !selectedLabels.isEmpty
      || selectedEmbedURL != nil || !urlsKeptForEmbed.isEmpty || pendingAudioURL != nil {
      return true
    }
    return threadEntries.enumerated().contains { index, entry in
      if entry.topic != nil || entry.draftQuotedPostURI != nil { return true }
      guard isThreadMode, index != currentThreadIndex else { return false }
      return !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || !entry.mediaItems.isEmpty || entry.videoItem != nil || entry.selectedGif != nil
        || entry.quotedPost != nil || !entry.hashtags.isEmpty || !entry.outlineTags.isEmpty
        || entry.selectedEmbedURL != nil || !entry.urlsKeptForEmbed.isEmpty
    }
  }

  @discardableResult
  func minimizeEditingDraft() -> Bool {
    guard !isSubmissionActive, ownsEditingDraft, let editingSession,
          let editingClaim, captureEditingSnapshot() != nil,
          editingSession.minimize(claim: editingClaim) else { return false }
    if !ownsEditingDraft { clearAll() }
    return true
  }

  @discardableResult
  func discardEditingDraft() -> Bool {
    guard ownsEditingDraft, let editingSession, let editingClaim,
          editingSession.discard(claim: editingClaim) else { return false }
    clearAll()
    return true
  }

  @discardableResult
  func revertEditingDraft() -> Bool {
    guard ownsEditingDraft, let editingSession, let editingClaim,
          editingSession.revert(claim: editingClaim) else { return false }
    clearAll()
    return true
  }

  @discardableResult
  func preserveRecordedAudio(at url: URL, claim: ComposerDraftClaim?, threadEntryID: UUID) -> Bool {
    guard ownsEditingDraft, editingClaim == claim, pendingAudioURL == nil,
          threadEntries.contains(where: { $0.id == threadEntryID }) else { return false }
    pendingAudioURL = url
    pendingAudioThreadEntryID = threadEntryID
    saveDraftIfNeeded()
    return true
  }

  func removePendingAudio() {
    guard ownsEditingDraft, !isPreparingPendingAudio else { return }
    // A saved row or another recovery envelope may still reference this file.
    pendingAudioURL = nil
    pendingAudioThreadEntryID = nil
    saveDraftIfNeeded()
  }

  @discardableResult
  func finishPendingAudio(
    withVideoAt videoURL: URL,
    audioURL: URL,
    claim: ComposerDraftClaim?,
    threadEntryID: UUID,
    prepareVideo: (@MainActor (URL) async throws -> PreparedPendingAudioVideo)? = nil
  ) async throws -> Bool {
    guard !Task.isCancelled, !isPreparingPendingAudio, ownsEditingDraft, editingClaim == claim,
          pendingAudioURL == audioURL, pendingAudioThreadEntryID == threadEntryID,
          threadEntries.contains(where: { $0.id == threadEntryID }) else { return false }
    // Includes live media identities and the active entry. No draft writes occur while staging.
    let originalContent = editingContent()
    isPreparingPendingAudio = true
    defer { isPreparingPendingAudio = false }

    let prepared: PreparedPendingAudioVideo
    if let prepareVideo {
      prepared = try await prepareVideo(videoURL)
    } else {
      prepared = try await preparePendingAudioVideo(videoURL)
    }
    var committed = false
    defer { if !committed { prepared.discard() } }
    guard !Task.isCancelled, ownsEditingDraft, editingClaim == claim,
          pendingAudioURL == audioURL, pendingAudioThreadEntryID == threadEntryID,
          editingContent() == originalContent,
          let index = threadEntries.firstIndex(where: { $0.id == threadEntryID }) else { return false }

    // One synchronous publication to the recording's original post, even when another is selected.
    threadEntries[index].mediaItems = []
    threadEntries[index].selectedGif = nil
    threadEntries[index].videoItem = prepared.item
    if index == currentThreadIndex {
      mediaItems = []
      selectedGif = nil
      videoItem = prepared.item
      videoUploadBlockedReason = prepared.blockedReason
      videoUploadBlockedCode = prepared.blockedCode
    }
    pendingAudioURL = nil
    pendingAudioThreadEntryID = nil
    saveDraftIfNeeded()
    committed = true
    return true
  }

  /// This comparison has no file writes, unlike the persisted media wrappers.
  struct EditingContent: Equatable {
    struct Media: Equatable {
      // periphery:ignore - read only through the synthesized Equatable conformance.
      let id: UUID
      // periphery:ignore - read only through the synthesized Equatable conformance.
      let data: Data?
      // periphery:ignore - read only through the synthesized Equatable conformance.
      let videoData: Data?
      // periphery:ignore - read only through the synthesized Equatable conformance.
      let videoURL: URL?
      // periphery:ignore - read only through the synthesized Equatable conformance.
      let imageURL: URL?
      // periphery:ignore - read only through the synthesized Equatable conformance.
      let altText: String
      // periphery:ignore - read only through the synthesized Equatable conformance.
      let aspectRatio: CGSize?
      // periphery:ignore - read only through the synthesized Equatable conformance.
      let isLoading: Bool
      // periphery:ignore - read only through the synthesized Equatable conformance.
      let isAudioVisualizerVideo: Bool
      // periphery:ignore - read only through the synthesized Equatable conformance.
      let isGifConversion: Bool
      // periphery:ignore - read only through the synthesized Equatable conformance.
      let caption: VideoCaption?

      init(_ item: MediaItem) {
        id = item.id
        data = item.rawData
        videoData = item.videoData
        videoURL = item.rawVideoURL
        imageURL = item.rawImageURL
        altText = item.altText
        aspectRatio = item.aspectRatio
        isLoading = item.isLoading
        isAudioVisualizerVideo = item.isAudioVisualizerVideo
        isGifConversion = item.isGifConversion
        caption = item.caption
      }
    }

    // periphery:ignore - read only through the synthesized Equatable conformance.
    let text: String
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let poll: CatbirdPollDraft?
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let media: [Media]
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let video: Media?
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let gif: TenorGif?
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let languages: [LanguageCodeContainer]
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let labels: Set<ComAtprotoLabelDefs.LabelValue>
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let tags: [String]
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let activeLinkFacets: [RichTextFacetUtils.LinkFacet]
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let threadEntries: [ThreadEntry]
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let threadMedia: [[Media]]
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let threadVideos: [Media?]
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let isThreadMode: Bool
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let currentThreadIndex: Int
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let parentURI: String?
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let quotedURI: String?
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let interactionSettings: PostInteractionSettingsState
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let pendingAudioURL: URL?
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let pendingAudioThreadEntryID: UUID?
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let detectedURLs: [String]
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let urlCards: [String: URLCardResponse]
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let selectedEmbedURL: String?
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let urlsKeptForEmbed: Set<String>
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let destination: CircleDestination
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let unresolvedCircleAudience: UnresolvedCircleAudience?
  }

  func editingContent() -> EditingContent {
    EditingContent(
      text: postText, poll: poll, media: mediaItems.map(EditingContent.Media.init),
      video: videoItem.map(EditingContent.Media.init), gif: selectedGif,
      languages: selectedLanguages, labels: selectedLabels, tags: outlineTags,
      activeLinkFacets: activeLinkFacets,
      threadEntries: threadEntries,
      threadMedia: threadEntries.map { $0.mediaItems.map(EditingContent.Media.init) },
      threadVideos: threadEntries.map { $0.videoItem.map(EditingContent.Media.init) },
      isThreadMode: isThreadMode, currentThreadIndex: currentThreadIndex,
      parentURI: parentPost?.uri.uriString() ?? pendingParentPostURI,
      quotedURI: quotedPost?.uri.uriString(), interactionSettings: interactionSettings,
      pendingAudioURL: pendingAudioURL, pendingAudioThreadEntryID: pendingAudioThreadEntryID,
      detectedURLs: detectedURLs, urlCards: urlCards,
      selectedEmbedURL: selectedEmbedURL, urlsKeptForEmbed: urlsKeptForEmbed,
      destination: destination, unresolvedCircleAudience: unresolvedCircleAudience
    )
  }

  @discardableResult
  func completeEditingSubmission(_ snapshot: ComposerEditingSnapshot?, content: EditingContent) -> Bool {
    guard let editingSession else { return true }
    guard ownsEditingDraft, let snapshot, snapshot.claim == editingClaim,
          content == editingContent() else { return false }
    return editingSession.completeSubmission(snapshot)
  }

  func editingOwnershipError() -> NSError {
    NSError(domain: "ComposerEditingSession", code: 1, userInfo: [
      NSLocalizedDescriptionKey: String(localized: "This draft is no longer open in this window.", comment: "Error when attempting to publish a draft whose editing ownership moved to another window")
    ])
  }

  struct MediaLoadContext: Sendable {
    let generation: UUID
    let claim: ComposerDraftClaim?
    let accountDID: String?
    let entryID: UUID?
  }

  func mediaLoadContext() -> MediaLoadContext {
    MediaLoadContext(
      generation: draftRestorationGeneration, claim: editingClaim, accountDID: appState.userDID,
      entryID: threadEntries.indices.contains(currentThreadIndex) ? threadEntries[currentThreadIndex].id : nil
    )
  }

  func ownsMediaLoadDraft(_ context: MediaLoadContext) -> Bool {
    context.generation == draftRestorationGeneration && context.claim == editingClaim
      && context.accountDID == appState.userDID
      && (editingSession == nil || ownsEditingDraft)
  }

  func ownsMediaLoad(_ context: MediaLoadContext) -> Bool {
    !isEditingPollPost && ownsMediaLoadDraft(context)
      && context.entryID == (threadEntries.indices.contains(currentThreadIndex) ? threadEntries[currentThreadIndex].id : nil)
  }

  /// A task that finishes offscreen must not leave a stored thread attachment spinning.
  func finishMediaLoad(withId id: UUID, context: MediaLoadContext) {
    guard ownsMediaLoadDraft(context) else { return }
    if ownsMediaLoad(context) {
      if videoItem?.id == id { videoItem?.isLoading = false }
      if let index = mediaItems.firstIndex(where: { $0.id == id }) {
        mediaItems[index].isLoading = false
      }
      syncMediaStateToCurrentThread()
    }
    if let index = threadEntries.firstIndex(where: { $0.id == context.entryID }) {
      if threadEntries[index].videoItem?.id == id { threadEntries[index].videoItem?.isLoading = false }
      if let mediaIndex = threadEntries[index].mediaItems.firstIndex(where: { $0.id == id }) {
        threadEntries[index].mediaItems[mediaIndex].isLoading = false
      }
    }
  }

  // MARK: - Video Upload Eligibility
  func checkVideoUploadEligibility(force: Bool = false) async {
    guard let videoID = videoItem?.id, let manager = mediaUploadManager else { 
      logger.trace("PostComposerViewModel: checkVideoUploadEligibility - no video or manager")
      return 
    }
    logger.info("PostComposerViewModel: Checking video upload eligibility - force: \(force)")
    let context = mediaLoadContext()
    if let owner = videoUploadOwner(for: videoID),
       let store = try? VideoUploadCheckpointStore.shared.get(),
       let saved = try? await store.load(owner: owner),
       [.uploading, .finishing, .processing, .complete].contains(saved.phase)
         || (saved.phase == .abandoned && saved.uploadJobID != nil) {
      guard !Task.isCancelled, videoItem?.id == videoID, ownsMediaLoad(context) else { return }
      // An existing reservation/job can be resumed even when no new upload allowance remains.
      // Submission still verifies the exact owner/file and asks the server for authoritative state.
      videoUploadBlockedReason = nil
      videoUploadBlockedCode = nil
      return
    }
    let result = await manager.preflightUploadPermission(force: force)
    guard !Task.isCancelled, videoItem?.id == videoID, ownsMediaLoad(context) else { return }
    if result.allowed {
      logger.info("PostComposerViewModel: Video upload allowed")
      self.videoUploadBlockedReason = nil
      self.videoUploadBlockedCode = nil
    } else {
      logger.warning("PostComposerViewModel: Video upload blocked - code: \(result.code ?? "none"), message: \(result.message ?? "none")")
      self.videoUploadBlockedReason = result.message
        ?? String(localized: "Video uploads are currently unavailable", comment: "Fallback message when video upload eligibility check blocks uploads")
      self.videoUploadBlockedCode = result.code
    }
  }

  // MARK: - Email Verification
  func resendVerificationEmail() async {
    guard !isResendingVerificationEmail else { return }
    guard let manager = mediaUploadManager else { 
      logger.warning("PostComposerViewModel: resendVerificationEmail - no mediaUploadManager")
      return 
    }
    isResendingVerificationEmail = true
    defer { isResendingVerificationEmail = false }
    logger.info("PostComposerViewModel: Requesting email verification")
    do {
      try await manager.requestEmailConfirmation()
      logger.info("PostComposerViewModel: Email verification request successful")
      self.videoUploadBlockedReason = String(localized: "Verification email sent. Check your inbox, then try again.", comment: "Confirmation message after resending account verification email")
      self.videoUploadBlockedCode = nil
      // Trigger a forced re-check after a short delay (user may confirm quickly)
      try? await Task.sleep(nanoseconds: 2_000_000_000) // 2s
      logger.debug("PostComposerViewModel: Re-checking video upload permission after email sent")
      let permission = await manager.preflightUploadPermission(force: true)
      if permission.allowed {
        self.videoUploadBlockedReason = nil
        self.videoUploadBlockedCode = nil
      } else if let code = permission.code {
        self.videoUploadBlockedCode = code
      }
    } catch {
      logger.error("PostComposerViewModel: Failed to send verification email - error: \(error.localizedDescription)")
      self.videoUploadBlockedReason = String(localized: "Failed to send verification email. Please try again.", comment: "Error message when resending account verification email fails")
    }
  }

  /// Takes over the text and the link that the link sheet made.
  func apply(_ edit: ComposerLinkEdit.Result) {
    // Links behind inserted words move along with the text.
    let inserted = edit.insertedRange
    let links = activeLinkFacets.map {
      $0.range.location >= inserted.location ? $0.moved(by: inserted.length) : $0
    }

    updateFromAttributedText(edit.attributedText, cursorPosition: edit.caretRange.location)
    updateManualLinkFacets(from: links + [edit.linkFacet])
    richAttributedText = edit.attributedText
  }

  // MARK: - Manual Link Facets Update
  /// Keeps every link on its words, and lets go of the links whose words are gone.
  func updateManualLinkFacets(from linkFacets: [RichTextFacetUtils.LinkFacet]) {
    activeLinkFacets = linkFacets.compactMap { $0.placed(in: postText) }
    if threadEntries.indices.contains(currentThreadIndex) {
      threadEntries[currentThreadIndex].linkFacets = activeLinkFacets
    }
    logger.debug(
      "PostComposerVM: Kept \(self.activeLinkFacets.count) of \(linkFacets.count) linkFacets, postText length: \(self.postText.count)"
    )
  }
  
  // MARK: - Initialization and State Management
  
  private func setupInitialState() {
    logger.debug("PostComposerViewModel: Setting up initial state")
    // Ensure thread entries are properly initialized
    if threadEntries.isEmpty {
      threadEntries = [ThreadEntry()]
      logger.debug("PostComposerViewModel: Initialized thread entries array")
    }
    currentThreadIndex = 0
    
    // Set up reply context if this is a reply
    if parentPost != nil {
      replyTo = parentPost
      logger.debug("PostComposerViewModel: Set up reply context")
    }
  }
  
  func saveDraftState(allowSynchronousImageWrite: Bool = true) -> PostComposerDraft {
    updateCurrentThreadEntry()
    let rootQuote = isThreadMode && currentThreadIndex != 0 ? threadEntries.first?.quotedPost : quotedPost
    let rootQuoteURI = threadEntries.first?.draftQuotedPostURI ?? rootQuote?.uri.uriString()
    let rootQuoteCID = threadEntries.first?.draftQuotedPostCID ?? rootQuote?.cid.string
    let rules = effectiveDraftInteractionRules()
    let imageFiles = persistDraftImageFiles(allowSynchronousWrite: allowSynchronousImageWrite)
    let codableMedia: (MediaItem) -> CodableMediaItem = { item in
      CodableMediaItem(
        from: item,
        persistedImageURLString: DraftImageFile.urlString(for: item, in: imageFiles),
        allowSynchronousImageWrite: allowSynchronousImageWrite
      )
    }
    return PostComposerDraft(
      postText: postText,
      mediaItems: mediaItems.map(codableMedia),
      videoItem: videoItem.map(codableMedia),
      selectedGif: selectedGif,
      selectedLanguages: selectedLanguages,
      selectedLabels: selectedLabels,
      outlineTags: outlineTags,
      threadEntries: threadEntries.enumerated().map { index, entry in
        CodableThreadEntry(from: entry, parentPost: index == 0 ? parentPost : nil,
                           quotedPost: index == 0 ? rootQuote : nil,
                           parentPostURI: index == 0 ? pendingParentPostURI : nil,
                           encodeMedia: codableMedia)
      },
      isThreadMode: isThreadMode,
      currentThreadIndex: currentThreadIndex,
      parentPostURI: parentPost?.uri.uriString() ?? pendingParentPostURI,
      quotedPostURI: rootQuoteURI,
      quotedPostCID: rootQuoteCID,
      draftPostgateEmbeddingRules: rules.postgate,
      draftThreadgateAllow: rules.threadgate,
      hasDraftInteractionSettings: true,
      pendingAudioURLString: pendingAudioURL?.absoluteString,
      pendingAudioThreadEntryID: pendingAudioThreadEntryID,
      circleDestination: savedCircleDestination(),
      poll: poll
    )
  }

  /// The audience saved with the draft. One the author has not picked again is saved
  /// back unchanged, so the draft stays blocked until they do.
  private func savedCircleDestination() -> CircleDraftDestination? {
    if var saved = unresolvedCircleAudience?.saved {
      if !isReply { saved.reply = nil }
      return saved
    }
    guard case .circle(let circle) = destination else { return nil }
    return CircleDraftDestination(
      circle: circle, accountDID: appState.userDID,
      reply: circleReplyRef().map(CircleDraftDestination.Reply.init)
    )
  }

  /// The thread a Circle reply posts into. A restored draft keeps the references it was
  /// saved with; loading its parent only fills in the preview.
  func circleReplyRef() -> AppBskyFeedPost.ReplyRef? {
    guard let parentURI = parentPost?.uri.uriString() ?? pendingParentPostURI else { return nil }
    if let restoredCircleReply, LegacySpaceURI.normalized(restoredCircleReply.parentURI) == parentURI,
       let ref = restoredCircleReply.ref {
      return ref
    }
    return parentPost.map { PostManager.createReplyRef(for: $0) }
  }
  
  /// Records a draft file written off the main actor for an attachment's bytes. `claim` is the
  /// composition the write was started for; a file the write created becomes one of its files.
  func rememberDraftImageFile(_ file: DraftImageWrite, for id: UUID, data: Data, claim: ComposerDraftClaim?) {
    draftImageFiles[id] = DraftImageFile(data: data, urlString: file.urlString)
    LiveDraftMediaReferences.recordMutation()
    noteCreatedDraftImageFile(file, claim: claim)
  }

  /// A draft file written for bytes that no attachment kept: the attachment was removed, an
  /// edit was superseded, or the composition ended while the work ran. Nothing will save it, so
  /// a file the write created is removed now unless something else names it.
  func releaseUnusedDraftImageFile(_ file: DraftImageWrite?) {
    Self.releaseUnusedDraftImageFile(file, session: editingSession)
  }

  /// The same, for work that finished after its editor was released.
  static func releaseUnusedDraftImageFile(_ file: DraftImageWrite?, session: SceneComposerEditingSession?) {
    guard let file, file.created, let session else { return }
    session.removeUnreferencedDraftImageFiles([file.urlString])
  }

  private func noteCreatedDraftImageFile(_ file: DraftImageWrite, claim: ComposerDraftClaim?) {
    guard file.created, let editingSession else { return }
    guard let claim else {
      unclaimedDraftImageFiles.insert(file.urlString)
      return
    }
    if !editingSession.recordCreatedDraftImageFile(file.urlString, claim: claim) {
      // The composition ended while the file was written; no one will save or discard it.
      editingSession.removeUnreferencedDraftImageFiles([file.urlString])
    }
  }

  /// Returns the draft file for an image's current bytes, verifying that it still exists on disk
  /// so files removed by cleanup are rewritten. Explicit saves check and rewrite inline;
  /// non-blocking autosaves verify existence off `@MainActor` and queue a rewrite through
  /// `enqueueDraftImageWrite` if the file is missing.
  private func draftImageURLString(for item: MediaItem, allowSynchronousWrite: Bool) -> String? {
    guard let data = item.rawData else { return nil }
    if let file = draftImageFiles[item.id], file.data == data {
      if allowSynchronousWrite {
        if file.exists { return file.urlString }
      } else {
        enqueueDraftImageExistenceCheck(for: item, file: file)
        return file.urlString
      }
    }
    guard allowSynchronousWrite else {
      enqueueDraftImageWrite(for: item, data: data)
      return item.rawImageURL?.absoluteString
    }
    guard let file = CodableMediaItem.writeImageData(data) else { return nil }
    rememberDraftImageFile(file, for: item.id, data: data, claim: editingClaim)
    return file.urlString
  }

  /// Verifies off `@MainActor` that a cached draft file is still on disk, queueing an off-main
  /// rewrite through `enqueueDraftImageWrite` when cleanup removed it.
  private func enqueueDraftImageExistenceCheck(for item: MediaItem, file: DraftImageFile) {
    let id = item.id
    if pendingDraftImageWriteTasks[id]?.revision == item.rawDataRevision {
      return
    }
    if draftImageExistenceChecks[id]?.urlString == file.urlString {
      return
    }
    draftImageExistenceChecks[id]?.task.cancel()
    let data = file.data
    let context = mediaLoadContext()
    let task = Task { @MainActor [weak self] in
      let exists = await Task.detached(priority: .utility) {
        guard !Task.isCancelled else { return true }
        return file.exists
      }.value
      guard let self else { return }
      if self.draftImageExistenceChecks[id]?.urlString == file.urlString {
        self.draftImageExistenceChecks[id] = nil
      }
      guard
        !Task.isCancelled, !exists, self.ownsMediaLoadDraft(context),
        self.draftImageFiles[id]?.urlString == file.urlString,
        self.draftImageFiles[id]?.data == data,
        let current = self.attachmentHoldingBytes(id: id, data: data)
      else { return }
      self.enqueueDraftImageWrite(for: current, data: data)
    }
    draftImageExistenceChecks[id] = (urlString: file.urlString, task: task)
  }

  /// Writes uncached attachment bytes off `@MainActor`, then populates `draftImageFiles` and
  /// schedules a follow-up save so periodic autosave never blocks the main thread.
  private func enqueueDraftImageWrite(for item: MediaItem, data: Data) {
    let id = item.id
    let revision = item.rawDataRevision
    draftImageExistenceChecks.removeValue(forKey: id)?.task.cancel()
    if let existing = pendingDraftImageWriteTasks[id], existing.revision == revision {
      return
    }
    pendingDraftImageWriteTasks[id]?.task.cancel()
    let context = mediaLoadContext()
    let task = Task { @MainActor [weak self, weak session = editingSession] in
      let file = await Task.detached(priority: .userInitiated) {
        guard !Task.isCancelled else { return nil as DraftImageWrite? }
        return CodableMediaItem.writeImageData(data)
      }.value
      guard let self else {
        Self.releaseUnusedDraftImageFile(file, session: session)
        return
      }
      if self.pendingDraftImageWriteTasks[id]?.revision == revision {
        self.pendingDraftImageWriteTasks[id] = nil
      }
      guard
        !Task.isCancelled, self.ownsMediaLoadDraft(context),
        self.attachmentHoldingBytes(id: id, data: data) != nil,
        let file
      else {
        self.releaseUnusedDraftImageFile(file)
        return
      }
      self.rememberDraftImageFile(file, for: id, data: data, claim: context.claim)
      self.serializedEditingContent = nil
      self.serializedEditingDraft = nil
      self.saveDraftIfNeeded(claim: context.claim)
    }
    pendingDraftImageWriteTasks[id] = (revision: revision, task: task)
  }

  private func attachmentHoldingBytes(id: UUID, data: Data) -> MediaItem? {
    if let item = mediaItems.first(where: { $0.id == id && $0.rawData == data }) { return item }
    if let videoItem, videoItem.id == id, videoItem.rawData == data { return videoItem }
    for entry in threadEntries {
      if let item = entry.mediaItems.first(where: { $0.id == id && $0.rawData == data }) { return item }
      if let videoItem = entry.videoItem, videoItem.id == id, videoItem.rawData == data { return videoItem }
    }
    return nil
  }

  /// Writes a file for each attachment whose current bytes have none, and drops entries for
  /// removed attachments so their bytes are not kept alive.
  private func persistDraftImageFiles(allowSynchronousWrite: Bool) -> [UUID: DraftImageFile] {
    var items = mediaItems + [videoItem].compactMap { $0 }
    for entry in threadEntries {
      items += entry.mediaItems + [entry.videoItem].compactMap { $0 }
    }
    let liveIDs = Set(items.map(\.id))
    draftImageFiles = draftImageFiles.filter { liveIDs.contains($0.key) }
    for item in items {
      _ = draftImageURLString(for: item, allowSynchronousWrite: allowSynchronousWrite)
    }
    return draftImageFiles
  }

  /// Cancels pending text and link-card passes and in-flight thumbnail uploads.
  private func cancelDebouncedWork() {
    textProcessingDebounceTask?.cancel()
    textProcessingDebounceTask = nil
    urlCardDebounceTask?.cancel()
    urlCardDebounceTask = nil
    thumbnailUploadTasks.values.forEach { $0.cancel() }
    thumbnailUploadTasks.removeAll()
  }

  func clearAll() {
    logger.info("PostComposerViewModel: Clearing all composer state")
    isUpdatingText = true
    defer { isUpdatingText = false }
    invalidateDraftRestoration()
    cancelDebouncedWork()
    // Posted or discarded photos should not stay in memory until the next save.
    draftImageFiles.removeAll()
    unclaimedDraftImageFiles.removeAll()
    parentPost = nil
    replyTo = nil
    quotedPost = nil
    pendingParentPostURI = nil
    replyParentSource = .network
    restoredCircleReply = nil
    if unresolvedCircleAudience != nil {
      // The restored draft is gone; a new post starts with an audience the author can see and change.
      unresolvedCircleAudience = nil
      isReplyLockedToCircle = false
    }
    restoredInteractionSnapshot = nil
    
    poll = nil
    postText = ""
    richAttributedText = NSAttributedString()
    attributedPostText = AttributedString()
    mediaItems = []
    videoItem = nil
    pendingAudioURL = nil
    pendingAudioThreadEntryID = nil
    selectedGif = nil
    selectedLanguages = []
    selectedLabels = []
    outlineTags = []
    activeLinkFacets = []
    threadEntries = [ThreadEntry()]
    currentThreadIndex = 0
    isThreadMode = false
    detectedURLs = []
    urlCards = [:]
    selectedEmbedURL = nil
    urlsKeptForEmbed = []
    mentionSuggestions = []
    loadDefaultInteractionSettings()
    
    logger.debug("PostComposerViewModel: All state cleared")
  }
  
  func restoreDraftState(_ draft: PostComposerDraft, hydrateRemoteReferences: Bool = true) {
    logger.info("PostComposerViewModel: Restoring draft state - text length: \(draft.postText.count), media: \(draft.mediaItems.count), video: \(draft.videoItem != nil), gif: \(draft.selectedGif != nil)")
    isUpdatingText = true
    isDraftMode = true
    invalidateDraftRestoration()

    defer {
      isUpdatingText = false
      isDraftMode = false
      logger.debug("PostComposerViewModel: Draft restoration complete")
    }

    poll = draft.poll
    postText = draft.postText
    mediaItems = draft.mediaItems.map { $0.toMediaItemPlaceholder() }
    videoItem = draft.videoItem?.toMediaItemPlaceholder()
    pendingAudioURL = draft.pendingAudioURLString.flatMap(URL.init(string:))
    pendingAudioThreadEntryID = pendingAudioURL == nil ? nil : draft.pendingAudioThreadEntryID
    selectedGif = draft.selectedGif
    selectedLanguages = draft.selectedLanguages
    selectedLabels = draft.selectedLabels
    outlineTags = draft.outlineTags
    threadEntries = draft.threadEntries.enumerated().map { index, codableEntry in
      var entry = codableEntry.toThreadEntryPlaceholder()
      // Legacy drafts stored languages only at top-level; preserve them on entries that predate per-entry storage.
      if codableEntry.selectedLanguages == nil, !draft.selectedLanguages.isEmpty {
        entry.selectedLanguages = draft.selectedLanguages
      }
      if !draft.isThreadMode, index == 0, entry.outlineTags.isEmpty, !draft.outlineTags.isEmpty {
        entry.outlineTags = draft.outlineTags
        entry.hashtags = draft.outlineTags
      }
      return entry
    }
    if threadEntries.isEmpty { threadEntries = [ThreadEntry()] }
    draftImageFiles.removeAll()
    isThreadMode = draft.isThreadMode
    currentThreadIndex = min(max(0, draft.currentThreadIndex), threadEntries.count - 1)
    let activeEntry = threadEntries[currentThreadIndex]
    detectedURLs = activeEntry.detectedURLs
    urlCards = activeEntry.urlCards
    selectedEmbedURL = activeEntry.selectedEmbedURL
    urlsKeptForEmbed = activeEntry.urlsKeptForEmbed
    if !activeEntry.selectedLanguages.isEmpty {
      selectedLanguages = activeEntry.selectedLanguages
    }
    if !activeEntry.outlineTags.isEmpty {
      outlineTags = activeEntry.outlineTags
    }
    activeLinkFacets = activeEntry.linkFacets
    parentPost = nil
    replyTo = nil
    quotedPost = nil
    // A Circle reply saved during the Spaces alpha names its parent as `at://{did}/space/...`.
    pendingParentPostURI = draft.parentPostURI.map(LegacySpaceURI.normalized)
    restoreCircleDestination(from: draft)
    if threadEntries[0].draftQuotedPostURI == nil {
      threadEntries[0].draftQuotedPostURI = draft.quotedPostURI
      threadEntries[0].draftQuotedPostCID = draft.quotedPostCID
    }
    restoredInteractionSnapshot = nil
    if draft.hasDraftInteractionSettings == true || draft.draftThreadgateAllow != nil || draft.draftPostgateEmbeddingRules != nil {
      interactionSettings = Self.interactionSettings(fromDraft: draft)
      restoredInteractionSnapshot = DraftInteractionSnapshot(
        settings: interactionSettings,
        threadgateAllow: draft.draftThreadgateAllow,
        postgateEmbeddingRules: draft.draftPostgateEmbeddingRules
      )
    } else {
      loadDefaultInteractionSettings()
    }
    
      logger.debug("PostComposerViewModel: Draft state restored - isThreadMode: \(self.isThreadMode), threadEntries: \(self.threadEntries.count), currentIndex: \(self.currentThreadIndex)")

    #if os(iOS)
    let baseAttributes: [NSAttributedString.Key: Any] = [
      .font: AppUIFont.font(
        appState.fontManager,
        size: Typography.Size.body,
        weight: .regular,
        textStyle: .body
      )
    ]
    richAttributedText = RichTextFacetUtils.createAttributedString(
      from: postText,
      linkFacets: activeLinkFacets,
      baseAttributes: baseAttributes
    )
    #else
    richAttributedText = RichTextFacetUtils.createAttributedString(
      from: postText,
      linkFacets: activeLinkFacets,
      baseAttributes: [:]
    )
    #endif
    updatePostContent()

    // Retain strong refs before fetching display metadata, so autosave is lossless.
    if hydrateRemoteReferences {
      if let parentURI = pendingParentPostURI {
        startParentRestoration(parentURI)
      }
      for entry in threadEntries {
        if let quotedURI = entry.draftQuotedPostURI {
          quoteRestorationTasks[entry.id] = restorePostFromURI(quotedURI, entryID: entry.id)
        }
      }
    }

    // Hydrate restored image attachments off the main actor with bounded concurrency.
    startDraftMediaHydration()

    // If the restored draft contains a video URL but no thumbnail yet, generate it now
    if let restoredVideo = videoItem, restoredVideo.image == nil, restoredVideo.rawVideoURL != nil {
      logger.debug("PostComposerViewModel: Loading video thumbnail for restored draft")
      var loadingVideo = restoredVideo
      loadingVideo.isLoading = true
      videoItem = loadingVideo
      Task { await loadVideoThumbnail(for: loadingVideo) }
    }
    // Also preflight eligibility when restoring draft with a video
    if videoItem != nil {
      logger.debug("PostComposerViewModel: Checking video upload eligibility for restored draft")
      Task { await checkVideoUploadEligibility() }
    }
  }

  private struct DraftMediaHydrationTarget: Sendable {
    let id: UUID
    let url: URL
    let isGifConversion: Bool
    let hasVideoURL: Bool
  }

  /// Awaits any in-flight background draft media hydration started by `restoreDraftState`.
  func awaitDraftMediaHydration() async {
    await draftMediaHydrationTask?.value
  }

  private func ownsDraftMediaHydration(_ context: MediaLoadContext) -> Bool {
    guard
      context.generation == draftRestorationGeneration,
      context.accountDID == appState.userDID
    else { return false }
    if let expectedClaim = context.claim {
      guard expectedClaim == editingClaim else { return false }
    }
    return editingSession == nil || ownsEditingDraft
  }

  private func collectDraftMediaHydrationTargets() -> [DraftMediaHydrationTarget] {
    var seenIDs = Set<UUID>()
    var targets: [DraftMediaHydrationTarget] = []
    func collect(_ item: MediaItem) {
      guard let url = item.rawImageURL, seenIDs.insert(item.id).inserted else { return }
      targets.append(
        DraftMediaHydrationTarget(
          id: item.id,
          url: url,
          isGifConversion: item.isGifConversion,
          hasVideoURL: item.rawVideoURL != nil
        )
      )
    }
    for item in mediaItems { collect(item) }
    if let videoItem { collect(videoItem) }
    for entry in threadEntries {
      for item in entry.mediaItems { collect(item) }
      if let entryVideo = entry.videoItem { collect(entryVideo) }
    }
    return targets
  }

  private func beginDraftMediaHydrationLoads(
    for targets: [DraftMediaHydrationTarget]
  ) -> [UUID: MediaPreviewLoadAttempt] {
    var attemptsByID: [UUID: MediaPreviewLoadAttempt] = [:]
    attemptsByID.reserveCapacity(targets.count)
    for target in targets {
      attemptsByID[target.id] = mediaPreviewLoads.begin(for: target.id)
      draftMediaHydrationIDs.insert(target.id)
    }
    return attemptsByID
  }

  private func startDraftMediaHydration() {
    let hydrationTargets = collectDraftMediaHydrationTargets()
    guard !hydrationTargets.isEmpty else { return }
    let context = mediaLoadContext()
    let hydrationAttempts = beginDraftMediaHydrationLoads(for: hydrationTargets)

    let maxConcurrentHydrations = 4
    draftMediaHydrationTask = Task { @MainActor [weak self] in
      await withTaskGroup(of: (DraftMediaHydrationTarget, CodableMediaItem.HydratedImage?).self) { group in
        var nextIndex = 0
        func enqueueNext() {
          guard nextIndex < hydrationTargets.count else { return }
          let target = hydrationTargets[nextIndex]
          nextIndex += 1
          group.addTask {
            let hydrated = await CodableMediaItem.hydrateImage(
              from: target.url,
              isGifConversion: target.isGifConversion,
              hasVideoURL: target.hasVideoURL
            )
            return (target, hydrated)
          }
        }
        for _ in 0..<min(maxConcurrentHydrations, hydrationTargets.count) {
          enqueueNext()
        }
        for await (target, hydrated) in group {
          guard !Task.isCancelled, let self, self.ownsDraftMediaHydration(context) else {
            group.cancelAll()
            return
          }
          if let attempt = hydrationAttempts[target.id] {
            self.applyHydratedDraftMedia(
              target: target,
              attempt: attempt,
              hydrated: hydrated,
              context: context
            )
          }
          enqueueNext()
        }
      }
      if let self, self.draftRestorationGeneration == context.generation {
        self.draftMediaHydrationTask = nil
        self.draftMediaHydrationIDs.removeAll()
      }
    }
  }

  private func applyHydratedDraftMedia(
    target: DraftMediaHydrationTarget,
    attempt: MediaPreviewLoadAttempt,
    hydrated: CodableMediaItem.HydratedImage?,
    context: MediaLoadContext
  ) {
    draftMediaHydrationIDs.remove(target.id)
    guard
      mediaPreviewLoads.finish(attempt, for: target.id),
      ownsDraftMediaHydration(context)
    else { return }

    func update(_ item: inout MediaItem) -> Bool {
      guard item.id == target.id else { return false }
      // Never overwrite newer bytes if the attachment was replaced while hydrating.
      guard item.rawData == nil else {
        item.isLoading = false
        return false
      }
      if let hydrated {
        item.rawData = hydrated.data
        if let preview = hydrated.preview {
          item.applyPreview(preview)
        }
      }
      item.isLoading = false
      return hydrated != nil
    }

    var applied = false
    if let index = mediaItems.firstIndex(where: { $0.id == target.id }) {
      applied = update(&mediaItems[index]) || applied
    }
    if var currentVideo = videoItem, currentVideo.id == target.id {
      applied = update(&currentVideo) || applied
      videoItem = currentVideo
    }
    for entryIndex in threadEntries.indices {
      if let index = threadEntries[entryIndex].mediaItems.firstIndex(where: { $0.id == target.id }) {
        applied = update(&threadEntries[entryIndex].mediaItems[index]) || applied
      }
      if var entryVideo = threadEntries[entryIndex].videoItem, entryVideo.id == target.id {
        applied = update(&entryVideo) || applied
        threadEntries[entryIndex].videoItem = entryVideo
      }
    }

    if applied, let hydrated,
      target.url.isFileURL, target.url.lastPathComponent.hasPrefix("draft_image_")
    {
      draftImageFiles[target.id] = DraftImageFile(data: hydrated.data, urlString: target.url.absoluteString)
      LiveDraftMediaReferences.recordMutation()
    }
  }

  private func invalidateDraftRestoration() {
    draftRestorationGeneration = UUID()
    draftMediaHydrationTask?.cancel()
    draftMediaHydrationTask = nil
    for id in draftMediaHydrationIDs {
      mediaPreviewLoads.cancel(for: id)
    }
    draftMediaHydrationIDs.removeAll()
    for entry in pendingDraftImageWriteTasks.values {
      entry.task.cancel()
    }
    pendingDraftImageWriteTasks.removeAll()
    for entry in draftImageExistenceChecks.values {
      entry.task.cancel()
    }
    draftImageExistenceChecks.removeAll()
    parentRestoreFailed = false
    parentRestorationTask?.cancel()
    parentRestorationTask = nil
    circleConfirmationTask?.cancel()
    circleConfirmationTask = nil
    unconfirmedCircleDestination = nil
    circleGoneDuringSubmission = nil
    endCircleCapabilityWait()
    // Only this draft's wait ends; the probe it started still answers for the account.
    circleCapabilityRetryTask?.cancel()
    circleCapabilityRetryTask = nil
    parentRestoreAwaitsCircles = false
    quoteRestorationTasks.values.forEach { $0.cancel() }
    quoteRestorationTasks.removeAll()
    interactionDefaultsTask?.cancel()
    interactionDefaultsTask = nil
  }

  /// Rebuilds the audience a draft was saved for; a draft without one is Public. A Circle
  /// of another account, or one that no longer parses, is never replaced with Public:
  /// posting stays blocked until the author picks an audience.
  private func restoreCircleDestination(from draft: PostComposerDraft) {
    unresolvedCircleAudience = nil
    restoredCircleReply = nil
    replyParentSource = .network
    guard let saved = draft.circleDestination else {
      destination = .public
      isReplyLockedToCircle = false
      return
    }
    replyParentSource = .unreadable
    guard saved.accountDID == appState.userDID, let circle = saved.circle else {
      destination = .public
      // A reply into a Circle never becomes a public reply: its audience can be chosen
      // only after it is turned into a new post.
      isReplyLockedToCircle = draft.parentPostURI != nil
      unresolvedCircleAudience = UnresolvedCircleAudience(
        saved: saved,
        issue: saved.accountDID == appState.userDID ? .circleUnavailable(name: saved.name) : .otherAccount
      )
      return
    }
    destination = .circle(circle)
    isReplyLockedToCircle = draft.parentPostURI != nil
    replyParentSource = .circle(circle)
    if let reply = saved.reply, reply.parentURI == draft.parentPostURI {
      restoredCircleReply = reply
    }
    unconfirmedCircleDestination = saved
    confirmRestoredCircle()
  }

  /// Circles are not known yet for this account. Capability is checked at every launch
  /// and account switch, and a check that ends inconclusively leaves it unknown.
  private var circleCapabilityPending: Bool {
    appState.circleCapability == .unknown
  }

  /// Runs the restored Circle draft's checks that waited for Circles: the Circle is
  /// confirmed once they are available, and a reply's parent is read, or shown as
  /// unavailable, once their availability is known or a probe ends without an answer.
  func circleAvailabilityChanged() {
    confirmRestoredCircle()
    guard case .circle = replyParentSource, let uriString = pendingParentPostURI,
          parentPost == nil, parentRestorationTask == nil else { return }
    if parentRestoreFailed {
      // A reply shown unavailable only because Circles were unknown is read once they are known.
      guard parentRestoreAwaitsCircles, !circleCapabilityPending else { return }
    }
    startParentRestoration(uriString)
  }

  /// Checks that a restored Circle is still one of this account's Circles. One that is
  /// gone keeps the draft private and blocks posting until the author picks an audience.
  /// Nothing is read while Circles are unavailable; the check runs once they are.
  private func confirmRestoredCircle() {
    guard appState.circlesEnabled, circleConfirmationTask == nil,
          let saved = unconfirmedCircleDestination,
          case .circle(let circle) = destination,
          unresolvedCircleAudience == nil else { return }
    let service = circleService ?? appState.circleService
    let generation = draftRestorationGeneration
    let accountDID = appState.userDID
    circleConfirmationTask = Task { [weak self] in
      let listed: CircleSummary?
      do {
        listed = try await service.listedCircle(circle.uri)
      } catch {
        // A failed listing proves nothing; posting still goes only to this Circle. The
        // check runs again the next time Circles become available.
        guard !Task.isCancelled, let self, self.draftRestorationGeneration == generation else { return }
        self.circleConfirmationTask = nil
        return
      }
      guard !Task.isCancelled, let self,
            self.draftRestorationGeneration == generation,
            self.appState.userDID == accountDID,
            self.unresolvedCircleAudience == nil,
            self.destination == .circle(circle) else { return }
      self.circleConfirmationTask = nil
      self.unconfirmedCircleDestination = nil
      if let listed {
        // A post in flight keeps the destination it started with.
        if self.activeSubmission == nil { self.destination = .circle(listed) }
      } else {
        let gone = UnresolvedCircleAudience(saved: saved, issue: .circleUnavailable(name: circle.name))
        // A post in flight decides whether it applies; see endSubmission(published:).
        if self.activeSubmission == nil {
          self.unresolvedCircleAudience = gone
        } else {
          self.circleGoneDuringSubmission = gone
        }
      }
    }
  }

  private func startParentRestoration(_ uriString: String) {
    parentRestorationTask?.cancel()
    parentRestorationTask = nil
    parentRestoreAwaitsCircles = false
    switch replyParentSource {
    case .network:
      parentRestorationTask = restorePostFromURI(uriString, entryID: nil)
    case .circle(let circle):
      guard !circleCapabilityPending else {
        waitForCircleCapability()
        return
      }
      endCircleCapabilityWait()
      parentRestorationTask = restoreCircleParent(uriString, circle: circle)
    case .unreadable:
      break
    }
    parentRestoreFailed = parentRestorationTask == nil
  }

  /// A Circle reply's parent is read only once Circles are known. It shows as loading while
  /// a probe can still answer, and as unavailable, with Try Again, once a probe finished
  /// without an answer or the wait ran out.
  private func waitForCircleCapability() {
    if appState.circleCapabilityProbeState == .finished, circleCapabilityRetryTask == nil {
      showParentAwaitingCircles()
      return
    }
    parentRestoreFailed = false
    startCircleCapabilityWait()
  }

  private func startCircleCapabilityWait() {
    guard circleCapabilityWaitTask == nil else { return }
    let generation = draftRestorationGeneration
    let limit = circleCapabilityWaitLimit
    circleCapabilityWaitTask = Task { [weak self] in
      try? await Task.sleep(for: limit)
      guard !Task.isCancelled, let self, self.draftRestorationGeneration == generation else { return }
      self.circleCapabilityWaitTask = nil
      guard self.circleCapabilityPending, case .circle = self.replyParentSource,
            self.pendingParentPostURI != nil, self.parentPost == nil,
            self.parentRestorationTask == nil, !self.parentRestoreFailed else { return }
      self.showParentAwaitingCircles()
    }
  }

  private func endCircleCapabilityWait() {
    circleCapabilityWaitTask?.cancel()
    circleCapabilityWaitTask = nil
  }

  private func showParentAwaitingCircles() {
    endCircleCapabilityWait()
    parentRestoreFailed = true
    parentRestoreAwaitsCircles = true
  }

  /// Probes Circles again for a reply that waited for them, showing it as loading meanwhile.
  /// Its parent is read once they are known to be available.
  private func recheckCircleCapability() {
    guard circleCapabilityRetryTask == nil else { return }
    parentRestoreFailed = false
    parentRestoreAwaitsCircles = false
    startCircleCapabilityWait()
    let generation = draftRestorationGeneration
    let appState = appState
    circleCapabilityRetryTask = Task { [weak self] in
      // The probe runs on its own task, so leaving this draft never discards its answer.
      await Task { await appState.probeCircleCapabilities() }.value
      guard !Task.isCancelled, let self, self.draftRestorationGeneration == generation else { return }
      self.circleCapabilityRetryTask = nil
      self.circleAvailabilityChanged()
    }
  }

  /// Loads a restored Circle reply's parent through the Circle's own thread read.
  private func restoreCircleParent(_ uriString: String, circle: CircleSummary) -> Task<Void, Never>? {
    guard appState.circlesEnabled, let uri = try? ATProtocolURI(uriString: uriString) else { return nil }
    let service = circleService ?? appState.circleService
    let generation = draftRestorationGeneration
    let accountDID = appState.userDID
    let activeAccountDID = AppStateManager.shared.lifecycle.userDID
    guard activeAccountDID == nil || activeAccountDID == accountDID else { return nil }
    return Task { [weak self] in
      do {
        let page = try await service.getPostThread(uri: uri, space: circle.uri)
        let verified = await self?.verifiedRestoredCircleParent(page: page, uriString: uriString, circle: circle)
        guard !Task.isCancelled, let self,
              self.draftRestorationGeneration == generation,
              self.appState.userDID == accountDID,
              AppStateManager.shared.lifecycle.userDID == activeAccountDID,
              self.pendingParentPostURI == uriString else { return }
        guard let post = verified else {
          self.markParentRestoreFailed(uriString, entryID: nil)
          return
        }
        self.parentRestorationTask = nil
        self.parentPost = post
        self.replyTo = post
      } catch {
        guard !Task.isCancelled, let self, self.draftRestorationGeneration == generation else { return }
        self.logger.error("Failed to restore Circle reply parent: \(error.localizedDescription)")
        self.markParentRestoreFailed(uriString, entryID: nil)
      }
    }
  }

  private func loadDefaultInteractionSettings() {
    interactionDefaultsTask?.cancel()
    let preferences = appState.preferencesManager
    if let pref = preferences.cachedPostInteractionSettingsPref() {
      interactionSettings = Self.interactionSettings(from: pref)
      return
    }
    interactionSettings = PostInteractionSettingsState()
    let generation = draftRestorationGeneration
    let revision = interactionSettingsRevision
    let accountDID = appState.userDID
    let activeAccountDID = AppStateManager.shared.lifecycle.userDID
    interactionDefaultsTask = Task { [weak self] in
      guard let pref = try? await preferences.getPostInteractionSettingsPref(),
            !Task.isCancelled, let self,
            self.appState.userDID == accountDID,
            AppStateManager.shared.lifecycle.userDID == activeAccountDID,
            self.draftRestorationGeneration == generation,
            self.interactionSettingsRevision == revision,
            self.restoredInteractionSnapshot == nil else { return }
      self.interactionSettings = Self.interactionSettings(from: pref)
    }
  }

  /// Fetch display metadata without replacing a removed or superseded strong reference.
  private func restorePostFromURI(_ uriString: String, entryID: UUID?) -> Task<Void, Never>? {
    guard let client = appState.atProtoClient else { return nil }
    let generation = draftRestorationGeneration
    let accountDID = appState.userDID
    let activeAccountDID = AppStateManager.shared.lifecycle.userDID
    guard activeAccountDID == nil || activeAccountDID == accountDID else { return nil }
    return Task { [weak self] in
      do {
        let uri = try ATProtocolURI(uriString: uriString)
        let params = AppBskyFeedGetPosts.Parameters(uris: [uri])
        let (responseCode, response) = try await client.app.bsky.feed.getPosts(input: params)
        guard !Task.isCancelled, let self,
              self.draftRestorationGeneration == generation,
              self.appState.userDID == accountDID,
              AppStateManager.shared.lifecycle.userDID == activeAccountDID,
              self.appState.atProtoClient === client else { return }
        guard (200..<300).contains(responseCode),
              let post = response?.posts.first(where: { $0.uri.uriString() == uriString }) else {
          self.logger.error("Draft post unavailable - response code: \(responseCode)")
          self.markParentRestoreFailed(uriString, entryID: entryID)
          return
        }
        if let entryID {
          guard let index = self.threadEntries.firstIndex(where: { $0.id == entryID }),
                self.threadEntries[index].draftQuotedPostURI == uriString else { return }
          self.threadEntries[index].quotedPost = post
          // Keep the saved CID stable; hydration is only for display metadata.
          if self.threadEntries[index].draftQuotedPostCID.flatMap({ try? CID.parse($0) }) == nil {
            self.threadEntries[index].draftQuotedPostCID = post.cid.string
          }
          self.quoteRestorationTasks[entryID] = nil
          if index == self.currentThreadIndex {
            let wasUpdatingText = self.isUpdatingText
            self.isUpdatingText = true
            self.quotedPost = post
            self.isUpdatingText = wasUpdatingText
          }
        } else {
          guard self.pendingParentPostURI == uriString else { return }
          self.parentRestorationTask = nil
          self.parentPost = post
          self.replyTo = post
        }
      } catch {
        guard !Task.isCancelled, let self else { return }
        self.logger.error("Failed to restore draft post: \(error.localizedDescription)")
        guard self.draftRestorationGeneration == generation else { return }
        self.markParentRestoreFailed(uriString, entryID: entryID)
      }
    }
  }

  private func markParentRestoreFailed(_ uriString: String, entryID: UUID?) {
    guard entryID == nil, pendingParentPostURI == uriString, parentPost == nil else { return }
    parentRestorationTask = nil
    parentRestoreFailed = true
  }

  /// Tries again to load the original post of a restored reply draft. A Circle reply that
  /// waited for Circles probes them again first.
  func retryParentRestore() {
    guard let uriString = pendingParentPostURI, parentPost == nil else { return }
    if case .circle = replyParentSource, circleCapabilityPending {
      recheckCircleCapability()
      return
    }
    startParentRestoration(uriString)
  }

  /// A Circle reply whose audience must be chosen again can continue only as a new post:
  /// a reply into a Circle never becomes a public reply. One whose parent is unavailable
  /// offers this alongside Try Again instead.
  var offersNewPostForUnresolvedCircleReply: Bool {
    isReply && unresolvedCircleAudience != nil && !parentRestoreFailed && activeSubmission == nil
  }

  /// Turns a reply draft into a new top-level post: one whose original post is unavailable,
  /// or a Circle reply whose audience must be chosen again. The parent and every saved
  /// thread reference are dropped, so a Public audience chosen next posts no Circle reply.
  func detachUnavailableParent() {
    guard activeSubmission == nil, isReply,
          parentPost == nil || unresolvedCircleAudience != nil else { return }
    parentRestorationTask?.cancel()
    parentRestorationTask = nil
    parentPost = nil
    replyTo = nil
    pendingParentPostURI = nil
    parentRestoreFailed = false
    parentRestoreAwaitsCircles = false
    endCircleCapabilityWait()
    replyParentSource = .network
    restoredCircleReply = nil
    if let unresolved = unresolvedCircleAudience {
      var saved = unresolved.saved
      saved.reply = nil
      unresolvedCircleAudience = UnresolvedCircleAudience(saved: saved, issue: unresolved.issue)
    }
    // No longer a reply, so its audience can be chosen again. A Circle stays selected.
    isReplyLockedToCircle = false
    saveDraftIfNeeded()
  }

  isolated deinit {
    if let editingClaim {
      _ = editingSession?.unregisterLiveDraftProvider(editorID: editingPresentationID, claim: editingClaim)
      _ = editingSession?.releaseEditor(editingPresentationID, claim: editingClaim)
    }
    draftMediaHydrationTask?.cancel()
    draftMediaHydrationTask = nil
    for entry in pendingDraftImageWriteTasks.values {
      entry.task.cancel()
    }
    pendingDraftImageWriteTasks.removeAll()
    for entry in draftImageExistenceChecks.values {
      entry.task.cancel()
    }
    draftImageExistenceChecks.removeAll()
    parentRestorationTask?.cancel()
    circleConfirmationTask?.cancel()
    circleCapabilityWaitTask?.cancel()
    circleCapabilityRetryTask?.cancel()
    quoteRestorationTasks.values.forEach { $0.cancel() }
    interactionDefaultsTask?.cancel()
    parentRestorationTask = nil
    quoteRestorationTasks.removeAll()
    interactionDefaultsTask = nil
    cancelDebouncedWork()
  }

  // MARK: - Post Interaction Settings Helper (G40)

  /// A quote can be published from its strong reference even if its preview is unavailable.
  func postingQuoteReference(for entry: ThreadEntry? = nil) -> ComAtprotoRepoStrongRef? {
    let source = entry ?? (threadEntries.indices.contains(currentThreadIndex) ? threadEntries[currentThreadIndex] : nil)
    if let uriString = source?.draftQuotedPostURI,
       let cidString = source?.draftQuotedPostCID,
       let uri = try? ATProtocolURI(uriString: uriString),
       let cid = try? CIDString(cidString: cidString) {
      return .init(uri: uri, cid: cid)
    }
    let post = entry == nil ? quotedPost : entry?.quotedPost
    return post.map { .init(uri: $0.uri, cid: $0.cid) }
  }

  var draftReferenceLoadingReason: PostComposerSubmitValidationState.Reason? {
    if let unresolvedCircleAudience { return .circleAudienceUnresolved(unresolvedCircleAudience.issue) }
    if pendingAudioURL != nil { return .pendingAudio }
    if pendingParentPostURI != nil && parentPost == nil { return parentRestoreFailed ? .replyUnavailable : .replyLoading }
    let entries = isThreadMode ? threadEntries : Array(threadEntries.prefix(1))
    if entries.contains(where: { $0.draftQuotedPostURI != nil && postingQuoteReference(for: $0) == nil }) {
      return .quoteLoading
    }
    return nil
  }

  var isReply: Bool {
    parentPost != nil || pendingParentPostURI != nil
  }

  func ensureDraftReferencesReadyForPosting() throws {
    guard let reason = draftReferenceLoadingReason else { return }
    let validation = PostComposerSubmitValidationState(canSubmit: false, reason: reason)
    throw NSError(domain: "PostError", code: 0, userInfo: [
      NSLocalizedDescriptionKey: validation.message
        ?? String(localized: "The saved post must load before posting.", comment: "Error when parent or quoted post referenced by a draft has not loaded yet")
    ])
  }

  private func effectiveDraftInteractionRules() -> (
    threadgate: [AppBskyDraftDefs.DraftThreadgateAllowUnion]?,
    postgate: [AppBskyDraftDefs.DraftPostgateEmbeddingRulesUnion]?
  ) {
    let current = Self.draftInteractionRules(from: interactionSettings)
    guard let restored = restoredInteractionSnapshot else { return current }
    // Preserve unsupported rules, and nil versus [], until that control is edited.
    return (
      restored.settings.threadgate == interactionSettings.threadgate ? restored.threadgateAllow : current.threadgate,
      restored.settings.allowQuotes == interactionSettings.allowQuotes ? restored.postgateEmbeddingRules : current.postgate
    )
  }

  func postingThreadgateRules() -> [AppBskyFeedThreadgate.AppBskyFeedThreadgateAllowUnion]? {
    // Bluesky only honors reply settings on the thread's root post.
    guard !isReply else { return nil }
    return effectiveDraftInteractionRules().threadgate?.map { rule in
      switch rule {
      case .appBskyFeedThreadgateMentionRule(let value): return .appBskyFeedThreadgateMentionRule(value)
      case .appBskyFeedThreadgateFollowerRule(let value): return .appBskyFeedThreadgateFollowerRule(value)
      case .appBskyFeedThreadgateFollowingRule(let value): return .appBskyFeedThreadgateFollowingRule(value)
      case .appBskyFeedThreadgateListRule(let value): return .appBskyFeedThreadgateListRule(value)
      case .unexpected(let value): return .unexpected(value)
      }
    }
  }

  func postingPostgateRules() -> [AppBskyFeedPostgate.AppBskyFeedPostgateEmbeddingRulesUnion]? {
    effectiveDraftInteractionRules().postgate?.map { rule in
      switch rule {
      case .appBskyFeedPostgateDisableRule(let value): return .appBskyFeedPostgateDisableRule(value)
      case .unexpected(let value): return .unexpected(value)
      }
    }
  }

  private static func draftInteractionRules(from settings: PostInteractionSettingsState) -> (
    threadgate: [AppBskyDraftDefs.DraftThreadgateAllowUnion]?,
    postgate: [AppBskyDraftDefs.DraftPostgateEmbeddingRulesUnion]?
  ) {
    let threadgate = settings.toThreadgateAllowRules()?.map { rule -> AppBskyDraftDefs.DraftThreadgateAllowUnion in
      switch rule {
      case .appBskyFeedThreadgateMentionRule(let value): return .appBskyFeedThreadgateMentionRule(value)
      case .appBskyFeedThreadgateFollowerRule(let value): return .appBskyFeedThreadgateFollowerRule(value)
      case .appBskyFeedThreadgateFollowingRule(let value): return .appBskyFeedThreadgateFollowingRule(value)
      case .appBskyFeedThreadgateListRule(let value): return .appBskyFeedThreadgateListRule(value)
      case .unexpected(let value): return .unexpected(value)
      }
    }
    let postgate = settings.toPostgateEmbeddingRules()?.map { rule -> AppBskyDraftDefs.DraftPostgateEmbeddingRulesUnion in
      switch rule {
      case .appBskyFeedPostgateDisableRule(let value): return .appBskyFeedPostgateDisableRule(value)
      case .unexpected(let value): return .unexpected(value)
      }
    }
    return (threadgate, postgate)
  }

  static func interactionSettings(fromDraft draft: PostComposerDraft) -> PostInteractionSettingsState {
    let threadgate = draft.draftThreadgateAllow?.map { rule -> AppBskyActorDefs.PostInteractionSettingsPrefThreadgateAllowRulesUnion in
      switch rule {
      case .appBskyFeedThreadgateMentionRule(let value): return .appBskyFeedThreadgateMentionRule(value)
      case .appBskyFeedThreadgateFollowerRule(let value): return .appBskyFeedThreadgateFollowerRule(value)
      case .appBskyFeedThreadgateFollowingRule(let value): return .appBskyFeedThreadgateFollowingRule(value)
      case .appBskyFeedThreadgateListRule(let value): return .appBskyFeedThreadgateListRule(value)
      case .unexpected(let value): return .unexpected(value)
      }
    }
    let postgate = draft.draftPostgateEmbeddingRules?.map { rule -> AppBskyActorDefs.PostInteractionSettingsPrefPostgateEmbeddingRulesUnion in
      switch rule {
      case .appBskyFeedPostgateDisableRule(let value): return .appBskyFeedPostgateDisableRule(value)
      case .unexpected(let value): return .unexpected(value)
      }
    }
    return interactionSettings(from: .init(threadgateAllowRules: threadgate, postgateEmbeddingRules: postgate))
  }

  static func interactionSettings(from pref: AppBskyActorDefs.PostInteractionSettingsPref?) -> PostInteractionSettingsState {
    guard let pref = pref else {
      return PostInteractionSettingsState()
    }
    
    var threadgate = ThreadgateSettings()
    if let rules = pref.threadgateAllowRules {
      if rules.isEmpty {
        threadgate.allowEverybody = false
        threadgate.allowNobody = true
        threadgate.allowMentioned = false
        threadgate.allowFollowing = false
        threadgate.allowFollowers = false
        threadgate.allowLists = false
        threadgate.selectedLists = []
      } else {
        threadgate.allowEverybody = false
        threadgate.allowNobody = false
        var allowMentioned = false
        var allowFollowing = false
        var allowFollowers = false
        var allowLists = false
        var selectedLists: [String] = []
        
        for rule in rules {
          switch rule {
          case .appBskyFeedThreadgateMentionRule:
            allowMentioned = true
          case .appBskyFeedThreadgateFollowingRule:
            allowFollowing = true
          case .appBskyFeedThreadgateFollowerRule:
            allowFollowers = true
          case .appBskyFeedThreadgateListRule(let listRule):
            allowLists = true
            selectedLists.append(listRule.list.uriString())
          case .unexpected:
            break
          }
        }
        threadgate.allowMentioned = allowMentioned
        threadgate.allowFollowing = allowFollowing
        threadgate.allowFollowers = allowFollowers
        threadgate.allowLists = allowLists
        threadgate.selectedLists = selectedLists
      }
    } else {
      threadgate.allowEverybody = true
    }
    
    var allowQuotes = true
    if let postgateRules = pref.postgateEmbeddingRules,
       postgateRules.contains(where: {
         if case .appBskyFeedPostgateDisableRule = $0 { return true }
         return false
       }) {
      allowQuotes = false
    }
    
    return PostInteractionSettingsState(threadgate: threadgate, allowQuotes: allowQuotes)
  }
  
  // MARK: - Media Item Model
  
  struct MediaItem: Identifiable {
    let id: UUID
    var pickerItem: PhotosPickerItem?
    /// `Image` is not Equatable, so every assignment advances `previewRevision`, which `==`
    /// compares. SwiftUI and Observation then see a decoded or edited preview as a change.
    var image: Image? { didSet { previewRevision &+= 1 } }
    private(set) var previewRevision: UInt64 = 0
    var isLoading: Bool = true
    var altText: String = ""
    var aspectRatio: CGSize?
    /// Compared by revision rather than by bytes, so a diff never compares megabytes.
    var rawData: Data? { didSet { rawDataRevision &+= 1 } }
    private(set) var rawDataRevision: UInt64 = 0
    var rawImageURL: URL?
    var videoData: Data? { didSet { videoDataRevision &+= 1 } }
    private(set) var videoDataRevision: UInt64 = 0
    var rawVideoURL: URL?
    var rawVideoAsset: AVAsset?
    var isAudioVisualizerVideo: Bool = false
    var isGifConversion: Bool = false
    var caption: VideoCaption? = nil

    var canRetryLoading: Bool {
      rawData != nil || pickerItem != nil || rawImageURL != nil || rawVideoURL != nil
    }
    
    init(pickerItem: PhotosPickerItem) {
      self.id = UUID()
      self.pickerItem = pickerItem
    }
    
    init(id: UUID = UUID()) {
      self.id = id
      self.pickerItem = nil
    }
    
    init(url: URL, isAudioVisualizerVideo: Bool = false) {
      self.id = UUID()
      self.pickerItem = nil
      self.rawVideoURL = url
      self.isAudioVisualizerVideo = isAudioVisualizerVideo
      self.rawVideoAsset = AVURLAsset(url: url)
    }
  }
}

// MARK: - Draft Media Held in Memory

extension PostComposerViewModel: DraftMediaReferenceHolder {
  /// An editor whose composition has ended can no longer save, reopen or hand off what it
  /// shows, so only an editor of a current composition (or one with no editing session) names
  /// files. Cancellation is ignored here: a cleanup may run in a cancelled load task.
  var heldDraftMediaURLStrings: [String] {
    var isCurrent = true
    if let editingSession {
      isCurrent = editingClaim.map { editingSession.isCurrent($0) } ?? false
    }
    guard isCurrent || !unclaimedDraftImageFiles.isEmpty else { return [] }
    var items = mediaItems + [videoItem].compactMap { $0 }
    for entry in threadEntries {
      items += entry.mediaItems + [entry.videoItem].compactMap { $0 }
    }
    var urls = draftImageFiles.values.map(\.urlString) + Array(unclaimedDraftImageFiles)
    urls += items.flatMap { [$0.rawImageURL?.absoluteString, $0.rawVideoURL?.absoluteString].compactMap { $0 } }
    urls += [pendingAudioURL?.absoluteString].compactMap { $0 }
    for draft in [serializedEditingDraft, submissionRecoveryDraft].compactMap({ $0 }) {
      urls += draft.referencedFileURLStrings
    }
    return urls
  }
}

// MARK: - MediaItem Hashable Conformance

extension PostComposerViewModel.MediaItem: Hashable {
    /// Compares everything an attachment tile, a draft or an upload reads. With an id-only `==`,
    /// SwiftUI took a decoded photo for the placeholder it had already drawn and kept the
    /// spinner, and @Observable skipped notifying when such an attachment was assigned.
    /// `hash(into:)` stays id-only, which `==` still implies.
    static func == (lhs: PostComposerViewModel.MediaItem, rhs: PostComposerViewModel.MediaItem) -> Bool {
        lhs.id == rhs.id
            && lhs.previewRevision == rhs.previewRevision
            && lhs.isLoading == rhs.isLoading
            && lhs.altText == rhs.altText
            && lhs.aspectRatio == rhs.aspectRatio
            && lhs.rawDataRevision == rhs.rawDataRevision
            && lhs.rawImageURL == rhs.rawImageURL
            && lhs.videoDataRevision == rhs.videoDataRevision
            && lhs.rawVideoURL == rhs.rawVideoURL
            && lhs.rawVideoAsset === rhs.rawVideoAsset
            && lhs.isAudioVisualizerVideo == rhs.isAudioVisualizerVideo
            && lhs.isGifConversion == rhs.isGifConversion
            && lhs.caption == rhs.caption
            && lhs.pickerItem == rhs.pickerItem
    }
    
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

  // MARK: - Media Source Tracking
  
// periphery:ignore - still referenced by the composer media-source tracking helpers.
  enum MediaSource {
    case photoPicker(String)
    case pastedImage(Data)
    case gifConversion(String)
    case genmojiConversion(Data)
  }
