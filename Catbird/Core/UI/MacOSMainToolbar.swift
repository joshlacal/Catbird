#if os(macOS)
  import SwiftUI

  /// Keep window actions on the detail side of the split, where they fit even at minimum width.
  struct MacOSMainToolbar: ToolbarContent {
    @Environment(\.openWindow) private var openWindow
    let actions: MacOSWindowActions
    let openFeedFilters: (() -> Void)?

    var body: some ToolbarContent {
      ToolbarItem(placement: .primaryAction) {
        Button(action: actions.refreshActiveView) {
          Label("Refresh", systemImage: "arrow.clockwise")
            .platformToolbarHitTarget()
        }
        .help(Text("Refresh (⌘R)", comment: "Tooltip for the macOS toolbar refresh button."))
      }
      ToolbarItem(placement: .primaryAction) {
        Button {
          openWindow(id: "compose")
        } label: {
          Label("New Post", systemImage: "square.and.pencil")
            .platformToolbarHitTarget()
        }
        .help(Text("New Post (⌥⌘N)", comment: "Tooltip for the macOS toolbar compose button."))
      }
      if actions.canUseAskCatbird {
        ToolbarItem(placement: .primaryAction) {
          Button(action: actions.toggleAskCatbird) {
            Label("Ask Catbird", systemImage: "sparkles")
              .platformToolbarHitTarget()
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
  }
#endif
