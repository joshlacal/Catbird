# Notification service extension

The Catbird app embeds this iOS target. It enriches mutable push notifications before iOS presents them. Build the **Catbird** scheme to compile the extension along with its host.

## How a push is handled

`NotificationService` checks which account the push addresses. It neutralizes pushes for signed-out recipients. For standard Bluesky chat pushes (`chat_message`), it can enrich the notification using cached profile information. For other social notifications it can attach an image. [Notification handler](NotificationService.swift) · [Profile cache](ProfileCacheDatabase.swift) · [Image attachments](NotificationImageAttachment.swift)

For an encrypted wake, the handler checks the recipient and the account’s chat and preview settings. Device-enrollment alerts have their own presentation path. For a message preview it passes the decoded wake, shared storage location and key store to `CatbirdMLSCore.MLSPushExtensionProcessor`. If a preview is unavailable, the handler can deliver generic content. [Encrypted messaging guide](../Catbird/Features/MLSChat/MLS_README.md)

## Check shared access

If a preview works in the app but fails in the extension, check both targets’ signing entitlements. The extension uses the `group.blue.catbird.shared` app group and the `$(AppIdentifierPrefix)blue.catbird.shared` keychain group. Also check the recipient account’s chat and notification settings before diagnosing decryption. [Extension entitlements](NotificationServiceExtension.entitlements)
