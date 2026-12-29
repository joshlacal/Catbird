import Foundation
import Petrel

/// Routing policy determining whether the optional Profile Identity step is presented
/// between the spatial primer and lens calibration.
public enum OnboardingProfileIdentityPolicy {
  /// Returns `true` when the account is cold-start or lacks both a non-blank display name
  /// and a non-blank bio. Warm-start accounts with an existing display name or bio skip the step.
  public static func shouldPresent(
    cohort: OnboardingCohortBranch,
    displayName: String?,
    description: String?
  ) -> Bool {
    if !cohort.isWarmStart {
      return true
    }
    let trimmedName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let trimmedBio = description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmedName.isEmpty && trimmedBio.isEmpty
  }
}

/// Normalized profile identity updates produced during onboarding.
/// Blank or whitespace-only text values normalize to `nil` so existing record fields are never cleared.
public struct OnboardingProfileIdentityPatch: Equatable, Sendable {
  public let displayName: String?
  public let description: String?
  public let avatar: Blob?

  public init(
    displayName: String? = nil,
    description: String? = nil,
    avatar: Blob? = nil
  ) {
    self.displayName = Self.normalizedText(
      displayName,
      maxLength: OnboardingProfileRecordWriter.displayNameMaxLength
    )
    self.description = Self.normalizedText(
      description,
      maxLength: OnboardingProfileRecordWriter.bioMaxLength
    )
    self.avatar = avatar
  }

  public var isEmpty: Bool {
    displayName == nil && description == nil && avatar == nil
  }

  public static func normalizedText(_ value: String?, maxLength: Int) -> String? {
    guard let value else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return String(trimmed.prefix(maxLength))
  }
}

/// Errors thrown while persisting an `app.bsky.actor.profile` record during onboarding.
public enum OnboardingProfileWriteError: Error, Equatable, Sendable {
  case clientUnavailable
  case displayNameTooLong(limit: Int)
  case bioTooLong(limit: Int)
  case uploadFailed(Int)
  case profileDecodeFailed
  case profileWriteFailed(Int)
}

/// User-facing inline error state for `OnboardingProfileIdentityView` rendered via `CatbirdNotice`.
public struct OnboardingProfileIdentityFailure: Equatable, Sendable {
  public let message: String
  public let canRetry: Bool

  public init(error: Error) {
    if let preparationError = error as? ProfileImagePreparation.PreparationError {
      self.message =
        preparationError.errorDescription
        ?? String(
          localized: "Couldn’t use that photo. Try choosing a different image.",
          comment: "Inline error shown when a selected profile photo cannot be prepared during onboarding."
        )
      self.canRetry = false
    } else if let writeError = error as? OnboardingProfileWriteError {
      switch writeError {
      case .displayNameTooLong(let limit):
        self.message = String(
          localized: "Display name must be \(limit) characters or fewer.",
          comment: "Validation error when onboarding display name exceeds the Bluesky limit."
        )
        self.canRetry = false
      case .bioTooLong(let limit):
        self.message = String(
          localized: "Bio must be \(limit) characters or fewer.",
          comment: "Validation error when onboarding bio exceeds the Bluesky limit."
        )
        self.canRetry = false
      case .clientUnavailable, .uploadFailed, .profileDecodeFailed, .profileWriteFailed:
        self.message = String(
          localized: "Couldn’t save your profile. Check your connection and try again.",
          comment: "Inline error shown when saving profile identity during onboarding fails."
        )
        self.canRetry = true
      }
    } else {
      self.message = String(
        localized: "Couldn’t save your profile. Check your connection and try again.",
        comment: "Inline error shown when saving profile identity during onboarding fails."
      )
      self.canRetry = true
    }
  }
}

/// Result of looking up the existing `app.bsky.actor.profile` record.
public enum OnboardingProfileRecordLookupResult: Sendable {
  case found(ComAtprotoRepoGetRecord.Output)
  case recordNotFound
  case failed(statusCode: Int)
}

/// Testable transport seam for `OnboardingProfileRecordWriter`.
public struct OnboardingProfileRecordTransport: Sendable {
  public typealias GetRecordResult = (Int, ComAtprotoRepoGetRecord.Output?)
  public typealias GetRecordHandler =
    @Sendable (ComAtprotoRepoGetRecord.Parameters) async throws -> GetRecordResult

