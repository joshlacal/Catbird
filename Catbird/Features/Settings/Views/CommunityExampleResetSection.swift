import Accessibility
import Combine
import SwiftUI

/// The confirmation belongs to the account activation and exact list the reader saw.
/// The store compares its service-scoped snapshot under lock before making a change.
struct CommunityExampleReset {
  let account: SettingsFeedRefreshContext
  let hidden: CommunityExampleHideStore.Snapshot

  func confirm(for current: SettingsFeedRefreshContext?, in store: CommunityExampleHideStore) -> Bool {
    guard current == account, !account.accountDID.isEmpty, !hidden.isEmpty else { return false }
    return store.apply(.clear(hidden))
  }
}

/// This local preference remains available without loading the catalog or any posts.
struct CommunityExampleResetSection: View {
  @Environment(AppState.self) private var appState
  @State private var displayed: CommunityExampleReset?
  @State private var pending: CommunityExampleReset?
  @State private var changed = false

  private var account: SettingsFeedRefreshContext? {
    let manager = AppStateManager.shared
    guard manager.lifecycle.isAuthenticated, manager.lifecycle.appState === appState,
      manager.lifecycle.userDID == appState.userDID, !appState.userDID.isEmpty,
      !appState.isAccountSwitchSuspended, !appState.isTransitioningAccounts
    else { return nil }
    return SettingsFeedRefreshContext(
      accountDID: appState.userDID, accountRevision: manager.settingsAccountContextRevision,
      clientIdentity: appState.atProtoClient.map(ObjectIdentifier.init))
  }

  var body: some View {
    Section {
      if let displayed, displayed.account == account {
        if displayed.hidden.isEmpty {
          Text("No hidden examples")
            .accessibilityIdentifier("settings.intel.noHiddenExamples")
        } else {
          resetButton(displayed)
        }
        if changed && !displayed.hidden.isEmpty {
          CatbirdNotice(tone: .warning, message: "The list changed. Nothing was cleared. Try again.")
        } else if displayed.hidden.isUnreadable {
          CatbirdNotice(tone: .warning, message: "Can’t read hidden examples. Clear the list to see examples again.")
        }
      }
    } header: {
      FeedSettingsSourceHeader(title: "Hidden examples", source: .thisDevice)
    } footer: {
      Text("Hiding examples affects only Communities for this account on this device.")
    }
    .onChange(of: account, initial: true) { _, _ in
      pending = nil
      changed = false
      refresh()
    }
    .onReceive(
      NotificationCenter.default.publisher(for: CommunityExampleHideStore.changed).receive(on: RunLoop.main)
    ) { _ in refresh() }
  }

  private func resetButton(_ reset: CommunityExampleReset) -> some View {
    Button(role: .destructive) {
      guard reset.account == account else { return }
      OnboardingHaptics.selection()
      pending = reset
    } label: {
      Text("Clear hidden examples")
        .frame(minHeight: ControlHeight.minHitTarget)
    }
    .accessibilityIdentifier("settings.intel.clearHiddenExamples")
    .confirmationDialog(
      "Clear hidden examples?",
      isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
      titleVisibility: .visible, presenting: pending
    ) { confirmed in
      Button("Clear list", role: .destructive) {
        guard let account, confirmed.account == account else { return }
        changed = !confirmed.confirm(for: account, in: store(for: account))
        refresh()
        if !changed {
          OnboardingHaptics.success()
          AccessibilityNotification.Announcement(String(localized: "Hidden examples cleared")).post()
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("Examples may reappear for this account on this device. Your shortcuts and filters stay the same.")
    }
  }

  private func store(for account: SettingsFeedRefreshContext) -> CommunityExampleHideStore {
    CommunityExampleHideStore(
      viewerDID: account.accountDID, serviceDID: CatbirdGatewayConfiguration.current.intelServiceDID)
  }

  private func refresh() {
    displayed = account.map { CommunityExampleReset(account: $0, hidden: store(for: $0).read()) }
  }
}
