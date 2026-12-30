import Foundation

extension UnifiedEmbedView {
  @MainActor
  static func copyGroupInviteLink(code: String) {
    PlatformApplication.copySensitiveToClipboard("https://bsky.app/chat/\(code)")
  }
}
