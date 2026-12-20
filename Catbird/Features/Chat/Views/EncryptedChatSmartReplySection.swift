import SwiftUI

/// Chat Settings section that lets the keyboard suggest replies in encrypted
/// chats. Off by default; shown only where Smart Reply exists.
struct EncryptedChatSmartReplySection: View {
  @Environment(AppState.self) private var appState
  @State private var revision = 0

  private var isOnBinding: Binding<Bool> {
    Binding(
      get: {
        _ = revision
        return ChatSmartReplyPreference.allowsEncryptedChats(for: appState.userDID)
      },
      set: { newValue in
        ChatSmartReplyPreference.setAllowsEncryptedChats(newValue, for: appState.userDID)
        revision &+= 1
      }
    )
  }

  var body: some View {
    if ChatSmartReplyPreference.isAvailable {
      Section {
        Toggle(isOn: isOnBinding) {
          Text(
            "Smart Reply in Encrypted Chats",
            comment: "Toggle in Chat Settings that lets the keyboard suggest replies in encrypted chats"
          )
        }
        .settingsControl(.init(rawValue: "messages.encryptedSmartReply"))
      } footer: {
        Text(
          "Lets the keyboard suggest replies in encrypted chats. To do that, Apple Intelligence reads each chat’s recent messages outside Catbird’s end-to-end encryption. This setting applies to this account on this device only. Bluesky direct messages always offer suggestions when Apple Intelligence is on.",
          comment: "Footer explaining what turning on Smart Reply in encrypted chats shares"
        )
      }
      .task(id: appState.userDID) {
        revision &+= 1
      }
    }
  }
}