  public let getRecord: GetRecordHandler
  public let putRecord: @Sendable (ComAtprotoRepoPutRecord.Input) async throws -> Int
  public let createRecord: @Sendable (ComAtprotoRepoCreateRecord.Input) async throws -> Int

  public init(
    getRecord: @escaping GetRecordHandler,
    putRecord: @escaping @Sendable (ComAtprotoRepoPutRecord.Input) async throws -> Int,
    createRecord: @escaping @Sendable (ComAtprotoRepoCreateRecord.Input) async throws -> Int
  ) {
    self.getRecord = getRecord
    self.putRecord = putRecord
    self.createRecord = createRecord
  }

  public static func live(client: ATProtoClient) -> Self {
    Self(
      getRecord: { params in
        try await client.com.atproto.repo.getRecord(input: params)
      },
      putRecord: { input in
        let (code, _) = try await client.com.atproto.repo.putRecord(input: input)
        return code
      },
      createRecord: { input in
        let (code, _) = try await client.com.atproto.repo.createRecord(input: input)
        return code
      }
    )
  }
}

/// Shared atomic writer for `app.bsky.actor.profile` updates during onboarding.
/// Trims blank inputs, preserves existing profile fields (such as `joinedViaStarterPack`,
/// `banner`, `pronouns`, `website`, `pinnedPost`, `links`, and `extraFields`), and writes
/// via `putRecord` (with optimistic `swapRecord`) or `createRecord`.
public enum OnboardingProfileRecordWriter {
  public static let displayNameMaxLength = 64
  public static let bioMaxLength = 256

  /// Returns `true` only when `error` explicitly indicates `RecordNotFound` from `getRecord`.
  /// Generic HTTP 400 responses (such as `InvalidRequest` or `ExpiredToken`) return `false`.
  public static func isRecordNotFoundError(_ error: Error) -> Bool {
    if let protoError = error as? ATProtoError<ComAtprotoRepoGetRecord.Error> {
      return protoError.error == .recordNotFound
    }
    if let directError = error as? ComAtprotoRepoGetRecord.Error {
      return directError == .recordNotFound
    }
    if let xrpcError = error as? ATProtoXRPCError {
      return xrpcError.error == "RecordNotFound"
    }
    return false
  }

  /// Pure merge helper combining an existing `AppBskyActorProfile` (if any) with a patch.
  /// Existing non-nil fields are never overwritten with `nil`.
  public static func mergedProfile(
    existing: AppBskyActorProfile?,
    patch: OnboardingProfileIdentityPatch,
    createdAt: Date = Date()
  ) -> AppBskyActorProfile {
    if let existing {
      return AppBskyActorProfile(
        displayName: patch.displayName ?? existing.displayName,
        description: patch.description ?? existing.description,
        pronouns: existing.pronouns,
        website: existing.website,
        avatar: patch.avatar ?? existing.avatar,
        banner: existing.banner,
        labels: existing.labels,
        joinedViaStarterPack: existing.joinedViaStarterPack,
        pinnedPost: existing.pinnedPost,
        links: existing.links,
        createdAt: existing.createdAt,
        extraFields: existing.extraFields
      )
    }

    return AppBskyActorProfile(
      displayName: patch.displayName,
      description: patch.description,
      pronouns: nil,
      website: nil,
      avatar: patch.avatar,
      banner: nil,
      labels: nil,
      joinedViaStarterPack: nil,
      pinnedPost: nil,
      createdAt: ATProtocolDate(date: createdAt)
    )
  }

  /// Fetches the existing `app.bsky.actor.profile` record if one exists, returning `nil` when absent.
  public static func fetchExistingProfile(
    client: ATProtoClient,
    userDID: String
  ) async -> AppBskyActorProfile? {
    guard !userDID.isEmpty, let repoID = try? ATIdentifier(string: userDID) else {
      return nil
    }
    guard case .found(let record) = try? await fetchExistingProfileRecord(repoID: repoID, client: client) else {
      return nil
    }
    return record.value.decoded(AppBskyActorProfile.self)
  }

