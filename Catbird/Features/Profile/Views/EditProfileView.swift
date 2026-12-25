//
//  EditProfileView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 8/5/24.
//

import SwiftUI
import Petrel
import NukeUI
import PhotosUI
import OSLog

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct EditProfileDraftState: Equatable, Sendable {
  let initialDisplayName: String
  let initialDescription: String
  let initialPronouns: String
  let initialWebsite: String
  let hasInitialAvatar: Bool
  let hasInitialBanner: Bool

  var displayName: String
  var description: String
  var pronouns: String
  var website: String
  var hasPickedAvatar: Bool
  var hasPickedBanner: Bool
  var removeAvatar: Bool
  var removeBanner: Bool

  init(
    displayName: String = "",
    description: String = "",
    pronouns: String = "",
    website: String = "",
    hasInitialAvatar: Bool = false,
    hasInitialBanner: Bool = false
  ) {
    self.initialDisplayName = displayName
    self.initialDescription = description
    self.initialPronouns = pronouns
    self.initialWebsite = website
    self.hasInitialAvatar = hasInitialAvatar
    self.hasInitialBanner = hasInitialBanner
    self.displayName = displayName
    self.description = description
    self.pronouns = pronouns
    self.website = website
    self.hasPickedAvatar = false
    self.hasPickedBanner = false
    self.removeAvatar = false
    self.removeBanner = false
  }

  var hasUnsavedChanges: Bool {
    displayName != initialDisplayName
      || description != initialDescription
      || pronouns != initialPronouns
      || website != initialWebsite
      || hasPickedAvatar
      || hasPickedBanner
      || (removeAvatar && hasInitialAvatar)
      || (removeBanner && hasInitialBanner)
  }

  var hasDisplayedAvatar: Bool {
    hasPickedAvatar || (!removeAvatar && hasInitialAvatar)
  }

  var hasDisplayedBanner: Bool {
    hasPickedBanner || (!removeBanner && hasInitialBanner)
  }

  mutating func stagePickedAvatar() {
    hasPickedAvatar = true
    removeAvatar = false
  }

  mutating func stagePickedBanner() {
    hasPickedBanner = true
    removeBanner = false
  }

  mutating func stageRemoveAvatar() {
    hasPickedAvatar = false
    removeAvatar = hasInitialAvatar
  }

  mutating func stageRemoveBanner() {
    hasPickedBanner = false
    removeBanner = hasInitialBanner
  }
}

