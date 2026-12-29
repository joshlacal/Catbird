import Petrel
import PhotosUI
import SwiftUI

/// Pillar 1: 15-second swipeable Liquid Glass spatial primer ("The Perch") with inline optional avatar picker.
public struct OnboardingSpatialPrimerView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdTheme) private var catbirdTheme

  let cohort: OnboardingCohortBranch
  let onContinueToCalibration: (Int) -> Void
  let onSkipToTimeline: () -> Void

  @State private var currentPage: Int = 0
  @State private var focusSliderDetent: Int = 2
  @State private var selectedPhotoItem: PhotosPickerItem?
  @State private var avatarPreviewImage: Image?
  @State private var isUploadingAvatar = false
  @State private var avatarUploadFailure: OnboardingAvatarUploadFailure?
  @Namespace private var glassUnionNamespace

  private var shieldGreen: Color { catbirdTheme.semantic(.encryptionShield) }

  public init(
    cohort: OnboardingCohortBranch,
    onContinueToCalibration: @escaping (Int) -> Void,
    onSkipToTimeline: @escaping () -> Void
  ) {
    self.cohort = cohort
    self.onContinueToCalibration = onContinueToCalibration
    self.onSkipToTimeline = onSkipToTimeline
  }

  private var cardCount: Int {
    cohort.isWarmStart ? 2 : 3
  }

  private var displayHandle: String {
    let raw = appState.currentUserProfile?.handle.description ?? ""
    if !raw.isEmpty { return raw }
    return "friend"
  }

  public var body: some View {
    VStack(spacing: 0) {
      inlineGreetingHeader
        .padding(.horizontal, Space.xl)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.sm)

      if let avatarUploadFailure {
        let retryItem = avatarUploadFailure.canRetry ? selectedPhotoItem : nil
        CatbirdNotice(
          tone: .error,
          message: Text(verbatim: avatarUploadFailure.message),
          onDismiss: { self.avatarUploadFailure = nil },
          actionTitle: retryItem == nil ? nil : Text("Retry"),
          action: retryItem.map { item in
            { Task { await uploadInlineAvatar(from: item) } }
          }
        )
        .padding(.horizontal, Space.xl)
        .padding(.bottom, Space.sm)
        .accessibilityIdentifier("onboarding.inlineAvatarError")
      }

      primerDeck
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      bottomActionDock
        .padding(.horizontal, Space.xl)
        .padding(.top, Space.md)
        .padding(.bottom, Space.xl)
    }
    .onChange(of: selectedPhotoItem) { _, newItem in
      guard let newItem else { return }
      Task { await uploadInlineAvatar(from: newItem) }
    }
    .accessibilityIdentifier("onboarding.spatialPrimer")
  }

  // MARK: - Inline Greeting & Optional 36x36 Avatar Picker

  private var inlineGreetingHeader: some View {
    HStack(spacing: Space.md) {
      PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
        ZStack(alignment: .bottomTrailing) {
          Group {
            if let avatarPreviewImage {
              avatarPreviewImage
                .resizable()
                .scaledToFill()
            } else if let urlStr = appState.currentUserProfile?.avatar?.uriString(),
              let url = URL(string: urlStr)
            {
              AsyncProfileImage(
                url: url,
                displayName: appState.currentUserProfile?.displayName,
                handle: appState.currentUserProfile?.handle.description,
                size: 36,
                did: appState.userDID
              )
            } else {
              Circle()
                .fill(catbirdTheme.surface(.elevated))
                .overlay {
                  Image(systemName: "person.crop.circle.badge.plus")
                    .appFont(AppTextRole.subheadline.weight(.semibold))
                    .foregroundStyle(catbirdTheme.accentChrome)
                }
            }
          }
          .frame(width: 36, height: 36)
          .clipShape(Circle())

          if isUploadingAvatar {
            ProgressView()
              .controlSize(.mini)
              .padding(Space.hairline)
              .catbirdGlass(.regular, in: Circle())
          } else {
            Image(systemName: "camera.circle.fill")
              .appFont(AppTextRole.caption)
              .foregroundStyle(catbirdTheme.onAccent, catbirdTheme.accentChrome)
          }
        }
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Choose profile photo")
      .accessibilityIdentifier("onboarding.inlineAvatarPicker")

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text("Welcome, @\(displayHandle)")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)
        Text(cohort.isWarmStart ? "Your follows & feeds are ready" : "Tap photo anytime to add an avatar")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(1)
      }

      Spacer()

      HStack(spacing: Space.sm) {
        ForEach(0..<cardCount, id: \.self) { index in
          Capsule()
            .fill(index == currentPage ? catbirdTheme.accentChrome : catbirdTheme.border(.prominent))
            .frame(width: index == currentPage ? 20 : 8, height: 8)
            .catbirdAnimation(Motion.instant, value: currentPage)
        }
      }
    }
  }

  // MARK: - Horizontal Paging Deck

  @ViewBuilder
  private var primerDeck: some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      GlassEffectContainer(spacing: 16) {
        pagingScrollContent
      }
    } else {
      pagingScrollContent
    }
  }

  private var pagingScrollContent: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(spacing: 0) {
        if cohort.isWarmStart {
          OnboardingPrimerLensCard(focusSliderDetent: $focusSliderDetent)
            .containerRelativeFrame(.horizontal)
            .id(0)
          OnboardingPrimerTwoRoomsCard(glassUnionNamespace: glassUnionNamespace)
            .containerRelativeFrame(.horizontal)
            .id(1)
        } else {
          OnboardingPrimerTwoRoomsCard(glassUnionNamespace: glassUnionNamespace)
            .containerRelativeFrame(.horizontal)
            .id(0)
          OnboardingPrimerLensCard(focusSliderDetent: $focusSliderDetent)
            .containerRelativeFrame(.horizontal)
            .id(1)
          OnboardingPrimerPocketKeysCard()
            .containerRelativeFrame(.horizontal)
            .id(2)
        }
      }
      .scrollTargetLayout()
    }
    .scrollTargetBehavior(.viewAligned)
    .scrollPosition(
      id: Binding(
        get: { currentPage },
        set: { if let next = $0 { currentPage = next } }
      )
    )
  }
}

