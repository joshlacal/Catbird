import CatbirdMLSCore
#if os(iOS)
import NukeUI
import Observation
import os
import SwiftUI
import UIKit
#if DEBUG
import Petrel
#endif

final class ChatCollectionViewController<DataSource: UnifiedChatDataSource>: UIViewController,
  UICollectionViewDelegateFlowLayout,
  UICollectionViewDataSourcePrefetching {
  typealias Message = DataSource.Message

  // MARK: - Types

  private enum Section: Int, CaseIterable {
    case messages
  }

  /// Wrapper for typing indicator avatar URL to avoid UIKit's NSNull crash
  /// when using Optional types with CellRegistration.
  private struct TypingAvatarItem: Hashable {
    let avatarURL: URL?
  }

  private enum Item: Hashable {
    case message(id: String)
    case timeSeparator(messageID: String, date: Date)
    case typingIndicator(TypingAvatarItem)
    case historyBoundary(id: String, text: String)

    func hash(into hasher: inout Hasher) {
      switch self {
      case .message(let id):
        hasher.combine(0)
        hasher.combine(id)
      case .timeSeparator(let messageID, _):
        hasher.combine(1)
        hasher.combine(messageID)
      case .typingIndicator:
        hasher.combine(2)
      case .historyBoundary(let id, _):
        hasher.combine(3)
        hasher.combine(id)
      }
    }

    static func == (lhs: Item, rhs: Item) -> Bool {
      switch (lhs, rhs) {
      case (.message(let a), .message(let b)): return a == b
      case (.timeSeparator(let a, let dateA), .timeSeparator(let b, let dateB)):
        return a == b && dateA == dateB
      case (.typingIndicator, .typingIndicator): return true
      case (.historyBoundary(let a, _), .historyBoundary(let b, _)): return a == b
      default: return false
      }
    }
  }

  // MARK: - Properties

  private(set) var collectionView: UICollectionView!
  private var diffableDataSource: UICollectionViewDiffableDataSource<Section, Item>!

  /// Message item IDs already shown at least once — used to detect genuinely
  /// new (appended) messages for the one-shot entrance animation.
  private var knownMessageItemIDs: Set<String> = []
  /// Message item IDs whose cells should play the entrance animation on next
  /// display. One-shot; consumed in `willDisplay`.
  private var entranceAnimationIDs: Set<String> = []
  /// True while a live update is applied and laid out without animation, so
  /// `willDisplay` hands new rows to the row-motion pass instead of animating.
  private var isCollectingRowMotion = false
  private var rowMotionEnteringItems: Set<Item> = []
  /// Rows' screen positions captured when a hosted row reported a late size
  /// change; animated after the collection view's next layout pass.
  private var pendingResizeMotion: ChatTranscriptRowMotion<Item>?
  private var pendingResizeMotionTime: CFTimeInterval = 0
  /// Start-of-day for each message timestamp, so date separators are not
  /// recomputed through Calendar on every update.
  private var dayStartCache = ChatDayStartCache()

    private var navigationPath: Binding<CatbirdNavigationPath>
  let dataSource: DataSource
  private weak var appState: AppState?
  private var sceneContext: SceneNavigationContext

  private var observationTask: Task<Void, Never>?
  private var themeObserver: UIKitStateObserver<ThemeManager>?
  private let embedPrefetchAdmission = ChatEmbedPrefetchAdmission()
  private var embedPrefetchTasks: [String: (id: UUID, task: Task<Void, Never>)] = [:]
  private var lastMessageSignaturesByID: [String: String] = [:]
  /// Separators, run positions and status-line owner for the current messages.
  private var transcriptPlan = ChatTranscriptPlan.empty
  /// The one message whose exact time is showing under its bubble, if any.
  private let timeReveal = ChatTimeRevealModel()
  private let menuLift = ChatMessageMenuLift()
  /// The lifted bubble's snapshot, reused for the dismissal preview because the
  /// bubble itself is hidden while its menu is open.
  private var menuPreviewSnapshot: (identity: ChatMessageMenuIdentity, view: UIView)?
    // periphery:ignore - holds the tap handler alive; it is never read back.
  private var backgroundTap: ChatTranscriptBackgroundTap?
  private let swipeToReply = ChatSwipeToReplyController()
  private var lastSnapshotItems: [Item] = []
  private var lastOldestMessageID: String?
  private var lastMessageCount: Int = 0
  private var isAtBottom = true
  /// Marks the conversation read only while it is on screen, at the bottom and
  /// active (ChatReadGate); see ChatCollectionViewController+ReadState.
  lazy var readTracker = makeReadTracker()
  var isTranscriptOnScreen = false
  var lastNewestMessageID: String?
  /// Tight threshold for treating the transcript as bottom-locked.
  let bottomLockThreshold: CGFloat = 24
  private var isLoadingOlderMessages = false
  
  // Callbacks for message actions
  var onMessageLongPress: ((Message) -> Void)?
  var onReactionTapped: ((String, String) -> Void)? // (messageID, emoji)
  var onRequestEmojiPicker: ((String) -> Void)?
  var onRetryMessage: ((String) -> Void)? // (messageID) retry a failed send (WS-6.5)
  var onEditMessage: ((Message) -> Void)?
  var onUnsendMessage: ((Message) -> Void)?
  var onReply: ((Message) -> Void)?
  var onDeleteMessage: ((Message) -> Void)?
  var onReportMessage: ((Message) -> Void)?
  var onRestoreFromBackup: (() -> Void)?
  private(set) var hasPerformedInitialScroll = false
  private var lastScrollToBottomTrigger: Int = 0
  /// Extra top clearance reserved below the navigation bar for a hanging chat header.
  private var transcriptTopOverhangInset: CGFloat = 0
  /// Height reserved by the SwiftUI footer overlay (Bluesky composer).
  private var transcriptBottomInset: CGFloat = 0
  /// Height reserved by the inline composer or state bar, 0 without one.
  private var composerInset: CGFloat = 0

  private let newMessagesPillButton: UIButton = {
    var config = UIButton.Configuration.filled()
    config.cornerStyle = .capsule
    config.baseBackgroundColor = .secondarySystemGroupedBackground
    config.baseForegroundColor = .label
    config.image = UIImage(systemName: "chevron.down")
    config.imagePlacement = .trailing
      config.imagePadding = Space.sm
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(scale: .small)
      config.contentInsets = NSDirectionalEdgeInsets(
        top: Space.sm, leading: Space.lg, bottom: Space.sm, trailing: Space.lg)

    let newMessagesTitle = String(localized: "New messages", comment: "Floating pill button in chat to jump down to new messages")
      config.title = newMessagesTitle
      config.titleLineBreakMode = .byWordWrapping
      config.titleAlignment = .center

    let button = UIButton(configuration: config)
    button.translatesAutoresizingMaskIntoConstraints = false
    button.accessibilityLabel = newMessagesTitle
    button.accessibilityHint = String(localized: "Jump to latest messages", comment: "Accessibility hint for the new messages pill button")
    button.layer.shadowOpacity = 0.12
    button.layer.shadowRadius = 8
    button.layer.shadowOffset = CGSize(width: 0, height: 2)
    button.alpha = 0
    button.isHidden = true
    return button
  }()

  private var pillBottomConstraint: NSLayoutConstraint?
    weak var placeholderView: ChatTranscriptPlaceholderView?

  // MARK: - Inline Composer

  /// Mounts the composer or state bar; created with the view.
  private var composerHost: ChatComposerHost?
  /// Hands the keyboard this chat's recent messages for reply suggestions.
  private let smartReply = ChatSmartReplyCoordinator()
  /// Top edge of the mounted composer or state bar, for the new-messages pill.
  private var composerTopAnchor: NSLayoutYAxisAnchor?
  private var lastComposerLayoutWidth: CGFloat = 0

  private weak var reactionDetailsController: UIViewController?
  private weak var imageViewerController: UIViewController?
  private weak var navigationScrollOwner: UIViewController?
    private weak var composerEdgeInteractionView: UIView?
  #if DEBUG
  private let fixtureRecordStore = ChatPresentationFixtureRecordStore()
  private(set) var fixtureNativeContextMenuRequestCount = 0
  private(set) var fixtureNativeContextMenuAttemptCount = 0
  private(set) var fixtureNativeContextMenuLastStatus = "not-requested"
  #endif
  private var messageMenuAccountID: String?
  private var messageMenuGeneration = UUID()
  private var messageMenuAnchors: [String: ChatMessageContextMenuAnchorReference] = [:]
  private var activeMessageMenuIdentity: ChatMessageMenuIdentity?
  private var pendingMessageMenuAction: (action: ChatMessageMenuAction, identity: ChatMessageMenuIdentity)?
  private weak var messageActionsController: UIAlertController?

  // MARK: - Initialization

  init(
      dataSource: DataSource,
      navigationPath: Binding<CatbirdNavigationPath>,
      appState: AppState,
      sceneContext: SceneNavigationContext
    ) {
    self.dataSource = dataSource
    self.navigationPath = navigationPath
    self.appState = appState
    self.messageMenuAccountID = appState.userDID
    self.sceneContext = sceneContext
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  isolated deinit {
    observationTask?.cancel()
    themeObserver?.stopObserving()
    for request in embedPrefetchTasks.values { request.task.cancel() }
    NotificationCenter.default.removeObserver(self)
  }

  // MARK: - Lifecycle

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
      view.keyboardLayoutGuide.usesBottomSafeArea = true
    setupCollectionView()
    setupDataSource()
    (collectionView.collectionViewLayout as? ChatAnchoredLayout)?.measuredItemKey = { [weak self] indexPath in
      self?.diffableDataSource.itemIdentifier(for: indexPath).map(AnyHashable.init)
    }
    bindThemeObserver()
    setupObservation()
    setupNewMessagesPill()
    applyVerticalInsets()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyVerticalInsets()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // The composer's frame is resolved now, inside whatever animation moved it
    // (keyboard, interactive dismissal, composer growth), so the transcript's
    // inset follows in the same frames. Read here rather than in
    // viewWillLayoutSubviews, where the frame would still be the previous one.
    applyVerticalInsets()
    // A resized window re-wraps the composer's text; re-measure its height.
    guard abs(view.bounds.width - lastComposerLayoutWidth) > 0.5 else { return }
    lastComposerLayoutWidth = view.bounds.width
    composerHost?.containerDidLayout()
  }
  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if observationTask == nil {
      hasPerformedInitialScroll = false
      collectionView.alpha = 0
      setupObservation()
    }
    // Open optional embed prefetch as the screen starts to appear, so the
    // newest shared posts can resolve before the first reveal.
    embedPrefetchAdmission.update(
      isVisible: true, cancel: cancelEmbedPrefetch, warm: warmNewestEmbeds
    )
    Task { await dataSource.loadMessages() }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    isTranscriptOnScreen = true
    applyVerticalInsets()
    transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in
      self?.applyVerticalInsets()
    }
    refreshReadState()
    connectNavigationScrolling()
    swipeToReply.yieldNavigationGestures(of: navigationController)
    embedPrefetchAdmission.update(
      isVisible: true, cancel: cancelEmbedPrefetch, warm: warmNewestEmbeds
    )
      refreshSmartReply()
  }

  override func didMove(toParent parent: UIViewController?) {
    super.didMove(toParent: parent)
    if parent != nil, isViewLoaded {
      connectNavigationScrolling()
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    swipeToReply.cancel()
    isTranscriptOnScreen = false
    refreshReadState()
    embedPrefetchAdmission.update(
      isVisible: false, cancel: cancelEmbedPrefetch, warm: warmNewestEmbeds
    )
    super.viewWillDisappear(animated)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
      smartReply.detach()
    disconnectNavigationScrolling()
    // Only tear down observation when truly leaving the screen (popped from nav stack),
    // not when a sheet or full-screen cover is presented over this view controller.
    // Cancelling here caused incoming websocket messages to be silently dropped from the
    // UI because the snapshot was never updated while observation was inactive.
    if isMovingFromParent || isBeingDismissed {
      dismissMessageMenus()
      observationTask?.cancel()
      observationTask = nil
    }
  }

  func dismantle() {
      smartReply.detach()
    disconnectNavigationScrolling()
    dismissMessageMenus()
    observationTask?.cancel()
    observationTask = nil
    themeObserver?.stopObserving()
    themeObserver = nil
  }

  private func bindThemeObserver() {
    themeObserver?.stopObserving()
    themeObserver = nil
    guard let themeManager = appState?.themeManager else { return }
    themeObserver = UIKitStateObserver(observing: themeManager) { [weak self] _ in
      self?.handleLiveAppearanceChange()
    }
  }

    private var resolvedTheme: CatbirdThemeColors {
      CatbirdThemeColors.resolve(
        themeManager: appState?.themeManager,
        colorScheme: ColorScheme(traitCollection.userInterfaceStyle) ?? .light,
        contrast: ColorSchemeContrast(traitCollection.accessibilityContrast) ?? .standard
      )
    }

    private func applyNewMessagesPillTheme() {
      let theme = resolvedTheme
      if theme.isTrueBlack {
        newMessagesPillButton.layer.shadowOpacity = 0
        newMessagesPillButton.layer.shadowColor = UIColor.clear.cgColor
      } else {
        newMessagesPillButton.layer.shadowOpacity = 1
        newMessagesPillButton.layer.shadowColor = UIColor(theme.shadowColor()).cgColor
      }
    }

  private func handleLiveAppearanceChange() {
    guard isViewLoaded, diffableDataSource != nil else { return }
      applyNewMessagesPillTheme()
    var snapshot = diffableDataSource.snapshot()
    let items = snapshot.itemIdentifiers
    guard !items.isEmpty else { return }
    snapshot.reconfigureItems(items)
    diffableDataSource.apply(snapshot, animatingDifferences: false)
  }

  private func connectNavigationScrolling() {
    guard let collectionView else { return }
      setShellContentScrollView(collectionView, for: .all)

      // Register the transcript on the enclosing navigation child (when wrapped)
      // so the navigation bar tracks scroll position and renders iOS 26 edge effects smoothly.
    var owner: UIViewController = self
    while let parent = owner.parent, !(parent is UINavigationController) {
      owner = parent
    }
    guard owner.parent is UINavigationController else { return }
    if navigationScrollOwner !== owner {
      disconnectNavigationScrolling()
      navigationScrollOwner = owner
    }
      owner.setContentScrollView(collectionView, for: .all)
  }

  private func disconnectNavigationScrolling() {
    guard let owner = navigationScrollOwner, let collectionView else { return }
    let topScrollView = owner.contentScrollView(for: .top)
    let bottomScrollView = owner.contentScrollView(for: .bottom)
    if topScrollView === collectionView || bottomScrollView === collectionView {
      owner.setContentScrollView(nil, for: .all)
      if let topScrollView, topScrollView !== collectionView {
        owner.setContentScrollView(topScrollView, for: .top)
      }
      if let bottomScrollView, bottomScrollView !== collectionView {
        owner.setContentScrollView(bottomScrollView, for: .bottom)
      }
    }
    navigationScrollOwner = nil
  }

  // MARK: - Setup

  private func setupCollectionView() {
    let transcript = ChatTranscriptCollectionView(frame: view.bounds, collectionViewLayout: createLayout())
    transcript.onDidLayout = { [weak self] in self?.collectionViewDidLayout() }
    collectionView = transcript
    collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    collectionView.backgroundColor = .clear
    collectionView.delegate = self
    collectionView.prefetchDataSource = self
    collectionView.keyboardDismissMode = .interactive
    collectionView.bounces = true
    collectionView.alwaysBounceVertical = true
    collectionView.showsVerticalScrollIndicator = true
    if #available(iOS 26.0, *) {
      collectionView.topEdgeEffect.style = .soft
      collectionView.bottomEdgeEffect.style = .soft
    }

    // Keep the collection view in a normal (unflipped) coordinate space.
    // We preserve scroll position when prepending older messages by adjusting contentOffset.
    collectionView.scrollsToTop = true

    // Hide until initial snapshot is applied and scrolled to bottom to prevent
    // the user seeing messages appear from the top and then jump down.
    collectionView.alpha = 0

    collectionView.registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self
    ]) { [weak self] (_: UICollectionView, _: UITraitCollection) in
      self?.handleLiveAppearanceChange()
    }

    view.addSubview(collectionView)
      setShellContentScrollView(collectionView, for: .all)

    let backgroundTap = ChatTranscriptBackgroundTap { [weak self] point, view in
      self?.transcriptTapped(at: point, in: view)
    }
    backgroundTap.attach(to: collectionView)
    self.backgroundTap = backgroundTap

    swipeToReply.resolveTarget = { [weak self] point in self?.swipeReplyTarget(at: point) }
    swipeToReply.onReply = { [weak self] messageID in
      guard let self, let message = self.dataSource.message(for: messageID) else { return }
      self.onReply?(message)
    }
    swipeToReply.attach(to: collectionView)
  }

  /// A bubble under `point` that may be swiped to reply: a real message that
  /// can be named in a reply, in a chat that supports replies, with no menu
  /// open. Only the bubble (plus slop) starts a swipe, not the whole row.
  private func swipeReplyTarget(at point: CGPoint) -> ChatSwipeToReplyController.Target? {
    guard onReply != nil, activeMessageMenuIdentity == nil,
          let indexPath = collectionView.indexPathForItem(at: point),
          case .message(let messageID)? = diffableDataSource.itemIdentifier(for: indexPath),
          let message = dataSource.message(for: messageID),
          message.canReply, !message.isTombstone, !message.isSystemMessage,
          let anchor = menuAnchor(messageID: messageID),
          ChatSwipeReplyRule.startsOnBubble(
            point: anchor.cell.contentView.convert(point, from: collectionView),
            bubbleFrame: anchor.rect
          ) else { return nil }
    return .init(messageID: messageID, cell: anchor.cell, isOutgoing: message.isFromCurrentUser, bubbleFrame: anchor.rect)
  }

  /// Reactions from the menu, a chip or a double-tap: one soft tick, then the data source.
  private func applyReaction(messageID: String, emoji: String, toggle: Bool) {
    PlatformHaptics.soft()
    if toggle {
      dataSource.toggleReaction(messageID: messageID, emoji: emoji)
    } else {
      dataSource.addReaction(messageID: messageID, emoji: emoji)
    }
    onReactionTapped?(messageID, emoji)
  }

  /// A tap outside the bubble whose time is showing closes it. Taps on any
  /// bubble are left to that bubble, which toggles its own time.
  private func transcriptTapped(at point: CGPoint, in view: UIView) {
    guard timeReveal.expandedMessageID != nil else { return }
    let hitsBubble = messageMenuAnchors.values.contains { reference in
      guard let anchor = reference.view, anchor.window != nil else { return false }
      return anchor.convert(anchor.bounds, to: view).contains(point)
    }
    if !hitsBubble { timeReveal.collapse() }
  }
  private func setupNewMessagesPill() {
    view.addSubview(newMessagesPillButton)
      updateNewMessagesFont()
      applyNewMessagesPillTheme()
      NotificationCenter.default.addObserver(
        self, selector: #selector(updateNewMessagesFont), name: Notification.Name("FontChanged"), object: nil)
      let traits: [UITrait] = [
        UITraitPreferredContentSizeCategory.self,
        UITraitUserInterfaceStyle.self,
        UITraitAccessibilityContrast.self
      ]
      newMessagesPillButton.registerForTraitChanges(traits) { [weak self] (_: UIButton, _) in
        self?.updateNewMessagesFont()
        self?.applyNewMessagesPillTheme()
      }
    newMessagesPillButton.addTarget(self, action: #selector(didTapNewMessagesPill), for: .touchUpInside)

    let constraint: NSLayoutConstraint
    if let composerTopAnchor {
      constraint = newMessagesPillButton.bottomAnchor.constraint(equalTo: composerTopAnchor, constant: -12)
    } else {
      constraint = newMessagesPillButton.bottomAnchor.constraint(
        equalTo: view.bottomAnchor,
        constant: -(effectiveBottomSafeAreaInset() + transcriptBottomInset + 12)
      )
    }
    pillBottomConstraint = constraint

    NSLayoutConstraint.activate([
        newMessagesPillButton.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
        newMessagesPillButton.leadingAnchor.constraint(
          greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Space.screenMargin),
        newMessagesPillButton.heightAnchor.constraint(greaterThanOrEqualToConstant: ControlHeight.minHitTarget),
      constraint
    ])
  }

    @objc private func updateNewMessagesFont() {
      let fonts = appState?.fontManager ?? FontManager.environmentDefault
      newMessagesPillButton.traitCollection.performAsCurrent {
        AppUIFont.applySubheadline(to: newMessagesPillButton, using: fonts, weight: .medium)
      }
    }

  private func createLayout() -> UICollectionViewLayout {
    ChatAnchoredLayout()
  }

  private func setupDataSource() {
    let messageRegistration = UICollectionView.CellRegistration<ChatTranscriptCell, String> {
      [weak self] cell, _, messageID in
      guard
        let self,
        let message = self.dataSource.message(for: messageID),
        let appState = self.appState
      else {
        cell.contentConfiguration = nil
        return
      }

      cell.backgroundConfiguration = UIBackgroundConfiguration.clear()
      cell.selectedBackgroundView = nil
      cell.clipsToBounds = false
      cell.contentView.clipsToBounds = false
      // Reused cells must never inherit a half-finished entrance animation.
      cell.contentView.layer.removeAllAnimations()
      cell.contentView.alpha = 1
      cell.contentView.transform = .identity
      cell.onContentResize = { [weak self] cell in self?.hostedRowWillResize(cell) }

      cell.contentConfiguration = UIHostingConfiguration {
        ChatTranscriptContent(cell: cell) {
          self.fixtureRecordsContent {
            UnifiedMessageBubble(
              message: message,
              navigationPath: self.navigationPath,
              onReactionTapped: { emoji in
                Task { @MainActor in self.applyReaction(messageID: messageID, emoji: emoji, toggle: true) }
              },
              onLongPress: nil,
              onMoreActions: { [weak self] in
                self?.presentAccessibleMessageActions(messageID: messageID)
              },
              onContextMenuAnchor: { [weak self, weak cell] anchor in
                // Hosting can finish layout in a reused or measurement cell.
                // Only the currently displayed message may replace its anchor.
                guard let self, let cell,
                      anchor.window != nil,
                      anchor.isDescendant(of: cell.contentView),
                      let indexPath = self.collectionView.indexPath(for: cell),
                      self.diffableDataSource.itemIdentifier(for: indexPath) == .message(id: messageID),
                      self.collectionView.cellForItem(at: indexPath) === cell else { return }
                self.messageMenuAnchors[messageID] = ChatMessageContextMenuAnchorReference(view: anchor, cell: cell)
              },
              onReactionLongPress: {
                Task { @MainActor [weak self] in
                  await self?.presentReactionDetailsSheet(messageID: messageID)
                }
              },
              onReply: { [weak self] in
                guard let self, let msg = self.dataSource.message(for: messageID) else { return }
                self.onReply?(msg)
              },
              onReplyTapped: { [weak self] referencedID in
                self?.scrollToMessage(id: referencedID, highlight: true)
              },
              onToggleGroup: { [weak self] in
                (self?.dataSource as? BlueskyConversationDataSource)?.toggleSystemGroup(groupID: messageID)
              },
              onRetry: self.dataSource.canRetryFailedSends
                ? { [weak self] in
                  self?.onRetryMessage?(messageID)
                }
                : nil,
              // Names and avatars label runs only in group chats; a 1:1 chat
              // already names the other person in its title.
              showSenderInfo: self.dataSource.isGroupConversation,
              showSenderName: self.dataSource.isGroupConversation,
              groupPosition: self.transcriptPlan.position(for: messageID),
              ownsStatusLine: self.transcriptPlan.ownsStatusLine(messageID),
              timeReveal: self.timeReveal,
              onDoubleTapReaction: { [weak self] emoji in
                self?.applyReaction(messageID: messageID, emoji: emoji, toggle: true)
              },
              menuLift: self.menuLift
            )
            // Quoted posts and avatars in a bubble read the moderation policy from
            // the environment; without it they would use the fail-closed policy.
            .trackingModerationPolicy(of: appState)
            .applyAppStateEnvironment(appState)
            .environment(self.sceneContext)
            // The row is a reusable hosted cell, so the transcript presents the
            // image viewer rather than the row.
            .environment(\.mlsChatImageViewerPresenter, { [weak self] request in
              self?.presentImageViewer(request)
            })
          }
        }
      }
      .margins(.all, 0)
    }

    let timeSeparatorRegistration = UICollectionView.CellRegistration<ChatTranscriptCell, Date> {
      [weak self] cell, _, date in
      cell.backgroundConfiguration = UIBackgroundConfiguration.clear()
      cell.selectedBackgroundView = nil
      let appState = self?.appState

      cell.contentConfiguration = UIHostingConfiguration {
        ChatTranscriptContent(cell: cell) {
          let label = ChatTimestampSeparatorView(date: date)
          if let appState {
            label.applyAppStateEnvironment(appState)
          } else {
            label
          }
        }
      }
      .margins(.all, 0)
    }

    let typingIndicatorRegistration = UICollectionView.CellRegistration<ChatTranscriptCell, TypingAvatarItem> {
      [weak self] cell, _, item in
      cell.backgroundConfiguration = UIBackgroundConfiguration.clear()
      let appState = self?.appState

      cell.contentConfiguration = UIHostingConfiguration {
        ChatTranscriptContent(cell: cell) {
          let indicator = TypingIndicatorView(avatarURL: item.avatarURL)
            .padding(.vertical, Space.xs)
          if let appState {
            indicator.applyAppStateEnvironment(appState)
          } else {
            indicator
          }
        }
      }
      .margins(.all, 0)
    }

    let historyBoundaryRegistration = UICollectionView.CellRegistration<ChatTranscriptCell, String> {
      [weak self] cell, _, text in
      cell.backgroundConfiguration = UIBackgroundConfiguration.clear()
      cell.selectedBackgroundView = nil
      let appState = self?.appState
      let onRestoreFromBackup = self?.onRestoreFromBackup

      cell.contentConfiguration = UIHostingConfiguration {
        ChatTranscriptContent(cell: cell) {
          let boundary = HistoryBoundaryView(
            text: text,
            onRestoreFromBackup: onRestoreFromBackup
          )
          if let appState {
            boundary.applyAppStateEnvironment(appState)
          } else {
            boundary
          }
        }
      }
      .margins(.all, 0)
    }

    diffableDataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) {
      collectionView, indexPath, item in
      switch item {
      case .message(let id):
        return collectionView.dequeueConfiguredReusableCell(
          using: messageRegistration,
          for: indexPath,
          item: id
        )
      case .timeSeparator(_, let date):
        return collectionView.dequeueConfiguredReusableCell(
          using: timeSeparatorRegistration,
          for: indexPath,
          item: date
        )
      case .typingIndicator(let avatarItem):
        return collectionView.dequeueConfiguredReusableCell(
          using: typingIndicatorRegistration,
          for: indexPath,
          item: avatarItem
        )
      case .historyBoundary(_, let text):
        return collectionView.dequeueConfiguredReusableCell(
          using: historyBoundaryRegistration,
          for: indexPath,
          item: text
        )
      }
    }
  }

  @ViewBuilder
  private func fixtureRecordsContent<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    #if DEBUG
    content().modifier(ChatPresentationFixtureRecordsModifier(store: fixtureRecordStore))
    #else
    content()
    #endif
  }

  #if DEBUG
  func updateFixtureRecords(_ records: [String: AppBskyEmbedRecord.ViewRecordUnion]) {
    guard fixtureRecordStore.records != records else { return }
    fixtureRecordStore.records = records
  }
  #endif

  private func setupObservation() {
    observationTask?.cancel()
    observationTask = Task { @MainActor [weak self] in
      // Perform an initial snapshot so the UI is populated immediately.
      await self?.processObservationCycle()

      // Re-arm observation each time a tracked property changes. `self` is
      // re-bound weakly for each change, so the suspended loop never keeps
      // the controller alive if a teardown path is missed; deinit, dismantle()
      // and viewDidDisappear cancel the task, which wakes the wait below and
      // ends the loop.
      while !Task.isCancelled {
        guard let dataSource = self?.dataSource else { return }
        await Self.waitForTranscriptChange(in: dataSource)
        guard !Task.isCancelled, let self else { return }
        await self.processObservationCycle()
      }
    }
  }

  /// Suspends until a transcript property the controller renders changes, or
  /// until the calling task is cancelled. (A cancelled continuation never
  /// resumes on its own, so the cancellation handler wakes it.) Internal so
  /// tests can exercise the cancellation paths.
  static func waitForTranscriptChange(in dataSource: DataSource) async {
    let wakeup = ObservationWakeup()
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        wakeup.arm(continuation)
        // withObservationTracking calls `apply` synchronously to register
        // which @Observable properties are read, then invokes `onChange`
        // the NEXT time any of them mutates.
        withObservationTracking {
          _ = dataSource.messages
          _ = dataSource.showsTypingIndicator
          _ = dataSource.typingParticipantAvatarURL
          _ = dataSource.scrollToBottomTrigger
          _ = dataSource.isGroupConversation
          _ = dataSource.canRetryFailedSends
        } onChange: {
          wakeup.fire()
        }
      }
    } onCancel: {
      wakeup.fire()
    }
  }

  @MainActor
  private func processObservationCycle() async {
    refreshSmartReply()
    warmNewestEmbeds()
    if !hasPerformedInitialScroll, !dataSource.messages.isEmpty {
      await awaitNewestEmbedWarmup()
      guard !Task.isCancelled else { return }
    }
    // Items are read after the warm-up wait so nothing that changed during it is missed.
    let newItems = currentSnapshotItems()
    let itemsChanged = newItems != lastSnapshotItems
    let newSignaturesByID = currentMessageSignaturesByID()
    let stableIDs = Set(lastMessageSignaturesByID.keys).intersection(newSignaturesByID.keys)
    let changedMessageIDs = Set(stableIDs.filter {
      lastMessageSignaturesByID[$0] != newSignaturesByID[$0]
    })

    // Detect if the data source requested a scroll-to-bottom (e.g. after sending)
    let currentTrigger = dataSource.scrollToBottomTrigger
    let shouldForceScrollToBottom = currentTrigger != lastScrollToBottomTrigger
    lastScrollToBottomTrigger = currentTrigger

    if itemsChanged || !changedMessageIDs.isEmpty {
      lastSnapshotItems = newItems
      lastMessageSignaturesByID = newSignaturesByID
      await updateSnapshot(
        items: newItems,
        itemsChanged: itemsChanged,
        forceScrollToBottom: shouldForceScrollToBottom,
        reconfiguringMessageIDs: changedMessageIDs
      )
    } else if shouldForceScrollToBottom {
      scrollToBottom(animated: true)
    }
  }

  // MARK: - Snapshot Updates

  @MainActor
  private func updateSnapshot(
    items: [Item],
    itemsChanged: Bool,
    forceScrollToBottom: Bool,
    reconfiguringMessageIDs: Set<String>
  ) async {
    guard diffableDataSource != nil else { return }
    defer { readStateAfterSnapshot() }
    let messageIDs = Set(items.compactMap { item -> String? in
      if case .message(let id) = item { return id }
      return nil
    })
    messageMenuAnchors = messageMenuAnchors.filter { messageIDs.contains($0.key) && $0.value.view != nil }
    if let identity = activeMessageMenuIdentity, message(for: identity) == nil {
      dismissMessageMenus()
    }
    // Rows may be re-dealt to other cells; put a mid-swipe row back at rest.
    if itemsChanged { swipeToReply.cancel() }

    // Capture current state before update for scroll position maintenance
    let previousItemCount = diffableDataSource.snapshot().numberOfItems
    let previousContentHeight = collectionView.contentSize.height
    let visibleAnchor = captureVisibleMessageAnchor()
    let previousContentOffsetY = collectionView.contentOffset.y
    let previousVisibleBottom =
      previousContentOffsetY +
      collectionView.bounds.height -
      collectionView.adjustedContentInset.bottom
    let wasLockedToBottom = previousVisibleBottom >= previousContentHeight - bottomLockThreshold
    let userIsInteracting =
      collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating
    let shouldAutoScrollForNewItems =
      itemsChanged &&
      ((previousItemCount == 0) || wasLockedToBottom)
    let shouldPinBottomAfterUpdate =
      !userIsInteracting &&
      (forceScrollToBottom || (!UIAccessibility.isVoiceOverRunning && (wasLockedToBottom || shouldAutoScrollForNewItems)))
    let currentOldestMessageID = dataSource.messages.first?.id
    let currentMessageCount = dataSource.messages.count
    let didPrependOlderMessages =
      previousItemCount > 0 &&
      currentMessageCount > lastMessageCount &&
      currentOldestMessageID != nil &&
      lastOldestMessageID != nil &&
      currentOldestMessageID != lastOldestMessageID

    // Entrance animation bookkeeping: animate only genuinely-new messages on
    // live appends — never on the initial population or history prepends, and
    // never for identity-stable reconfigures (pending→confirmed handover).
    let messageItemIDs = Set(items.compactMap { item -> String? in
      if case .message(let id) = item { return id }
      return nil
    })
    if previousItemCount == 0 || didPrependOlderMessages {
      knownMessageItemIDs = messageItemIDs
    } else {
      let appended = messageItemIDs.subtracting(knownMessageItemIDs)
      if !appended.isEmpty {
        entranceAnimationIDs.formUnion(appended)
      }
      knownMessageItemIDs = messageItemIDs
    }

    var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
    snapshot.appendSections([.messages])
    snapshot.appendItems(items, toSection: .messages)
    
    if !reconfiguringMessageIDs.isEmpty {
      let itemsToReconfigure = items.filter { item in
        switch item {
        case .message(let id), .historyBoundary(let id, _):
          return reconfiguringMessageIDs.contains(id)
        case .timeSeparator, .typingIndicator:
          return false
        }
      }
      if !itemsToReconfigure.isEmpty {
        snapshot.reconfigureItems(itemsToReconfigure)
      }
    }
    
    // When prepending older messages or performing initial load, disable animation.
    let isInitialPopulate = !hasPerformedInitialScroll && previousItemCount == 0 && items.count > 0

    if isInitialPopulate {
      let layout = collectionView.collectionViewLayout as? ChatAnchoredLayout
      layout?.preservesSelfSizingAnchor = false
      defer { layout?.preservesSelfSizingAnchor = true }

      UIView.performWithoutAnimation {
        diffableDataSource.applySnapshotUsingReloadData(snapshot)
        if snapshot.numberOfItems > 0 {
          collectionView.scrollToItem(
            at: IndexPath(item: snapshot.numberOfItems - 1, section: 0),
            at: .bottom,
            animated: false
          )
        }
        scrollToBottom(animated: false)
      }
      // Content is already at the bottom; fade it in rather than popping.
      CatbirdUIMotion.animate(.instant) { [weak self] in self?.collectionView.alpha = 1 }
      hasPerformedInitialScroll = true
      hideNewMessagesPill(animated: false)
      lastOldestMessageID = currentOldestMessageID
      lastMessageCount = currentMessageCount
    } else if didPrependOlderMessages {
      // Apply without animation, then restore scroll position so viewport stays stable.
      UIView.performWithoutAnimation {
        diffableDataSource.apply(snapshot, animatingDifferences: false)
        collectionView.layoutIfNeeded()
        restoreVisibleMessageAnchor(visibleAnchor)
      }
      lastOldestMessageID = currentOldestMessageID
      lastMessageCount = currentMessageCount
    } else {
      // Apply without animating differences — diffable animation fights estimated
      // self-sizing heights. Instead the update lands at its final layout and
      // offset in one pass, then every visible row springs from where it was on
      // screen (ChatTranscriptRowMotion): appended messages, the neighbour whose
      // time row changed, reaction chips and the bottom glide move as one.
      let motion = captureRowMotion()
      isCollectingRowMotion = true
      UIView.performWithoutAnimation {
        diffableDataSource.apply(snapshot, animatingDifferences: false)
      }
      if shouldPinBottomAfterUpdate {
        let offsetBeforePin = collectionView.contentOffset.y
        UIView.performWithoutAnimation {
          scrollToBottom(animated: false)
        }
        isCollectingRowMotion = false
        if motion.crossfadeSnapshot == nil,
           !motion.sharesVisibleRow(in: collectionView, itemAt: { self.diffableDataSource.itemIdentifier(for: $0) }) {
          // Far from the bottom no row is on screen both before and after, so
          // row motion has nothing to carry: glide the scroll instead of cutting.
          rowMotionEnteringItems.removeAll()
          UIView.performWithoutAnimation {
            collectionView.contentOffset.y = offsetBeforePin
          }
          scrollToBottom(animated: true)
        } else {
          animateRowMotion(motion)
        }
        hideNewMessagesPill(animated: true)
      } else {
        defer {
          isCollectingRowMotion = false
          animateRowMotion(motion)
        }
        collectionView.layoutIfNeeded()
        restoreVisibleMessageAnchor(visibleAnchor)
        let newlyAppendedCount = currentMessageCount - lastMessageCount
        if itemsChanged && newlyAppendedCount > 0 && !forceScrollToBottom {
          let latestMessageIsFromSelf = dataSource.messages.last?.isFromCurrentUser ?? false
          if !latestMessageIsFromSelf {
            showNewMessagesPill(animated: true)
          }
        }
      }
      lastOldestMessageID = currentOldestMessageID
      lastMessageCount = currentMessageCount
    }
  }
  private func captureRowMotion() -> ChatTranscriptRowMotion<Item> {
    rowMotionEnteringItems.removeAll()
    return ChatTranscriptRowMotion.capture(in: collectionView) { self.diffableDataSource.itemIdentifier(for: $0) }
  }

  private func animateRowMotion(_ motion: ChatTranscriptRowMotion<Item>) {
    let entering = rowMotionEnteringItems
    rowMotionEnteringItems.removeAll()
    motion.animate(in: collectionView, entering: entering) { self.diffableDataSource.itemIdentifier(for: $0) }
  }

  /// A hosted row changed size after it appeared (an embed resolved, a late
  /// name). Capture where rows are now; the collection view's next layout pass
  /// resizes it and `collectionViewDidLayout` springs the rows into place.
  private func hostedRowWillResize(_ cell: ChatTranscriptCell) {
    if pendingResizeMotion == nil, cell.window != nil, !isCollectingRowMotion,
       hasPerformedInitialScroll, collectionView.alpha > 0 {
      pendingResizeMotion = captureRowMotion()
      pendingResizeMotionTime = CACurrentMediaTime()
    }
    cell.invalidateIntrinsicContentSize()
  }

  private func collectionViewDidLayout() {
    guard let motion = pendingResizeMotion, !isCollectingRowMotion,
          // The resize itself lands in a later pass when this one was already
          // under way; wait for the pass that has nothing left to size.
          !collectionView.layer.needsLayout() else { return }
    pendingResizeMotion = nil
    // A capture that no layout followed promptly describes a stale picture.
    guard CACurrentMediaTime() - pendingResizeMotionTime < 0.25 else { return }
    animateRowMotion(motion)
  }

  private func captureVisibleMessageAnchor() -> ChatVisibleItemAnchor<Item>? {
    ChatVisibleItemAnchor.capture(
      in: collectionView,
      itemAt: { self.diffableDataSource.itemIdentifier(for: $0) },
      include: { if case .message = $0 { return true }; return false }
    )
  }

  private func restoreVisibleMessageAnchor(_ anchor: ChatVisibleItemAnchor<Item>?) {
    anchor?.restore(in: collectionView, indexPathFor: { self.diffableDataSource.indexPath(for: $0) })
  }

  func updateTranscriptTopInset(_ height: CGFloat) {
    loadViewIfNeeded()
    guard height.isFinite else { return }
    let newInset = max(0, height)
    guard abs(transcriptTopOverhangInset - newInset) > 0.5 else { return }
    transcriptTopOverhangInset = newInset
    applyVerticalInsets()
  }

  func updateTranscriptBottomInset(_ height: CGFloat) {
    loadViewIfNeeded()
    guard height.isFinite else { return }
    let newInset = max(0, height)
    guard abs(transcriptBottomInset - newInset) > 0.5 else { return }
    transcriptBottomInset = newInset
    applyVerticalInsets()
  }

  /// Folds the container's top/bottom safe areas together with hanging header
  /// chrome and the active composer into the collection view's insets, keeping
  /// contentInsetAdjustmentBehavior == .never so insets are never double-counted.
  private func applyVerticalInsets() {
    guard isViewLoaded, collectionView != nil else { return }
    let top = view.safeAreaInsets.top + transcriptTopOverhangInset
    let bottom = composerOccupiedHeight() + transcriptBottomInset
    var insets = collectionView.contentInset
    let previousTop = insets.top
    let topChanged = abs(previousTop - top) > 0.5
    var changed = topChanged
    if topChanged {
      insets.top = top
    }
    if abs(insets.bottom - bottom) > 0.5 {
      insets.bottom = bottom
      changed = true
    }
    if changed {
      let wasAtTop = collectionView.contentOffset.y <= -previousTop + 1.0
      collectionView.contentInset = insets
      collectionView.verticalScrollIndicatorInsets.top = top
      collectionView.verticalScrollIndicatorInsets.bottom = bottom
      // Keep transcripts resting at the top edge (including short threads whose
      // content fits in the viewport) pinned below newly inserted top safe-area
      // banners instead of letting the banner overlap the first messages.
      if topChanged,
         wasAtTop,
         !collectionView.isTracking,
         !collectionView.isDragging,
         !collectionView.isDecelerating {
        collectionView.contentOffset.y = -top
      }
    }
      placeholderView?.contentInset = insets
      pillBottomConstraint?.constant = composerTopAnchor == nil ? -(bottom + 12) : -12
  }

    /// Bottom safe area clearance from the view's native safe area insets.
  private func effectiveBottomSafeAreaInset() -> CGFloat {
      view.safeAreaInsets.bottom
  }

  /// Space from the composer's top edge to the bottom of the view: the
  /// composer, the keyboard under it (via `keyboardLayoutGuide`) and the visible
  /// tab bar or home indicator. Without a mounted, laid-out composer, the
  /// resolved bottom clearance plus the measured composer height.
  private func composerOccupiedHeight() -> CGFloat {
    let fallback = effectiveBottomSafeAreaInset() + composerInset
    guard composerTopAnchor != nil, let mounted = composerHost?.mountedView,
          mounted.superview === view, mounted.frame.height > 0 else { return fallback }
    return max(0, view.bounds.maxY - mounted.frame.minY)
  }

    func updateNavigationBinding(_ binding: Binding<CatbirdNavigationPath>) {
    navigationPath = binding
  }

  func updateSceneContext(_ context: SceneNavigationContext) {
    guard sceneContext !== context else { return }
    reactionDetailsController?.dismiss(animated: false)
    dismissMessageMenus()
    sceneContext = context
    collectionView?.reloadData()
  }

  func updateAppState(_ newAppState: AppState) {
    let didChangeAppState = appState !== newAppState
    if didChangeAppState { cancelEmbedPrefetch() }
    if didChangeAppState || messageMenuAccountID != newAppState.userDID {
        smartReply.detach()
        _ = smartReply.update(conversation: nil, textView: nil)
      reactionDetailsController?.dismiss(animated: false)
      dismissMessageMenus()
    }
    appState = newAppState
    messageMenuAccountID = newAppState.userDID
    if didChangeAppState, isViewLoaded {
      bindThemeObserver()
        updateNewMessagesFont()
    }
  }

  // MARK: - Inline Composer Management

  func updateComposer(config: InlineComposerConfig?) {
    loadViewIfNeeded()
    let host = composerHost ?? makeComposerHost()
    host.update(config: config, fontManager: appState?.fontManager ?? FontManager())
      updateComposerScrollEdgeInteraction()
    if smartReply.update(conversation: config?.smartReply, textView: composerView?.textView) {
      // Read the transcript after this update, outside the SwiftUI pass that called it.
      Task { @MainActor [weak self] in self?.refreshSmartReply() }
    }
  }

  private func refreshSmartReply() {
    smartReply.refresh(messages: dataSource.messages, textView: composerView?.textView)
  }

  /// The mounted composer, if any (state bar and pending requests have none).
  var composerView: ChatComposerView? { composerHost?.composer }
    // periphery:ignore - mounted container inspected by ChatViewportIntegrationTests.
    var composerContainerView: UIView? { composerHost?.mountedView }
    // periphery:ignore - ChatViewportIntegrationTests and MLSSendBlockingTests replay late delegate callbacks.
    var composerHostForTesting: ChatComposerHost? { composerHost }

    /// Dragging the transcript is the one gesture that swipes the keyboard down, so
    /// the composer hears where the finger is, and the keyboard with it.
    @objc private func transcriptPanned(_ pan: UIPanGestureRecognizer) {
      switch pan.state {
      case .began, .changed:
        composerHost?.transcriptDragged(toY: pan.location(in: view).y)
      case .ended, .cancelled, .failed: composerHost?.transcriptDragDidEnd()
      default: break
      }
    }

  private func makeComposerHost() -> ChatComposerHost {
    let host = ChatComposerHost(containerView: view)
    host.themeManager = appState?.themeManager
    host.onLayoutChange = { [weak self] inset, topAnchor in
      self?.composerLayoutDidChange(inset: inset, topAnchor: topAnchor)
    }
    composerHost = host
      collectionView.panGestureRecognizer.addTarget(self, action: #selector(transcriptPanned(_:)))
    return host
  }

    private func updateComposerScrollEdgeInteraction() {
      if #available(iOS 26.0, *) {
        let target = composerHost?.mountedView
        if let previous = composerEdgeInteractionView, previous !== target {
          for interaction in previous.interactions where interaction is UIScrollEdgeElementContainerInteraction {
            previous.removeInteraction(interaction)
          }
          composerEdgeInteractionView = nil
        }
        guard let target, let collectionView else { return }
        let hasInteraction = target.interactions.contains {
          $0 is UIScrollEdgeElementContainerInteraction
        }
        if !hasInteraction {
          let interaction = UIScrollEdgeElementContainerInteraction()
          interaction.scrollView = collectionView
          interaction.edge = .bottom
          target.addInteraction(interaction)
        }
        composerEdgeInteractionView = target
      }
    }

  /// One entry point for bottom-chrome height changes. The composer calls it from
  /// inside its own height animation, so the transcript inset moves with it.
  private func composerLayoutDidChange(inset: CGFloat, topAnchor: NSLayoutYAxisAnchor?) {
      updateComposerScrollEdgeInteraction()
    if composerTopAnchor !== topAnchor {
      composerTopAnchor = topAnchor
      pillBottomConstraint?.isActive = false
      let constraint: NSLayoutConstraint
      if let topAnchor {
        constraint = newMessagesPillButton.bottomAnchor.constraint(equalTo: topAnchor, constant: -12)
      } else {
        constraint = newMessagesPillButton.bottomAnchor.constraint(
          equalTo: view.bottomAnchor,
          constant: -(effectiveBottomSafeAreaInset() + transcriptBottomInset + 12)
        )
      }
      pillBottomConstraint = constraint
      constraint.isActive = true
    }
    let newInset = topAnchor == nil ? 0 : max(0, inset)
    guard abs(newInset - composerInset) > 0.5 else {
      applyVerticalInsets()
      return
    }
    composerInset = newInset
    applyVerticalInsets()
  }

  // MARK: - Actions

  private func signature(for message: Message) -> String {
    UnifiedChatRenderSignature.messageSignature(for: message)
  }
  
  /// Call after `currentSnapshotItems()`, which rebuilds the transcript plan.
  private func currentMessageSignaturesByID() -> [String: String] {
    var signatures: [String: String] = [:]
    let messages = dataSource.messages
    let isGroup = dataSource.isGroupConversation
    let canRetry = dataSource.canRetryFailedSends
    signatures.reserveCapacity(messages.count)
    for message in messages {
      // A row's look depends on its neighbours too: appending a message moves
      // the previous one's corners and the status line. Those inputs are part
      // of the signature so affected rows reconfigure in the same update.
      let id = message.diffableID
      signatures[id] = UnifiedChatRenderSignature.rowSignature(
        messageSignature: signature(for: message),
        position: transcriptPlan.position(for: id),
        ownsStatusLine: transcriptPlan.ownsStatusLine(id),
        isGroupConversation: isGroup,
        isTimeExpanded: timeReveal.isExpanded(id),
        canRetryFailedSends: canRetry
      )
    }
    return signatures
  }

    func messageMenuIdentity(messageID: String) -> ChatMessageMenuIdentity {
    ChatMessageMenuIdentity(
      messageID: messageID,
      accountID: appState?.userDID,
      sceneID: ObjectIdentifier(sceneContext),
      generation: messageMenuGeneration
    )
  }

  private func message(for identity: ChatMessageMenuIdentity) -> Message? {
    guard appState != nil,
          identity == messageMenuIdentity(messageID: identity.messageID),
          let message = dataSource.message(for: identity.messageID),
          message.diffableID == identity.messageID,
          !message.isSystemMessage, !message.isTombstone else { return nil }
    return message
  }

  private func menuActions(for message: Message) -> [ChatMessageMenuAction] {
    ChatMessageMenuActions.available(
      for: message,
      callbacks: ChatMessageMenuCallbacks(
        canReply: onReply != nil, canDelete: onDeleteMessage != nil, canReport: onReportMessage != nil
      ),
      quickReactions: UnifiedQuickReactionBar.defaultQuickReactions
    )
  }

  private func dismissMessageMenus() {
    messageMenuGeneration = UUID()
    pendingMessageMenuAction = nil
    activeMessageMenuIdentity = nil
    menuLift.liftedMessageID = nil
    menuPreviewSnapshot = nil
    collectionView?.contextMenuInteraction?.dismissMenu()
    messageActionsController?.dismiss(animated: false)
    messageActionsController = nil
  }

  private func menuAnchor(messageID: String) -> (view: ChatMessageContextMenuAnchorView, cell: UICollectionViewCell, rect: CGRect)? {
    guard let reference = messageMenuAnchors[messageID],
          let anchor = reference.view,
          let indexPath = diffableDataSource.indexPath(for: .message(id: messageID)),
          let cell = collectionView.cellForItem(at: indexPath),
          reference.cell === cell,
          anchor.window != nil,
          anchor.isDescendant(of: cell.contentView) else { return nil }
    let rect = anchor.convert(anchor.bounds, to: cell.contentView)
    guard !rect.isEmpty, !rect.isInfinite, !rect.isNull,
          rect.origin.x.isFinite, rect.origin.y.isFinite else { return nil }
    return (anchor, cell, rect)
  }

  #if DEBUG
  /// A read-only witness for the local fixture; no message content is recorded.
  func fixtureMessageMenuAnchorStatus(messageID: String) -> String {
    let reference = messageMenuAnchors[messageID]
    let anchor = reference?.view
    let storedCell = reference?.cell
    let indexPath = diffableDataSource.indexPath(for: .message(id: messageID))
    let currentCell = indexPath.flatMap { collectionView.cellForItem(at: $0) }
    let sameCell = storedCell != nil && storedCell === currentCell
    let hasWindow = anchor?.window != nil
    let isDescendant: Bool
    let rect: CGRect?
    if let anchor, let currentCell {
      isDescendant = anchor.isDescendant(of: currentCell.contentView)
      rect = anchor.convert(anchor.bounds, to: currentCell.contentView)
    } else {
      isDescendant = false
      rect = nil
    }
    let validRect = rect.map {
      !$0.isEmpty && !$0.isInfinite && !$0.isNull && $0.origin.x.isFinite && $0.origin.y.isFinite
    } ?? false
    let reason: String
    if reference == nil { reason = "missing-reference" } else if anchor == nil { reason = "released-anchor" } else if indexPath == nil { reason = "missing-index-path" } else if currentCell == nil { reason = "no-visible-cell" } else if !sameCell { reason = "cell-mismatch" } else if !hasWindow { reason = "no-window" } else if !isDescendant { reason = "not-current-content-descendant" } else if !validRect { reason = "invalid-rect" } else { reason = "valid" }
    let storedCellID = storedCell.map { String(describing: ObjectIdentifier($0)) } ?? "nil"
    let currentCellID = currentCell.map { String(describing: ObjectIdentifier($0)) } ?? "nil"
    let location = indexPath.map { "\($0.section):\($0.item)" } ?? "nil"
    let bounds = anchor.map { String(describing: $0.bounds) } ?? "nil"
    let convertedRect = rect.map { String(describing: $0) } ?? "nil"
    return "\(reason) references=\(messageMenuAnchors.count) indexPath=\(location) storedCell=\(storedCellID) currentCell=\(currentCellID) sameCell=\(sameCell) window=\(hasWindow) descendant=\(isDescendant) bounds=\(bounds) rect=\(convertedRect)"
  }

  private func fixtureMessageMenuConfigurationFailure(indexPaths: [IndexPath], point: CGPoint) -> String {
    let geometry = "point=\(point) indexPathCount=\(indexPaths.count)"
    guard indexPaths.count == 1, let indexPath = indexPaths.first else {
      return "invalid-index-path-count \(geometry)"
    }
    guard let item = diffableDataSource.itemIdentifier(for: indexPath) else {
      return "missing-item indexPath=\(indexPath.section):\(indexPath.item) \(geometry)"
    }
    guard case .message(let messageID) = item else {
      return "non-message-item indexPath=\(indexPath.section):\(indexPath.item) \(geometry)"
    }
    return "invalid-anchor \(fixtureMessageMenuAnchorStatus(messageID: messageID)) \(geometry)"
  }
  #endif

  func collectionView(
    _ collectionView: UICollectionView,
    contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
    point: CGPoint
  ) -> UIContextMenuConfiguration? {
    #if DEBUG
    fixtureNativeContextMenuAttemptCount += 1
    fixtureNativeContextMenuLastStatus = "entered point=\(point)"
    #endif
    guard indexPaths.count == 1,
          let indexPath = indexPaths.first,
          let item = diffableDataSource.itemIdentifier(for: indexPath),
          case .message(let messageID) = item,
          let anchor = menuAnchor(messageID: messageID) else {
      #if DEBUG
      fixtureNativeContextMenuLastStatus = fixtureMessageMenuConfigurationFailure(indexPaths: indexPaths, point: point)
      #endif
      return nil
    }
    let localPoint = collectionView.convert(point, to: anchor.cell.contentView)
    #if DEBUG
    let fixtureMenuGeometry = "point=\(point) localPoint=\(localPoint) anchorRect=\(anchor.rect)"
    #endif
    guard anchor.rect.contains(localPoint) else {
      #if DEBUG
      fixtureNativeContextMenuLastStatus = "outside-anchor \(fixtureMenuGeometry)"
      #endif
      return nil
    }

    // Preserve an embedded control's own hold menu. Ordinary card buttons
    // still allow a message hold menu; their normal tap is unchanged. The
    // native anchor never participates in hit testing.
    var hitView = anchor.cell.contentView.hitTest(localPoint, with: nil)
    while let candidate = hitView, candidate !== anchor.cell.contentView {
      if candidate.interactions.contains(where: { $0 is UIContextMenuInteraction }) {
        #if DEBUG
        fixtureNativeContextMenuLastStatus = "nested-interaction class=\(String(describing: type(of: candidate))) \(fixtureMenuGeometry)"
        #endif
        return nil
      }
      hitView = candidate.superview
    }

    messageMenuGeneration = UUID()
    let identity = messageMenuIdentity(messageID: messageID)
    guard message(for: identity) != nil else {
      #if DEBUG
      fixtureNativeContextMenuLastStatus = "invalid-message \(fixtureMenuGeometry)"
      #endif
      return nil
    }
    #if DEBUG
    fixtureNativeContextMenuRequestCount += 1
    fixtureNativeContextMenuLastStatus = "accepted \(fixtureMenuGeometry)"
    #endif
    return UIContextMenuConfiguration(identifier: ChatMessageMenuConfigurationIdentifier(identity: identity), previewProvider: nil) { [weak self] _ in
      self?.nativeMessageMenu(for: identity)
    }
  }

  private func nativeMessageMenu(for identity: ChatMessageMenuIdentity) -> UIMenu? {
    guard let message = message(for: identity), let appState else { return nil }
    return ChatMessageNativeMenu.make(
      actions: menuActions(for: message),
      reactedEmojis: ChatQuickReaction.reactedEmojis(on: message),
      fontManager: appState.fontManager
    ) { [weak self] action in
      self?.selectMessageMenuAction(action, identity: identity)
    }
  }

  func collectionView(
    _ collectionView: UICollectionView,
    contextMenuConfiguration configuration: UIContextMenuConfiguration,
    highlightPreviewForItemAt indexPath: IndexPath
  ) -> UITargetedPreview? {
    messageMenuPreview(configuration: configuration, indexPath: indexPath)
  }

  func collectionView(
    _ collectionView: UICollectionView,
    contextMenuConfiguration configuration: UIContextMenuConfiguration,
    dismissalPreviewForItemAt indexPath: IndexPath
  ) -> UITargetedPreview? {
    messageMenuPreview(configuration: configuration, indexPath: indexPath)
  }

  private func messageMenuPreview(configuration: UIContextMenuConfiguration, indexPath: IndexPath) -> UITargetedPreview? {
    guard let identifier = configuration.identifier as? ChatMessageMenuConfigurationIdentifier,
          message(for: identifier.identity) != nil,
          case .message(let messageID)? = diffableDataSource.itemIdentifier(for: indexPath),
          messageID == identifier.identity.messageID,
          let anchor = menuAnchor(messageID: messageID) else { return nil }
    let snapshot: UIView
    if let cached = menuPreviewSnapshot, cached.identity == identifier.identity {
      snapshot = cached.view
    } else {
      guard let fresh = anchor.cell.contentView.resizableSnapshotView(
        from: anchor.rect, afterScreenUpdates: false, withCapInsets: .zero
      ) else { return nil }
      menuPreviewSnapshot = (identifier.identity, fresh)
      snapshot = fresh
    }
    let parameters = UIPreviewParameters()
    parameters.backgroundColor = .clear
    let outline = ChatBubbleShape.bezierPath(
      in: CGRect(origin: .zero, size: anchor.rect.size), corners: anchor.view.corners,
      isRightToLeft: anchor.view.effectiveUserInterfaceLayoutDirection == .rightToLeft
    )
    // The lifted shadow follows the same grouped outline as the clip, so no
    // rectangular edge shows around a bubble with tight corners.
    parameters.visiblePath = outline
    parameters.shadowPath = outline
    let target = UIPreviewTarget(
      container: anchor.cell.contentView,
      center: CGPoint(x: anchor.rect.midX, y: anchor.rect.midY)
    )
    // A crop of the rendered cell preserves loaded media without a second
    // SwiftUI tree, record request, or change to transcript sizing.
    return UITargetedPreview(view: snapshot, parameters: parameters, target: target)
  }

  func collectionView(
    _ collectionView: UICollectionView,
    willDisplayContextMenu configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    guard let identifier = configuration.identifier as? ChatMessageMenuConfigurationIdentifier else { return }
    let identity = identifier.identity
    guard let message = message(for: identity) else { return }
    activeMessageMenuIdentity = identity
    menuLift.liftedMessageID = identity.messageID
    onMessageLongPress?(message)
  }

  func collectionView(
    _ collectionView: UICollectionView,
    willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    guard let identifier = configuration.identifier as? ChatMessageMenuConfigurationIdentifier else { return }
    let identity = identifier.identity
    let complete = { [weak self] in
      guard let self else { return }
      if self.menuLift.liftedMessageID == identity.messageID {
        self.menuLift.liftedMessageID = nil
        self.menuPreviewSnapshot = nil
      }
      guard self.activeMessageMenuIdentity == identity else { return }
      self.activeMessageMenuIdentity = nil
      let pending = self.pendingMessageMenuAction
      self.pendingMessageMenuAction = nil
      if let pending { self.performMessageMenuAction(pending.action, identity: pending.identity) }
    }
    if let animator { animator.addCompletion(complete) } else { complete() }
  }

  private func selectMessageMenuAction(_ action: ChatMessageMenuAction, identity: ChatMessageMenuIdentity) {
    guard message(for: identity) != nil else { return }
    if activeMessageMenuIdentity == identity {
      pendingMessageMenuAction = (action, identity)
      collectionView.contextMenuInteraction?.dismissMenu()
    } else {
      performMessageMenuAction(action, identity: identity)
    }
  }

  #if DEBUG
  func fixturePresentAccessibleMessageActions(messageID: String) {
    presentAccessibleMessageActions(messageID: messageID)
  }
  #endif

  /// VoiceOver's named action uses the same descriptors without attempting to
  /// programmatically present UIContextMenuInteraction through private API.
  private func presentAccessibleMessageActions(messageID: String) {
    dismissMessageMenus()
    let identity = messageMenuIdentity(messageID: messageID)
    guard let message = message(for: identity), let anchor = menuAnchor(messageID: messageID) else { return }
    let alert = UIAlertController(
      title: String(localized: "Message Actions", comment: "Action sheet title for VoiceOver chat message actions"),
      message: nil,
      preferredStyle: .actionSheet
    )
    for action in menuActions(for: message) {
      alert.addAction(UIAlertAction(title: action.title, style: action.isDestructive ? .destructive : .default) { [weak self, weak alert] _ in
        guard let self else { return }
        let perform: () -> Void = { [weak self] in self?.performMessageMenuAction(action, identity: identity) }
        if let alert { alert.dismiss(animated: true, completion: perform) } else { perform() }
      })
    }
    alert.addAction(UIAlertAction(title: String(localized: "Cancel", comment: "Button to dismiss an action sheet or dialog"), style: .cancel))
    alert.popoverPresentationController?.sourceView = anchor.cell.contentView
    alert.popoverPresentationController?.sourceRect = anchor.rect
    messageActionsController = alert
    onMessageLongPress?(message)
    present(alert, animated: true)
  }

    func performMessageMenuAction(_ action: ChatMessageMenuAction, identity: ChatMessageMenuIdentity) {
    guard viewIfLoaded?.window != nil,
          let message = message(for: identity), menuActions(for: message).contains(action) else { return }
    switch action {
    case .reaction(let emoji):
      // A reaction the user already chose shows selected in the palette;
      // picking it again takes it back.
      applyReaction(
        messageID: identity.messageID, emoji: emoji,
        toggle: ChatQuickReaction.picksRemove(emoji, on: message)
      )
    case .moreReactions:
      onRequestEmojiPicker?(identity.messageID)
    case .reply:
      onReply?(message)
    case .copy:
        PlatformApplication.copySensitiveToClipboard(message.text)
      PlatformHaptics.light()
    case .deleteForMe:
      onDeleteMessage?(message)
    case .report:
      onReportMessage?(message)
    case .edit:
      onEditMessage?(message)
    case .unsend:
      let alert = UIAlertController(
        title: String(localized: "Unsend Message", comment: "Confirmation alert title before unsending an encrypted message"),
        message: String(localized: "This removes the message for everyone in the conversation.", comment: "Confirmation alert body explaining what unsending a message does"),
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      alert.addAction(UIAlertAction(title: String(localized: "Unsend", comment: "Destructive button to unsend a message for everyone"), style: .destructive) { [weak self] _ in
        guard let self, let current = self.message(for: identity), current.canUnsend else { return }
        self.onUnsendMessage?(current)
      })
      messageActionsController = alert
      present(alert, animated: true)
    }
  }

  @MainActor
  private func presentReactionDetailsSheet(messageID: String) {
    dismissMessageMenus()
    guard let message = dataSource.message(for: messageID),
          !message.isSystemMessage, !message.reactions.isEmpty, let appState else { return }
      let details = UnifiedReactionDetailsSheet(
      dataSource: dataSource, messageID: messageID, appState: appState, accountDID: appState.userDID
      )
      .applyAppStateEnvironment(appState)
      .environment(\.fontManager, appState.fontManager)
      .environment(sceneContext)
      let host = UIHostingController(rootView: details)
    host.modalPresentationStyle = .pageSheet
      host.sheetPresentationController?.detents = [.medium(), .large()]
      host.sheetPresentationController?.prefersGrabberVisible = true
    reactionDetailsController = host
      present(host, animated: !CatbirdUIMotion.isReduceMotionEnabled)
  }

  /// Opens a tapped chat image in the full-screen viewer, over the whole chat.
  /// The transcript presents it because a cover presented from a hosted row
  /// would end whenever that cell is reconfigured or reused.
  private func presentImageViewer(_ request: MLSChatImageViewerRequest) {
    guard let appState, imageViewerController == nil else { return }
    dismissMessageMenus()
    guard presentedViewController == nil else { return }
    view.window?.endEditing(true)
    let viewer = MLSFullscreenImageView(
      thumbnail: request.thumbnail,
      imageEmbed: request.imageEmbed,
      userDID: appState.userDID,
      conversationID: request.conversationID,
      onClose: { [weak self] in
        self?.imageViewerController?.dismiss(animated: true)
      }
    )
    .applyAppStateEnvironment(appState)
    .environment(sceneContext)
    let host = UIHostingController(rootView: viewer)
    host.modalPresentationStyle = .fullScreen
    host.overrideUserInterfaceStyle = .dark
    if !UIAccessibility.isReduceMotionEnabled,
       let zoomSource = request.zoomSource,
       zoomSource.sourceView(forIndex: 0) != nil {
      let thumbnailSize = request.thumbnail.size
      let options = NativeRowMediaZoomSupport.makeImageZoomOptions(
        zoomedViewProvider: { [weak host] in host?.view },
        mediaSizeProvider: { thumbnailSize.width > 0 && thumbnailSize.height > 0 ? thumbnailSize : nil }
      )
      host.preferredTransition = .zoom(options: options) { _ in
        zoomSource.sourceView(forIndex: 0)
      }
    } else {
      host.modalTransitionStyle = .crossDissolve
    }
    imageViewerController = host
    present(host, animated: true)
  }

  /// Rebuilds the transcript plan and returns the rows it lays out.
  private func currentSnapshotItems() -> [Item] {
    dayStartCache.use(Calendar.current)
    transcriptPlan = ChatTranscriptPlan.build(messages: dataSource.messages) { [self] date in
      dayStartCache.startOfDay(for: date)
    }
    var items: [Item] = transcriptPlan.entries.map { entry in
      switch entry {
      case .timeSeparator(let messageID, let date): return .timeSeparator(messageID: messageID, date: date)
      case .historyBoundary(let id, let text): return .historyBoundary(id: id, text: text)
      case .message(let id): return .message(id: id)
      }
    }
    if dataSource.showsTypingIndicator {
      items.append(.typingIndicator(TypingAvatarItem(avatarURL: dataSource.typingParticipantAvatarURL)))
    }
    return items
  }

  /// Offset that pins the transcript to its bottom edge, clamped for content
  /// shorter than the viewport.
  private func bottomContentOffsetY() -> CGFloat {
    max(
      collectionView.contentSize.height
        - collectionView.bounds.height
        + collectionView.adjustedContentInset.bottom,
      -collectionView.adjustedContentInset.top
    )
  }

  func scrollToBottom(animated: Bool = true) {
    hideNewMessagesPill(animated: animated)

    guard
      diffableDataSource != nil,
      diffableDataSource.snapshot().numberOfItems > 0,
      collectionView.bounds.height > 0
    else { return }

    // Never fight an active touch — bottom pins during interaction are already
    // excluded in updateSnapshot; this covers the keyboard/composer paths.
    if animated,
       collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating {
      return
    }

    // Settle the layout at the bottom first so self-sizing cells there are
    // measured and the target offset is exact — with estimated heights,
    // contentSize is approximate until the bottom cells have been created.
    // Nothing renders mid-transaction, so the temporary offset is invisible.
    let layout = collectionView.collectionViewLayout as? ChatAnchoredLayout
    layout?.preservesSelfSizingAnchor = false
    defer { layout?.preservesSelfSizingAnchor = true }
    let startOffsetY = collectionView.contentOffset.y
    var targetY = startOffsetY
    UIView.performWithoutAnimation {
      collectionView.layoutIfNeeded()
      collectionView.contentOffset.y = bottomContentOffsetY()
      collectionView.layoutIfNeeded()
      targetY = bottomContentOffsetY()
      collectionView.contentOffset.y = targetY
    }

    if !animated || CatbirdUIMotion.isReduceMotionEnabled {
      return
    }

    // Already pinned (or an in-flight glide is heading here): leave the model
    // offset where it is so we don't disturb the running animation.
    guard abs(targetY - startOffsetY) > 0.5 else { return }

    // Rewind to where the transcript was and glide to the bottom on the
    // transcript's row spring. Property animations are additive, so a new
    // update landing mid-flight retargets smoothly instead of snapping.
    UIView.performWithoutAnimation {
      collectionView.contentOffset.y = startOffsetY
    }
    CatbirdUIMotion.animate(timing: CatbirdUIMotion.transcriptTiming(reduceMotion: false)) { [weak self] in
      self?.collectionView.contentOffset.y = targetY
    }
  }

  func scrollToMessage(id: String, highlight: Bool = true) {
    guard let diffableDataSource else { return }
    // A reply quote names the server's message ID, but a send confirmed this
    // session keeps its pending row's item identity.
    let itemID = dataSource.message(for: id)?.diffableID ?? id
    let snapshot = diffableDataSource.snapshot()
    guard let item = snapshot.itemIdentifiers.first(where: {
      if case .message(let snapshotItemID) = $0 {
        return snapshotItemID == itemID
      }
      return false
    }), let indexPath = diffableDataSource.indexPath(for: item) else { return }

    collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: true)

    if highlight {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
          guard let self, let cell = self.collectionView.cellForItem(at: indexPath) else { return }
          let highlightColor = UIColor(self.resolvedTheme.surface(.card))
        CatbirdUIMotion.animate(.instant) {
            cell.contentView.backgroundColor = highlightColor
        } completion: { [weak cell] in
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard let cell else { return }
            CatbirdUIMotion.animate(.exit) {
              cell.contentView.backgroundColor = .clear
            }
          }
        }
      }
    }
  }

  // MARK: - UICollectionViewDelegate

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    let visibleTop = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
    let visibleBottom =
      scrollView.contentOffset.y +
      scrollView.bounds.height -
      scrollView.adjustedContentInset.bottom

    isAtBottom = visibleBottom >= scrollView.contentSize.height - bottomLockThreshold
    if isAtBottom {
      hideNewMessagesPill(animated: true)
    }
    refreshReadState()

    // Trigger pagination when approaching the top (older messages)
    let threshold: CGFloat = 200
    if
      visibleTop < threshold &&
      dataSource.hasMoreMessages &&
      !dataSource.isLoading &&
      !isLoadingOlderMessages {
      isLoadingOlderMessages = true
      Task {
        await dataSource.loadMoreMessages()
        await MainActor.run { isLoadingOlderMessages = false }
      }
    }
  }

  func collectionView(
    _ collectionView: UICollectionView,
    willDisplay cell: UICollectionViewCell,
    forItemAt indexPath: IndexPath
  ) {
    guard
      let item = diffableDataSource.itemIdentifier(for: indexPath),
      case .message(let id) = item,
      entranceAnimationIDs.remove(id) != nil
    else { return }

    // During a live update the row-motion pass animates it with its neighbours.
    if isCollectingRowMotion {
      rowMotionEnteringItems.insert(item)
      return
    }
    // A new message first shown later (scrolled to, or via the pill).
    let reduceMotion = CatbirdUIMotion.isReduceMotionEnabled
    let content = cell.contentView
    content.alpha = 0
    content.transform = reduceMotion ? .identity : CGAffineTransform(translationX: 0, y: ChatRowMotionPlan.entranceRise)
    CatbirdUIMotion.animate(timing: CatbirdUIMotion.transcriptTiming(reduceMotion: reduceMotion)) {
      content.alpha = 1
      content.transform = .identity
    }
  }

  /// With self-sizing enabled this is each item's starting estimate: the last
  /// fitted height for the same message, so off-screen rows keep their measured
  /// size across snapshot applies instead of collapsing to the default.
  func collectionView(
    _ collectionView: UICollectionView,
    layout collectionViewLayout: UICollectionViewLayout,
    sizeForItemAt indexPath: IndexPath
  ) -> CGSize {
    guard let layout = collectionViewLayout as? ChatAnchoredLayout else {
      return CGSize(width: collectionView.bounds.width, height: ChatAnchoredLayout.defaultEstimatedHeight)
    }
    return layout.estimatedSize(at: indexPath)
  }

  // MARK: - UICollectionViewDataSourcePrefetching

  func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
    for index in indexPaths {
      guard case .message(let id) = diffableDataSource.itemIdentifier(for: index),
        let uri = dataSource.message(for: id)?.embed?.recordURI else { continue }
      prefetchEmbed(uri: uri)
    }
  }

  func collectionView(
    _ collectionView: UICollectionView,
    cancelPrefetchingForItemsAt indexPaths: [IndexPath]
  ) {
    for index in indexPaths {
      guard case .message(let id) = diffableDataSource.itemIdentifier(for: index),
        let uri = dataSource.message(for: id)?.embed?.recordURI else { continue }
      embedPrefetchTasks.removeValue(forKey: uri)?.task.cancel()
    }
  }

  func updatePrefetchSceneActivity(isActive: Bool) {
    embedPrefetchAdmission.update(
      isSceneActive: isActive, cancel: cancelEmbedPrefetch, warm: warmNewestEmbeds
    )
  }

  private func warmNewestEmbeds() {
    // Observation remains live when covered; only optional metadata work stops.
    embedPrefetchAdmission.performIfAllowed {
      for message in dataSource.messages.suffix(8).reversed() {
        if let uri = message.embed?.recordURI { prefetchEmbed(uri: uri) }
      }
    }
  }

  /// Before the first reveal, give cached or fast shared-post resolution a
  /// short window so the newest cards appear at their real size instead of
  /// resizing on screen. Returns at once when nothing is in flight.
  private func awaitNewestEmbedWarmup() async {
    let warmed = Set(dataSource.messages.suffix(8).compactMap { $0.embed?.recordURI })
    let deadline = ContinuousClock.now + .milliseconds(100)
    while !warmed.isDisjoint(with: embedPrefetchTasks.keys), ContinuousClock.now < deadline, !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private func prefetchEmbed(uri: String) {
    #if DEBUG
    guard fixtureRecordStore.records[uri] == nil else { return }
    #endif
    guard embedPrefetchAdmission.isAllowed,
      embedPrefetchTasks.count < 4, embedPrefetchTasks[uri] == nil,
      let appState, ChatRecordEmbedStore.shared.cachedRecord(uri: uri, appState: appState) == nil else { return }
    let requestID = UUID()
    let task = Task { @MainActor [weak self] in
      guard !Task.isCancelled, self?.embedPrefetchAdmission.isAllowed == true else { return }
      _ = try? await ChatRecordEmbedStore.shared.load(uri: uri, appState: appState)
      if self?.embedPrefetchTasks[uri]?.id == requestID {
        self?.embedPrefetchTasks.removeValue(forKey: uri)
      }
    }
    embedPrefetchTasks[uri] = (requestID, task)
  }

  private func cancelEmbedPrefetch() {
    for request in embedPrefetchTasks.values { request.task.cancel() }
    embedPrefetchTasks.removeAll()
  }

  // MARK: - New Messages Pill Actions

  @objc private func didTapNewMessagesPill() {
    PlatformHaptics.light()
    scrollToBottom(animated: true)
    hideNewMessagesPill(animated: true)
  }

  @MainActor
  private func showNewMessagesPill(animated: Bool = true) {
    guard newMessagesPillButton.isHidden || newMessagesPillButton.alpha < 1 else { return }
    newMessagesPillButton.isHidden = false
    view.bringSubviewToFront(newMessagesPillButton)
    CatbirdUIMotion.animate(.enter, animated: animated) { [weak self] in
      self?.newMessagesPillButton.alpha = 1
      self?.newMessagesPillButton.transform = .identity
    }
  }

  @MainActor
  private func hideNewMessagesPill(animated: Bool = true) {
    guard !newMessagesPillButton.isHidden else { return }
    CatbirdUIMotion.animate(.exit, animated: animated) { [weak self] in
      self?.newMessagesPillButton.alpha = 0
      self?.newMessagesPillButton.transform = CGAffineTransform(translationX: 0, y: 10)
    } completion: { [weak self] in
      guard let self, self.newMessagesPillButton.alpha == 0 else { return }
      self.newMessagesPillButton.isHidden = true
    }
  }
}

