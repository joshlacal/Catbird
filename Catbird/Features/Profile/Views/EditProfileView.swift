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
  @Environment(\.colorScheme) private var colorScheme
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
        VStack(spacing: 0) {
          // Banner + Avatar overlay
          bannerSection

          // Form fields
          VStack(spacing: 20) {
            profileTextField("Display Name", text: $displayName, icon: "person.fill", limit: displayNameCharLimit)

            profileTextField("Pronouns", text: $pronouns, icon: "text.quote", placeholder: "e.g. they/them", limit: pronounsCharLimit)

            VStack(alignment: .leading, spacing: Space.xs) {
              profileTextField("Website", text: $website, icon: "link", placeholder: "https://example.com")
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()

              if links?.items.isEmpty == false {
                Text("Catbird shows this website when there are no profile links.")
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(theme.text(.secondary))
              }
              if let websiteValidationError {
                Text(websiteValidationError)
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(theme.semantic(.danger))
              }
            }

            if canEditLinks {
              ProfileLinksEditor(viewModel: viewModel, changes: $links)
                .disabled(isUploading)
            }

            // Bio
            VStack(alignment: .leading, spacing: 8) {
              Label("Bio", systemImage: "text.alignleft")
                .appFont(AppTextRole.subheadline.weight(.medium))
                .foregroundStyle(.secondary)

              TextEditor(text: $description)
                .frame(minHeight: 100)
                .padding(8)
                .background(
                  RoundedRectangle(cornerRadius: 10)
                    .fill(Color.systemGray6)
                )
                .overlay(
                  RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.systemGray4, lineWidth: 0.5)
                )
                .scrollContentBackground(.hidden)

              HStack {
                Spacer()
                Text(
                  "\(description.count)/\(bioCharLimit)",
                  comment: "Character count indicator — %1$lld is the current character count, %2$lld is the maximum allowed."
                )
                  .appFont(AppTextRole.caption2)
                  .foregroundStyle(description.count > bioCharLimit ? .red : .secondary)
              }
            }
          }
          .padding(.horizontal, 20)
          .padding(.top, 20)
          .padding(.bottom, 32)

          // Error
          if let errorMessage {
            HStack(spacing: 8) {
              Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
              Text(errorMessage)
                .appFont(AppTextRole.caption)
                .foregroundStyle(.red)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
          }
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
                .fontWeight(.semibold)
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

  // MARK: - Banner + Avatar Section

  private var bannerSection: some View {
    ZStack(alignment: .bottomLeading) {
      // Banner
      Group {
        if draftState.hasDisplayedBanner {
          Menu {
            Button {
              imagePickerType = .banner
              showingImagePicker = true
            } label: {
              Label("Choose Photo", systemImage: "photo")
            }

            Button(role: .destructive) {
              bannerImage = nil
              selectedBannerItem = nil
              removeBanner = hasInitialBanner
            } label: {
              Label("Remove Photo", systemImage: "trash")
            }
          } label: {
            bannerOverlayLabel
          }
          .buttonStyle(.plain)
          .disabled(isUploading)
        } else {
          Button {
            imagePickerType = .banner
            showingImagePicker = true
          } label: {
            bannerOverlayLabel
          }
          .buttonStyle(.plain)
          .disabled(isUploading)
        }
      }
      .accessibilityLabel("Change Banner Image")

      // Avatar
      Group {
        if draftState.hasDisplayedAvatar {
          Menu {
            Button {
              imagePickerType = .avatar
              showingImagePicker = true
            } label: {
              Label("Choose Photo", systemImage: "photo")
            }

            Button(role: .destructive) {
              avatarImage = nil
              selectedAvatarItem = nil
              removeAvatar = hasInitialAvatar
            } label: {
              Label("Remove Photo", systemImage: "trash")
            }
          } label: {
            avatarOverlayLabel
          }
          .buttonStyle(.plain)
          .disabled(isUploading)
        } else {
          Button {
            imagePickerType = .avatar
            showingImagePicker = true
          } label: {
            avatarOverlayLabel
          }
          .buttonStyle(.plain)
          .disabled(isUploading)
        }
      }
      .accessibilityLabel("Change Profile Picture")
      .offset(x: 20, y: 40)
    }
    .padding(.bottom, 44)
  }

  private var bannerOverlayLabel: some View {
    ZStack {
      bannerContent
        .frame(height: 150)
        .clipped()

      // Overlay
      Color.black.opacity(0.2)

      Image(systemName: "camera.fill")
        .appFont(AppTextRole.title3)
        .foregroundStyle(.white)
    }
    .frame(height: 150)
  }

  private var avatarOverlayLabel: some View {
    ZStack {
      avatarContent
        .frame(width: 80, height: 80)
        .clipShape(Circle())

      Circle()
        .fill(.black.opacity(0.3))
        .frame(width: 80, height: 80)

      Image(systemName: "camera.fill")
        .appFont(AppTextRole.body)
        .foregroundStyle(.white)
    }
    .overlay(
      Circle()
        .stroke(Color.systemBackground, lineWidth: 3)
    )
  }

  @ViewBuilder
  private var bannerContent: some View {
    if let bannerImage {
      #if os(iOS)
      Image(uiImage: bannerImage)
        .resizable()
        .aspectRatio(contentMode: .fill)
      #else
      Image(nsImage: bannerImage)
        .resizable()
        .aspectRatio(contentMode: .fill)
      #endif
    } else if !removeBanner,
              let bannerURL = viewModel.profile?.banner?.uriString(),
              let url = URL(string: bannerURL) {
      LazyImage(url: url) { state in
        if let image = state.image {
          image.resizable().aspectRatio(contentMode: .fill)
        } else {
          Rectangle().fill(Color.systemGray5)
        }
      }
    } else {
      Rectangle().fill(Color.systemGray5)
    }
  }

  @ViewBuilder
  private var avatarContent: some View {
    if let avatarImage {
      #if os(iOS)
      Image(uiImage: avatarImage)
        .resizable()
        .aspectRatio(contentMode: .fill)
      #else
      Image(nsImage: avatarImage)
        .resizable()
        .aspectRatio(contentMode: .fill)
      #endif
    } else if !removeAvatar,
              let avatarURL = viewModel.profile?.avatar?.uriString(),
              let url = URL(string: avatarURL) {
      LazyImage(url: url) { state in
        if let image = state.image {
          image.resizable().aspectRatio(contentMode: .fill)
        } else {
          Circle().fill(Color.systemGray4)
        }
      }
    } else {
      Circle().fill(Color.systemGray4)
        .overlay(
          Image(systemName: "person.fill")
            .appFont(AppTextRole.title1)
            .foregroundStyle(.white)
        )
    }
  }

  // MARK: - Reusable Field

  private func profileTextField(
    _ title: LocalizedStringKey,
    text: Binding<String>,
    icon: String,
    placeholder: LocalizedStringKey? = nil,
    limit: Int? = nil
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(title, systemImage: icon)
        .appFont(AppTextRole.subheadline.weight(.medium))
        .foregroundStyle(.secondary)

      TextField(placeholder ?? title, text: text)
        .padding(12)
        .background(
          RoundedRectangle(cornerRadius: 10)
            .fill(Color.systemGray6)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 10)
            .stroke(Color.systemGray4, lineWidth: 0.5)
        )

      if let limit {
        HStack {
          Spacer()
          Text(
            "\(text.wrappedValue.count)/\(limit)",
            comment: "Character count indicator — %1$lld is the current character count, %2$lld is the maximum allowed."
          )
            .appFont(AppTextRole.caption2)
            .foregroundStyle(text.wrappedValue.count > limit ? .red : .secondary)
        }
      }
    }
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
        var avatarBlob: Blob?
        var bannerBlob: Blob?

        if let avatarImage,
           let avatarData = Self.preparedImageData(avatarImage, targetSize: Self.avatarPixelSize) {
          avatarBlob = try await viewModel.uploadImageBlob(avatarData)
        }

        if let bannerImage,
           let bannerData = Self.preparedImageData(bannerImage, targetSize: Self.bannerPixelSize) {
          bannerBlob = try await viewModel.uploadImageBlob(bannerData)
        }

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
