import Petrel
import PhotosUI
import SwiftUI

/// Show the lookup before the first request, including for accounts without known follows.
enum CommunitySetupCopy {
  static var followLookup: LocalizedStringKey {
    "For suggestions, Catbird can look up your public follows and send the IDs of accounts you follow to its servers."
  }
}

public struct OnboardingSpatialPrimerView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize

  let cohort: OnboardingCohortBranch
  let onContinueToCalibration: () -> Void

  @State private var selectedPhotoItem: PhotosPickerItem?
  @State private var avatarPreviewImage: Image?
  @State private var isUploadingAvatar = false
  @State private var avatarUploadFailure: OnboardingAvatarUploadFailure?

  public init(
    cohort: OnboardingCohortBranch,
    onContinueToCalibration: @escaping () -> Void
  ) {
    self.cohort = cohort
    self.onContinueToCalibration = onContinueToCalibration
  }

  public var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xxl) {
        accountHeader
        introduction
        steps
        continueSection
      }
      .padding(Space.xl)
      .catbirdMeasure(.form)
    }
    .defaultScrollAnchor(.center, for: .alignment)
    .scrollBounceBehavior(.basedOnSize)
    .onChange(of: selectedPhotoItem) { _, newItem in
      guard let newItem else { return }
      Task { await uploadInlineAvatar(from: newItem) }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("onboarding.spatialPrimer")
  }

  private var introduction: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(cohort.isWarmStart ? "Find more feeds and people" : "Find feeds and people")
        .appFont(AppTextRole.display)
        .foregroundStyle(theme.text(.primary))
        .accessibilityAddTraits(.isHeader)
      Text("Communities bring together public Bluesky posts about a topic. You can read without joining anything.")
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.secondary))
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  private var steps: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      step(
        "Preview a community", systemImage: "person.3.fill", hue: .laurel,
        detail: "Choose one or more communities to see suggestions."
      )
      step(
        "Review before applying", systemImage: "checklist", hue: .goldenrod,
        detail: "You decide which feeds to pin and who to follow. Follows are public."
      )
      step(
        "Come back anytime", systemImage: "bookmark.fill", hue: .thistle,
        detail: "Open Communities in Search to save a private shortcut on this device."
      )
    }
  }

  private func step(
    _ title: LocalizedStringKey, systemImage: String, hue: CatbirdHue, detail: LocalizedStringKey
  ) -> some View {
    HStack(alignment: .top, spacing: Space.md) {
      if !typeSize.isAccessibilitySize {
        CatbirdKindMark(systemImage: systemImage, hue: hue)
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(title)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
        Text(detail)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }

  private var continueSection: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Text(CommunitySetupCopy.followLookup)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("onboarding.primer.followLookup")
      Button("Explore Communities") {
        OnboardingTelemetry.emitPrimerCompleted(skipped: false)
        onContinueToCalibration()
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
      .accessibilityIdentifier("onboarding.primer.primaryCTA")
    }
  }

  private var accountHeader: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.md) {
        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
          avatar
        }
        .buttonStyle(.plain)
        .disabled(isUploadingAvatar)
        .accessibilityLabel("Choose public profile photo")
        .accessibilityHint("Choosing a photo updates your public profile immediately.")
        .accessibilityIdentifier("onboarding.inlineAvatarPicker")

        VStack(alignment: .leading, spacing: Space.xs) {
          Group {
            if let handle = appState.currentUserProfile?.handle.description, !handle.isEmpty {
              Text("Welcome, @\(handle)")
            } else {
              Text("Welcome to Catbird")
            }
          }
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          Text(isUploadingAvatar ? "Updating your public photo…" : "Choose a photo to update your public profile now.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        .fixedSize(horizontal: false, vertical: true)
      }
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
        .accessibilityIdentifier("onboarding.inlineAvatarError")
      }
    }
  }

  private var avatar: some View {
    ZStack(alignment: .bottomTrailing) {
      Group {
        if let avatarPreviewImage {
          avatarPreviewImage.resizable().scaledToFill()
        } else {
          CatbirdAvatar(
            url: appState.currentUserProfile?.avatar.flatMap { URL(string: $0.uriString()) },
            displayName: appState.currentUserProfile?.displayName,
            handle: appState.currentUserProfile?.handle.description,
            size: AvatarSize.lg,
            did: appState.userDID
          )
        }
      }
      .frame(width: AvatarSize.lg, height: AvatarSize.lg)
      .clipShape(Circle())

      if isUploadingAvatar {
        ProgressView()
          .controlSize(.mini)
          .padding(Space.hairline)
          .catbirdGlass(.regular, in: Circle())
      } else {
        Image(systemName: "camera.circle.fill")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.onAccent, theme.accentChrome)
      }
    }
    .contentShape(Rectangle())
  }
}

