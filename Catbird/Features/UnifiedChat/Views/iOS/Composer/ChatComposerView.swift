#if os(iOS)
  import SwiftUI
import UIKit

/// The one iOS chat composer, used by Bluesky DMs and encrypted chats alike.
/// What it offers (attachments, reply, edit, voice, a character limit) comes
/// from `capabilities`; its geometry comes from `ChatComposerEditorMetrics`.
///
/// Layout, inside a glass surface:
/// - a column of optional rows (edit, reply, attachment) that share the text's
///   leading edge, collapsing to nothing when none is shown;
/// - the input row: plus, text, send/mic. Controls are centred on the first
///   line and stay on the last line as the text wraps.
final class ChatComposerView: UIView {
  weak var delegate: ChatComposerDelegate?
  let fontManager: FontManager

  // MARK: - Configuration

  var capabilities: ChatComposerCapabilities = .encrypted {
    didSet {
      guard oldValue != capabilities else { return }
      applyCapabilities()
    }
  }

  var text: String {
    get { textView.text ?? "" }
    set {
      guard newValue != textView.text else { return }
      textView.text = newValue
      textDidChange(fromUser: false)
    }
  }

  var placeholderText: String = String(localized: "Message", comment: "Default placeholder text in the chat composer") {
    didSet { updatePlaceholder() }
  }

  /// Sending is paused (for example during encrypted-session recovery): the send
  /// control is disabled and taps keep the draft.
  var isSendBlocked = false {
    didSet {
      guard oldValue != isSendBlocked else { return }
      updateControls(animated: true)
    }
  }

  var attachment: ChatComposerAttachment? {
    didSet {
      guard oldValue != attachment else { return }
      updateRows(animated: true)
      updateControls(animated: true)
    }
  }

  var reply: ChatComposerReply? {
    didSet {
      guard oldValue != reply else { return }
      updateRows(animated: true)
    }
  }

  var isEditMode = false {
    didSet {
      guard oldValue != isEditMode else { return }
      textView.isImagePasteSuspended = isEditMode
      if !isEditMode {
          editErrorMessage = nil
        textView.text = ""
        textDidChange(fromUser: false)
      }
      updatePlaceholder()
      updateRows(animated: true)
      updateControls(animated: true)
    }
  }

    var editErrorMessage: String? {
      didSet {
        guard oldValue != editErrorMessage else { return }
        updateRows(animated: true)
      }
    }

  /// Change through `setMode(_:animated:)`, which also swaps the visible panel.
  internal(set) var mode: ComposerMode = .compose

    /// Use the same palette for the input prompt and the menu above the keyboard.
    weak var themeManager: ThemeManager? {
      didSet { updatePromptColor() }
    }

  let keyboardMenu = KeyboardMenuController()
  /// Whether the glass menu over the keyboard is open. The plus button steps aside
  /// meanwhile, since the menu grows out of it.
  var isKeyboardMenuOpen = false

    // MARK: - Mention State

    var internalMentionSuggester: ChatMentionSuggester?
    weak var externalMentionSuggester: ChatMentionSuggester?
    var presentsMentionsInternally = true
    var mentionOverlayHost: UIHostingController<AnyView>?
    var isApplyingMentionSelection = false

  // MARK: - Subviews

  let glassView = ChatComposerGlass.makeView()
  let textView = ChatComposerTextView()
  let placeholderLabel = UILabel()
  let attachButton = ChatComposerHitButton(type: .system)
  let sendButton = ChatComposerHitButton(type: .system)
  let voiceButton = ChatComposerHitButton(type: .system)
  let counterLabel = UILabel()
  /// Holds the counter on its own line, inset from the glass's curved corner.
  let counterRow = UIView()
  let hintLabel = ChatComposerHintLabel()
  let voicePanel: ChatComposerVoicePanel
  let columnStack = UIStackView()
  let rowsContainer = UIView()
  let rowsStack = UIStackView()
  let inputRow = UIView()
  let editRow: ChatComposerAccessoryRow
  let replyRow: ChatComposerAccessoryRow
  let attachmentRow: ChatComposerAccessoryRow

  // MARK: - Layout State

  private var textHeightConstraint: NSLayoutConstraint!
  private var controlInsetConstraints: [NSLayoutConstraint] = []
  private var minimumTextHeight = ChatComposerEditorMetrics.floorHeight
  private var maximumTextHeight = ChatComposerEditorMetrics.floorHeight * 3
  private var wasTyping = false
  private var restingWidthConstraints: [NSLayoutConstraint] = []
  private var expandedWidthConstraints: [NSLayoutConstraint] = []
  /// Whether the glass spans the full width (the keyboard is up) rather than
  /// matching the thread reply bar's resting width.
  private(set) var isExpanded = false
  var voiceGesture = ChatComposerVoiceGesture()
  var voicePressOrigin: CGPoint = .zero
  var voiceRecordingStart: Date?
  var hasLockedRecording = false
  var hasCancelledRecording = false

