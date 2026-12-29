import Petrel
import PhotosUI
import SwiftUI

/// Dedicated optional Profile Identity step ("Introduce Yourself") presented between
/// the spatial primer and lens calibration for cold-start accounts or accounts missing
/// both a display name and bio.
public struct OnboardingProfileIdentityView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme

  let onSavingStateChanged: ((Bool) -> Void)?
  let onContinue: (OnboardingProfileIdentityPatch?) -> Void
  let onSkipForNow: () -> Void

  @State private var displayName: String
  @State private var bio: String
  @State private var selectedPhotoItem: PhotosPickerItem?
  @State private var preparedAvatarData: Data?
  @State private var uploadedAvatarBlob: Blob?
  @State private var avatarPreviewImage: Image?
  @State private var isPreparingAvatar = false
  @State private var isSaving = false
  @State private var saveFailure: OnboardingProfileIdentityFailure?
  @FocusState private var focusedField: OnboardingProfileIdentityField?

  private static let avatarDiameter: CGFloat = 88
  private static let cameraBadgeDiameter: CGFloat = 28

  public init(
    initialDisplayName: String? = nil,
    initialBio: String? = nil,
    onSavingStateChanged: ((Bool) -> Void)? = nil,
    onContinue: @escaping (OnboardingProfileIdentityPatch?) -> Void,
    onSkipForNow: @escaping () -> Void
  ) {
    let clampedName = String(
      (initialDisplayName ?? "").prefix(OnboardingProfileRecordWriter.displayNameMaxLength)
    )
    let clampedBio = String(
      (initialBio ?? "").prefix(OnboardingProfileRecordWriter.bioMaxLength)
    )
    _displayName = State(initialValue: clampedName)
    _bio = State(initialValue: clampedBio)
    self.onSavingStateChanged = onSavingStateChanged
    self.onContinue = onContinue
    self.onSkipForNow = onSkipForNow
  }

  private var trimmedDisplayName: String {
    displayName.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var displayHandle: String {
    let raw = appState.currentUserProfile?.handle.description ?? ""
    return raw.isEmpty ? "you.bsky.social" : raw
  }

  private var livePreviewName: String {
    trimmedDisplayName.isEmpty
      ? String(localized: "Your Name", comment: "Placeholder live display name in onboarding profile setup.")
      : trimmedDisplayName
  }

  public var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(spacing: Space.xxl) {
          OnboardingStepProgressBar(activeStep: 1, totalSteps: 3)

          Text("Introduce Yourself")
            .appFont(AppTextRole.title1.weight(.bold))
            .foregroundStyle(catbirdTheme.text(.primary))
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)

          liveIdentityHeader

          if let saveFailure {
            CatbirdNotice(
              tone: .error,
              message: Text(verbatim: saveFailure.message),
              onDismiss: { self.saveFailure = nil },
              actionTitle: saveFailure.canRetry ? Text("Retry") : nil,
              action: saveFailure.canRetry ? { Task { await saveAndContinue() } } : nil
            )
            .accessibilityIdentifier("onboarding.profileIdentity.errorNotice")
          }

          ProfileIdentityFormCard(
            displayName: $displayName,
            bio: $bio,
            isDisabled: isSaving,
            focusedField: $focusedField
          )
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.x3l)
        .catbirdMeasure(.form)
      }
      .scrollDismissesKeyboard(.interactively)

      bottomActionDock
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.md)
        .padding(.bottom, Space.xl)
        .catbirdMeasure(.form)
    }
    .background(catbirdTheme.surface(.canvas))
    .onChange(of: selectedPhotoItem) { _, newItem in
      guard let newItem else { return }
      Task { await prepareSelectedAvatar(from: newItem) }
    }
    .onChange(of: isSaving) { _, saving in
      onSavingStateChanged?(saving)
    }
    .accessibilityIdentifier("onboarding.profileIdentity")
  }

  // MARK: - Live Identity Header

  private var liveIdentityHeader: some View {
    VStack(spacing: Space.md) {
      PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
        ZStack(alignment: .bottomTrailing) {
          avatarPreviewContent
            .frame(width: Self.avatarDiameter, height: Self.avatarDiameter)
            .clipShape(Circle())
            .overlay {
              Circle()
                .strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1)
            }

          ProfileIdentityCameraBadge(
            diameter: Self.cameraBadgeDiameter,
            isLoading: isPreparingAvatar
          )
        }
        .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .disabled(isSaving)
      .accessibilityLabel("Choose profile photo")
      .accessibilityIdentifier("onboarding.profileIdentity.avatarPicker")

      VStack(spacing: Space.hairline) {
        Text(livePreviewName)
          .appFont(AppTextRole.headline)
          .foregroundStyle(catbirdTheme.text(trimmedDisplayName.isEmpty ? .secondary : .primary))
          .multilineTextAlignment(.center)
          .lineLimit(2)
          .accessibilityIdentifier("onboarding.profileIdentity.liveDisplayName")

        Text("@\(displayHandle)")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .multilineTextAlignment(.center)
          .lineLimit(1)
          .accessibilityIdentifier("onboarding.profileIdentity.handle")
      }
    }
  }

  @ViewBuilder
  private var avatarPreviewContent: some View {
    if let avatarPreviewImage {
      avatarPreviewImage
        .resizable()
        .scaledToFill()
    } else if let urlString = appState.currentUserProfile?.avatar?.uriString(),
      let avatarURL = URL(string: urlString) {
      AsyncProfileImage(
        url: avatarURL,
        displayName: trimmedDisplayName.isEmpty ? appState.currentUserProfile?.displayName : trimmedDisplayName,
        handle: appState.currentUserProfile?.handle.description,
        size: Self.avatarDiameter,
        did: appState.userDID
      )
    } else {
      CatbirdAvatarFallback(
        did: appState.userDID,
        displayName: trimmedDisplayName,
        handle: appState.currentUserProfile?.handle.description,
        size: Self.avatarDiameter
      )
    }
  }

  // MARK: - Bottom Action Dock

  private var bottomActionDock: some View {
    VStack(spacing: Space.md) {
      Button {
        Task { await saveAndContinue() }
      } label: {
        HStack(spacing: Space.sm) {
          if isSaving {
            ProgressView()
              .controlSize(.small)
              .tint(catbirdTheme.onAccent)
          }
          Text(isSaving ? "Saving…" : "Save & Continue")
        }
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.catbird(.primary, size: .lg))
      .disabled(isSaving || isPreparingAvatar)
      .accessibilityIdentifier("onboarding.profileIdentity.saveButton")

      Button {
        OnboardingHaptics.selection()
        OnboardingTelemetry.emitProfileIdentityCompleted(
          skipped: true,
          setDisplayName: false,
          setBio: false,
          setAvatar: false
        )
        onSkipForNow()
      } label: {
        Text("Skip for now")
      }
      .buttonStyle(.catbird(.quiet, size: .md))
      .disabled(isSaving)
      .accessibilityIdentifier("onboarding.profileIdentity.skipButton")
    }
  }
}

