import SwiftUI

/// Inline `CatbirdNotice` banner surfacing pending or paused outbox items
/// for the active account with Retry, Edit, and Discard controls.
struct ComposerOutboxBanner: View {
  @Environment(AppState.self) private var appState

  let outbox: ComposerOutbox
  let onRetry: (ComposerOutboxItem) -> Void
  let onEdit: (ComposerOutboxItem) -> Void
  let onDiscard: (ComposerOutboxItem) -> Void

  init(
    outbox: ComposerOutbox = .shared,
    onRetry: @escaping (ComposerOutboxItem) -> Void,
    onEdit: @escaping (ComposerOutboxItem) -> Void,
    onDiscard: @escaping (ComposerOutboxItem) -> Void
  ) {
    self.outbox = outbox
    self.onRetry = onRetry
    self.onEdit = onEdit
    self.onDiscard = onDiscard
  }

  var body: some View {
    let accountItems = outbox.items(for: appState.userDID)
    if let featuredItem = featuredItem(in: accountItems) {
      CatbirdNotice(
        tone: featuredItem.isPaused ? .warning : .info,
        title: bannerTitle(for: featuredItem, totalCount: accountItems.count),
        message: bannerMessage(for: featuredItem),
        actions: [
          CatbirdNoticeAction(
            title: Text("Retry", comment: "Button to immediately retry publishing a queued post"),
            handler: { self.onRetry(featuredItem) }
          ),
          CatbirdNoticeAction(
            title: Text("Edit", comment: "Button to reopen a queued post in the composer"),
            handler: { self.onEdit(featuredItem) }
          ),
          CatbirdNoticeAction(
            title: Text("Discard", comment: "Button to permanently discard a queued post"),
            isDestructive: true,
            handler: { self.onDiscard(featuredItem) }
          )
        ]
      )
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.xs)
      .transition(.move(edge: .top).combined(with: .opacity))
      .catbirdAnimation(MotionIntent.enter, value: featuredItem.id)
    }
  }

  private func featuredItem(in items: [ComposerOutboxItem]) -> ComposerOutboxItem? {
    items.first(where: \.isPaused) ?? items.first
  }

  private func bannerTitle(for item: ComposerOutboxItem, totalCount: Int) -> Text {
    if item.isPaused {
      if totalCount > 1 {
        return Text(
          "Queued post paused (\(totalCount) in outbox)",
          comment: "Outbox banner title when a queued post paused and more items remain"
        )
      }
      return Text(
        item.isThread ? "Queued thread paused" : "Queued post paused",
        comment: "Outbox banner title when a single queued post or thread paused"
      )
    }

    if item.state == .publishing {
      return Text(
        item.isThread ? "Sending queued thread…" : "Sending queued post…",
        comment: "Outbox banner title while a queued post or thread is actively publishing"
      )
    }

    if totalCount > 1 {
      return Text(
        "\(totalCount) posts queued to send",
        comment: "Outbox banner title when multiple posts are waiting to publish"
      )
    }

    return Text(
      item.isThread ? "Thread queued to send" : "Post queued to send",
      comment: "Outbox banner title when a single post or thread is waiting to publish"
    )
  }

  private func bannerMessage(for item: ComposerOutboxItem) -> Text {
    if item.isPaused, let errorMessage = item.lastErrorMessage, !errorMessage.isEmpty {
      return Text(verbatim: errorMessage)
    }
    let preview = item.previewText
    if !appState.networkMonitor.isConnected {
      return Text(
        "Will send automatically when you’re back online: “\(preview)”",
        comment: "Outbox banner message while offline; variable is a short preview of the queued post"
      )
    }
    return Text(
      "Waiting to send: “\(preview)”",
      comment: "Outbox banner message while waiting to retry; variable is a short preview of the queued post"
    )
  }
}
