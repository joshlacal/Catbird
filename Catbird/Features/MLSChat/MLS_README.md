# Encrypted messaging in the Apple app

Catbird shows encrypted Messaging Layer Security (MLS) conversations alongside Bluesky direct messages. The two use different backends. Follow the encrypted path below when investigating membership, message delivery or recovery.

| To work on | Start here |
| --- | --- |
| Account opt-in, device state and the lifetime of the account’s `MLSClientCoordinator` | [AppState](../../Core/State/AppState.swift) |
| Conversation list and choice of chat type | [Chat tab](../Chat/Views/ChatTabView.swift) and [new conversation](../Chat/Views/NewConversationView.swift) |
| Encrypted conversation rendering and interaction | [MLS conversation detail](MLSConversationDetailView.swift) |
| Message history, sends and read progress | [MLS conversation data source](../UnifiedChat/ViewModels/MLSConversationDataSource.swift) |
| Backup, device pairing and restore | [Backup views and view model](Backup/) |
| Background delivery | [Notification service extension](../../../NotificationServiceExtension/README.md) |

The app calls the Rust-backed coordinator through the sibling `CatbirdMLSCore` Swift package. That SDK owns the per-account encrypted store and MLS operations. The app’s message data source adapts coordinator state for the UI. Start with the pinned sibling revision when investigating behavior across this boundary. [Dependency manifest](../../../.github/ci/ios-dependencies.json)
