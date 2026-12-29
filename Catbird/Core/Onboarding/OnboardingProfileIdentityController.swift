import Foundation
import Observation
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

/// State controller for `OnboardingProfileIdentityView`.
/// Tracks edited fields relative to prefilled baselines, binds async avatar preparation and
/// profile writes to the originating account and selection generation, ignores stale completions,
/// and propagates the final saving state synchronously before invoking navigation callbacks.
@MainActor
@Observable
public final class OnboardingProfileIdentityController {
  private struct StaleOperationError: Error {}

  public var displayName: String
  public var bio: String
  public private(set) var boundAccountDID: String
  public private(set) var preparedAvatar: OnboardingPreparedAvatar?
  public private(set) var isPreparingAvatar = false
  public private(set) var isSaving = false
  public var saveFailure: OnboardingProfileIdentityFailure?

  private var initialNormalizedDisplayName: String?
  private var initialNormalizedBio: String?
  private var photoSelectionGeneration = 0
  private var activeSaveGeneration = 0

  public init(
    accountDID: String = "",
    initialDisplayName: String? = nil,
    initialBio: String? = nil
  ) {
    let clampedName = Self.clampedDisplayName(initialDisplayName)
    let clampedBio = Self.clampedBio(initialBio)
    self.boundAccountDID = accountDID
    self.displayName = clampedName
    self.bio = clampedBio
    self.initialNormalizedDisplayName = OnboardingProfileIdentityPatch.normalizedText(
      clampedName,
      maxLength: OnboardingProfileRecordWriter.displayNameMaxLength
    )
    self.initialNormalizedBio = OnboardingProfileIdentityPatch.normalizedText(
      clampedBio,
      maxLength: OnboardingProfileRecordWriter.bioMaxLength
    )
  }

