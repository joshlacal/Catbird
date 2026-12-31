import Foundation
import Petrel

// MARK: - Thumbnail Cache Key

/// Composite cache key scoping link-card thumbnail blobs and in-flight upload tasks
/// to both the uploading posting account DID and the card's resolved URL.
struct ThumbnailCacheKey: Hashable, Sendable {
  let accountDID: String
  // periphery:ignore - read only through the synthesized Hashable conformance.
  let resolvedURL: String
}

// MARK: - Account Routing & Switch Helpers

extension PostComposerViewModel {
  /// Cancels in-flight thumbnail uploads for `previousDID`, clears stale `thumbnailBlob`
  /// copies across `urlCards` and `threadEntries`, and kicks off pre-upload for the new account
  /// while keeping account-scoped `thumbnailCache` entries intact for A -> B -> A reuse.
  func handlePostingAccountDidChange(from previousDID: String) {
    let staleKeys = thumbnailUploadTasks.keys.filter { $0.accountDID == previousDID }
    for key in staleKeys {
      thumbnailUploadTasks[key]?.cancel()
      thumbnailUploadTasks.removeValue(forKey: key)
    }
    clearURLCardThumbnailBlobs()
    preUploadThumbnails()
  }

  private func clearURLCardThumbnailBlobs() {
    for key in urlCards.keys where urlCards[key]?.thumbnailBlob != nil {
      urlCards[key]?.thumbnailBlob = nil
    }
    for entryIndex in threadEntries.indices {
      for key in threadEntries[entryIndex].urlCards.keys
      where threadEntries[entryIndex].urlCards[key]?.thumbnailBlob != nil {
        threadEntries[entryIndex].urlCards[key]?.thumbnailBlob = nil
      }
    }
  }

  func thumbnailCacheKey(for resolvedURL: String, accountDID: String? = nil) -> ThumbnailCacheKey {
    ThumbnailCacheKey(
      accountDID: accountDID ?? activePostingAccount.did,
      resolvedURL: resolvedURL
    )
  }

  /// Verifies that the posting account and client captured at the start of an upload
  /// are still current (no account switch or suspension occurred while work was in flight).
  func isPostingClientCurrent(
    _ client: ATProtoClient,
    targetDID: String,
    isAlternateAccount: Bool
  ) -> Bool {
    guard !Task.isCancelled,
      activePostingAccount.did == targetDID,
      !appState.isAccountSwitchSuspended
    else {
      return false
    }
    if isAlternateAccount {
      return isPostingAsAlternateAccount
    }
    return !isPostingAsAlternateAccount && appState.atProtoClient === client
  }

  /// Returns the ATProtoClient for `activePostingAccount` (active client for primary,
  /// isolated DID-pinned client for an alternate account).
  func resolveActivePostingClient() async throws -> ATProtoClient {
    if isPostingAsAlternateAccount {
      #if DEBUG
        if let alternateClientResolverForTesting {
          return try await alternateClientResolverForTesting(activePostingAccount.did)
        }
      #endif
      return try await MultiAccountSessionClientProvider.shared.client(
        for: activePostingAccount.did
      )
    }
    guard let client = appState.atProtoClient else {
      throw AuthError.clientNotInitialized
    }
    return client
  }

  #if DEBUG
    func makeImageTestUpload(
      for client: ATProtoClient
    ) -> (@Sendable (Data, String) async throws -> Blob)? {
      if let clientUpload = clientBlobUploadForTesting {
        return { data, mimeType in
          try await clientUpload(client, data, mimeType)
        }
      }
      return imageBlobUploadForTesting
    }
  #endif
}
