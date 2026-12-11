import SwiftUI
import CatbirdMLSCore

/// Encrypted chat troubleshooting: diagnostics and a local reset. Nothing here runs automatically.
struct ChatTroubleshootingSettingsView: View {
  @Environment(AppState.self) private var appState

  let initialFocus: SettingsControlID?
  @State private var isResetting = false
  @State private var resetIdentityPrompt: ResetLocalChatIdentityPrompt?
  @State private var showsResetRefused = false
  @State private var isShowingSupportSheet = false

  init(initialFocus: SettingsControlID? = nil) {
    self.initialFocus = initialFocus
  }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus) {
      Section {
        SettingsLink(
          screen: .systemLogs,
          summary: "View and export redacted app logs",
          systemImage: "doc.text.magnifyingglass",
          family: .advanced,
          control: nil
        )
        .settingsControl(.init(rawValue: "troubleshooting.systemLogs"))

        Button {
          isShowingSupportSheet = true
        } label: {
          SettingsNavigationRow(
            title: "Report a Problem",
            summary: "Export redacted diagnostics and device info",
            systemImage: "ladybug",
            family: .support
          )
        }
        .settingsControl(.init(rawValue: "troubleshooting.reportProblem"))
      } header: {
        Text("App Diagnostics")
      } footer: {
        Text("Diagnostic bundles are generated on this device and redact account IDs, tokens, and private messages.")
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
        Section("Encrypted Chat") {
          Text("Encrypted chat is off, so encrypted chat tools are unavailable on this device.")
            .appFont(AppTextRole.body)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .navigationTitle("Troubleshooting")
    .modifier(ChatTroubleshootingInlineTitleModifier())
    .sheet(isPresented: $isShowingSupportSheet) {
      SupportReportSheet(mlsRuntimeAllowed: appState.isMLSRuntimeAllowed)
    }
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

private struct ChatTroubleshootingInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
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
