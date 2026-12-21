import SwiftUI

// MARK: - Home Quick Filter Toolbar Button

struct HomeQuickFilterToolbarButton: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  @State private var activeFilterCount: Int = 0

  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(
        systemName: activeFilterCount > 0
          ? "line.3.horizontal.decrease.circle.fill"
          : "line.3.horizontal.decrease.circle"
      )
      .foregroundStyle(activeFilterCount > 0 ? catbirdTheme.accentChrome : catbirdTheme.text(.primary))
    }
    .accessibilityLabel(
      Text("Quick Filters", comment: "Accessibility label for the Home feed quick filters toolbar button.")
    )
    .accessibilityValue(
      activeFilterCount > 0
        ? Text(
          "\(activeFilterCount) active", comment: "Accessibility value showing how many feed quick filters are active.")
        : Text("")
    )
    .accessibilityIdentifier("home.quickFilter")
    .modifier(
      QuickFilterCountObserverModifier(
        isEnabled: true,
        activeFilterCount: $activeFilterCount
      )
    )
  }
}

// MARK: - Quick Filter Count Observer

struct QuickFilterCountObserverModifier: ViewModifier {
  @Environment(AppState.self) private var appState

  let isEnabled: Bool
  @Binding var activeFilterCount: Int

  func body(content: Content) -> some View {
    if isEnabled {
      content
        .task(id: appState.userDID) {
          refresh()
        }
        .onChange(of: appState.feedFilterSettings.activeFilterSignature) { _, _ in
          refresh()
        }
        .onChange(of: appState.appSettings.hideNonPreferredLanguages) { _, _ in
          refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("FeedFiltersChanged"))) { _ in
          refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("FeedPreferencesChanged"))) { _ in
          refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("LanguagePreferencesChanged"))) { _ in
          refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AppSettingsChanged"))) { _ in
          refresh()
        }
    } else {
      content
    }
  }

  @MainActor
  private func refresh() {
    let count = QuickFilterSheet.activeFilterCount(in: appState)
    if activeFilterCount != count {
      activeFilterCount = count
    }
  }
}
