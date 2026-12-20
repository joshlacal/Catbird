# Notification service extension

The Catbird app embeds this iOS target. It enriches mutable push notifications before iOS presents them. Build the **Catbird** scheme to compile the extension along with its host.

## How a push is handled

`NotificationService` verifies which account the push addresses, neutralizes pushes for signed-out recipients, and enforces notification anti-spam and automated-account shielding before displaying enriched content. For standard Bluesky chat pushes (`chat_message`), it enriches notifications using cached profile information. For other social notifications it can attach an image. [Notification handler](NotificationService.swift) · [Profile cache](ProfileCacheDatabase.swift) · [Image attachments](NotificationImageAttachment.swift)

For an encrypted MLS wake, the handler verifies the recipient account and its encrypted chat and preview settings. Device-enrollment and security alerts have their own presentation path. Before opening `CatbirdMLSCore.MLSPushExtensionProcessor` to decrypt a message preview from the shared per-account SQLCipher store, the extension checks available process memory headroom via `os_proc_available_memory()`. When available headroom is below threshold or a preview cannot be decrypted, the extension degrades cleanly to generic wake content instead of risking extension jetsam termination. [Encrypted messaging guide](../Catbird/Features/MLSChat/MLS_README.md)

## Check shared access

If a preview works in the app but fails in the extension, check both targets’ signing entitlements (audited via `./scripts/audit_entitlements.sh`). The extension uses the `group.blue.catbird.shared` app group and the `$(AppIdentifierPrefix)blue.catbird.shared` keychain group. Also verify the recipient account’s chat and notification settings and extension memory headroom logs before diagnosing decryption failures. [Extension entitlements](NotificationServiceExtension.entitlements)