// MARK: - Avatar Preparation & Atomic Save

extension OnboardingProfileIdentityView {
  private static func previewImage(from data: Data) -> Image? {
    #if os(iOS)
      return UIImage(data: data).map { Image(uiImage: $0) }
    #elseif os(macOS)
      return NSImage(data: data).map { Image(nsImage: $0) }
    #else
      return nil
    #endif
  }

  @MainActor
  private func prepareSelectedAvatar(from item: PhotosPickerItem) async {
    saveFailure = nil
    isPreparingAvatar = true
    defer { isPreparingAvatar = false }

    let previousPreview = avatarPreviewImage
    do {
      guard let rawData = try await item.loadTransferable(type: Data.self) else {
        throw ProfileImagePreparation.PreparationError.unreadableImage
      }
      let preparedData = try await ProfileImagePreparation.prepareAvatarData(from: rawData)
      preparedAvatarData = preparedData
      uploadedAvatarBlob = nil
      avatarPreviewImage = Self.previewImage(from: preparedData) ?? previousPreview
    } catch {
      avatarPreviewImage = previousPreview
      saveFailure = OnboardingProfileIdentityFailure(error: error)
    }
  }

  @MainActor
  private func saveAndContinue() async {
    guard !isSaving else { return }
    focusedField = nil
    saveFailure = nil
    isSaving = true
    defer { isSaving = false }

    do {
      let savedPatch = try await persistDraftIfNeeded()
      OnboardingTelemetry.emitProfileIdentityCompleted(
        skipped: false,
        setDisplayName: savedPatch?.displayName != nil,
        setBio: savedPatch?.description != nil,
        setAvatar: savedPatch?.avatar != nil
      )
      onContinue(savedPatch)
    } catch {
      saveFailure = OnboardingProfileIdentityFailure(error: error)
    }
  }

  @MainActor
  private func persistDraftIfNeeded() async throws -> OnboardingProfileIdentityPatch? {
    try OnboardingProfileRecordWriter.validateDraft(displayName: displayName, bio: bio)
    let draftPatch = OnboardingProfileIdentityPatch(
      displayName: displayName,
      description: bio,
      avatar: uploadedAvatarBlob
    )
    if draftPatch.isEmpty && preparedAvatarData == nil {
      OnboardingHaptics.selection()
      return nil
    }

    guard let client = appState.atProtoClient, !appState.userDID.isEmpty else {
      throw OnboardingProfileWriteError.clientUnavailable
    }

    let resolvedBlob = try await resolveAvatarBlobIfNeeded(client: client)
    let finalPatch = OnboardingProfileIdentityPatch(
      displayName: displayName,
      description: bio,
      avatar: resolvedBlob
    )
    try await OnboardingProfileRecordWriter.writeProfile(
      finalPatch,
      client: client,
      userDID: appState.userDID
    )
    await appState.refreshCurrentUserProfile()
    OnboardingHaptics.success()
    return finalPatch
  }

  @MainActor
  private func resolveAvatarBlobIfNeeded(client: ATProtoClient) async throws -> Blob? {
    if let uploadedAvatarBlob {
      return uploadedAvatarBlob
    }
    guard let preparedAvatarData else { return nil }
    let (uploadCode, blobOutput) = try await client.com.atproto.repo.uploadBlob(
      data: preparedAvatarData,
      mimeType: ProfileImagePreparation.jpegMIMEType,
      stripMetadata: true
    )
    guard uploadCode == 200, let blob = blobOutput?.blob else {
      throw OnboardingProfileWriteError.uploadFailed(uploadCode)
    }
    uploadedAvatarBlob = blob
    return blob
  }
}
