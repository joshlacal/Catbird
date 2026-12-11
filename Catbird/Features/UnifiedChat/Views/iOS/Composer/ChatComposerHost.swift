#if os(iOS)
import OSLog
import UIKit

/// Mounts the composer (or, when this chat cannot send, the state bar) at the
/// bottom of the transcript, pinned to the keyboard layout guide, and routes
/// its events to the current `InlineComposerConfig`. Owned by
/// `ChatCollectionViewController`, which only hears about the bottom chrome's
/// height and top edge.
@MainActor
final class ChatComposerHost: NSObject {
  private static let logger = Logger(subsystem: "blue.catbird", category: "ChatComposerKeyboard")

  /// The bottom chrome's height (for the transcript inset) and its top edge
  /// (for the new-messages pill); `nil` anchor when nothing is mounted.
  var onLayoutChange: ((_ inset: CGFloat, _ topAnchor: NSLayoutYAxisAnchor?) -> Void)?

  private weak var containerView: UIView?
  private(set) var composer: ChatComposerView?
  private(set) var stateBar: ChatComposerStateBar?
  private var bottomConstraint: NSLayoutConstraint?
  private var restCeilingConstraint: NSLayoutConstraint?
  private var restAnchorConstraint: NSLayoutConstraint?
  /// Holds the bar above a docked keyboard when the keyboard layout guide was
  /// left behind. Its constant is zero, and has no effect, until then.
  private var keyboardFallbackConstraint: NSLayoutConstraint?
  private var keyboardFallbackClearance: CGFloat = 0
  private var restingBottomInset: CGFloat = 0
  private var config: InlineComposerConfig?
  private var restoredDraftKey: ChatComposerDraftKey?
  /// The stored draft this host put in the field, until the person edits it.
  /// A handoff that arrives while the field still shows it may replace it.
  private var untouchedRestoredDraft: String?
  private var lastHintMessage: String?
  private let draftStore: ChatComposerDraftStore
  /// Passed to the composer for its glass menu over the keyboard.
  weak var themeManager: ThemeManager? {
    didSet { composer?.themeManager = themeManager }
  }