  public var trimmedDisplayName: String {
    displayName.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Builds a patch containing only fields changed relative to the initial prefilled baseline.
  /// Untouched prefilled fields are omitted (`nil`) so fresher remote values are preserved on merge.
  public func editedPatch(avatar: Blob? = nil) -> OnboardingProfileIdentityPatch {
    let currentName = OnboardingProfileIdentityPatch.normalizedText(
      displayName,
      maxLength: OnboardingProfileRecordWriter.displayNameMaxLength
    )
    let currentBio = OnboardingProfileIdentityPatch.normalizedText(
      bio,
      maxLength: OnboardingProfileRecordWriter.bioMaxLength
    )
    let changedName = currentName != initialNormalizedDisplayName ? currentName : nil
    let changedBio = currentBio != initialNormalizedBio ? currentBio : nil
    return OnboardingProfileIdentityPatch(
      displayName: changedName,
      description: changedBio,
      avatar: avatar
    )
  }

  /// Applies prefetched initial profile values arriving after initialization without overwriting
  /// fields the user has already edited.
  public func applyLatePrefill(displayName newInitialName: String?, bio newInitialBio: String?) {
    let clampedName = Self.clampedDisplayName(newInitialName)
    let clampedBio = Self.clampedBio(newInitialBio)
    let currentName = OnboardingProfileIdentityPatch.normalizedText(
      displayName,
      maxLength: OnboardingProfileRecordWriter.displayNameMaxLength
    )
    let currentBio = OnboardingProfileIdentityPatch.normalizedText(
      bio,
      maxLength: OnboardingProfileRecordWriter.bioMaxLength
    )
    if currentName == initialNormalizedDisplayName {
      displayName = clampedName
    }
    if currentBio == initialNormalizedBio {
      bio = clampedBio
    }
    initialNormalizedDisplayName = OnboardingProfileIdentityPatch.normalizedText(
      clampedName,
      maxLength: OnboardingProfileRecordWriter.displayNameMaxLength
    )
    initialNormalizedBio = OnboardingProfileIdentityPatch.normalizedText(
      clampedBio,
      maxLength: OnboardingProfileRecordWriter.bioMaxLength
    )
  }

  /// Resets all draft state, invalidates in-flight photo/save operations, and notifies the parent
  /// that saving is no longer active when the signed-in account changes.
  public func handleAccountChange(
    newAccountDID: String,
    initialDisplayName: String?,
    initialBio: String?,
    onSavingStateChanged: ((Bool) -> Void)? = nil
  ) {
    guard newAccountDID != boundAccountDID else { return }
    boundAccountDID = newAccountDID
    photoSelectionGeneration += 1
    activeSaveGeneration += 1
    preparedAvatar = nil
    isPreparingAvatar = false
    saveFailure = nil
    setSavingState(false, onSavingStateChanged: onSavingStateChanged)

    let clampedName = Self.clampedDisplayName(initialDisplayName)
    let clampedBio = Self.clampedBio(initialBio)
    displayName = clampedName
    bio = clampedBio
    initialNormalizedDisplayName = OnboardingProfileIdentityPatch.normalizedText(
      clampedName,
      maxLength: OnboardingProfileRecordWriter.displayNameMaxLength
    )
    initialNormalizedBio = OnboardingProfileIdentityPatch.normalizedText(
      clampedBio,
      maxLength: OnboardingProfileRecordWriter.bioMaxLength
    )
  }

  /// Prepares a newly selected avatar photo, ignoring completions from superseded selections
  /// or a different account.
  public func prepareAvatar(
    currentAccountDID: @MainActor () -> String,
    loadAndPrepare: @Sendable () async throws -> Data
  ) async {
    let capturedAccountDID = currentAccountDID()
    boundAccountDID = capturedAccountDID
    photoSelectionGeneration += 1
    let generation = photoSelectionGeneration

    preparedAvatar = nil
    saveFailure = nil
    isPreparingAvatar = true

    do {
      let preparedData = try await loadAndPrepare()
      guard generation == photoSelectionGeneration, currentAccountDID() == capturedAccountDID else {
        return
      }
      preparedAvatar = OnboardingPreparedAvatar(
        selectionGeneration: generation,
        accountDID: capturedAccountDID,
        data: preparedData,
        uploadedBlob: nil
      )
      isPreparingAvatar = false
    } catch {
      guard generation == photoSelectionGeneration, currentAccountDID() == capturedAccountDID else {
        return
      }
      isPreparingAvatar = false
      saveFailure = OnboardingProfileIdentityFailure(error: error)
    }
  }

  /// Saves edited fields and/or the selected avatar bound to the account active at save start,
  /// propagates `isSaving = false` before calling `onContinue`, and ignores stale completions.
  public func saveAndContinue(
    currentAccountDID: @MainActor () -> String,
    resolveDependencies: @MainActor () throws -> OnboardingProfileSaveDependencies,
    onSavingStateChanged: ((Bool) -> Void)? = nil,
    onContinue: (OnboardingProfileIdentityPatch?) -> Void
  ) async {
    guard !isSaving else { return }

    let targetAccountDID = currentAccountDID()
    boundAccountDID = targetAccountDID
    activeSaveGeneration += 1
    let saveGeneration = activeSaveGeneration

    saveFailure = nil
    setSavingState(true, onSavingStateChanged: onSavingStateChanged)

    do {
      let savedPatch = try await performSaveIfNeeded(
        targetAccountDID: targetAccountDID,
        saveGeneration: saveGeneration,
        currentAccountDID: currentAccountDID,
        resolveDependencies: resolveDependencies
      )
      guard isActiveSave(saveGeneration, targetAccountDID: targetAccountDID, currentAccountDID: currentAccountDID)
      else {
        clearSavingIfCurrent(saveGeneration, onSavingStateChanged: onSavingStateChanged)
        return
      }
      setSavingState(false, onSavingStateChanged: onSavingStateChanged)
      onContinue(savedPatch)
    } catch is StaleOperationError {
      clearSavingIfCurrent(saveGeneration, onSavingStateChanged: onSavingStateChanged)
    } catch {
      let stillActive = isActiveSave(
        saveGeneration,
        targetAccountDID: targetAccountDID,
        currentAccountDID: currentAccountDID
      )
      clearSavingIfCurrent(saveGeneration, onSavingStateChanged: onSavingStateChanged)
      if stillActive {
        saveFailure = OnboardingProfileIdentityFailure(error: error)
      }
    }
  }
}

extension OnboardingProfileIdentityController {
  private func clearSavingIfCurrent(_ saveGeneration: Int, onSavingStateChanged: ((Bool) -> Void)?) {
    if saveGeneration == activeSaveGeneration {
      setSavingState(false, onSavingStateChanged: onSavingStateChanged)
    }
  }