  static let controlSize = ControlHeight.sm - Space.xs
  private static let verticalPadding = Space.xs
  private static let horizontalPadding = Space.sm

  // MARK: - Init

  init(fontManager: FontManager) {
    self.fontManager = fontManager
    self.voicePanel = ChatComposerVoicePanel(fontManager: fontManager)
    self.editRow = ChatComposerAccessoryRow(fontManager: fontManager)
    self.replyRow = ChatComposerAccessoryRow(fontManager: fontManager)
    self.attachmentRow = ChatComposerAccessoryRow(fontManager: fontManager)
    super.init(frame: .zero)
    setUpViews()
    setUpConstraints()
    setUpControls()
    setUpVoice()
      ChatComposerTypography.install(on: self, using: fontManager) { $0.applyFonts() }
    applyCapabilities()
    updateRows(animated: false)
    updateControls(animated: false)
      let mentionTraits: [UITrait] = [UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]
      registerForTraitChanges(mentionTraits) { (composer: Self, _) in
        composer.syncMentionOverlay()
      }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // MARK: - Setup

  private func setUpViews() {
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    accessibilityIdentifier = "chat.composer"
    addSubview(glassView)
    addSubview(hintLabel)

    columnStack.axis = .vertical
    columnStack.spacing = Space.xs
    columnStack.translatesAutoresizingMaskIntoConstraints = false
    glassView.contentView.addSubview(columnStack)

    rowsStack.axis = .vertical
    rowsStack.spacing = Space.xs
    rowsStack.translatesAutoresizingMaskIntoConstraints = false
    rowsContainer.addSubview(rowsStack)
    for row in [editRow, replyRow, attachmentRow] {
      row.isHidden = true
      rowsStack.addArrangedSubview(row)
    }
    columnStack.addArrangedSubview(rowsContainer)
    columnStack.addArrangedSubview(inputRow)
    // The counter gets its own trailing line under the text, so it never covers typed text.
    counterRow.isHidden = true
    counterRow.addSubview(counterLabel)
    columnStack.addArrangedSubview(counterRow)

    textView.backgroundColor = .clear
    textView.textContainerInset = UIEdgeInsets(
      top: ChatComposerEditorMetrics.textInset, left: 0, bottom: ChatComposerEditorMetrics.textInset, right: 0)
    textView.textContainer.lineFragmentPadding = 0
    textView.isScrollEnabled = false
    textView.showsVerticalScrollIndicator = false
    textView.adjustsFontForContentSizeCategory = true
    textView.translatesAutoresizingMaskIntoConstraints = false
    textView.accessibilityIdentifier = "chat.composer.textInput"
    textView.delegate = self

      observePromptColor()
    placeholderLabel.numberOfLines = 1
    placeholderLabel.adjustsFontForContentSizeCategory = true
    placeholderLabel.isAccessibilityElement = false
    placeholderLabel.isUserInteractionEnabled = false
    placeholderLabel.translatesAutoresizingMaskIntoConstraints = false

    counterLabel.adjustsFontForContentSizeCategory = true
    counterLabel.textAlignment = .right
    counterLabel.translatesAutoresizingMaskIntoConstraints = false

    for view in [attachButton, textView, placeholderLabel, sendButton, voiceButton] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      inputRow.addSubview(view)
    }
    glassView.contentView.addSubview(voicePanel)
    // Compose mode shows the input row; the panel only fades in for voice.
    voicePanel.alpha = 0
  }