  init(
    containerView: UIView,
    draftStore: ChatComposerDraftStore = .shared,
    notificationCenter: NotificationCenter = .default
  ) {
    self.containerView = containerView
    self.draftStore = draftStore
    super.init()
    notificationCenter.addObserver(
      self, selector: #selector(keyboardWillChangeFrame(_:)),
      name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    notificationCenter.addObserver(
      self, selector: #selector(keyboardDidChangeFrame(_:)),
      name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
    notificationCenter.addObserver(
      self, selector: #selector(keyboardWillHide(_:)),
      name: UIResponder.keyboardWillHideNotification, object: nil)
  }

  /// The view currently occupying the bottom of the chat, if any.
  var mountedView: UIView? { composer ?? stateBar }

  // MARK: - Configuration

  func update(config newConfig: InlineComposerConfig?, fontManager: FontManager) {
    guard let newConfig else {
      config = nil
      unmountComposer()
      unmountStateBar()
      return
    }
    config = newConfig
    if let reason = newConfig.unavailableReason {
      unmountComposer()
      mountStateBar(reason: reason, fontManager: fontManager)
      return
    }
    unmountStateBar()
    let composer = composer ?? mountComposer(fontManager: fontManager)
    apply(newConfig, to: composer)
  }

  private func apply(_ config: InlineComposerConfig, to composer: ChatComposerView) {
    composer.capabilities = config.capabilities
    composer.placeholderText = config.placeholderText
    composer.isSendBlocked = config.isSendBlocked
    composer.attachment = config.attachment
    composer.reply = config.capabilities.allowsReply ? config.reply : nil
    composer.setMode(config.voiceMode)
    if case .recording = config.voiceMode {
      composer.updateRecordingDuration(config.voiceRecordingDuration)
    }
    if let url = config.voicePreviewURL, case .preview = config.voiceMode {
      composer.loadPreviewAudio(url: url)
    }
    let isLeavingEdit = composer.isEditMode && !config.isEditMode
    composer.isEditMode = config.isEditMode
    if isLeavingEdit { restoreDraftAfterEditing(config: config, composer: composer) }
    if config.isEditMode, let editText = config.editMessageText, composer.text != editText {
      composer.text = editText
    }
    // An owner-held draft (Bluesky) is mirrored both ways.
    if !config.isEditMode, let boundText = config.boundText, composer.text != boundText {
      composer.text = boundText
      // Text the owner put there (a handoff) is this chat's draft from now on.
      if let key = config.draftKey { draftStore.save(boundText, for: key) }
    }
    restoreDraftIfNeeded(config: config, composer: composer)
    if let prefill = config.prefillText, !config.isEditMode, applyPrefill(prefill, to: composer) {
      config.onPrefillApplied?()
    }
    if let hint = config.hintMessage, hint != lastHintMessage {
      composer.showHint(hint)
      config.onHintShown?()
    }
    lastHintMessage = config.hintMessage
  }

  /// A stored draft fills the composer once per conversation, only while it is
  /// empty. A Siri/Shortcuts handoff waiting when the chat opens is the newer
  /// intent and wins for both chat kinds: it replaces the stored draft, so the
  /// field and the list preview never disagree.
  private func restoreDraftIfNeeded(config: InlineComposerConfig, composer: ChatComposerView) {
    guard let key = config.draftKey, key != restoredDraftKey else { return }
    restoredDraftKey = key
    guard !config.isEditMode else { return }
    switch ChatComposerDraftRestore.action(
      composerText: composer.text,
      storedDraft: draftStore.text(for: key),
      hasPendingPrefill: config.prefillText != nil
    ) {
    case .restore(let draft):
      composer.text = draft
      config.onTextChanged?(draft)
      untouchedRestoredDraft = draft
    case .adopt(let text):
      draftStore.save(text, for: key)
    case .leave:
      break
    }
  }

  /// Editing borrows the field; once it ends (saved or cancelled) the unsent
  /// draft it displaced comes back, so the field matches the list's preview.
  private func restoreDraftAfterEditing(config: InlineComposerConfig, composer: ChatComposerView) {
    guard config.boundText == nil, composer.trimmedText.isEmpty,
          let key = config.draftKey, let draft = draftStore.text(for: key) else { return }
    composer.text = draft
    config.onTextChanged?(draft)
  }

  /// Applies an external draft only when doing so cannot overwrite user text
  /// or an active edit session.
  private func applyPrefill(_ text: String, to composer: ChatComposerView) -> Bool {
    let showsUntouchedDraft = untouchedRestoredDraft != nil && composer.text == untouchedRestoredDraft
    guard !composer.isEditMode, composer.trimmedText.isEmpty || showsUntouchedDraft else { return false }
    untouchedRestoredDraft = nil
    composer.text = text
    config?.onTextChanged?(text)
    if let key = config?.draftKey { draftStore.save(text, for: key) }
    return true
  }

  // MARK: - Mounting

  private func mountComposer(fontManager: FontManager) -> ChatComposerView {
    let composer = ChatComposerView(fontManager: fontManager)
    composer.themeManager = themeManager
    composer.delegate = self
    install(composer)
    self.composer = composer
    publishLayout()
    return composer
  }

  private func mountStateBar(reason: String, fontManager: FontManager) {
    let bar = stateBar ?? {
      let bar = ChatComposerStateBar(fontManager: fontManager)
      install(bar)
      stateBar = bar
      return bar
    }()
    if bar.reason != reason { bar.reason = reason }
    publishLayout()
  }

  private func install(_ view: UIView) {
    guard let containerView else { return }
    containerView.addSubview(view)
    NSLayoutConstraint.activate([
      view.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
      view.trailingAnchor.constraint(equalTo: containerView.trailingAnchor)
    ])
    installBottomConstraints(for: view, in: containerView)
    containerView.layoutIfNeeded()
  }

  /// Pins the bar's bottom edge: on the keyboard layout guide, above the resting
  /// clearance, and under the notification fallback's ceiling.
  private func installBottomConstraints(for view: UIView, in containerView: UIView) {
    if #available(iOS 17.0, *) {
      // Track the keyboard directly from the container's bottom so a visible tab
      // bar's clearance is never double-counted when the keyboard opens, while
      // `restingBottomInset` holds the composer cleanly above the tab bar when closed.
      containerView.keyboardLayoutGuide.usesBottomSafeArea = false
      let keyboardCeiling = view.bottomAnchor.constraint(
        lessThanOrEqualTo: containerView.keyboardLayoutGuide.topAnchor
      )
      let restCeiling = view.bottomAnchor.constraint(
        lessThanOrEqualTo: containerView.bottomAnchor,
        constant: -restingBottomInset
      )
      let restAnchor = view.bottomAnchor.constraint(
        equalTo: containerView.bottomAnchor,
        constant: -restingBottomInset
      )
      restAnchor.priority = .defaultHigh
      let keyboardFallback = view.bottomAnchor.constraint(
        lessThanOrEqualTo: containerView.bottomAnchor,
        constant: -keyboardFallbackClearance
      )
      bottomConstraint = keyboardCeiling
      restCeilingConstraint = restCeiling
      restAnchorConstraint = restAnchor
      keyboardFallbackConstraint = keyboardFallback
      NSLayoutConstraint.activate([keyboardCeiling, restCeiling, restAnchor, keyboardFallback])
    } else {
      let bottom = containerView.keyboardLayoutGuide.topAnchor.constraint(equalTo: view.bottomAnchor)
      bottomConstraint = bottom
      bottom.isActive = true
    }
  }

  /// Replaces the bar's bottom constraints with fresh ones. When Auto Layout
  /// has given up on one of them to resolve a conflict (a transition can leave
  /// the container shorter than the keyboard for a pass), it can keep ignoring
  /// it for the life of the screen, and neither the keyboard guide nor a new
  /// fallback constant moves the bar. Constraints added afresh are honoured.
  private func rebuildBottomConstraints() {
    guard let containerView, let view = mountedView else { return }
    NSLayoutConstraint.deactivate(
      [bottomConstraint, restCeilingConstraint, restAnchorConstraint, keyboardFallbackConstraint].compactMap { $0 }
    )
    installBottomConstraints(for: view, in: containerView)
  }

  /// Updates the bottom resting clearance (visible tab bar or home indicator) used
  /// when the keyboard is closed, without adding to keyboard overlap when open.
  func updateRestingBottomInset(_ inset: CGFloat) {
    guard inset.isFinite else { return }
    let clamped = max(0, inset)
    guard abs(clamped - restingBottomInset) > 0.5 else { return }
    restingBottomInset = clamped
    restCeilingConstraint?.constant = -clamped
    restAnchorConstraint?.constant = -clamped
  }

  /// Removing the view also retires callbacks held by a previously open menu.
  private func unmountComposer() {
    guard let composer else { return }
    composer.endEditing(true)
    composer.delegate = nil
    composer.removeFromSuperview()
    self.composer = nil
    bottomConstraint = nil
    restCeilingConstraint = nil
    restAnchorConstraint = nil
    keyboardFallbackConstraint = nil
    restoredDraftKey = nil
    untouchedRestoredDraft = nil
    publishLayout()
  }

  private func unmountStateBar() {
    guard let stateBar else { return }
    stateBar.removeFromSuperview()
    self.stateBar = nil
    bottomConstraint = nil
    restCeilingConstraint = nil
    restAnchorConstraint = nil
    keyboardFallbackConstraint = nil
    publishLayout()
  }

  // MARK: - Keyboard

  /// The composer widens as a docked keyboard comes up and narrows as it goes,
  /// in the keyboard's own motion. While the fallback holds the bar, it follows
  /// each later keyboard move, so the bar and the keyboard travel together.
  @objc private func keyboardWillChangeFrame(_ notification: Notification) {
    guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
    let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
    let overlap = keyboardOverlap(screenFrame: frame)
    setComposerExpanded(overlap > 0, duration: duration)
    guard keyboardFallbackClearance > 0 else { return }
    setKeyboardFallbackClearance(overlap, duration: duration)
  }

  /// Once the keyboard has settled, checks where the bar actually is. When the
  /// keyboard layout guide has not moved, the bar still sits under the
  /// keyboard, and the fallback lifts it to the keyboard's top edge.
  @objc private func keyboardDidChangeFrame(_ notification: Notification) {
    guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
          let containerView, let view = mountedView
    else { return }
    let overlap = keyboardOverlap(screenFrame: frame)
    guard overlap > 0 else {
      setKeyboardFallbackClearance(0, duration: nil)
      return
    }
    containerView.layoutIfNeeded()
    // Already holding the bar: hand it back once the guide has caught up, so
    // the interactive swipe down moves the bar with the keyboard again;
    // otherwise stay on the keyboard's settled frame.
    if keyboardFallbackClearance > 0 {
      let guideTracks = ChatComposerKeyboardGeometry.guideTracksKeyboard(
        guideTop: containerView.keyboardLayoutGuide.layoutFrame.minY,
        containerMaxY: containerView.bounds.maxY,
        keyboardOverlap: overlap
      )
      setKeyboardFallbackClearance(guideTracks ? 0 : overlap, duration: nil)
      return
    }
    let clearance = ChatComposerKeyboardGeometry.fallbackClearance(
      barMaxY: view.frame.maxY,
      containerMaxY: containerView.bounds.maxY,
      keyboardOverlap: overlap
    )
    guard clearance > 0 else { return }
    liftBarOntoKeyboard(view, in: containerView, overlap: overlap)
  }

  /// The keyboard settled over the bar. Rebuilds the bar's bottom constraints
  /// with the fallback ceiling at the keyboard's top, so the bar comes up even
  /// when the old constraints are no longer honoured, and logs the geometry.
  private func liftBarOntoKeyboard(_ view: UIView, in containerView: UIView, overlap: CGFloat) {
    let guideTop = containerView.keyboardLayoutGuide.layoutFrame.minY
    let barMaxY = view.frame.maxY
    let containerMaxY = containerView.bounds.maxY
    let ceilingActive = bottomConstraint?.isActive ?? false
    Self.logger.error(
      "Keyboard covered the composer: bar maxY \(barMaxY, privacy: .public), container maxY \(containerMaxY, privacy: .public), keyboard overlap \(overlap, privacy: .public), guide top \(guideTop, privacy: .public), ceiling active \(ceilingActive, privacy: .public)"
    )
    keyboardFallbackClearance = overlap
    rebuildBottomConstraints()
    CatbirdUIMotion.animate(timing: keyboardTiming(duration: nil)) { [weak containerView] in
      containerView?.layoutIfNeeded()
    }
    let liftedMaxY = view.frame.maxY
    if liftedMaxY > containerMaxY - overlap + 1 {
      Self.logger.error("Composer still under the keyboard after rebuilding: bar maxY \(liftedMaxY, privacy: .public)")
    }
  }

  @objc private func keyboardWillHide(_ notification: Notification) {
    let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
    setComposerExpanded(false, duration: duration)
    setKeyboardFallbackClearance(0, duration: duration)
  }

  /// Morphs the composer between its resting width and its full typing width.
  private func setComposerExpanded(_ expanded: Bool, duration: Double?) {
    guard let composer, composer.isExpanded != expanded, let containerView else { return }
    guard containerView.window != nil else {
      composer.setExpanded(expanded)
      return
    }
    containerView.layoutIfNeeded()
    CatbirdUIMotion.animate(timing: keyboardTiming(duration: duration)) { [weak containerView] in
      composer.setExpanded(expanded)
      containerView?.layoutIfNeeded()
    }
  }

  /// The keyboard's own duration as a critically damped spring, or the instant
  /// intent when a notification gives none. Reduce Motion gets an ease-out.
  private func keyboardTiming(duration: Double?) -> CatbirdUIMotion.Timing {
    let reduceMotion = UIAccessibility.isReduceMotionEnabled
    guard let duration, duration > 0 else { return CatbirdUIMotion.timing(.instant, reduceMotion: reduceMotion) }
    return CatbirdUIMotion.Timing(duration: duration, dampingRatio: reduceMotion ? nil : 1)
  }

  /// Lets go of the fallback as soon as the keyboard layout guide holds the bar
  /// at the keyboard's top itself, so the guide alone tracks the interactive
  /// swipe down. The bar does not move. Called after every container layout.
  func reconcileKeyboardFallback() {
    guard keyboardFallbackClearance > 0,
          let containerView, let constraint = keyboardFallbackConstraint,
          ChatComposerKeyboardGeometry.guideTracksKeyboard(
            guideTop: containerView.keyboardLayoutGuide.layoutFrame.minY,
            containerMaxY: containerView.bounds.maxY,
            keyboardOverlap: keyboardFallbackClearance
          )
    else { return }
    keyboardFallbackClearance = 0
    constraint.constant = 0
  }

  /// The keyboard's overlap with the container, from a frame in screen
  /// coordinates (as the keyboard notifications give it).
  private func keyboardOverlap(screenFrame: CGRect) -> CGFloat {
    guard let containerView, let window = containerView.window else { return 0 }
    let frame: CGRect
    let screenMaxY: CGFloat
    if let screen = window.windowScene?.screen {
      frame = containerView.convert(screenFrame, from: screen.coordinateSpace)
      screenMaxY = containerView.convert(screen.bounds, from: screen.coordinateSpace).maxY
    } else {
      frame = containerView.convert(screenFrame, from: window)
      screenMaxY = containerView.convert(window.bounds, from: window).maxY
    }
    return ChatComposerKeyboardGeometry.overlap(
      keyboardFrame: frame,
      containerBounds: containerView.bounds,
      screenMaxY: screenMaxY
    )
  }

  /// Moves the bar to `clearance` above the container's bottom (zero lets the
  /// keyboard layout guide and resting inset place it), relaying out the
  /// container so the transcript's bottom inset follows. A keyboard
  /// `duration` matches the keyboard's own move.
  private func setKeyboardFallbackClearance(_ clearance: CGFloat, duration: Double?) {
    guard abs(clearance - keyboardFallbackClearance) > 0.5 else { return }
    keyboardFallbackClearance = clearance
    guard let constraint = keyboardFallbackConstraint, let containerView else { return }
    CatbirdUIMotion.animate(timing: keyboardTiming(duration: duration)) { [weak containerView] in
      constraint.constant = -clearance
      containerView?.layoutIfNeeded()
    }
  }

  private func publishLayout() {
    guard let view = mountedView else {
      onLayoutChange?(0, nil)
      return
    }
    let width = containerView?.bounds.width ?? view.bounds.width
    let height = view.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    ).height
    onLayoutChange?(height, view.topAnchor)
  }

