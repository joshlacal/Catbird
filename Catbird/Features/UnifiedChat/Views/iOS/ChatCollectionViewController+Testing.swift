#if os(iOS) && DEBUG
  extension ChatCollectionViewController {
    // periphery:ignore - exercised by SensitiveClipboardAndInviteCacheTests.
    func performMessageMenuActionForTesting(_ action: ChatMessageMenuAction, messageID: String) {
      performMessageMenuAction(action, identity: messageMenuIdentity(messageID: messageID))
    }
  }
#endif
