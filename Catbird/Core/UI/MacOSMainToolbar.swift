#if os(macOS)
  import SwiftUI

  /// Keep window actions on the detail side of the split, where they fit even at minimum width.
  struct MacOSMainToolbar: ToolbarContent {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.catbirdTheme) private var theme
    let actions: MacOSWindowActions
    let openFeedFilters: (() -> Void)?
    var outboxPendingCount: Int = 0
    var outboxPausedCount: Int = 0

    private var outboxBadge: ComposeButtonOutboxBadge {
      ComposeButtonOutboxBadge.resolve(
        pendingCount: outboxPendingCount,
        pausedCount: outboxPausedCount
      )
    }

    private var composeAccessibilityLabel: String {
      if outboxPausedCount == 1 {
        return String(
          localized: "New Post, 1 queued post paused",
          comment: "Accessibility label for macOS compose toolbar button when one queued post is paused."
        )
      }
      if outboxPausedCount > 1 {
        return String(
          localized: "New Post, \(outboxPausedCount) queued posts paused",
          comment:
            "Accessibility label for macOS compose toolbar button when multiple queued posts are paused; variable is count."
        )
      }
      if outboxPendingCount == 1 {
        return String(
          localized: "New Post, 1 post waiting to send",
          comment: "Accessibility label for macOS compose toolbar button when one queued post is waiting to send."
        )
      }
      if outboxPendingCount > 1 {
        return String(
          localized: "New Post, \(outboxPendingCount) posts waiting to send",
          comment:
            "Accessibility label for macOS compose toolbar button when multiple queued posts are waiting to send; variable is count."
        )
      }
      return String(localized: "New Post", comment: "Accessibility label for the macOS toolbar compose button.")
    }

    private var composeHelpText: Text {
      if outboxPausedCount > 0 {
        return Text(
          "New Post (⌥⌘N) — \(outboxPausedCount) queued post(s) paused",
          comment: "Tooltip for macOS toolbar compose button when queued posts are paused; variable is count."
        )
      }
      if outboxPendingCount > 0 {
        return Text(
          "New Post (⌥⌘N) — \(outboxPendingCount) post(s) waiting to send",
          comment: "Tooltip for macOS toolbar compose button when queued posts are pending; variable is count."
        )
      }
      return Text("New Post (⌥⌘N)", comment: "Tooltip for the macOS toolbar compose button.")
    }

    var body: some ToolbarContent {
      ToolbarItem(placement: .primaryAction) {
        Button(action: actions.refreshActiveView) {
          Label("Refresh", systemImage: "arrow.clockwise")
            .macOSHitTarget()
        }
        .help(Text("Refresh (⌘R)", comment: "Tooltip for the macOS toolbar refresh button."))
      }
      ToolbarItem(placement: .primaryAction) {
        Button {
          openWindow(id: "compose")
        } label: {
          ZStack(alignment: .topTrailing) {
            Label("New Post", systemImage: "square.and.pencil")
              .macOSHitTarget()
            composeToolbarBadge
          }
        }
        .accessibilityLabel(composeAccessibilityLabel)
        .help(composeHelpText)
        .accessibilityIdentifier("macos.toolbar.compose")
      }
      if actions.canPinDetailPane && actions.canTogglePinDetailPane {
        ToolbarItem(placement: .primaryAction) {
          Button(action: actions.togglePinDetailPane) {
            Label(
              actions.isDetailPanePinned
                ? String(localized: "Unpin Detail Pane", comment: "macOS toolbar label to unpin the detail column.")
                : String(localized: "Pin Detail Pane", comment: "macOS toolbar label to pin the detail column."),
              systemImage: actions.isDetailPanePinned ? "pin.fill" : "pin"
            )
            .macOSHitTarget()
          }
          .help(
            actions.isDetailPanePinned
              ? Text("Unpin Detail Pane (⇧⌘P)", comment: "Tooltip for unpinning the detail pane on macOS.")
              : Text("Pin Detail Pane (⇧⌘P)", comment: "Tooltip for pinning the detail pane on macOS.")
          )
          .accessibilityIdentifier("macos.toolbar.pinDetailPane")
        }
      }
      if actions.canUseAskCatbird {
        ToolbarItem(placement: .primaryAction) {
          Button(action: actions.toggleAskCatbird) {
            Label("Ask Catbird", systemImage: "sparkles")
              .macOSHitTarget()
          }
          .help(Text("Ask Catbird (⌘K)", comment: "Tooltip for the macOS toolbar Ask Catbird button."))
          .accessibilityIdentifier("macos.toolbar.askCatbird")
        }
      }
      ToolbarItem(placement: .primaryAction) {
        SettingsAvatarToolbarButton(
          onOpenProfile: { actions.selectItem(.profile) },
          onOpenQuickFilters: openFeedFilters,
          action: { openWindow(id: "settings") }
        )
        .platformToolbarMenu()
        .help(Text("Your Account", comment: "Tooltip for the macOS toolbar account menu."))
      }
    }

    @ViewBuilder
    private var composeToolbarBadge: some View {
      switch outboxBadge {
      case .none:
        EmptyView()
      case .paused:
        Circle()
          .fill(CatbirdTone.warning.color(in: theme))
          .frame(width: Space.md, height: Space.md)
          .overlay {
            Image(systemName: "exclamationmark")
              .appFont(AppTextRole.caption2.weight(.bold))
              .foregroundStyle(theme.onAccent)
          }
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      case .pending:
        Circle()
          .fill(CatbirdTone.info.color(in: theme))
          .frame(width: Space.sm, height: Space.sm)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
  }
#endif
