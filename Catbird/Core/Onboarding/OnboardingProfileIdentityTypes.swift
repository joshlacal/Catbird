import Foundation
import Petrel

/// Bound photo preparation payload tied to a specific account and selection generation
/// so stale preparations or cached blobs from prior selections or accounts are never reused.
public struct OnboardingPreparedAvatar: Equatable, Sendable {
  public let selectionGeneration: Int
  public let accountDID: String
  public let data: Data
  public var uploadedBlob: Blob?

  public init(
    selectionGeneration: Int,
    accountDID: String,
    data: Data,
    uploadedBlob: Blob? = nil
  ) {
    self.selectionGeneration = selectionGeneration
    self.accountDID = accountDID
    self.data = data
    self.uploadedBlob = uploadedBlob
  }
}

/// Dependencies captured for a single save attempt, bound to the account and client
/// active when the user initiated saving.
public struct OnboardingProfileSaveDependencies: Sendable {
  public let accountDID: String
  public let uploadBlob: @Sendable (Data) async throws -> Blob
  public let writeProfile: @Sendable (OnboardingProfileIdentityPatch, String) async throws -> Void
  public let refreshProfile: @MainActor @Sendable () async -> Void

  public init(
    accountDID: String,
    uploadBlob: @escaping @Sendable (Data) async throws -> Blob,
    writeProfile: @escaping @Sendable (OnboardingProfileIdentityPatch, String) async throws -> Void,
    refreshProfile: @escaping @MainActor @Sendable () async -> Void
  ) {
    self.accountDID = accountDID
    self.uploadBlob = uploadBlob
    self.writeProfile = writeProfile
    self.refreshProfile = refreshProfile
  }
}

/// Synchronous snapshot of the draft's originating account and session generation,
/// captured at the UI action before any async `Task` starts.
public struct OnboardingProfileActionContext: Equatable, Sendable {
  public let accountDID: String
  public let accountGeneration: Int
  public let actionGeneration: Int

  public init(accountDID: String, accountGeneration: Int, actionGeneration: Int) {
    self.accountDID = accountDID
    self.accountGeneration = accountGeneration
    self.actionGeneration = actionGeneration
  }
}
