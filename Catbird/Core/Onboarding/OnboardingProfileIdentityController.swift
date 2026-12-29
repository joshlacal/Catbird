import Foundation
import Observation
import Petrel

/// State controller for `OnboardingProfileIdentityView`.
/// Tracks edited fields relative to prefilled baselines, binds async avatar preparation and
/// profile writes to the originating account and generation, rejects stale work without
/// rebinding, and propagates the final saving state synchronously before invoking navigation.
@MainActor
@Observable
public final class OnboardingProfileIdentityController {
  private struct StaleOperationError: Error {}

  public var displayName: String
  public var bio: String
  public private(set) var boundAccountDID: String
  public private(set) var accountGeneration = 0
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
  /// fields the user has already edited or applying values for a different account.
  public func applyLatePrefill(
    displayName newInitialName: String?,
    bio newInitialBio: String?,
    accountDID: String? = nil
  ) {
    if let accountDID, accountDID != boundAccountDID {
      return
    }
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

  /// Resets all draft state, advances the account generation, invalidates in-flight photo/save
  /// operations, and notifies the parent that saving is no longer active when the account changes.
  public func handleAccountChange(
    newAccountDID: String,
    initialDisplayName: String?,
    initialBio: String?,
    onSavingStateChanged: ((Bool) -> Void)? = nil
  ) {
    guard newAccountDID != boundAccountDID else { return }
    boundAccountDID = newAccountDID
    accountGeneration += 1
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

  /// Synchronously binds a photo selection to the draft's originating account and generation
  /// before creating an async `Task`. Returns `nil` without rebinding if the account no longer matches.
  public func beginAvatarPreparation(currentAccountDID: String) -> OnboardingProfileActionContext? {
    guard !boundAccountDID.isEmpty, currentAccountDID == boundAccountDID else {
      return nil
    }
    photoSelectionGeneration += 1
    preparedAvatar = nil
    saveFailure = nil
    isPreparingAvatar = true
    return OnboardingProfileActionContext(
      accountDID: boundAccountDID,
      accountGeneration: accountGeneration,
      actionGeneration: photoSelectionGeneration
    )
  }

  /// Synchronously binds a save or retry action to the draft's originating account and generation
  /// before creating an async `Task`. Returns `nil` without rebinding if already saving or stale.
  public func beginSave(
    currentAccountDID: String,
    onSavingStateChanged: ((Bool) -> Void)? = nil
  ) -> OnboardingProfileActionContext? {
    guard !isSaving, !boundAccountDID.isEmpty, currentAccountDID == boundAccountDID else {
      return nil
    }
    activeSaveGeneration += 1
    saveFailure = nil
    setSavingState(true, onSavingStateChanged: onSavingStateChanged)
    return OnboardingProfileActionContext(
      accountDID: boundAccountDID,
      accountGeneration: accountGeneration,
      actionGeneration: activeSaveGeneration
    )
  }

  /// Prepares a newly selected avatar photo, rejecting stale work without rebinding.
  public func prepareAvatar(
    context: OnboardingProfileActionContext? = nil,
    currentAccountDID: @MainActor () -> String,
    loadAndPrepare: @Sendable () async throws -> Data
  ) async {
    let resolvedContext: OnboardingProfileActionContext
    if let context {
      guard isValidAvatarContext(context, currentAccountDID: currentAccountDID()) else {
        clearAvatarPreparationIfCurrent(context)
        return
      }
      resolvedContext = context
    } else {
      guard let started = beginAvatarPreparation(currentAccountDID: currentAccountDID()) else {
        return
      }
      resolvedContext = started
    }

    do {
      let preparedData = try await loadAndPrepare()
      guard isValidAvatarContext(resolvedContext, currentAccountDID: currentAccountDID()) else {
        clearAvatarPreparationIfCurrent(resolvedContext)
        return
      }
      preparedAvatar = OnboardingPreparedAvatar(
        selectionGeneration: resolvedContext.actionGeneration,
        accountDID: resolvedContext.accountDID,
        data: preparedData,
        uploadedBlob: nil
      )
      isPreparingAvatar = false
    } catch {
      guard isValidAvatarContext(resolvedContext, currentAccountDID: currentAccountDID()) else {
        clearAvatarPreparationIfCurrent(resolvedContext)
        return
      }
      isPreparingAvatar = false
      saveFailure = OnboardingProfileIdentityFailure(error: error)
    }
  }

  /// Saves edited fields and/or the selected avatar bound to the originating account and generation,
  /// propagates `isSaving = false` before calling `onContinue`, and rejects stale work without rebinding.
  public func saveAndContinue(
    context: OnboardingProfileActionContext? = nil,
    currentAccountDID: @MainActor () -> String,
    resolveDependencies: @MainActor () throws -> OnboardingProfileSaveDependencies,
    onSavingStateChanged: ((Bool) -> Void)? = nil,
    onContinue: (OnboardingProfileIdentityPatch?) -> Void
  ) async {
    let resolvedContext: OnboardingProfileActionContext
    if let context {
      guard isValidSaveContext(context, currentAccountDID: currentAccountDID()) else {
        clearSavingIfCurrent(context, onSavingStateChanged: onSavingStateChanged)
        return
      }
      resolvedContext = context
    } else {
      guard
        let started = beginSave(
          currentAccountDID: currentAccountDID(),
          onSavingStateChanged: onSavingStateChanged
        )
      else {
        return
      }
      resolvedContext = started
    }

    do {
      let savedPatch = try await performSaveIfNeeded(
        context: resolvedContext,
        currentAccountDID: currentAccountDID,
        resolveDependencies: resolveDependencies
      )
      guard isValidSaveContext(resolvedContext, currentAccountDID: currentAccountDID()) else {
        clearSavingIfCurrent(resolvedContext, onSavingStateChanged: onSavingStateChanged)
        return
      }
      setSavingState(false, onSavingStateChanged: onSavingStateChanged)
      onContinue(savedPatch)
    } catch is StaleOperationError {
      clearSavingIfCurrent(resolvedContext, onSavingStateChanged: onSavingStateChanged)
    } catch {
      let stillActive = isValidSaveContext(resolvedContext, currentAccountDID: currentAccountDID())
      clearSavingIfCurrent(resolvedContext, onSavingStateChanged: onSavingStateChanged)
      if stillActive {
        saveFailure = OnboardingProfileIdentityFailure(error: error)
      }
    }
  }
}

extension OnboardingProfileIdentityController {
  private func clearAvatarPreparationIfCurrent(_ context: OnboardingProfileActionContext) {
    if context.accountGeneration == accountGeneration,
      context.actionGeneration == photoSelectionGeneration
    {
      isPreparingAvatar = false
    }
  }

  private func clearSavingIfCurrent(
    _ context: OnboardingProfileActionContext,
    onSavingStateChanged: ((Bool) -> Void)?
  ) {
    if context.accountGeneration == accountGeneration,
      context.actionGeneration == activeSaveGeneration
    {
      setSavingState(false, onSavingStateChanged: onSavingStateChanged)
    }
  }

  private func performSaveIfNeeded(
    context: OnboardingProfileActionContext,
    currentAccountDID: @MainActor () -> String,
    resolveDependencies: @MainActor () throws -> OnboardingProfileSaveDependencies
  ) async throws -> OnboardingProfileIdentityPatch? {
    try OnboardingProfileRecordWriter.validateDraft(displayName: displayName, bio: bio)

    let activeAvatar = validPreparedAvatar(for: context.accountDID)
    let textPatch = editedPatch(avatar: activeAvatar?.uploadedBlob)
    if textPatch.isEmpty && activeAvatar == nil { return nil }

    guard !context.accountDID.isEmpty else { throw OnboardingProfileWriteError.clientUnavailable }
    let dependencies = try resolveDependencies()
    guard dependencies.accountDID == context.accountDID, !dependencies.accountDID.isEmpty else {
      throw OnboardingProfileWriteError.clientUnavailable
    }

    let resolvedBlob = try await resolveAvatarBlob(
      activeAvatar: activeAvatar,
      dependencies: dependencies,
      context: context,
      currentAccountDID: currentAccountDID
    )
    let finalPatch = editedPatch(avatar: resolvedBlob)
    guard !finalPatch.isEmpty else { return nil }

    try await dependencies.writeProfile(finalPatch, dependencies.accountDID)
    guard isValidSaveContext(context, currentAccountDID: currentAccountDID()) else {
      throw StaleOperationError()
    }
    await dependencies.refreshProfile()
    return finalPatch
  }

  private func resolveAvatarBlob(
    activeAvatar: OnboardingPreparedAvatar?,
    dependencies: OnboardingProfileSaveDependencies,
    context: OnboardingProfileActionContext,
    currentAccountDID: @MainActor () -> String
  ) async throws -> Blob? {
    guard let activeAvatar else { return nil }
    if let cachedBlob = activeAvatar.uploadedBlob { return cachedBlob }
    let uploadedBlob = try await dependencies.uploadBlob(activeAvatar.data)
    guard isValidSaveContext(context, currentAccountDID: currentAccountDID()) else {
      throw StaleOperationError()
    }
    if var current = preparedAvatar,
      current.selectionGeneration == activeAvatar.selectionGeneration,
      current.accountDID == dependencies.accountDID
    {
      current.uploadedBlob = uploadedBlob
      preparedAvatar = current
    }
    return uploadedBlob
  }

  private func validPreparedAvatar(for accountDID: String) -> OnboardingPreparedAvatar? {
    guard let preparedAvatar,
      preparedAvatar.accountDID == accountDID,
      preparedAvatar.selectionGeneration == photoSelectionGeneration
    else { return nil }
    return preparedAvatar
  }

  private func isValidAvatarContext(
    _ context: OnboardingProfileActionContext,
    currentAccountDID: String
  ) -> Bool {
    !context.accountDID.isEmpty
      && context.accountDID == boundAccountDID
      && context.accountGeneration == accountGeneration
      && context.actionGeneration == photoSelectionGeneration
      && currentAccountDID == context.accountDID
  }

  private func isValidSaveContext(
    _ context: OnboardingProfileActionContext,
    currentAccountDID: String
  ) -> Bool {
    isSaving
      && !context.accountDID.isEmpty
      && context.accountDID == boundAccountDID
      && context.accountGeneration == accountGeneration
      && context.actionGeneration == activeSaveGeneration
      && currentAccountDID == context.accountDID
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