  private func performSaveIfNeeded(
    targetAccountDID: String,
    saveGeneration: Int,
    currentAccountDID: @MainActor () -> String,
    resolveDependencies: @MainActor () throws -> OnboardingProfileSaveDependencies
  ) async throws -> OnboardingProfileIdentityPatch? {
    try OnboardingProfileRecordWriter.validateDraft(displayName: displayName, bio: bio)

    let activeAvatar = validPreparedAvatar(for: targetAccountDID)
    let textPatch = editedPatch(avatar: activeAvatar?.uploadedBlob)
    if textPatch.isEmpty && activeAvatar == nil {
      return nil
    }

    guard !targetAccountDID.isEmpty else {
      throw OnboardingProfileWriteError.clientUnavailable
    }
    let dependencies = try resolveDependencies()
    guard dependencies.accountDID == targetAccountDID, !dependencies.accountDID.isEmpty else {
      throw OnboardingProfileWriteError.clientUnavailable
    }

    let resolvedBlob = try await resolveAvatarBlob(
      activeAvatar: activeAvatar,
      dependencies: dependencies,
      saveGeneration: saveGeneration,
      currentAccountDID: currentAccountDID
    )
    let finalPatch = editedPatch(avatar: resolvedBlob)
    guard !finalPatch.isEmpty else {
      return nil
    }

    try await dependencies.writeProfile(finalPatch, dependencies.accountDID)
    guard isActiveSave(saveGeneration, targetAccountDID: targetAccountDID, currentAccountDID: currentAccountDID) else {
      throw StaleOperationError()
    }
    await dependencies.refreshProfile()
    return finalPatch
  }

  private func resolveAvatarBlob(
    activeAvatar: OnboardingPreparedAvatar?,
    dependencies: OnboardingProfileSaveDependencies,
    saveGeneration: Int,
    currentAccountDID: @MainActor () -> String
  ) async throws -> Blob? {
    guard let activeAvatar else { return nil }
    if let cachedBlob = activeAvatar.uploadedBlob {
      return cachedBlob
    }
    let uploadedBlob = try await dependencies.uploadBlob(activeAvatar.data)
    guard
      isActiveSave(
        saveGeneration,
        targetAccountDID: dependencies.accountDID,
        currentAccountDID: currentAccountDID
      )
    else {
      throw StaleOperationError()
    }
    if var current = preparedAvatar,
      current.selectionGeneration == activeAvatar.selectionGeneration,
      current.accountDID == dependencies.accountDID {
      current.uploadedBlob = uploadedBlob
      preparedAvatar = current
    }
    return uploadedBlob
  }

  private func validPreparedAvatar(for accountDID: String) -> OnboardingPreparedAvatar? {
    guard let preparedAvatar,
      preparedAvatar.accountDID == accountDID,
      preparedAvatar.selectionGeneration == photoSelectionGeneration
    else {
      return nil
    }
    return preparedAvatar
  }

  private func isActiveSave(
    _ saveGeneration: Int,
    targetAccountDID: String,
    currentAccountDID: @MainActor () -> String
  ) -> Bool {
    saveGeneration == activeSaveGeneration && currentAccountDID() == targetAccountDID
  }

  private func setSavingState(_ saving: Bool, onSavingStateChanged: ((Bool) -> Void)?) {
    guard isSaving != saving else { return }
    isSaving = saving
    onSavingStateChanged?(saving)
  }

  private static func clampedDisplayName(_ value: String?) -> String {
    String((value ?? "").prefix(OnboardingProfileRecordWriter.displayNameMaxLength))
  }

  private static func clampedBio(_ value: String?) -> String {
    String((value ?? "").prefix(OnboardingProfileRecordWriter.bioMaxLength))
  }
}