  private func setUpConstraints() {
    let verticalPadding = Self.verticalPadding
    let horizontalPadding = Self.horizontalPadding
    let content = glassView.contentView
    textHeightConstraint = textView.heightAnchor.constraint(equalToConstant: minimumTextHeight)
    textHeightConstraint.priority = .required - 1

    for button in [attachButton, sendButton, voiceButton] {
      NSLayoutConstraint.activate([
        button.widthAnchor.constraint(equalToConstant: Self.controlSize),
        button.heightAnchor.constraint(equalToConstant: Self.controlSize)
      ])
      let bottom = button.bottomAnchor.constraint(equalTo: textView.bottomAnchor)
      controlInsetConstraints.append(bottom)
    }

    restingWidthConstraints = ChatComposerGlass.horizontalConstraints(for: glassView, in: self)
    expandedWidthConstraints = ChatComposerGlass.expandedHorizontalConstraints(for: glassView, in: self)
    NSLayoutConstraint.activate(controlInsetConstraints + restingWidthConstraints + [
      glassView.topAnchor.constraint(equalTo: topAnchor, constant: Space.xs),
      glassView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Space.sm),

      columnStack.topAnchor.constraint(equalTo: content.topAnchor, constant: verticalPadding),
      columnStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: horizontalPadding),
      columnStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -horizontalPadding),
      columnStack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -verticalPadding),

      // Rows share the typed text's leading edge and the send control's trailing edge.
      rowsStack.topAnchor.constraint(equalTo: rowsContainer.topAnchor),
      rowsStack.bottomAnchor.constraint(equalTo: rowsContainer.bottomAnchor),
      rowsStack.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
      rowsStack.trailingAnchor.constraint(equalTo: sendButton.trailingAnchor),

      attachButton.leadingAnchor.constraint(equalTo: inputRow.leadingAnchor),
      textView.leadingAnchor.constraint(equalTo: attachButton.trailingAnchor, constant: Space.sm),
      textView.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -Space.sm),
      textView.topAnchor.constraint(equalTo: inputRow.topAnchor),
      textView.bottomAnchor.constraint(equalTo: inputRow.bottomAnchor),
      textHeightConstraint,
      sendButton.trailingAnchor.constraint(equalTo: inputRow.trailingAnchor),
      voiceButton.centerXAnchor.constraint(equalTo: sendButton.centerXAnchor),

      // The placeholder sits exactly where the first typed glyph will.
      placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
      placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: textView.trailingAnchor),
      placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor, constant: ChatComposerEditorMetrics.textInset),

      voicePanel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: horizontalPadding),
      voicePanel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -horizontalPadding),
      voicePanel.centerYAnchor.constraint(equalTo: inputRow.centerYAnchor),

      counterLabel.topAnchor.constraint(equalTo: counterRow.topAnchor),
      counterLabel.bottomAnchor.constraint(equalTo: counterRow.bottomAnchor),
      counterLabel.leadingAnchor.constraint(greaterThanOrEqualTo: counterRow.leadingAnchor),
      counterLabel.trailingAnchor.constraint(equalTo: counterRow.trailingAnchor, constant: -Space.sm),

      hintLabel.bottomAnchor.constraint(equalTo: glassView.topAnchor, constant: -Space.xs),
      hintLabel.trailingAnchor.constraint(equalTo: glassView.trailingAnchor),
      hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: glassView.leadingAnchor)
    ])
  }

  // MARK: - Fonts & Metrics

  private func applyFonts() {
    traitCollection.performAsCurrent {
      let body = AppUIFont.font(fontManager, size: Typography.Size.body, weight: .regular, textStyle: .body)
      textView.font = body
      placeholderLabel.font = body
      counterLabel.font = AppUIFont.font(
        fontManager, size: Typography.Size.caption, weight: .regular, textStyle: .caption1, monospacedDigits: true)
      hintLabel.font = AppUIFont.font(
        fontManager, size: Typography.Size.footnote, weight: .medium, textStyle: .footnote)
      minimumTextHeight = ChatComposerEditorMetrics.minimumHeight(for: body)
      maximumTextHeight = ChatComposerEditorMetrics.maximumHeight(for: body)
    }
    let inset = ChatComposerEditorMetrics.controlBottomInset(
      singleLineHeight: minimumTextHeight, controlSize: Self.controlSize)
    for constraint in controlInsetConstraints { constraint.constant = -inset }
    let symbol = UIImage.SymbolConfiguration(pointSize: CatbirdButtonSize.sm.iconGlyphSize, weight: .semibold)
    for button in [attachButton, sendButton, voiceButton] {
      var config = button.configuration
      config?.preferredSymbolConfigurationForImage = symbol
      button.configuration = config
    }
    updateTextHeight(animated: false)
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    // The glass menu is drawn in another window; it must not outlive the composer.
    if window == nil { keyboardMenu.tearDown() }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    ChatComposerGlass.applyCornerRadius(to: glassView)
    updateTextHeight(animated: false)
  }

  /// Height of the composer at its current width (glass plus outer margins).
  var fittingHeight: CGFloat {
    systemLayoutSizeFitting(
      CGSize(width: bounds.width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    ).height
  }

  // MARK: - Width

  /// Switches the glass between its resting width and the full width it takes
  /// while the keyboard is up. The caller animates the superview's layout so
  /// the glass morphs with the keyboard.
  func setExpanded(_ expanded: Bool) {
    guard expanded != isExpanded else { return }
    isExpanded = expanded
    if expanded {
      NSLayoutConstraint.deactivate(restingWidthConstraints)
      NSLayoutConstraint.activate(expandedWidthConstraints)
    } else {
      NSLayoutConstraint.deactivate(expandedWidthConstraints)
      NSLayoutConstraint.activate(restingWidthConstraints)
    }
    setNeedsLayout()
  }

  // MARK: - Height Changes

  /// The single place the composer's height changes. The delegate hears about the
  /// new height inside the same animation, so the transcript moves with it.
  func performHeightChange(animated: Bool, _ changes: @escaping @MainActor () -> Void) {
    guard animated, window != nil else {
      changes()
      setNeedsLayout()
      delegate?.composerDidChangeHeight(self, height: fittingHeight)
      return
    }
    CatbirdUIMotion.animate(.instant) { [weak self] in
      guard let self else { return }
      changes()
      self.superview?.layoutIfNeeded()
      self.delegate?.composerDidChangeHeight(self, height: self.fittingHeight)
    }
  }

  func updateTextHeight(animated: Bool) {
    let width = textView.bounds.width > 0 ? textView.bounds.width : max(1, bounds.width - Space.x6l * 2)
    let fitting = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    let minimum = minimumTextHeight
    let target = min(max(fitting, minimum), max(minimum, maximumTextHeight))
    let scrolls = fitting > maximumTextHeight
    if textView.isScrollEnabled != scrolls { textView.isScrollEnabled = scrolls }
    guard abs(target - textHeightConstraint.constant) > 0.5 else { return }
    performHeightChange(animated: animated) { [weak self] in
      self?.textHeightConstraint.constant = target
    }
  }

  // MARK: - Text

  func textDidChange(fromUser: Bool) {
    updatePlaceholder()
    updateControls(animated: true)
    updateTextHeight(animated: fromUser)
      if fromUser {
        updateMentionQueryIfNeeded()
      } else if text.isEmpty {
        dismissMentions(rememberCurrentQuery: false)
      }
    guard fromUser else { return }
    delegate?.composerDidChangeText(self, text: text)
    let isTyping = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if isTyping != wasTyping {
      wasTyping = isTyping
      delegate?.composerDidChangeTypingState(self, isTyping: isTyping)
    }
  }

  private func updatePlaceholder() {
    placeholderLabel.text = isEditMode
      ? String(localized: "Edit message", comment: "Placeholder text in chat composer when editing a message")
      : placeholderText
    placeholderLabel.isHidden = !text.isEmpty
    textView.accessibilityLabel = placeholderLabel.text
  }

  var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  var characterBudget: ChatComposerCharacterBudget {
    ChatComposerCharacterBudget(text: text, limit: capabilities.characterLimit)
  }

  var hasSendableContent: Bool {
    !trimmedText.isEmpty || attachment != nil
  }

  var canSend: Bool {
    hasSendableContent && !isSendBlocked && !characterBudget.isOverLimit && mode == .compose
  }

  // MARK: - Send

  @objc func sendTapped() {
    guard canSend else { return }
      dismissMentions(rememberCurrentQuery: false)
    let message = text
    if !isEditMode {
      textView.text = ""
      textDidChange(fromUser: false)
      if wasTyping {
        wasTyping = false
        delegate?.composerDidChangeTypingState(self, isTyping: false)
      }
    }
    delegate?.composerDidTapSend(self, text: message)
  }

  // MARK: - Hit Testing

  /// The compact controls draw at `controlSize` and answer touches across
  /// `ControlHeight.minHitTarget`. Their ancestors are no larger than the
  /// controls, so UIKit would drop a touch in the widened margin before it
  /// reached them. Such a touch is handed to the control here.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      if let overlay = visibleMentionOverlayView {
        let overlayPoint = convert(point, to: overlay)
        if overlay.point(inside: overlayPoint, with: event) {
          return true
        }
      }
      return super.point(inside: point, with: event)
    }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      if let overlay = visibleMentionOverlayView {
        let overlayPoint = convert(point, to: overlay)
        if overlay.point(inside: overlayPoint, with: event),
          let overlayHit = overlay.hitTest(overlayPoint, with: event)
        {
          return overlayHit
        }
      }
    guard let hit = super.hitTest(point, with: event) else { return nil }
    if hit is UIControl || hit.isDescendant(of: textView) { return hit }
    return ChatComposerHitButton.widenedTarget(at: point, in: self, with: event) ?? hit
  }
}

// MARK: - UITextViewDelegate

extension ChatComposerView: UITextViewDelegate {
  func textViewDidBeginEditing(_ textView: UITextView) {
    delegate?.composerDidFocus(self)
      updateMentionQueryIfNeeded()
  }

    func textViewDidEndEditing(_ textView: UITextView) {
      dismissMentions(rememberCurrentQuery: false)
    }

  func textViewDidChange(_ textView: UITextView) {
    textDidChange(fromUser: true)
  }

    func textViewDidChangeSelection(_ textView: UITextView) {
      guard textView.isFirstResponder else { return }
      updateMentionQueryIfNeeded()
    }
}
#endif
