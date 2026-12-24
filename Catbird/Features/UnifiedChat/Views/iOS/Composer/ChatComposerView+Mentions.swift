#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Mention Type-Ahead & Floating Overlay

  extension ChatComposerView {
    /// The active suggester, preferring an externally owned suggester (for SwiftUI wrappers
    /// like `DirectChatDraftComposer`) over the composer's own internal suggester.
    var activeMentionSuggester: ChatMentionSuggester? {
      externalMentionSuggester ?? internalMentionSuggester
    }

    /// Configures or updates the composer's mention source without cancelling an active
    /// Bluesky type-ahead query on routine SwiftUI/UIKit config refreshes.
    /// Switching to `.encryptedLocalOnly` or `nil` immediately cancels any remote search.
    func configureMentionSource(_ source: ChatMentionSource?) {
      guard externalMentionSuggester == nil else {
        if let source {
          externalMentionSuggester?.updateSource(source)
        }
        return
      }

      guard let source else {
        internalMentionSuggester?.dismiss(rememberCurrentQuery: false)
        internalMentionSuggester = nil
        hideMentionOverlay()
        return
      }

      if let existing = internalMentionSuggester {
        existing.updateSource(source)
      } else {
        let suggester = ChatMentionSuggester(source: source)
        suggester.onStateChange = { [weak self] in
          self?.syncMentionOverlay()
        }
        internalMentionSuggester = suggester
      }
    }

    /// Attaches an externally hosted `ChatMentionSuggester` (used when SwiftUI renders
    /// `ChatMentionSuggestionListView` directly above the composer in `safeAreaInset`).
    func attachExternalMentionSuggester(_ suggester: ChatMentionSuggester?) {
      externalMentionSuggester = suggester
      presentsMentionsInternally = (suggester == nil)
      if suggester != nil {
        internalMentionSuggester?.dismiss(rememberCurrentQuery: false)
        internalMentionSuggester = nil
        hideMentionOverlay()
      }
    }

    /// Re-evaluates the active mention query against refreshed local profiles.
    func refreshMentionsIfActive() {
      activeMentionSuggester?.refreshIfActive()
    }

    /// Dismisses the mention popup (for example on blur, send, or mode change).
    func dismissMentions(rememberCurrentQuery: Bool = false) {
      activeMentionSuggester?.dismiss(rememberCurrentQuery: rememberCurrentQuery)
      hideMentionOverlay()
    }

    /// Updates the active `@query` from `textView`'s current text and caret position.
    func updateMentionQueryIfNeeded() {
      guard !isApplyingMentionSelection, mode == .compose else { return }
      guard let suggester = activeMentionSuggester else { return }
      suggester.update(text: text, selectedUTF16Range: textView.selectedRange)
    }

    // MARK: - Hardware Keyboard Navigation

    /// Handles Up/Down/Return/Tab/Escape when the mention suggestion list is visible.
    /// Returns `true` when the key was consumed so Return does NOT send the message.
    func handleMentionKeyPress(_ key: UIKey) -> Bool {
      guard mode == .compose,
        let suggester = activeMentionSuggester,
        suggester.isPresented,
        ChatComposerTextView.isPlainReturn(key.modifierFlags)
      else {
        return false
      }

      switch key.keyCode {
      case .keyboardUpArrow:
        suggester.moveSelectionUp()
        return true
      case .keyboardDownArrow:
        suggester.moveSelectionDown()
        return true
      case .keyboardReturnOrEnter, .keypadEnter, .keyboardTab:
        return acceptSelectedMention()
      case .keyboardEscape:
        suggester.dismiss(rememberCurrentQuery: true)
        return true
      default:
        return false
      }
    }

    @discardableResult
    func acceptSelectedMention() -> Bool {
      guard let suggester = activeMentionSuggester,
        let result = suggester.acceptSelected(in: text)
      else {
        return false
      }
      applyMentionSelectionResult(result)
      return true
    }

    func selectMentionCandidate(_ candidate: ChatMentionCandidate) {
      guard let suggester = activeMentionSuggester,
        let result = suggester.selectCandidate(candidate, in: text)
      else {
        return
      }
      applyMentionSelectionResult(result)
    }

    private func applyMentionSelectionResult(_ result: ChatMentionDetector.SelectionResult) {
      isApplyingMentionSelection = true
      defer { isApplyingMentionSelection = false }
      textView.text = result.text
      textView.selectedRange = NSRange(location: result.cursorUTF16Offset, length: 0)
      textDidChange(fromUser: true)
    }

    // MARK: - Floating UIKit Overlay

    func syncMentionOverlay() {
      guard presentsMentionsInternally,
        let suggester = activeMentionSuggester,
        suggester.isPresented,
        mode == .compose
      else {
        hideMentionOverlay()
        return
      }

      let root = makeMentionOverlayRootView(suggester: suggester)
      if let host = mentionOverlayHost {
        host.rootView = root
        host.view.isHidden = false
        host.view.invalidateIntrinsicContentSize()
      } else {
        let host = UIHostingController(rootView: root)
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host.view)
        NSLayoutConstraint.activate([
          host.view.bottomAnchor.constraint(equalTo: glassView.topAnchor, constant: -Space.xs),
          host.view.leadingAnchor.constraint(equalTo: glassView.leadingAnchor),
          host.view.trailingAnchor.constraint(equalTo: glassView.trailingAnchor)
        ])
        mentionOverlayHost = host
      }
      setNeedsLayout()
    }

    func hideMentionOverlay() {
      mentionOverlayHost?.view.isHidden = true
    }

    private func makeMentionOverlayRootView(suggester: ChatMentionSuggester) -> AnyView {
      let theme = CatbirdThemeColors.resolve(
        themeManager: themeManager,
        colorScheme: ColorScheme(traitCollection.userInterfaceStyle) ?? .light,
        contrast: ColorSchemeContrast(traitCollection.accessibilityContrast) ?? .standard
      )
      return AnyView(
        ChatMentionSuggestionListView(
          suggestions: suggester.suggestions,
          selectedIndex: suggester.selectedIndex,
          showsInChatBadge: suggester.showsInChatBadge,
          onSelect: { [weak self] candidate in
            self?.selectMentionCandidate(candidate)
          }
        )
        .environment(\.catbirdTheme, theme)
        .environment(\.fontManager, fontManager)
      )
    }

    /// Visible mention popup view when internally hosted above `glassView`.
    var visibleMentionOverlayView: UIView? {
      guard let view = mentionOverlayHost?.view, !view.isHidden, view.alpha > 0.01 else {
        return nil
      }
      return view
    }
  }
#endif
