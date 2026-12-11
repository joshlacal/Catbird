import SwiftUI
import CatbirdMLSCore

/// Encrypted chat troubleshooting: diagnostics and a local reset. Nothing here runs automatically.
struct ChatTroubleshootingSettingsView: View {
  @Environment(AppState.self) private var appState

  let initialFocus: SettingsControlID?
  @State private var isResetting = false
  @State private var resetIdentityPrompt: ResetLocalChatIdentityPrompt?
  @State private var showsResetRefused = false
  @State private var isShowingSupportReport = false

  init(initialFocus: SettingsControlID? = nil) {
    self.initialFocus = initialFocus
  }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus) {
      Section {
        SettingsLink(
          screen: .systemLogs,
          summary: "View and export recent app logs",
          systemImage: "doc.text.magnifyingglass",
          family: .advanced
        )
        .settingsControl(.init(rawValue: "troubleshooting.systemLogs"))

        Button {
          isShowingSupportReport = true
        } label: {
          SettingsNavigationRow(
            title: "Report a Problem",
            summary: "Bundle redacted logs and device details for support",
            systemImage: "exclamationmark.bubble",
            family: .advanced
          )
        }
        .accessibilityIdentifier("troubleshooting.reportProblem")
        .settingsControl(.init(rawValue: "troubleshooting.reportProblem"))
      } header: {
        Text("App Diagnostics")
      } footer: {
        Text("Diagnostics are prepared on this device with account identifiers and tokens redacted.")
      }

      if appState.isMLSRuntimeAllowed {
        Section {
          NavigationLink(destination: ChatCheckupView()) {
            SettingsNavigationRow(
              title: "Chat Checkup",
              summary: "Find and fix problems with encrypted chat on this device",
              systemImage: "stethoscope",
              family: .advanced
            )
          }
          .settingsControl(.init(rawValue: "troubleshooting.chatCheckup"))
          NavigationLink(destination: MLSChatDiagnosticsView()) {
            SettingsNavigationRow(
              title: "Chat Diagnostics",
              summary: "Recent send failures and recovery events",
              systemImage: "bubble.left.and.exclamationmark.bubble.right",
              family: .advanced
            )
          }
          .settingsControl(.init(rawValue: "troubleshooting.chatDiagnostics"))
        } header: {
          Text("Encrypted Chat")
        } footer: {
          Text("Chat Checkup fixes only what it can undo by itself, and asks before anything else. The other tools never run automatically.")
        }

        Section {
          Button(role: .destructive) {
            resetIdentityPrompt = ResetLocalChatIdentityPrompt(appState: appState)
          } label: {
            HStack {
              if isResetting {
                ProgressView()
              }
              Text(isResetting ? "Resetting…" : "Reset Encrypted Chat on This Device")
            }
          }
          .disabled(isResetting)
          .settingsControl(.init(rawValue: "troubleshooting.resetEncryptedChat"))
        } footer: {
          Text("Erases the encrypted chats, message history and keys stored on this device and gives it a new identity. Your chats return only if you restore an encrypted backup.")
        }
      } else {
        Section {
          Text("Encrypted chat is off, so there is nothing to reset on this device.")
            .appFont(AppTextRole.body)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .navigationTitle("Troubleshooting")
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    // The same confirmation and the same reset as Encrypted Chat Backups and Authorized
    // Devices: it names what is erased and will not erase an unsaved recovery code unasked.
    .resetLocalChatIdentityConfirmation($resetIdentityPrompt) { discardingUnsavedRecoveryMaterial in
      await resetEncryptedChat(discardingUnsavedRecoveryMaterial: discardingUnsavedRecoveryMaterial)
    }
    .alert("Couldn’t Reset Encrypted Chat", isPresented: $showsResetRefused) {
      Button("OK", role: .cancel) {}
    } message: {
      Text("Nothing was erased. A recovery code on this device has not been saved yet. Save it in Encrypted Chat Backups, then try again.")
    }
    .sheet(isPresented: $isShowingSupportReport) {
      SupportReportSheet(mlsRuntimeAllowed: appState.isMLSRuntimeAllowed)
    }
  }

  @MainActor
  private func resetEncryptedChat(discardingUnsavedRecoveryMaterial: Bool) async {
    guard !isResetting else { return }
    guard appState.isMLSRuntimeAllowed else { return }
    isResetting = true
    defer { isResetting = false }

    let didReset = await appState.resetLocalChatIdentity(
      discardingUnsavedRecoveryMaterial: discardingUnsavedRecoveryMaterial
    )
    if didReset {
      appState.toastManager.show(ToastItem(
        message: String(localized: "Encrypted chat was reset on this device.", comment: "Toast shown after resetting encrypted chat on this device."),
        icon: "checkmark.circle.fill"
      ))
    } else {
      showsResetRefused = true
    }
  }
}

#if DEBUG
#Preview("ChatTroubleshootingSettingsView") {
  NavigationStack {
    ChatTroubleshootingSettingsView()
  }
  .previewWithAuthenticatedState()
}
#endif
