import SwiftUI

/// Inline `CatbirdNotice` banner surfacing pending, sending, or paused outbox items
/// for the active account with Retry, Edit, and Discard controls.
struct ComposerOutboxBanner: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.catbirdTheme) private var theme

  private let outbox: ComposerOutbox
  private let onEditedItem: (() -> Void)?

  init(outbox: ComposerOutbox = .shared, onEditedItem: (() -> Void)? = nil) {
    self.outbox = outbox
    self.onEditedItem = onEditedItem
  }

  private var accountItems: [ComposerOutboxItem] {
    outbox.items(for: appState.userDID)
  }

  var body: some View {
    if let primaryItem = accountItems.first {
      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdNotice(
          tone: bannerTone(for: primaryItem),
          title: Text(bannerTitle(for: primaryItem, totalCount: accountItems.count)),
          message: Text(bannerMessage(for: primaryItem, totalCount: accountItems.count)),
          actionTitle: primaryItem.status == .sending
            ? nil
            : Text(String(localized: "Retry", comment: "Button to immediately retry sending a queued outbox post.")),
          action: primaryItem.status == .sending
            ? nil
            : {
              let capturedAppState = appState
              Task { @MainActor in
                if accountItems.count > 1 {
                  await outbox.retryAll(for: capturedAppState.userDID, appState: capturedAppState)
                } else {
                  await outbox.retryNow(id: primaryItem.id, appState: capturedAppState)
                }
              }
            }
        )

        outboxItemActions(for: primaryItem)
      }
      .catbirdAnimation(MotionIntent.enter, value: accountItems.map(\.id))
    }
  }

  @ViewBuilder
  private func outboxItemActions(for item: ComposerOutboxItem) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.sm) {
        editButton(for: item)
        discardButton(for: item)
        Spacer(minLength: 0)
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        editButton(for: item)
        discardButton(for: item)
      }
    }
    .padding(.horizontal, Space.xs)
  }

  private func editButton(for item: ComposerOutboxItem) -> some View {
    Button {
      reopenInComposer(item)
    } label: {
      Label(
        String(localized: "Edit", comment: "Button to reopen a queued outbox post in the composer."),
        systemImage: "square.and.pencil"
      )
    }
    .buttonStyle(.catbird(.muted, size: .sm))
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .disabled(item.status == .sending)
    .accessibilityHint(
      String(localized: "Reopens this queued post in the composer so you can edit it.", comment: "Accessibility hint for the outbox Edit button.")
    )
  }

  private func discardButton(for item: ComposerOutboxItem) -> some View {
    Button(role: .destructive) {
      outbox.discard(id: item.id, appState: appState)
    } label: {
      Label(
        String(localized: "Discard", comment: "Button to permanently discard a queued outbox post."),
        systemImage: "trash"
      )
    }
    .buttonStyle(.catbird(.destructive, size: .sm))
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .disabled(item.status == .sending)
    .accessibilityHint(
      String(localized: "Removes this queued post from the outbox.", comment: "Accessibility hint for the outbox Discard button.")
    )
  }

  private func reopenInComposer(_ item: ComposerOutboxItem) {
    guard let sceneContext, !sceneContext.isInvalidated else { return }
    do {
      // Install into the live editing session first so LiveDraftMediaReferences keeps
      // protecting the draft's photos before removing the item from the outbox.
      let claim = try sceneContext.composerEditingSession.beginNew(draft: item.draft)
      _ = outbox.takeForEditing(id: item.id)
      onEditedItem?()
      sceneContext.postComposerRequest = ScenePostComposerRequest(editingClaim: claim)
    } catch {
      let message = UserFacingError.message(
        for: error,
        action: String(localized: "reopen your queued post", comment: "Action phrase when reopening a queued outbox post fails.")
      ) ?? String(
        localized: "Couldn’t reopen this queued post right now. Please try again.",
        comment: "Fallback error when reopening a queued outbox post fails."
      )
      appState.toastManager.show(ToastItem(
        message: message,
        icon: "exclamationmark.triangle.fill"
      ))
    }
  }

  private func bannerTone(for item: ComposerOutboxItem) -> CatbirdTone {
    switch item.status {
    case .paused:
      return .warning
    case .pending, .sending:
      return .info
    }
  }

  private func bannerTitle(for item: ComposerOutboxItem, totalCount: Int) -> String {
    if item.status == .sending {
      return item.isThread
        ? String(localized: "Sending queued thread…", comment: "Title of outbox banner while sending a queued thread.")
        : String(localized: "Sending queued post…", comment: "Title of outbox banner while sending a queued post.")
    }
    if item.status == .paused {
      return totalCount > 1
        ? String(localized: "\(totalCount) queued posts need attention", comment: "Title of outbox banner when multiple queued posts are paused; variable is count.")
        : String(localized: "Queued post paused", comment: "Title of outbox banner when a single queued post is paused after errors.")
    }
    if totalCount > 1 {
      return String(localized: "\(totalCount) posts waiting to send", comment: "Title of outbox banner when multiple posts are waiting for network; variable is count.")
    }
    return item.isThread
      ? String(localized: "Thread waiting to send", comment: "Title of outbox banner when a single thread is waiting for network.")
      : String(localized: "Post waiting to send", comment: "Title of outbox banner when a single post is waiting for network.")
  }

  private func bannerMessage(for item: ComposerOutboxItem, totalCount: Int) -> String {
    if item.status == .paused, let errorMessage = item.lastErrorMessage, !errorMessage.isEmpty {
      return errorMessage
    }
    let preview = item.previewText
    if totalCount > 1 {
      return String(
        localized: "Next: \"\(preview)\"",
        comment: "Preview line in outbox banner showing the next queued post text."
      )
    }
    return preview
  }
}
