#if os(iOS)
  extension ChatCollectionViewController {
    func copyMessageText(_ text: String) {
      if dataSource.copiesMessageTextAsSensitive {
        PlatformApplication.copySensitiveToClipboard(text)
      } else {
        PlatformApplication.copyToClipboard(text)
      }
    }
  }
#endif