// MARK: - Bottom Action Dock & Optional Inline Avatar Upload

extension OnboardingSpatialPrimerView {
  private var bottomActionDock: some View {
    let isLastCard = currentPage >= cardCount - 1
    let primaryLabel: String = {
      if !isLastCard {
        return "Next"
      }
      return cohort.isWarmStart ? "Tune My Orbit" : "Focus My Lens"
    }()

    return VStack(spacing: Space.md) {
      Button {
        OnboardingHaptics.selection()
        if !isLastCard {
          Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
            currentPage += 1
          }
        } else {
          OnboardingTelemetry.emitPrimerCompleted(skipped: false)
          onContinueToCalibration(focusSliderDetent)
        }
      } label: {
        HStack(spacing: Space.sm) {
          Text(primaryLabel)
          Image(systemName: isLastCard ? "sparkles" : "arrow.right")
        }
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.catbird(.primary, size: .lg))
      .accessibilityIdentifier("onboarding.primer.primaryCTA")

      if !isLastCard {
        Button {
          OnboardingHaptics.selection()
          OnboardingTelemetry.emitPrimerCompleted(skipped: false)
          onContinueToCalibration(focusSliderDetent)
        } label: {
          Text(cohort.isWarmStart ? "Jump straight to Tune My Orbit" : "Jump straight to Focus My Lens")
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
      }
    }
  }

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
  private func uploadInlineAvatar(from item: PhotosPickerItem) async {
    avatarUploadFailure = nil
    isUploadingAvatar = true
    defer { isUploadingAvatar = false }

    let previousPreview = avatarPreviewImage
    do {
      guard let rawData = try await item.loadTransferable(type: Data.self) else {
        throw ProfileImagePreparation.PreparationError.unreadableImage
      }
      let preparedData = try await ProfileImagePreparation.prepareAvatarData(from: rawData)
      if let preview = Self.previewImage(from: preparedData) {
        avatarPreviewImage = preview
      }
      let targetDID = appState.userDID
      guard let client = appState.atProtoClient, !targetDID.isEmpty else {
        throw OnboardingProfileWriteError.clientUnavailable
      }
      let (uploadCode, blobOutput) = try await client.com.atproto.repo.uploadBlob(
        data: preparedData,
        mimeType: ProfileImagePreparation.jpegMIMEType,
        stripMetadata: true
      )
      guard appState.userDID == targetDID else { return }
      guard uploadCode == 200, let blob = blobOutput?.blob else {
        throw OnboardingProfileWriteError.uploadFailed(uploadCode)
      }
      try await OnboardingProfileRecordWriter.writeProfile(
        OnboardingProfileIdentityPatch(avatar: blob),
        client: client,
        userDID: targetDID
      )
      guard appState.userDID == targetDID else { return }
      await appState.refreshCurrentUserProfile()
    } catch {
      avatarPreviewImage = previousPreview
      avatarUploadFailure = OnboardingAvatarUploadFailure(error: error)
    }
  }
}