  /// Fetches the `app.bsky.actor.profile` record, distinguishing an explicit `RecordNotFound`
  /// response from non-missing HTTP errors (including generic HTTP 400 responses).
  public static func fetchExistingProfileRecord(
    repoID: ATIdentifier,
    getRecord: @Sendable (ComAtprotoRepoGetRecord.Parameters) async throws -> (Int, ComAtprotoRepoGetRecord.Output?)
  ) async throws -> OnboardingProfileRecordLookupResult {
    let getParams = ComAtprotoRepoGetRecord.Parameters(
      repo: repoID,
      collection: AppBskyActorProfile.typeNSID,
      rkey: RecordKey.selfKey
    )
    do {
      let (code, output) = try await getRecord(getParams)
      if code == 200, let output {
        return .found(output)
      }
      return .failed(statusCode: code)
    } catch {
      if isRecordNotFoundError(error) {
        return .recordNotFound
      }
      throw error
    }
  }

  /// Fetches the `app.bsky.actor.profile` record using `client`.
  public static func fetchExistingProfileRecord(
    repoID: ATIdentifier,
    client: ATProtoClient
  ) async throws -> OnboardingProfileRecordLookupResult {
    try await fetchExistingProfileRecord(repoID: repoID) { params in
      try await client.com.atproto.repo.getRecord(input: params)
    }
  }

  /// Validates raw text lengths against Bluesky limits before creating a patch.
  public static func validateDraft(displayName: String, bio: String) throws {
    if displayName.count > displayNameMaxLength {
      throw OnboardingProfileWriteError.displayNameTooLong(limit: displayNameMaxLength)
    }
    if bio.count > bioMaxLength {
      throw OnboardingProfileWriteError.bioTooLong(limit: bioMaxLength)
    }
  }

  /// Atomically writes non-empty avatar, display name, and bio updates to `app.bsky.actor.profile`.
  public static func writeProfile(
    _ patch: OnboardingProfileIdentityPatch,
    client: ATProtoClient,
    userDID: String
  ) async throws {
    try await writeProfile(patch, transport: .live(client: client), userDID: userDID)
  }

  /// Atomically writes non-empty avatar, display name, and bio updates using the given transport.
  /// Only creates a new record when `getRecord` returns an explicit `RecordNotFound` error.
  public static func writeProfile(
    _ patch: OnboardingProfileIdentityPatch,
    transport: OnboardingProfileRecordTransport,
    userDID: String
  ) async throws {
    guard !patch.isEmpty else { return }
    guard !userDID.isEmpty else {
      throw OnboardingProfileWriteError.clientUnavailable
    }

    let repoID = try ATIdentifier(string: userDID)
    let lookup = try await fetchExistingProfileRecord(repoID: repoID, getRecord: transport.getRecord)

    switch lookup {
    case .found(let existingRecord):
      guard let existing = existingRecord.value.decoded(AppBskyActorProfile.self) else {
        throw OnboardingProfileWriteError.profileDecodeFailed
      }
      let updated = mergedProfile(existing: existing, patch: patch)
      let putInput = ComAtprotoRepoPutRecord.Input(
        repo: repoID,
        collection: AppBskyActorProfile.typeNSID,
        rkey: RecordKey.selfKey,
        record: ATProtocolUnknown.record(updated),
        swapRecord: existingRecord.cid.map { .value($0) }
      )
      let putCode = try await transport.putRecord(putInput)
      guard putCode == 200 else {
        throw OnboardingProfileWriteError.profileWriteFailed(putCode)
      }
    case .recordNotFound:
      let created = mergedProfile(existing: nil, patch: patch)
      let createInput = ComAtprotoRepoCreateRecord.Input(
        repo: repoID,
        collection: AppBskyActorProfile.typeNSID,
        rkey: RecordKey.selfKey,
        record: ATProtocolUnknown.record(created)
      )
      let createCode = try await transport.createRecord(createInput)
      guard createCode == 200 else {
        throw OnboardingProfileWriteError.profileWriteFailed(createCode)
      }
    case .failed(let statusCode):
      throw OnboardingProfileWriteError.profileWriteFailed(statusCode)
    }
  }
}
