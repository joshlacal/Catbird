#if os(iOS)
import SwiftUI
import UIKit

// MARK: - Controls, rows and modes

extension ChatComposerView {
  func setUpControls() {
    var attach = UIButton.Configuration.plain()
    attach.image = UIImage(systemName: "plus")
    attach.baseForegroundColor = .label
    attach.background.backgroundColor = .tertiarySystemFill
    attach.cornerStyle = .capsule
    attach.contentInsets = .zero
    attachButton.configuration = attach
    attachButton.addTarget(self, action: #selector(attachTapped), for: .touchUpInside)
    keyboardMenu.attach(to: attachButton)
    attachButton.accessibilityLabel = String(
      localized: "Add attachment", comment: "Accessibility label for the chat composer attachment menu button")

    var send = UIButton.Configuration.filled()
    send.image = UIImage(systemName: "arrow.up")
    send.cornerStyle = .capsule
    send.contentInsets = .zero
    sendButton.configuration = send
    sendButton.accessibilityIdentifier = "chat.composer.sendButton"
    sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
    let sendInk = ChatComposerGlass.onAccent(tintOf: sendButton)
    sendButton.configurationUpdateHandler = { button in
      var config = button.configuration
      config?.baseBackgroundColor = button.isEnabled ? .tintColor : .tertiarySystemFill
      config?.baseForegroundColor = button.isEnabled ? sendInk : .tertiaryLabel
      button.configuration = config
    }

    var voice = UIButton.Configuration.plain()
    voice.image = UIImage(systemName: "mic.fill")
    voice.baseForegroundColor = .label
    voice.background.backgroundColor = .tertiarySystemFill
    voice.cornerStyle = .capsule
    voice.contentInsets = .zero
    voiceButton.configuration = voice
    voiceButton.accessibilityLabel = String(
      localized: "Record voice message", comment: "Accessibility label for the voice recording button")
    voiceButton.accessibilityHint = String(
      localized: "Touch and hold to record.", comment: "Accessibility hint for the voice recording button")

    editRow.configure(.init(
      systemImage: "square.and.pencil",
      title: String(localized: "Editing Message", comment: "Banner label above the chat composer when editing a sent message"),
      subtitle: nil, thumbnail: nil,
      dismissLabel: String(localized: "Cancel edit", comment: "Accessibility label for button canceling message edit mode")))
    editRow.onDismiss = { [weak self] in
      guard let self else { return }
      self.delegate?.composerDidTapCancelEdit(self)
    }
    replyRow.onDismiss = { [weak self] in
      guard let self else { return }
      self.delegate?.composerDidTapCancelReply(self)
    }
    attachmentRow.onDismiss = { [weak self] in
      guard let self else { return }
      self.attachment = nil
      self.delegate?.composerDidRemoveAttachment(self)
    }

      textView.onMentionKeyPress = { [weak self] key in
        self?.handleMentionKeyPress(key) ?? false
      }

    textView.onHardwareReturn = { [weak self] in
      guard let self, self.mode == .compose else { return false }
      self.sendTapped()
      return true
    }
  }

  // MARK: - Capabilities

  func applyCapabilities() {
    // The plus button opens the glass menu over the keyboard from `attachTapped`.
    attachButton.menu = nil
    attachButton.showsMenuAsPrimaryAction = false
    if capabilities.allowsImages {
      textView.onPasteImage = { [weak self] data in
        guard let self else { return }
        self.delegate?.composerDidPasteImage(self, data: data)
      }
    } else {
      textView.onPasteImage = nil
    }
    if !capabilities.allowsReply { reply = nil }
    updateControls(animated: false)
    updateTextHeight(animated: false)
  }

  // MARK: - Attachment menu

  /// The kinds the plus button offers, in `capabilities` order.
  var menuAttachmentKinds: [ChatComposerAttachmentKind] {
    capabilities.attachments.filter { $0.menuTitle != nil }
  }

  /// Whether the plus button has anything to offer.
  var hasAttachmentMenu: Bool { !menuAttachmentKinds.isEmpty }

  /// The glass menu's rows, top to bottom. The first kind in `capabilities` sits last,
  /// nearest the plus button.
  var keyboardMenuSections: [KeyboardMenuSection] {
    let entries = menuAttachmentKinds.reversed().compactMap { kind -> KeyboardMenuEntry? in
      guard let title = kind.menuTitle else { return nil }
      return KeyboardMenuEntry(
        id: kind.rawValue,
        title: title,
        systemImage: kind.systemImage,
          hue: kind.menuHue,
        action: { [weak self] in self?.pickAttachment(kind) }
      )
    }
    return entries.isEmpty ? [] : [KeyboardMenuSection(id: "attachments", iconStyle: .filled, entries: entries)]
  }

  func pickAttachment(_ kind: ChatComposerAttachmentKind) {
    switch kind {
    case .photo: delegate?.composerDidTapPhoto(self)
    case .gif: delegate?.composerDidTapGif(self)
    case .post: delegate?.composerDidTapSharePost(self)
    case .voice: break
    }
  }

    private var composerTheme: CatbirdThemeColors {
      CatbirdThemeColors.resolve(
        themeManager: themeManager,
        colorScheme: ColorScheme(traitCollection.userInterfaceStyle) ?? .light,
        contrast: ColorSchemeContrast(traitCollection.accessibilityContrast) ?? .standard
      )
    }

    func observePromptColor() {
      updatePromptColor()
      let traits: [UITrait] = [UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]
      registerForTraitChanges(traits) { (view: ChatComposerView, _) in
        view.updatePromptColor()
      }
      NotificationCenter.default.addObserver(
        self, selector: #selector(updatePromptColor), name: Notification.Name("ThemeChanged"), object: nil)
    }

    @objc func updatePromptColor() {
      placeholderLabel.textColor = UIColor(composerTheme.text(.secondary))
    }

    @objc func attachTapped() {
      guard hasAttachmentMenu, !isEditMode else { return }
      let theme = composerTheme
    keyboardMenu.toggle(
      sections: keyboardMenuSections,
      glyph: Image(systemName: "plus")
        .appFont(size: Typography.Size.body, weight: .medium, relativeTo: .body)
        .foregroundStyle(theme.text(.primary)),
      theme: theme,
      fontManager: fontManager,
      accessibilityIdentifier: "chat.composer.keyboardMenu",
      onOpenChange: { [weak self] isOpen in self?.setKeyboardMenuOpen(isOpen) }
    )
  }

  private func setKeyboardMenuOpen(_ isOpen: Bool) {
    isKeyboardMenuOpen = isOpen
    // The glyph drawn over the button takes over at once; the button steps aside with
    // no motion of its own, as the post composer's paperclip does.
    attachButton.alpha = isOpen || !(hasAttachmentMenu && !isEditMode) ? 0 : 1
    attachButton.accessibilityTraits = isOpen ? [.button, .selected] : .button
  }

  // MARK: - Send / Mic

  /// Morphs between send and mic, enables controls and shows the counter.
  func updateControls(animated: Bool) {
    let showsSend = !capabilities.allowsVoice || isEditMode || hasSendableContent
    sendButton.isEnabled = canSend
    let budget = characterBudget
    sendButton.accessibilityLabel = isEditMode
      ? String(localized: "Confirm edit", comment: "Accessibility label for button saving an edited message")
      : String(localized: "Send message", comment: "Accessibility label for the send message button")
    var send = sendButton.configuration
    send?.image = UIImage(systemName: isEditMode ? "checkmark" : "arrow.up")
    sendButton.configuration = send

    let hasMenu = hasAttachmentMenu && !isEditMode
    if !hasMenu { keyboardMenu.dismiss() }
    attachButton.isEnabled = hasMenu
    attachButton.isAccessibilityElement = hasMenu
    sendButton.isAccessibilityElement = showsSend
    voiceButton.isAccessibilityElement = !showsSend
    voiceButton.isUserInteractionEnabled = !showsSend
    sendButton.isUserInteractionEnabled = showsSend

    let counterWasHidden = counterRow.isHidden
    if let limit = budget.limit {
      counterLabel.text = "\(budget.length.formatted())/\(limit.formatted())"
      counterLabel.textColor = budget.isOverLimit
        ? UIColor(CatbirdSRGBColor.semanticDangerColor) : .secondaryLabel
      counterLabel.accessibilityLabel = budget.isOverLimit
        ? String(localized: "Message too long. \(budget.length) of \(limit) characters.",
          comment: "Accessibility label when message exceeds character limit (%1$lld = current length, %2$lld = maximum length)")
        : String(localized: "\(budget.length) of \(limit) characters",
          comment: "Accessibility label for character counter in message composer (%1$lld = current length, %2$lld = maximum length)")
    }
    if counterWasHidden == budget.showsCounter {
      performHeightChange(animated: animated) { [weak self] in
        self?.counterRow.isHidden = !budget.showsCounter
      }
    }

    let morph = { [weak self] in
      guard let self else { return }
      self.attachButton.alpha = hasMenu && !self.isKeyboardMenuOpen ? 1 : 0
      self.sendButton.alpha = showsSend ? 1 : 0
      self.sendButton.transform = showsSend ? .identity : CGAffineTransform(scaleX: 0.5, y: 0.5)
      self.voiceButton.alpha = showsSend ? 0 : 1
      self.voiceButton.transform = showsSend ? CGAffineTransform(scaleX: 0.5, y: 0.5) : .identity
    }
    CatbirdUIMotion.animate(.emphasis, animated: animated && window != nil, changes: morph)
  }

  // MARK: - Rows

  func updateRows(animated: Bool) {
    let showsEdit = isEditMode
    let showsReply = !isEditMode && reply != nil
    let showsAttachment = !isEditMode && attachment != nil

      let editContentChanged = editRow.configure(
        .init(
          systemImage: editErrorMessage != nil ? "exclamationmark.triangle.fill" : "square.and.pencil",
          title: String(
            localized: "Editing Message",
            comment: "Banner label above the chat composer when editing a sent message"
          ),
          subtitle: editErrorMessage,
          thumbnail: nil,
          dismissLabel: String(
            localized: "Cancel edit",
            comment: "Accessibility label for button canceling message edit mode"
          ),
          isError: editErrorMessage != nil
        ))

    if let reply {
      let title = reply.senderName.map {
        String(localized: "Replying to \($0)", comment: "Reply banner header in chat composer (%@ = sender display name)")
      } ?? String(localized: "Replying to message", comment: "Reply banner header in chat composer when sender name is unavailable")
      replyRow.configure(.init(
        systemImage: "arrowshape.turn.up.left.fill", title: title, subtitle: reply.text, thumbnail: nil,
        dismissLabel: String(localized: "Cancel reply", comment: "Accessibility label for button cancelling a reply in the chat composer")))
    }
    if let attachment {
      attachmentRow.configure(.init(
        systemImage: attachment.kind.systemImage, title: attachment.kind.title, subtitle: attachment.subtitle,
        thumbnail: attachment.thumbnail,
        dismissLabel: String(localized: "Remove attachment", comment: "Accessibility label for button removing a staged attachment")))
    }

    let rows: [(ChatComposerAccessoryRow, Bool)] = [
      (editRow, showsEdit), (replyRow, showsReply), (attachmentRow, showsAttachment)
    ]
    let inCompose = mode == .compose
    let containerHidden = !inCompose || !(showsEdit || showsReply || showsAttachment)
      let visibilityChanged = rows.contains { $0.0.isHidden == $0.1 } || rowsContainer.isHidden != containerHidden
      guard visibilityChanged || (showsEdit && editContentChanged) else { return }
    for (row, visible) in rows where row.isHidden == visible {
      row.alpha = visible ? 0 : row.alpha
    }
    performHeightChange(animated: animated) { [weak self] in
      guard let self else { return }
      for (row, visible) in rows {
        if row.isHidden == visible { row.isHidden = !visible }
        row.alpha = visible ? 1 : 0
      }
      self.rowsContainer.isHidden = containerHidden
    }
  }

  // MARK: - Mode

  func setMode(_ newMode: ComposerMode, animated: Bool = true) {
    guard newMode != mode else { return }
    keyboardMenu.dismiss()
      if newMode != .compose {
        dismissMentions(rememberCurrentQuery: false)
      }
    let wasCompose = mode == .compose
    mode = newMode
    let isCompose = newMode == .compose

    let tint: UIColor? = {
      if case .recording = newMode { return UIColor(CatbirdSRGBColor.semanticDangerColor) }
      return nil
    }()
    ChatComposerGlass.applyEffect(to: glassView, tint: tint)

    if isCompose { inputRow.isHidden = false }
      inputRow.accessibilityElementsHidden = !isCompose
      voicePanel.show(newMode)
    if !wasCompose || !isCompose {
      voicePanel.alpha = isCompose ? 1 : 0
    }
    if case .recording(let locked) = newMode {
      UIAccessibility.post(
        notification: .announcement,
        argument: locked
          ? String(localized: "Recording locked", comment: "VoiceOver announcement when voice recording is locked hands-free")
          : String(localized: "Recording", comment: "VoiceOver announcement when voice recording starts"))
    }
    updateControls(animated: animated)
    updateRows(animated: animated)
    CatbirdUIMotion.animate(.enter, animated: animated && window != nil) { [weak self] in
      guard let self else { return }
      self.inputRowContentAlpha = isCompose ? 1 : 0
      self.voicePanel.alpha = isCompose ? 0 : 1
    }
  }

  /// Fades the input row's contents (not its height, which the voice panel reuses).
  var inputRowContentAlpha: CGFloat {
    get { textView.alpha }
    set {
      for view in [attachButton, textView, placeholderLabel, counterLabel] as [UIView] {
        view.alpha = view === attachButton && !attachButton.isEnabled ? 0 : newValue
      }
      if newValue == 0 {
        sendButton.alpha = 0
        voiceButton.alpha = 0
      }
      textView.isUserInteractionEnabled = newValue > 0
    }
  }
}
#endif
