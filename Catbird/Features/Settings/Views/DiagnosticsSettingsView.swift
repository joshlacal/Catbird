import SwiftUI
import CatbirdMLSCore

struct DiagnosticsSettingsView: View {
  @Environment(AppState.self) private var appState

  @State private var isResetting = false
  @State private var resetIdentityPrompt: ResetLocalChatIdentityPrompt?
  @State private var showsResetRefused = false

  var body: some View {
    ResponsiveContentView {
      List {
        Section {
          NavigationLink(destination: MLSChatDiagnosticsView()) {
            SettingsNavigationRow(
              title: "Chat Diagnostics",
              summary: "Recent send failures and recovery events",
              systemImage: "bubble.left.and.exclamationmark.bubble.right",
              family: .advanced
            )
          }
        } header: {
          Text("Encrypted Chat")
        } footer: {
          Text("These troubleshooting tools never run automatically.")
        }

        Section {
          Button(role: .destructive) {
            resetIdentityPrompt = ResetLocalChatIdentityPrompt(appState: appState)
          } label: {
            HStack {
              if isResetting {
                ProgressView()
              }
              Text(isResetting ? "Resetting…" : "Reset MLS Storage")
            }
          }
          .disabled(isResetting)
        } header: {
          Text("MLS Storage")
        } footer: {
          Text("Erases the encrypted chats, message history and keys stored on this device and gives it a new identity. Your chats return only if you restore an encrypted backup.")
        }
      }
    }
    .navigationTitle("Diagnostics")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    // The same confirmation and the same reset as Encrypted Chat Backups and Authorized
    // Devices: it names what is erased and will not erase an unsaved recovery code unasked.
    .resetLocalChatIdentityConfirmation($resetIdentityPrompt) { discardingUnsavedRecoveryMaterial in
      await resetMLSStorage(discardingUnsavedRecoveryMaterial: discardingUnsavedRecoveryMaterial)
    }
    .alert("Couldn’t Reset MLS Storage", isPresented: $showsResetRefused) {
      Button("OK", role: .cancel) {}
    } message: {
      Text("Nothing was erased. A recovery code on this device has not been saved yet. Save it in Encrypted Chat Backups, then try again.")
    }
  }

  @MainActor
  private func resetMLSStorage(discardingUnsavedRecoveryMaterial: Bool) async {
    guard !isResetting else { return }
    isResetting = true
    defer { isResetting = false }

    let didReset = await appState.resetLocalChatIdentity(
      discardingUnsavedRecoveryMaterial: discardingUnsavedRecoveryMaterial
    )
    showsResetRefused = !didReset
  }
}

#Preview("DiagnosticsSettingsView") {
  NavigationStack {
    DiagnosticsSettingsView()
  }
  .previewWithAuthenticatedState()
}
