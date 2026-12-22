import SwiftUI

/// Dedicated Support Catbird settings screen for optional one-time tips.
struct SupportCatbirdSettingsView: View {
  let initialFocus: SettingsControlID?
  @Environment(\.scenePhase) private var scenePhase
  @State private var supportStore: SupportTipStore

  @MainActor init(
    initialFocus: SettingsControlID? = nil,
    supportStore: SupportTipStore? = nil
  ) {
    self.initialFocus = initialFocus
    self._supportStore = State(initialValue: supportStore ?? .shared)
  }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus) {
      SupportCatbirdSection(supportStore: supportStore)
    }
    .navigationTitle(SettingsScreenID.supportCatbird.title)
    .modifier(InlineNavigationTitleModifier())
    .task {
      await supportStore.loadProducts()
      await supportStore.reconcileEntitlements()
    }
    .refreshable {
      await supportStore.loadProducts(forceReload: true)
      await supportStore.reconcileEntitlements()
    }
    .onChange(of: scenePhase) { _, newPhase in
      if newPhase == .active {
        Task { await supportStore.reconcileEntitlements() }
      }
    }
  }
}

private struct InlineNavigationTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

#if DEBUG
  #Preview {
    AsyncPreviewContent { _ in
      NavigationStack {
        SupportCatbirdSettingsView()
      }
    }
  }
#endif