struct EditProfileView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @State private var displayName: String = ""
  @State private var description: String = ""
  @State private var pronouns: String = ""
  @State private var links: ProfileLinkChanges?
  @State private var website: String = ""
  @State private var avatarImage: PlatformImage?
  @State private var bannerImage: PlatformImage?
  @State private var removeAvatar = false
  @State private var removeBanner = false
  @State private var selectedAvatarItem: PhotosPickerItem?
  @State private var selectedBannerItem: PhotosPickerItem?
  @State private var isUploading = false
  @State private var errorMessage: String?
  @State private var showingImagePicker = false
  @State private var showingDiscardAlert = false
  @State private var imagePickerType: ImagePickerType = .avatar
  @FocusState private var isBioFocused: Bool
  @Binding var isPresented: Bool
  var viewModel: ProfileViewModel

  private let initialDisplayName: String
  private let initialDescription: String
  private let initialPronouns: String
  private let initialWebsite: String
  private let hasInitialAvatar: Bool
  private let hasInitialBanner: Bool
  private let logger = Logger(subsystem: "blue.catbird", category: "EditProfileView")
  private let bioCharLimit = 256
  private let displayNameCharLimit = 64
  private let pronounsCharLimit = 20
  /// Bluesky rejects profile image blobs over 1,000,000 bytes; stay safely below that.
  private static let maxImageBytes = 976_000
  private static let avatarPixelSize = CGSize(width: 1000, height: 1000)
  private static let bannerPixelSize = CGSize(width: 3000, height: 1000)
  /// The size of the avatar on the profile itself.
  private static let avatarSize: CGFloat = 80

  enum ImagePickerType {
    case avatar, banner
  }

  init(isPresented: Binding<Bool>, viewModel: ProfileViewModel) {
    self._isPresented = isPresented
    self.viewModel = viewModel
    let initialDisplayName = viewModel.profile?.displayName ?? ""
    let initialDescription = viewModel.profile?.description ?? ""
    let initialPronouns = viewModel.profile?.pronouns ?? ""
    let initialWebsite = viewModel.profile?.website?.uriString() ?? ""
    self.initialDisplayName = initialDisplayName
    self.initialDescription = initialDescription
    self.initialPronouns = initialPronouns
    self.initialWebsite = initialWebsite
    self.hasInitialAvatar = viewModel.profile?.avatar != nil
    self.hasInitialBanner = viewModel.profile?.banner != nil
    _displayName = State(initialValue: initialDisplayName)
    _description = State(initialValue: initialDescription)
    _pronouns = State(initialValue: initialPronouns)
    _website = State(initialValue: initialWebsite)
  }

  private var draftState: EditProfileDraftState {
    var state = EditProfileDraftState(
      displayName: initialDisplayName,
      description: initialDescription,
      pronouns: initialPronouns,
      website: initialWebsite,
      hasInitialAvatar: hasInitialAvatar,
      hasInitialBanner: hasInitialBanner
    )
    state.displayName = displayName
    state.description = description
    state.pronouns = pronouns
    state.website = website
    state.hasPickedAvatar = avatarImage != nil
    state.hasPickedBanner = bannerImage != nil
    state.removeAvatar = removeAvatar
    state.removeBanner = removeBanner
    return state
  }

  private var hasUnsavedChanges: Bool {
    draftState.hasUnsavedChanges || links?.hasChanges == true
  }

  private var canEditLinks: Bool {
    viewModel.isCurrentUser && appState.userDID == viewModel.currentUserDID
      && !appState.ageAccess.restrictsMatureContent
  }

  private var linksAreValid: Bool {
    guard let links, links.hasChanges else { return true }
    return canEditLinks && links.isValid
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          photos
          fields
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.x3l)
      }
      .scrollDismissesKeyboard(.interactively)
      .background(theme.surface(.canvas))
      // Stays in view wherever the form is scrolled when saving fails.
      .safeAreaInset(edge: .bottom) {
        if let errorMessage {
          CatbirdNotice(tone: .error, message: Text(errorMessage))
            .background(theme.surface(.canvas), in: Radius.md.shape)
            .padding(.horizontal, Space.screenMargin)
            .padding(.bottom, Space.sm)
        }
      }
      .navigationTitle("Edit Profile")
      #if os(iOS)
      .toolbarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            if hasUnsavedChanges {
              showingDiscardAlert = true
            } else {
              isPresented = false
            }
          }
          .disabled(isUploading)
        }

        ToolbarItem(placement: .primaryAction) {
          Button {
            saveProfile()
          } label: {
            if isUploading {
              ProgressView()
            } else {
              Text("Save")
                .appFont(AppTextRole.body.weight(.semibold))
            }
          }
          .disabled(isUploading || isOverLimit || !isWebsiteValid || !linksAreValid)
        }
      }
      .photosPicker(
        isPresented: $showingImagePicker,
        selection: imagePickerType == .avatar ? $selectedAvatarItem : $selectedBannerItem,
        matching: .images,
        photoLibrary: .shared()
      )
      .onChange(of: selectedAvatarItem) { _, newItem in
        loadImage(from: newItem, for: .avatar)
      }
      .onChange(of: selectedBannerItem) { _, newItem in
        loadImage(from: newItem, for: .banner)
      }
      .alert("Discard Changes?", isPresented: $showingDiscardAlert) {
        Button("Discard", role: .destructive) {
          isPresented = false
        }
        Button("Keep Editing", role: .cancel) {}
      } message: {
        Text("You have unsaved changes. Are you sure you want to discard them?")
      }
    }
    .interactiveDismissDisabled(isUploading || hasUnsavedChanges)
  }

  // MARK: - Photos

  /// The banner and avatar as the profile shows them. Each photo is its own button.
  private var photos: some View {
    ZStack(alignment: .bottomLeading) {
      photoButton(.banner, hasPhoto: draftState.hasDisplayedBanner) {
        bannerPreview
      }
      .accessibilityLabel("Change Banner Image")

      photoButton(.avatar, hasPhoto: draftState.hasDisplayedAvatar) {
        avatarPreview
      }
      .accessibilityLabel("Change Profile Picture")
      .offset(x: Space.lg, y: Self.avatarSize / 2)
    }
    .padding(.bottom, Self.avatarSize / 2)
  }

  /// Opens the photo picker, or a menu when there is a photo to remove.
  @ViewBuilder
  private func photoButton<Preview: View>(
    _ type: ImagePickerType,
    hasPhoto: Bool,
    @ViewBuilder preview: () -> Preview
  ) -> some View {
    if hasPhoto {
      Menu {
        Button {
          choosePhoto(type)
        } label: {
          Label("Choose Photo", systemImage: "photo")
        }

        Button(role: .destructive) {
          removePhoto(type)
        } label: {
          Label("Remove Photo", systemImage: "trash")
        }
      } label: {
        preview()
      }
      .buttonStyle(.plain)
      .disabled(isUploading)
    } else {
      Button {
        choosePhoto(type)
      } label: {
        preview()
      }
      .buttonStyle(.plain)
      .disabled(isUploading)
    }
  }

  private func choosePhoto(_ type: ImagePickerType) {
    imagePickerType = type
    showingImagePicker = true
  }

  private func removePhoto(_ type: ImagePickerType) {
    switch type {
    case .avatar:
      avatarImage = nil
      selectedAvatarItem = nil
      removeAvatar = hasInitialAvatar
    case .banner:
      bannerImage = nil
      selectedBannerItem = nil
      removeBanner = hasInitialBanner
    }
  }

  /// Cropped to the shape it is saved in.
  private var bannerPreview: some View {
    Color.clear
      .aspectRatio(Self.bannerPixelSize.width / Self.bannerPixelSize.height, contentMode: .fit)
      .overlay {
        bannerContent
      }
      .overlay(alignment: .bottomTrailing) {
        ChangePhotoBadge()
          .padding(Space.md)
      }
      .catbirdClip(.lg)
      .contentShape(Radius.lg.shape)
  }

  private var avatarPreview: some View {
    avatarContent
      .frame(width: Self.avatarSize, height: Self.avatarSize)
      .clipShape(Circle())
      .background {
        Circle()
          .fill(theme.surface(.canvas))
          .padding(-Space.xs)
      }
      .overlay(alignment: .bottomTrailing) {
        ChangePhotoBadge()
          .offset(x: Space.xs, y: Space.xs)
      }
      .contentShape(Circle())
  }

  @ViewBuilder
  private var bannerContent: some View {
    if let bannerImage {
      Image(platformImage: bannerImage)
        .resizable()
        .scaledToFill()
    } else if !removeBanner,
      let bannerURL = viewModel.profile?.banner?.uriString(),
      let url = URL(string: bannerURL)
    {
      LazyImage(url: url) { state in
        if let image = state.image {
          image
            .resizable()
            .scaledToFill()
        } else {
          ProfileBannerFallback()
        }
      }
    } else {
      ProfileBannerFallback()
    }
  }

  @ViewBuilder
  private var avatarContent: some View {
    if let avatarImage {
      Image(platformImage: avatarImage)
        .resizable()
        .scaledToFill()
    } else if !removeAvatar,
      let avatarURL = viewModel.profile?.avatar?.uriString(),
      let url = URL(string: avatarURL)
    {
      LazyImage(url: url) { state in
        if let image = state.image {
          image
            .resizable()
            .scaledToFill()
        } else if state.error != nil {
          avatarFallback
        } else {
          CatbirdAvatarLoadingFill()
        }
      }
    } else {
      avatarFallback
    }
  }

  /// The letter follows the name as it is typed.
  private var avatarFallback: some View {
    CatbirdAvatarFallback(
      did: viewModel.profile?.did.didString(),
      displayName: displayName,
      handle: viewModel.profile?.handle.description,
      size: Self.avatarSize
    )
  }

  // MARK: - Fields

  private var fields: some View {
    VStack(alignment: .leading, spacing: Space.xl) {
      EditProfileField("Display Name", count: displayName.count, limit: displayNameCharLimit) {
        CatbirdTextField(
          text: $displayName,
          // What people see when the name is left empty.
          prompt: viewModel.profile?.handle.description ?? String(localized: "Display Name"),
          label: String(localized: "Display Name")
        )
      }

      EditProfileField("Pronouns", count: pronouns.count, limit: pronounsCharLimit) {
        CatbirdTextField(
          text: $pronouns,
          prompt: String(localized: "e.g. they/them"),
          label: String(localized: "Pronouns")
        )
      }

      EditProfileField("Bio", count: description.count, limit: bioCharLimit) {
        bioEditor
      }

      EditProfileField("Website") {
        ProfileAddressField(
          text: $website,
          label: String(localized: "Website"),
          validationError: websiteValidationError
        )
        if links?.items.isEmpty == false {
          Text("Catbird shows this website when there are no profile links.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
      }

      if canEditLinks {
        ProfileLinksEditor(viewModel: viewModel, changes: $links)
          .disabled(isUploading)
      }
    }
  }

  private var bioEditor: some View {
    TextEditor(text: $description)
      .appFont(AppTextRole.body)
      .foregroundStyle(theme.text(.primary))
      .focused($isBioFocused)
      .scrollContentBackground(.hidden)
      .scrollDisabled(true)
      .frame(minHeight: 100)
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.xs)
      .catbirdTextFieldChrome(isFocused: isBioFocused)
      .accessibilityLabel("Bio")
  }

  private var isOverLimit: Bool {
    displayName.count > displayNameCharLimit
      || pronouns.count > pronounsCharLimit
      || description.count > bioCharLimit
  }

  private var websiteValidationError: String? {
    guard website != initialWebsite, let normalized = ProfileViewModel.normalizedWebsite(website) else {
      return nil
    }
    do {
      _ = try ProfileViewModel.validatedWebsiteURI(from: normalized)
      return nil
    } catch {
      return ProfileViewModel.ProfileUpdateError.invalidWebsiteURL.errorDescription
    }
  }

  private var isWebsiteValid: Bool {
    websiteValidationError == nil
  }

  // MARK: - Actions

  private func loadImage(from item: PhotosPickerItem?, for type: ImagePickerType) {
    guard let item else { return }

    Task {
      do {
        if let data = try await item.loadTransferable(type: Data.self),
           let image = PlatformImage(data: data) {
          await MainActor.run {
            switch type {
            case .avatar:
              self.avatarImage = image
              self.removeAvatar = false
            case .banner:
              self.bannerImage = image
              self.removeBanner = false
            }
            self.errorMessage = nil
          }
        }
      } catch {
        await MainActor.run {
          self.errorMessage = String(
            localized: "Couldn’t load that image. Try a different one.",
            comment: "Error message when a selected profile or banner photo fails to load."
          )
          logger.error("Failed to load image: \(error.localizedDescription)")
        }
      }
    }
  }

  /// Normalizes a website string by prepending "https://" if no scheme is present.
  private func normalizedWebsite(_ raw: String) -> String? {
    ProfileViewModel.normalizedWebsite(raw)
  }

  /// Center-crops `image` to the aspect ratio of `targetSize`, scales it down to at most
  /// `targetSize` pixels, and JPEG-encodes it under the profile image size limit.
  private static func preparedImageData(_ image: PlatformImage, targetSize: CGSize) -> Data? {
    let sourceSize = image.imageSize
    guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }

    let aspect = targetSize.width / targetSize.height
    let cropWidth = min(sourceSize.width, sourceSize.height * aspect)
    let cropHeight = cropWidth / aspect
    let outputWidth = min(targetSize.width, cropWidth).rounded()
    let outputSize = CGSize(width: outputWidth, height: (outputWidth / aspect).rounded())
    let drawScale = outputSize.width / cropWidth
    let drawRect = CGRect(
      x: -((sourceSize.width - cropWidth) / 2) * drawScale,
      y: -((sourceSize.height - cropHeight) / 2) * drawScale,
      width: sourceSize.width * drawScale,
      height: sourceSize.height * drawScale
    )

    guard let rendered = renderImage(image, in: drawRect, canvasSize: outputSize) else { return nil }

    var quality: CGFloat = 0.85
    while quality > 0.3 {
      if let data = rendered.jpegData(compressionQuality: quality), data.count <= maxImageBytes {
        return data
      }
      quality -= 0.15
    }
    return rendered.jpegData(compressionQuality: 0.3)
  }

  private static func renderImage(_ image: PlatformImage, in drawRect: CGRect, canvasSize: CGSize) -> PlatformImage? {
    #if os(iOS)
    // Render at 1x so the output's pixel size matches `canvasSize`.
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: canvasSize, format: format).image { _ in
      image.draw(in: drawRect)
    }
    #else
    return CrossPlatformImageRenderer(size: canvasSize).image { _ in
      image.draw(in: drawRect)
    }
    #endif
  }

  private func uploadProfileImage(_ image: PlatformImage?, targetSize: CGSize) async throws -> Blob? {
    guard let image, let data = Self.preparedImageData(image, targetSize: targetSize) else { return nil }
    return try await viewModel.uploadImageBlob(data)
  }

  private func saveProfile() {
    guard !isOverLimit, isWebsiteValid, linksAreValid else {
      errorMessage = websiteValidationError
      return
    }

    Task {
      await MainActor.run {
        isUploading = true
        errorMessage = nil
      }

      do {
        let avatarBlob = try await uploadProfileImage(avatarImage, targetSize: Self.avatarPixelSize)
        let bannerBlob = try await uploadProfileImage(bannerImage, targetSize: Self.bannerPixelSize)

        // Preserve newer repository fields when only the links changed. An
        // explicit empty string still clears a field the person edited.
        try await viewModel.updateProfile(
          displayName: displayName == initialDisplayName ? nil : displayName,
          description: description == initialDescription ? nil : description,
          pronouns: pronouns == initialPronouns ? nil : pronouns,
          website: website == initialWebsite ? nil : (normalizedWebsite(website) ?? ""),
          avatar: avatarBlob,
          banner: bannerBlob,
          removeAvatar: removeAvatar && avatarBlob == nil,
          removeBanner: removeBanner && bannerBlob == nil,
          linkChanges: links?.hasChanges == true ? links : nil
        )

        await MainActor.run {
          isUploading = false
          isPresented = false
        }
      } catch {
        await MainActor.run {
          isUploading = false
          if let linkError = error as? ProfileLinkError {
            errorMessage = linkError.errorDescription
          } else if let updateError = error as? ProfileViewModel.ProfileUpdateError {
            errorMessage = updateError.errorDescription
          } else {
            errorMessage = UserFacingError.message(for: error, action: "save your profile")
              ?? String(
                localized: "Couldn’t save your profile. Try again.",
                comment: "Error message when saving profile edits fails."
              )
          }
          logger.error("Failed to save profile: \(error.localizedDescription)")
        }
      }
    }
  }
}

