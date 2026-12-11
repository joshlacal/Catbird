import SwiftUI

/// Chat Settings section that lets the keyboard suggest replies in encrypted
/// chats. Off by default; shown only where Smart Reply exists.
struct EncryptedChatSmartReplySection: View {
  @AppStorage(ChatSmartReplyPreference.encryptedChatsKey)
  private var isOn = ChatSmartReplyPreference.encryptedChatsDefault

  var body: some View {
    if ChatSmartReplyPreference.isAvailable {
      Section {
        Toggle(isOn: $isOn) {
          Text("Smart Reply in Encrypted Chats", comment: "Toggle in Chat Settings that lets the keyboard suggest replies in encrypted chats")
        }
        .settingsControl(.init(rawValue: "messages.encryptedSmartReply"))
      } footer: {
        Text(
          "Lets the keyboard suggest replies in encrypted chats. To do that, Apple Intelligence reads each chat’s recent messages outside Catbird’s end-to-end encryption. This setting applies to this device only. Bluesky direct messages always offer suggestions when Apple Intelligence is on.",
          comment: "Footer explaining what turning on Smart Reply in encrypted chats shares"
        )
      }
    }
  }
}
