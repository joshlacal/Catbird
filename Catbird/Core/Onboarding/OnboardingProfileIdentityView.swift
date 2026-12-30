import Petrel
import PhotosUI
import SwiftUI

/// Dedicated optional Profile Identity step ("Introduce Yourself") presented between
/// the spatial primer and lens calibration for cold-start accounts or accounts missing
/// both a display name and bio.
public struct OnboardingProfileIdentityView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme

  let initialDisplayName: String?
  let initialBio: String?
  let onSavingStateChanged: ((Bool) -> Void)?
  let onContinue: (OnboardingProfileIdentityPatch?) -> Void
  let onSkipForNow: () -> Void

  @State private var controller: OnboardingProfileIdentityController
  @State private var selectedPhotoItem: PhotosPickerItem?
  @State private var avatarPreviewImage: Image?
  @FocusState private var focusedField: OnboardingProfileIdentityField?

  private static let avatarDiameter: CGFloat = 88
  private static let cameraBadgeDiameter: CGFloat = 28

  public init(
    accountDID: String = "",
    initialDisplayName: String? = nil,
    initialBio: String? = nil,
    onSavingStateChanged: ((Bool) -> Void)? = nil,
    onContinue: @escaping (OnboardingProfileIdentityPatch?) -> Void,
    onSkipForNow: @escaping () -> Void
  ) {
    self.initialDisplayName = initialDisplayName
    self.initialBio = initialBio
    _controller = State(
      initialValue: OnboardingProfileIdentityController(
        accountDID: accountDID,
        initialDisplayName: initialDisplayName,
        initialBio: initialBio
      )
    )
    self.onSavingStateChanged = onSavingStateChanged
    self.onContinue = onContinue
    self.onSkipForNow = onSkipForNow
  }

  private var trimmedDisplayName: String {
    controller.trimmedDisplayName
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
    @Bindable var bindableController = controller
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

          if let saveFailure = controller.saveFailure {
            CatbirdNotice(
              tone: .error,
              message: Text(verbatim: saveFailure.message),
              onDismiss: { controller.saveFailure = nil },
              actionTitle: saveFailure.canRetry ? Text("Retry") : nil,
              action: saveFailure.canRetry ? { startSaveAndContinue() } : nil
            )
            .accessibilityIdentifier("onboarding.profileIdentity.errorNotice")
          }

          ProfileIdentityFormCard(
            displayName: $bindableController.displayName,
            bio: $bindableController.bio,
            isDisabled: controller.isSaving,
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
    .onAppear {
      if controller.boundAccountDID.isEmpty, !appState.userDID.isEmpty {
        controller.handleAccountChange(
          newAccountDID: appState.userDID,
          initialDisplayName: initialDisplayName,
          initialBio: initialBio,
          onSavingStateChanged: onSavingStateChanged
        )
      }
    }
    .onChange(of: selectedPhotoItem) { _, newItem in
      guard let newItem else { return }
      startAvatarPreparation(from: newItem)
    }
    .onChange(of: controller.preparedAvatar?.selectionGeneration) { _, _ in
      avatarPreviewImage = controller.preparedAvatar.flatMap { Self.previewImage(from: $0.data) }
    }
    .onChange(of: initialDisplayName) { _, newValue in
      controller.applyLatePrefill(displayName: newValue, bio: initialBio, accountDID: appState.userDID)
    }
    .onChange(of: initialBio) { _, newValue in
      controller.applyLatePrefill(displayName: initialDisplayName, bio: newValue, accountDID: appState.userDID)
    }
    .onChange(of: appState.userDID) { _, newDID in
      selectedPhotoItem = nil
      avatarPreviewImage = nil
      controller.handleAccountChange(
        newAccountDID: newDID,
        initialDisplayName: initialDisplayName,
        initialBio: initialBio,
        onSavingStateChanged: onSavingStateChanged
      )
    }
    .accessibilityIdentifier("onboarding.profileIdentity")
  }

  // MARK: - Live Identity Header

  private var liveIdentityHeader: some View {
    let isPreparingAvatar = controller.isPreparingAvatar
    return VStack(spacing: Space.md) {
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
      .disabled(controller.isSaving)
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
      let avatarURL = URL(string: urlString)
    {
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
        startSaveAndContinue()
      } label: {
        HStack(spacing: Space.sm) {
          if controller.isSaving {
            ProgressView()
              .controlSize(.small)
              .tint(catbirdTheme.onAccent)
          }
          Text(controller.isSaving ? "Saving…" : "Save & Continue")
        }
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.catbird(.primary, size: .lg))
      .disabled(controller.isSaving || controller.isPreparingAvatar)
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
      .disabled(controller.isSaving)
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
  private func startAvatarPreparation(from item: PhotosPickerItem) {
    guard let context = controller.beginAvatarPreparation(currentAccountDID: appState.userDID) else {
      return
    }
    Task {
      await controller.prepareAvatar(
        context: context,
        currentAccountDID: { appState.userDID },
        loadAndPrepare: {
          guard let rawData = try await item.loadTransferable(type: Data.self) else {
            throw ProfileImagePreparation.PreparationError.unreadableImage
          }
          return try await ProfileImagePreparation.prepareAvatarData(from: rawData)
        }
      )
    }
  }

  @MainActor
  private func makeSaveDependencies(expectedAccountDID: String) throws -> OnboardingProfileSaveDependencies {
    let targetDID = appState.userDID
    guard targetDID == expectedAccountDID, let client = appState.atProtoClient, !targetDID.isEmpty else {
      throw OnboardingProfileWriteError.clientUnavailable
    }
    return OnboardingProfileSaveDependencies(
      accountDID: targetDID,
      uploadBlob: { data in
        let (uploadCode, blobOutput) = try await client.com.atproto.repo.uploadBlob(
          data: data,
          mimeType: ProfileImagePreparation.jpegMIMEType,
          stripMetadata: true
        )
        guard uploadCode == 200, let blob = blobOutput?.blob else {
          throw OnboardingProfileWriteError.uploadFailed(uploadCode)
        }
        return blob
      },
      writeProfile: { patch, boundDID in
        try await OnboardingProfileRecordWriter.writeProfile(
          patch,
          client: client,
          userDID: boundDID
        )
      },
      refreshProfile: {
        guard appState.userDID == targetDID else { return }
        await appState.refreshCurrentUserProfile()
      }
    )
  }

  @MainActor
  private func startSaveAndContinue() {
    focusedField = nil
    guard
      let context = controller.beginSave(
        currentAccountDID: appState.userDID,
        onSavingStateChanged: onSavingStateChanged
      )
    else {
      return
    }
    Task {
      await controller.saveAndContinue(
        context: context,
        currentAccountDID: { appState.userDID },
        resolveDependencies: { try makeSaveDependencies(expectedAccountDID: context.accountDID) },
        onSavingStateChanged: onSavingStateChanged,
        onContinue: { savedPatch in
          if savedPatch != nil {
            OnboardingHaptics.success()
          } else {
            OnboardingHaptics.selection()
          }
          OnboardingTelemetry.emitProfileIdentityCompleted(
            skipped: false,
            setDisplayName: savedPatch?.displayName != nil,
            setBio: savedPatch?.description != nil,
            setAvatar: savedPatch?.avatar != nil
          )
          onContinue(savedPatch)
        }
      )
    }
  }
}
