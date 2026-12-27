import SwiftUI

extension ComposerOutbox {
  func discard(id: UUID, appState: AppState) async {
    let account = appState.userDID
    guard !appState.isAccountSwitchSuspended, actionableItem(id: id, for: account) != nil else { return }
    let manager = appState.composerDraftManager
    let discarded = await discard(id: id) { mediaURLs in
      manager.removeUnreferencedDraftImageFiles(mediaURLs)
    }
    if !discarded { showRemovalFailure(for: account, appState: appState) }
  }

  func moveToEditor(
    _ item: ComposerOutboxItem, session: SceneComposerEditingSession, appState: AppState
  ) async throws -> ComposerDraftClaim? {
    guard let claim = try await moveToEditor(item, session: session) else {
      showRemovalFailure(for: item.accountDID, appState: appState)
      return nil
    }
    guard !appState.isAccountSwitchSuspended, appState.userDID == item.accountDID,
      session.isCurrent(claim)
    else { return nil }
    return claim
  }

  func moveToEditor(_ item: ComposerOutboxItem, session: SceneComposerEditingSession) async throws
    -> ComposerDraftClaim?
  {
    guard let item = actionableItem(id: item.id, for: session.accountDID) else { return nil }
    // Stage a recovery copy before relinquishing the queue's media references.
    let claim = try session.beginNew(draft: item.draft)
    let revision = session.snapshot()?.revision
    guard await takeForEditing(id: item.id) != nil else {
      if session.isCurrent(claim), session.snapshot()?.revision == revision {
        session.discard(claim: claim)
      }
      return nil
    }
    return claim
  }

  private func showRemovalFailure(for account: String, appState: AppState) {
    guard !appState.isAccountSwitchSuspended, appState.userDID == account else { return }
    appState.toastManager.show(
      ToastItem(
        message: String(localized: "Couldn’t remove this post from the outbox. It may still send."),
        icon: "exclamationmark.triangle.fill"
      )
    )
  }
}

/// Display mode for `ComposerOutboxBanner` based on queued item count for the active account.
enum ComposerOutboxBannerMode: Equatable, Sendable {
  case hidden
  case singleItem
  case multiItem

  static func mode(for itemCount: Int) -> ComposerOutboxBannerMode {
    switch itemCount {
    case ...0:
      return .hidden
    case 1:
      return .singleItem
    default:
      return .multiItem
    }
  }
}

/// Shared localized copy for confirming permanent discard of a queued outbox item.
enum ComposerOutboxDiscardCopy {
  static var title: String {
    String(
      localized: "Discard Queued Post?",
      comment: "Confirmation dialog title before permanently discarding a queued outbox post."
    )
  }

  static var confirmButtonTitle: String {
    String(
      localized: "Discard Post",
      comment: "Destructive button confirming permanent discard of a queued outbox post."
    )
  }

  static var cancelButtonTitle: String {
    String(
      localized: "Cancel",
      comment: "Button canceling discard of a queued outbox post."
    )
  }

  static func message(for item: ComposerOutboxItem) -> String {
    let photoCount =
      item.draft.mediaItems.count
      + item.draft.threadEntries.reduce(0) { $0 + $1.mediaItems.count }
    let hasVideo =
      item.draft.videoItem != nil
      || item.draft.threadEntries.contains(where: { $0.videoItem != nil })

    if photoCount == 1 && !hasVideo {
      return String(
        localized: "This removes the queued post and its attached photo from this device.",
        comment: "Confirmation message when discarding a queued post with 1 attached photo."
      )
    }
    if photoCount > 1 && !hasVideo {
      return String(
        localized: "This removes the queued post and its \(photoCount) attached photos from this device.",
        comment: "Confirmation message when discarding a queued post with multiple attached photos."
      )
    }
    return String(
      localized: "This removes the queued post and any attached media from this device.",
      comment: "Confirmation message when discarding a queued post explaining it removes the post and attached media."
    )
  }
}