/// A field's name with its character count, above the input.
private struct EditProfileField<Input: View>: View {
  let title: LocalizedStringKey
  let count: Int
  /// Nil when the field has no limit, which hides the count.
  let limit: Int?
  let input: Input

  @Environment(\.catbirdTheme) private var theme

  init(_ title: LocalizedStringKey, count: Int = 0, limit: Int? = nil, @ViewBuilder input: () -> Input) {
    self.title = title
    self.count = count
    self.limit = limit
    self.input = input()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        Text(title)
          .appFont(AppTextRole.subheadline.weight(.medium))
          .foregroundStyle(theme.text(.secondary))
        Spacer(minLength: Space.sm)
        if let limit {
          Text(
            "\(count)/\(limit)",
            comment: "Character count indicator — %1$lld is the current character count, %2$lld is the maximum allowed."
          )
          .appFont(AppTextRole.caption)
          .monospacedDigit()
          .foregroundStyle(count > limit ? theme.semantic(.danger) : theme.text(.secondary))
        }
      }
      input
    }
  }
}

/// Marks a photo as one you can change. The whole photo is the button.
private struct ChangePhotoBadge: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Image(systemName: "camera.fill")
      .catbirdSymbol(.inline)
      .foregroundStyle(theme.text(.primary))
      .frame(width: ControlHeight.sm, height: ControlHeight.sm)
      .catbirdGlass(in: Circle())
      .accessibilityHidden(true)
  }
}

#if DEBUG
#Preview("EditProfileView") {
  AsyncPreviewContent { appState in
    EditProfileView(
      isPresented: .constant(true),
      viewModel: ProfileViewModel(
        client: appState.atProtoClient,
        userDID: appState.userDID,
        currentUserDID: appState.userDID,
        stateInvalidationBus: appState.stateInvalidationBus
      )
    )
  }
}
#endif