#if DEBUG
extension ChatCollectionViewController: ChatMessageContextMenuFixtureReporting {}
#endif

// MARK: - Typing Indicator View

private struct TypingIndicatorView: View {
  let avatarURL: URL?
  @Environment(\.displayScale) private var displayScale
    @Environment(\.catbirdTheme) private var theme
  @State private var animate = false

  var body: some View {
      HStack(spacing: Space.sm) {
      if let avatarURL {
        let request = ImageRequestFactory.avatar(avatarURL, pointSize: 28, scale: displayScale)
        LazyImage(request: request) { state in
          if let image = state.image {
            image
              .resizable()
              .scaledToFill()
          } else {
            Circle()
                .fill(theme.surface(.card))
          }
        }
        .frame(width: 28, height: 28)
        .clipShape(Circle())
      } else {
        Circle()
            .fill(theme.surface(.card))
          .frame(width: 28, height: 28)
      }

        HStack(spacing: Space.xs) {
        ForEach(0..<3, id: \.self) { index in
          Circle()
              .fill(theme.text(.secondary))
              .frame(width: Space.sm, height: Space.sm)
            .scaleEffect(animate ? 1.0 : 0.6)
            .opacity(animate ? 1 : 0.4)
            .catbirdAnimation(
              .easeInOut(duration: 0.6)
                .repeatForever()
                .delay(Double(index) * 0.15),
              reducedFallback: nil,
              value: animate
            )
        }
      }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
        .background(theme.surface(.card), in: Radius.lg.shape)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.leading, Space.md)
    .onAppear { animate = true }
  }
}

/// Resumes an observation wait exactly once, from whichever comes first: the
/// observed change or the waiting task's cancellation.
private final class ObservationWakeup: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Void, Never>?
  private var hasFired = false

  func arm(_ continuation: CheckedContinuation<Void, Never>) {
    lock.lock()
    if hasFired {
      lock.unlock()
      continuation.resume()
      return
    }
    self.continuation = continuation
    lock.unlock()
  }

  func fire() {
    lock.lock()
    hasFired = true
    let continuation = self.continuation
    self.continuation = nil
    lock.unlock()
    continuation?.resume()
  }
}

#endif