/// Inline `CatbirdNotice` banner surfacing pending, sending, or paused outbox items
/// for the active account. Shows single-item Retry, Edit, and Discard controls for one item,
/// and a compact Retry All + Review Queue layout when multiple items are queued.
struct ComposerOutboxBanner: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.mainComposeOverlayActions) private var composeOverlayActions
  @Environment(\.catbirdTheme) private var theme

  @State private var itemToDiscard: ComposerOutboxItem?

  private let outbox: ComposerOutbox
  private let onEditedItem: (() -> Void)?
  private let onReviewQueue: (() -> Void)?
  private let onDismiss: (() -> Void)?

  init(
    outbox: ComposerOutbox = .shared,
    onEditedItem: (() -> Void)? = nil,
    onReviewQueue: (() -> Void)? = nil,
    onDismiss: (() -> Void)? = nil
  ) {
    self.outbox = outbox
    self.onEditedItem = onEditedItem
    self.onReviewQueue = onReviewQueue
    self.onDismiss = onDismiss
  }

  private var accountItems: [ComposerOutboxItem] {
    outbox.items(for: appState.userDID)
  }

  private var bannerMode: ComposerOutboxBannerMode {
    ComposerOutboxBannerMode.mode(for: accountItems.count)
  }

  private var reviewQueueAction: (() -> Void)? {
    if let onReviewQueue {
      return onReviewQueue
    }
    guard let composeOverlayActions else { return nil }
    return { composeOverlayActions.showDrafts() }
  }

  var body: some View {
    Group {
      switch bannerMode {
      case .hidden:
        EmptyView()
      case .singleItem:
        if let primaryItem = accountItems.first {
          VStack(alignment: .leading, spacing: Space.sm) {
            CatbirdNotice(
              tone: bannerTone(for: accountItems),
              title: Text(bannerTitle(for: primaryItem, items: accountItems)),
              message: Text(bannerMessage(for: primaryItem, totalCount: 1)),
              onDismiss: onDismiss,
              actionTitle: primaryItem.status == .sending
                ? nil
                : Text(
                  String(
                    localized: "Retry",
                    comment: "Button to immediately retry sending a queued outbox post."
                  )
                ),
              action: primaryItem.status == .sending
                ? nil
                : {
                  let capturedAppState = appState
                  Task { @MainActor in
                    await outbox.retryNow(id: primaryItem.id, appState: capturedAppState)
                  }
                }
            )

            singleItemActions(for: primaryItem)
          }
          .catbirdAnimation(MotionIntent.enter, value: accountItems.map(\.id))
        }
      case .multiItem:
        if let primaryItem = accountItems.first {
          VStack(alignment: .leading, spacing: Space.sm) {
            CatbirdNotice(
              tone: bannerTone(for: accountItems),
              title: Text(bannerTitle(for: primaryItem, items: accountItems)),
              message: Text(bannerMessage(for: primaryItem, totalCount: accountItems.count)),
              onDismiss: onDismiss
            )

            multiItemActions(for: accountItems)
          }
          .catbirdAnimation(MotionIntent.enter, value: accountItems.map(\.id))
        }
      }
    }
    .confirmationDialog(
      ComposerOutboxDiscardCopy.title,
      isPresented: Binding(
        get: { itemToDiscard != nil },
        set: { if !$0 { itemToDiscard = nil } }
      ),
      titleVisibility: .visible,
      presenting: itemToDiscard
    ) { item in
      Button(ComposerOutboxDiscardCopy.confirmButtonTitle, role: .destructive) {
        Task { @MainActor in await outbox.discard(id: item.id, appState: appState) }
        itemToDiscard = nil
      }
      Button(ComposerOutboxDiscardCopy.cancelButtonTitle, role: .cancel) {}
    } message: { item in
      Text(ComposerOutboxDiscardCopy.message(for: item))
    }
  }

  @ViewBuilder
  private func singleItemActions(for item: ComposerOutboxItem) -> some View {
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

  @ViewBuilder
  private func multiItemActions(for items: [ComposerOutboxItem]) -> some View {
    let allSending = items.allSatisfy { $0.status == .sending }
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.sm) {
        retryAllButton(disabled: allSending)
        if let reviewQueueAction {
          reviewQueueButton(action: reviewQueueAction)
        }
        Spacer(minLength: 0)
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        retryAllButton(disabled: allSending)
        if let reviewQueueAction {
          reviewQueueButton(action: reviewQueueAction)
        }
      }
    }
    .padding(.horizontal, Space.xs)
  }

  private func retryAllButton(disabled: Bool) -> some View {
    Button {
      let capturedAppState = appState
      Task { @MainActor in
        await outbox.retryAll(for: capturedAppState.userDID, appState: capturedAppState)
      }
    } label: {
      Label(
        String(localized: "Retry All", comment: "Button to retry sending all queued outbox posts."),
        systemImage: "arrow.clockwise"
      )
    }
    .buttonStyle(.catbird(.tonal, size: .sm))
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .disabled(disabled)
    .accessibilityLabel(
      String(localized: "Retry all queued posts", comment: "Accessibility label for the outbox Retry All button.")
    )
    .accessibilityHint(
      String(
        localized: "Retries sending every queued post in the outbox.",
        comment: "Accessibility hint for the outbox Retry All button."
      )
    )
  }

  private func reviewQueueButton(action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Label(
        String(localized: "Review Queue", comment: "Button to open Drafts to review all queued outbox posts."),
        systemImage: "tray.full"
      )
    }
    .buttonStyle(.catbird(.muted, size: .sm))
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .accessibilityLabel(
      String(localized: "Review outbox queue", comment: "Accessibility label for the outbox Review Queue button.")
    )
    .accessibilityHint(
      String(
        localized: "Opens Drafts so you can retry, edit, or discard individual queued posts.",
        comment: "Accessibility hint for the outbox Review Queue button."
      )
    )
  }

  private func editButton(for item: ComposerOutboxItem) -> some View {
    Button {
      Task { @MainActor in await reopenInComposer(item) }
    } label: {
      Label(
        String(localized: "Edit", comment: "Button to reopen a queued outbox post in the composer."),
        systemImage: "square.and.pencil"
      )
    }
    .buttonStyle(.catbird(.muted, size: .sm))
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .disabled(item.status == .sending)
    .accessibilityLabel(
      String(localized: "Edit queued post", comment: "Accessibility label for the outbox Edit button.")
    )
    .accessibilityHint(
      String(
        localized: "Reopens this queued post in the composer so you can edit it.",
        comment: "Accessibility hint for the outbox Edit button."
      )
    )
  }

  private func discardButton(for item: ComposerOutboxItem) -> some View {
    Button(role: .destructive) {
      itemToDiscard = item
    } label: {
      Label(
        String(localized: "Discard", comment: "Button to permanently discard a queued outbox post."),
        systemImage: "trash"
      )
    }
    .buttonStyle(.catbird(.destructive, size: .sm))
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .disabled(item.status == .sending)
    .accessibilityLabel(
      String(localized: "Discard queued post", comment: "Accessibility label for the outbox Discard button.")
    )
    .accessibilityHint(
      String(
        localized: "Asks for confirmation before removing this queued post and its attached media from this device.",
        comment: "Accessibility hint for the outbox Discard button."
      )
    )
  }

  private func reopenInComposer(_ item: ComposerOutboxItem) async {
    guard !appState.isAccountSwitchSuspended, let sceneContext, !sceneContext.isInvalidated,
      sceneContext.accountDID == appState.userDID,
      let item = outbox.actionableItem(id: item.id, for: appState.userDID)
    else { return }
    do {
      guard
        let claim = try await outbox.moveToEditor(
          item, session: sceneContext.composerEditingSession, appState: appState
        ), !sceneContext.isInvalidated
      else { return }
      onEditedItem?()
      sceneContext.postComposerRequest = ScenePostComposerRequest(editingClaim: claim)
    } catch {
      let message =
        UserFacingError.message(
          for: error,
          action: String(
            localized: "reopen your queued post",
            comment: "Action phrase when reopening a queued outbox post fails."
          )
        )
        ?? String(
          localized: "Couldn’t reopen this queued post right now. Please try again.",
          comment: "Fallback error when reopening a queued outbox post fails."
        )
      appState.toastManager.show(
        ToastItem(
          message: message,
          icon: "exclamationmark.triangle.fill"
        )
      )
    }
  }

  private func bannerTone(for items: [ComposerOutboxItem]) -> CatbirdTone {
    if items.contains(where: { $0.status == .paused }) {
      return .warning
    }
    return .info
  }

  private func bannerTitle(for item: ComposerOutboxItem, items: [ComposerOutboxItem]) -> String {
    let totalCount = items.count
    if totalCount == 1 && item.status == .sending {
      return item.isThread
        ? String(
          localized: "Sending queued thread…",
          comment: "Title of outbox banner while sending a queued thread."
        )
        : String(
          localized: "Sending queued post…",
          comment: "Title of outbox banner while sending a queued post."
        )
    }
    if items.contains(where: { $0.status == .paused }) {
      return totalCount > 1
        ? String(
          localized: "\(totalCount) queued posts need attention",
          comment: "Title of outbox banner when multiple queued posts are paused; variable is count."
        )
        : String(
          localized: "Queued post paused",
          comment: "Title of outbox banner when a single queued post is paused after errors."
        )
    }
    if totalCount > 1 {
      return String(
        localized: "\(totalCount) posts waiting to send",
        comment: "Title of outbox banner when multiple posts are waiting for network; variable is count."
      )
    }
    return item.isThread
      ? String(
        localized: "Thread waiting to send",
        comment: "Title of outbox banner when a single thread is waiting for network."
      )
      : String(
        localized: "Post waiting to send",
        comment: "Title of outbox banner when a single post is waiting for network."
      )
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