// MARK: - Optional public profile photo upload

extension OnboardingSpatialPrimerView {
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
      guard let client = appState.atProtoClient, !appState.userDID.isEmpty else {
        throw OnboardingAvatarUploadError.clientUnavailable
      }
      let (uploadCode, blobOutput) = try await client.com.atproto.repo.uploadBlob(
        data: preparedData,
        mimeType: ProfileImagePreparation.jpegMIMEType,
        stripMetadata: true
      )
      guard uploadCode == 200, let blob = blobOutput?.blob else {
        throw OnboardingAvatarUploadError.uploadFailed(uploadCode)
      }
      try await persistProfileAvatar(blob: blob, client: client, userDID: appState.userDID)
      await appState.refreshCurrentUserProfile()
    } catch {
      avatarPreviewImage = previousPreview
      avatarUploadFailure = OnboardingAvatarUploadFailure(error: error)
    }
  }

  private func fetchExistingProfileRecord(
    repoID: ATIdentifier,
    client: ATProtoClient
  ) async throws -> (Int, ComAtprotoRepoGetRecord.Output?) {
    let getParams = ComAtprotoRepoGetRecord.Parameters(
      repo: repoID,
      collection: AppBskyActorProfile.typeNSID,
      rkey: RecordKey.selfKey
    )
    do {
      return try await client.com.atproto.repo.getRecord(input: getParams)
    } catch let error as ATProtoError<ComAtprotoRepoGetRecord.Error>
      where error.error == .recordNotFound || error.statusCode == 400
    {
      return (400, nil)
    } catch let error as ComAtprotoRepoGetRecord.Error where error == .recordNotFound {
      return (400, nil)
    } catch let error as ATProtoXRPCError where error.error == "RecordNotFound" {
      return (400, nil)
    }
  }

  private func persistProfileAvatar(
    blob: Blob,
    client: ATProtoClient,
    userDID: String
  ) async throws {
    let repoID = try ATIdentifier(string: userDID)
    let (getCode, getOutput) = try await fetchExistingProfileRecord(repoID: repoID, client: client)

    if getCode == 200, let existingRecord = getOutput {
      guard let existing = existingRecord.value.decoded(AppBskyActorProfile.self) else {
        throw OnboardingAvatarUploadError.profileDecodeFailed
      }
      let updated = AppBskyActorProfile(
        displayName: existing.displayName,
        description: existing.description,
        pronouns: existing.pronouns,
        website: existing.website,
        avatar: blob,
        banner: existing.banner,
        labels: existing.labels,
        joinedViaStarterPack: existing.joinedViaStarterPack,
        pinnedPost: existing.pinnedPost,
        links: existing.links,
        createdAt: existing.createdAt,
        extraFields: existing.extraFields
      )
      let putInput = ComAtprotoRepoPutRecord.Input(
        repo: repoID,
        collection: AppBskyActorProfile.typeNSID,
        rkey: RecordKey.selfKey,
        record: ATProtocolUnknown.record(updated),
        swapRecord: existingRecord.cid.map { .value($0) }
      )
      let (putCode, _) = try await client.com.atproto.repo.putRecord(input: putInput)
      guard putCode == 200 else {
        throw OnboardingAvatarUploadError.profileWriteFailed(putCode)
      }
    } else if getCode == 400 {
      let created = AppBskyActorProfile(
        displayName: nil,
        description: nil,
        pronouns: nil,
        website: nil,
        avatar: blob,
        banner: nil,
        labels: nil,
        joinedViaStarterPack: nil,
        pinnedPost: nil,
        createdAt: ATProtocolDate(date: Date())
      )
      let createInput = ComAtprotoRepoCreateRecord.Input(
        repo: repoID,
        collection: AppBskyActorProfile.typeNSID,
        rkey: RecordKey.selfKey,
        record: ATProtocolUnknown.record(created)
      )
      let (createCode, _) = try await client.com.atproto.repo.createRecord(input: createInput)
      guard createCode == 200 else {
        throw OnboardingAvatarUploadError.profileWriteFailed(createCode)
      }
    } else {
      throw OnboardingAvatarUploadError.profileWriteFailed(getCode)
    }
  }
}

private enum OnboardingAvatarUploadError: Error {
  case clientUnavailable
  case uploadFailed(Int)
  case profileDecodeFailed
  case profileWriteFailed(Int)
}