  /// Re-measures after the container's width changes.
  func containerDidLayout() {
    publishLayout()
  }

  private func owns(_ composer: ChatComposerView) -> Bool {
    composer === self.composer && config != nil
  }
}

// MARK: - ChatComposerDelegate

extension ChatComposerHost: ChatComposerDelegate {
  func composerDidFocus(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onFocus?()
  }

  func composerDidChangeHeight(_ composer: ChatComposerView, height: CGFloat) {
    guard owns(composer) else { return }
    onLayoutChange?(height, composer.topAnchor)
  }

  func composerDidChangeText(_ composer: ChatComposerView, text: String) {
    untouchedRestoredDraft = nil
    guard owns(composer), let config else { return }
    config.onTextChanged?(text)
    if !composer.isEditMode, let key = config.draftKey {
      draftStore.save(text, for: key)
    }
  }

  func composerDidTapSend(_ composer: ChatComposerView, text: String) {
    guard owns(composer), let config else { return }
    if !composer.isEditMode, let key = config.draftKey {
      draftStore.clear(key)
    }
    // The data source raises its scroll-to-bottom trigger when the send is
    // appended, which is the transcript's one scroll for this send.
    config.onSend(text)
  }

  func composerDidTapAttach(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onAttachTapped()
  }

  func composerDidChangeTypingState(_ composer: ChatComposerView, isTyping: Bool) {
    guard owns(composer) else { return }
    config?.onTypingChanged?(isTyping)
  }

  func composerDidTapPhoto(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onPhotoPicker?()
  }

  func composerDidTapGif(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onGifPicker?()
  }

  func composerDidTapSharePost(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onPostPicker?()
  }

  func composerDidPasteImage(_ composer: ChatComposerView, data: Data) {
    guard owns(composer), composer.capabilities.allowsImages else { return }
    config?.onPasteImage?(data)
  }

  func composerDidRemoveAttachment(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onEmbedRemoved?()
  }

  func composerDidTapCancelReply(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onCancelReply?()
  }

  func composerDidTapCancelEdit(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onCancelEdit?()
  }

  func composerDidStartVoiceRecording(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onVoiceRecordingStarted?()
  }

  func composerDidLockVoiceRecording(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onVoiceRecordingLocked?()
  }

  func composerDidStopVoiceRecording(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onVoiceRecordingStopped?()
  }

  func composerDidCancelVoiceRecording(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onVoiceRecordingCancelled?()
  }

  func composerDidTapSendVoice(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onVoicePreviewSend?()
  }

  func composerDidTapDiscardVoice(_ composer: ChatComposerView) {
    guard owns(composer) else { return }
    config?.onVoicePreviewDiscard?()
  }
}
#endif
