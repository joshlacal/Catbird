# Encrypted messaging in the Apple app

Catbird presents end-to-end encrypted Messaging Layer Security (MLS) conversations alongside standard Bluesky direct messages. The two transports use completely separate backends and storage: Catbird never silently falls back or cross-routes messages between encrypted MLS conversations and unencrypted Bluesky direct messages.

## Core architecture invariants

- **Cryptographic core (`CatbirdMLSCore`)**: Wraps the shared Rust `catbird-mls` crate via UniFFI using OpenMLS `0.10.0-rc.1` with hybrid post-quantum ciphersuite `0x0010` (`MLKEM768X25519`) and owns a per-account encrypted SQLCipher database.
- **Activation**: Encrypted chat is on by default and its permissions are requested at sign-in. Until the user continues past the one-time introduction, the app creates no keys, registers no device and only makes read-only checks for AT Protocol Spaces support.
- **Non-destructive sign-out**: Signing out of an account retains its local encrypted SQLCipher chat database on device rather than wiping local message state, while unregistering push delivery for the signed-out account so signing back in preserves local conversation history.
- **Partridge encrypted history backups (`blue.catbird.partridge.*`)**: Encrypted message-history archives (formerly `blue.catbird.labyrinth.*`) reside in AT Protocol Spaces on supported servers, enabling post-OAuth hybrid post-quantum QR device pairing and recovery-code or passkey history restoration.

## Code entry points

| To work on | Start here |
| --- | --- |
| Account opt-in, device state and the lifetime of the account’s `MLSClientCoordinator` | [AppState](../../Core/State/AppState.swift) |
| Conversation list, UIKit chat host and choice of chat type | [Chat tab](../Chat/Views/ChatTabView.swift) and [new conversation](../Chat/Views/NewConversationView.swift) |
| Encrypted conversation rendering and interaction | [MLS conversation detail](MLSConversationDetailView.swift) |
| Message history, sends and read progress | [MLS conversation data source](../UnifiedChat/ViewModels/MLSConversationDataSource.swift) |
| Partridge backup, hybrid-PQ QR device pairing and restore | [Backup views and view model](Backup/) |
| Background delivery and memory-gated wake decryption | [Notification service extension](../../../NotificationServiceExtension/README.md) |

Start with the pinned sibling revisions when investigating behavior across the Swift/Rust FFI boundary. [Dependency manifest](../../../.github/ci/ios-dependencies.json)
