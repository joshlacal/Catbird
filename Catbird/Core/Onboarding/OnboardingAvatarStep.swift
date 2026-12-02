import Foundation
import ImageIO
import OSLog
import Petrel
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Onboarding step for setting up a user's profile avatar using Catbird's original vector emblems,
/// rounded-type initials monograms, curated brand gradients, or an uploaded photo.
public struct OnboardingAvatarStep: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  let onContinue: () -> Void
  let onSkip: () -> Void

  // State
  @State private var avatarMode: AvatarCreationMode = .emblem
  @State private var selectedPhotoItem: PhotosPickerItem?
  @State private var selectedPhoto: PlatformImage?
  @State private var selectedEmblem: OnboardingAvatarEmblem = .catbird
  @State private var selectedGradient: OnboardingAvatarGradient = .catbird
  @State private var customInitials: String = ""
  @State private var hasEditedInitials: Bool = false
  /// Becomes true once the person customizes an emblem, initials, or gradient, so an existing avatar
  /// is never overwritten silently by default.
  @State private var customizedModes: Set<AvatarCreationMode> = []

  private var hasCustomizedAvatar: Bool { customizedModes.contains(avatarMode) }

  @State private var isUploading: Bool = false
  @State private var uploadErrorMessage: String?
  @State private var hasSavedAvatar: Bool = false

  private let logger = Logger(subsystem: "blue.catbird", category: "OnboardingAvatarStep")
  private static let previewDiameter: CGFloat = 140
  private static let emblemTileHeight: CGFloat = 52
  private static let fallbackInitials = "CB"

  public enum AvatarCreationMode: String, CaseIterable, Identifiable, Sendable {
    case emblem
    case initials
    case photo

    public var id: String { rawValue }

    public var localizedTitle: LocalizedStringResource {
      switch self {
      case .emblem:
        LocalizedStringResource("Emblem", comment: "Onboarding mode option to create a vector emblem avatar.")
      case .initials:
        LocalizedStringResource("Initials", comment: "Onboarding mode option to create a monogram initials avatar.")
      case .photo:
        LocalizedStringResource("Photo", comment: "Onboarding mode option to upload a profile photo.")
      }
    }
  }

  public init(onContinue: @escaping () -> Void, onSkip: @escaping () -> Void) {
    self.onContinue = onContinue
    self.onSkip = onSkip
  }

  internal init(
    initialMode: AvatarCreationMode,
    initialEmblem: OnboardingAvatarEmblem = .catbird,
    initialGradient: OnboardingAvatarGradient = .catbird,
    initialMonogram: String = "",
    onContinue: @escaping () -> Void,
    onSkip: @escaping () -> Void
  ) {
    self.onContinue = onContinue
    self.onSkip = onSkip
    _avatarMode = State(initialValue: initialMode)
    _selectedEmblem = State(initialValue: initialEmblem)
    _selectedGradient = State(initialValue: initialGradient)
    _customInitials = State(initialValue: OnboardingAvatarInitials.sanitize(initialMonogram))
    _hasEditedInitials = State(initialValue: !initialMonogram.isEmpty)
  }

  /// Pure policy determining whether continuing should upload a new avatar blob.
  /// Preserves an account's existing avatar unless the user explicitly customized or chose a photo.
  public static func shouldUploadAvatar(
    mode: AvatarCreationMode,
    hasExistingAvatar: Bool,
    hasCustomizedAvatar: Bool,
    hasSelectedPhoto: Bool,
    sanitizedInitials: String
  ) -> Bool {
    switch mode {
    case .photo:
      return hasSelectedPhoto
    case .emblem:
      return !hasExistingAvatar || hasCustomizedAvatar
    case .initials:
      guard !sanitizedInitials.isEmpty else { return false }
      return !hasExistingAvatar || hasCustomizedAvatar
    }
  }

  /// The account's current avatar, if it already has one.
  private var existingAvatarURL: URL? {
    appState.currentUserProfile?.finalAvatarURL()
  }

  private var derivedProfileInitials: String {
    OnboardingAvatarInitials.derive(
      displayName: appState.currentUserProfile?.displayName,
      handle: appState.currentUserProfile?.handle.description
    )
  }

  private var sanitizedInitials: String {
    OnboardingAvatarInitials.sanitize(customInitials)
  }

  private var currentArtwork: OnboardingAvatarArtwork {
    switch avatarMode {
    case .emblem, .photo:
      return .emblem(selectedEmblem, gradient: selectedGradient)
    case .initials:
      return .initials(sanitizedInitials, gradient: selectedGradient)
    }
  }

  /// Uploads only a chosen photo, a customized avatar, or the designed avatar for an account without one.
  private var willUpload: Bool {
    Self.shouldUploadAvatar(
      mode: avatarMode,
      hasExistingAvatar: existingAvatarURL != nil,
      hasCustomizedAvatar: hasCustomizedAvatar,
      hasSelectedPhoto: selectedPhoto != nil,
      sanitizedInitials: sanitizedInitials
    )
  }

  private var isPrimaryActionDisabled: Bool {
    if isUploading { return true }
    switch avatarMode {
    case .photo:
      return selectedPhoto == nil
    case .initials:
      if existingAvatarURL != nil && !hasCustomizedAvatar {
        return false
      }
      return sanitizedInitials.isEmpty
    case .emblem:
      return false
    }
  }

  private var primaryButtonTitle: LocalizedStringResource {
    if isUploading {
      return LocalizedStringResource("Saving…", comment: "Progress button label while uploading onboarding avatar.")
    }
    return willUpload
      ? LocalizedStringResource("Save & Continue", comment: "Button to upload selected onboarding avatar and advance.")
      : LocalizedStringResource("Continue", comment: "Button to advance onboarding without uploading a new avatar.")
  }

  public var body: some View {
    ScrollView {
      VStack(spacing: Space.xxl) {
        // Header
        VStack(spacing: Space.sm) {
          Text("Add a Profile Picture")
            .appFont(AppTextRole.title2.weight(.bold))
            .foregroundStyle(catbirdTheme.text(.primary))

          Text("Choose a photo, pick a Catbird emblem, or create a monogram to help friends recognize you.")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .multilineTextAlignment(.center)
            .padding(.horizontal, Space.lg)
        }
        .padding(.top, Space.sm)

        // Avatar Preview
        VStack(spacing: Space.sm) {
          avatarPreview
            .frame(width: Self.previewDiameter, height: Self.previewDiameter)
            .catbirdElevation(.floating)

          if existingAvatarURL != nil && hasCustomizedAvatar && avatarMode != .photo {
            Button("Keep Current Photo") {
              customizedModes.removeAll()
              avatarMode = .emblem
            }
            .buttonStyle(.catbird(.quiet, size: .sm))
            .disabled(isUploading)
          }
        }
        .padding(.vertical, Space.sm)

        // Mode Picker
        Picker(selection: $avatarMode) {
          ForEach(AvatarCreationMode.allCases) { mode in
            Text(mode.localizedTitle).tag(mode)
          }
        } label: {
          Text("Avatar Mode", comment: "Segmented control label for choosing emblem, initials, or photo avatar.")
        }
        .pickerStyle(.segmented)
        .disabled(isUploading)
        .padding(.horizontal, Space.xxl)
        .onChange(of: avatarMode) { _, newMode in
          if newMode == .initials {
            seedInitialsIfNeeded(useFallbackIfEmpty: true)
          }
        }

        // Mode-specific Controls
        Group {
          switch avatarMode {
          case .emblem:
            emblemControls
              .transition(.opacity)
          case .initials:
            initialsControls
              .transition(.opacity)
          case .photo:
            photoControls
              .transition(.opacity)
          }
        }
        .disabled(isUploading)

        // Error display
        if let error = uploadErrorMessage {
          CatbirdNotice(
            tone: .danger,
            message: Text(error),
            actionTitle: Text("Try Again"),
            action: {
              saveAndContinue()
            }
          )
          .padding(.horizontal, Space.xxl)
        }

        // Actions
        VStack(spacing: Space.md) {
          Button(action: saveAndContinue) {
            Text(primaryButtonTitle)
          }
          .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isUploading))
          .disabled(isPrimaryActionDisabled)

          Button("Skip for Now") {
            onSkip()
          }
          .buttonStyle(.catbird(.quiet, size: .md))
          .disabled(isUploading)
        }
        .padding(.horizontal, Space.xxl)
        .padding(.top, Space.md)
        .padding(.bottom, Space.xxl)
      }
    }
    .catbirdAnimation(MotionIntent.enter, value: avatarMode)
    .onAppear {
      seedInitialsIfNeeded(useFallbackIfEmpty: false)
    }
    .onChange(of: appState.currentUserProfile?.displayName) { _, _ in
      seedInitialsIfNeeded(useFallbackIfEmpty: false)
    }
    .onChange(of: appState.currentUserProfile?.handle) { _, _ in
      seedInitialsIfNeeded(useFallbackIfEmpty: false)
    }
  }

  // MARK: - Avatar Preview

  @ViewBuilder
  private var avatarPreview: some View {
    if avatarMode == .photo, let selectedPhoto {
      Image(platformImage: selectedPhoto)
        .resizable()
        .scaledToFill()
        .frame(width: Self.previewDiameter, height: Self.previewDiameter)
        .clipShape(Circle())
        .overlay {
          Circle().strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1.5)
        }
        .accessibilityLabel(Text("Selected profile photo", comment: "Accessibility label for chosen avatar photo preview."))
    } else if (!hasCustomizedAvatar || avatarMode == .photo), let existingAvatarURL {
      ProfileAvatarView(url: existingAvatarURL, fallbackText: "", size: Self.previewDiameter)
        .overlay {
          Circle().strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1.5)
        }
        .accessibilityLabel(Text("Your current profile picture", comment: "Accessibility label for existing avatar preview."))
    } else {
      OnboardingAvatarArtworkView(
        artwork: currentArtwork,
        diameter: Self.previewDiameter
      )
      .overlay {
        Circle().strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1.5)
      }
      .catbirdAnimation(MotionIntent.instant, value: selectedGradient)
      .catbirdAnimation(MotionIntent.instant, value: selectedEmblem)
      .accessibilityLabel(previewAccessibilityLabel)
    }
  }

  private var previewAccessibilityLabel: Text {
    switch avatarMode {
    case .emblem, .photo:
      Text(
        "\(String(localized: selectedEmblem.localizedName)) emblem on \(String(localized: selectedGradient.localizedName)) gradient",
        comment: "Accessibility label describing the live vector emblem avatar preview."
      )
    case .initials:
      if sanitizedInitials.isEmpty {
        Text(
          "Empty monogram on \(String(localized: selectedGradient.localizedName)) gradient",
          comment: "Accessibility label describing an empty initials avatar preview."
        )
      } else {
        Text(
          "Monogram \(sanitizedInitials) on \(String(localized: selectedGradient.localizedName)) gradient",
          comment: "Accessibility label describing the live initials avatar preview."
        )
      }
    }
  }

  // MARK: - Emblem Controls

  private var emblemControls: some View {
    VStack(spacing: Space.xl) {
      VStack(alignment: .leading, spacing: Space.md) {
        Text("Select an Emblem")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.secondary))
          .accessibilityAddTraits(.isHeader)
          .padding(.horizontal, Space.xxl)

        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: Space.md), count: 4),
          spacing: Space.md
        ) {
          ForEach(OnboardingAvatarEmblem.allCases) { emblem in
            let isSelected = selectedEmblem == emblem && (existingAvatarURL == nil || hasCustomizedAvatar)
            Button {
              selectedEmblem = emblem
              customizedModes.insert(avatarMode)
            } label: {
              ZStack {
                Radius.md.shape
                  .fill(isSelected ? catbirdTheme.surface(.elevated) : catbirdTheme.surface(.card))
                Radius.md.shape
                  .strokeBorder(
                    isSelected ? catbirdTheme.accentChrome : catbirdTheme.border(.subtle),
                    lineWidth: isSelected ? 2 : 1
                  )

                OnboardingAvatarEmblemShape(emblem: emblem)
                  .fill(
                    isSelected ? catbirdTheme.accentText : catbirdTheme.text(.primary),
                    style: FillStyle(eoFill: true)
                  )
                  .frame(width: IconSize.lg, height: IconSize.lg)
              }
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: Self.emblemTileHeight)
              .contentShape(Radius.md.shape)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(emblem.localizedName))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
          }
        }
        .padding(.horizontal, Space.xxl)
      }

      gradientPaletteSection
    }
  }

  // MARK: - Initials Controls

  private var initialsControls: some View {
    VStack(spacing: Space.xl) {
      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(spacing: Space.sm) {
          Text("Monogram Letters")
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(catbirdTheme.text(.secondary))
            .accessibilityAddTraits(.isHeader)

          Spacer(minLength: 0)

          if !derivedProfileInitials.isEmpty && sanitizedInitials != derivedProfileInitials {
            Button("Reset") {
              customInitials = derivedProfileInitials
              hasEditedInitials = false
              customizedModes.insert(avatarMode)
            }
            .buttonStyle(.catbird(.quiet, size: .sm))
          }
        }

        initialsInputField

        Text("Enter 1–2 letters or numbers. Symbols and emoji are omitted automatically.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
      }
      .padding(.horizontal, Space.xxl)

      gradientPaletteSection
    }
  }

  private var initialsBinding: Binding<String> {
    Binding(
      get: { customInitials },
      set: { newValue in
        customInitials = OnboardingAvatarInitials.sanitize(newValue)
        hasEditedInitials = true
        customizedModes.insert(avatarMode)
      }
    )
  }

  private var initialsInputField: some View {
    makeInitialsTextField()
  }

  private func makeInitialsTextField() -> some View {
    #if os(iOS)
    CatbirdTextField(
      text: initialsBinding,
      prompt: String(localized: "e.g. CB", comment: "Placeholder for 1-2 character avatar monogram input."),
      label: String(localized: "Avatar initials", comment: "Accessibility label for monogram input field."),
      validationError: sanitizedInitials.isEmpty
        ? String(localized: "Enter 1 or 2 letters or numbers.", comment: "Validation message when monogram field is empty.")
        : nil,
      autocorrectionDisabled: true,
      keyboardType: .default,
      autocapitalization: .characters,
      submitLabel: .done
    )
    #else
    CatbirdTextField(
      text: initialsBinding,
      prompt: String(localized: "e.g. CB", comment: "Placeholder for 1-2 character avatar monogram input."),
      label: String(localized: "Avatar initials", comment: "Accessibility label for monogram input field."),
      validationError: sanitizedInitials.isEmpty
        ? String(localized: "Enter 1 or 2 letters or numbers.", comment: "Validation message when monogram field is empty.")
        : nil,
      autocorrectionDisabled: true,
      submitLabel: .done
    )
    #endif
  }

  // MARK: - Brand Gradient Palette

  private var gradientPaletteSection: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Text("Select Background")
        .appFont(AppTextRole.caption.weight(.semibold))
        .foregroundStyle(catbirdTheme.text(.secondary))
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, Space.xxl)

      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: Space.md), count: 4),
        spacing: Space.md
      ) {
        ForEach(OnboardingAvatarGradient.allCases) { gradient in
          let isSelected = selectedGradient == gradient && (existingAvatarURL == nil || hasCustomizedAvatar)
          Button {
            selectedGradient = gradient
            customizedModes.insert(avatarMode)
          } label: {
            ZStack {
              if isSelected {
                Circle()
                  .strokeBorder(catbirdTheme.accentChrome, lineWidth: 2.5)
                  .frame(width: ControlHeight.lg, height: ControlHeight.lg)
              }

              Circle()
                .fill(gradient.linearGradient)
                .frame(width: ControlHeight.md, height: ControlHeight.md)

              if isSelected {
                Image(systemName: "checkmark")
                  .catbirdSymbol(.compact, weight: .bold)
                  .foregroundStyle(gradient.foregroundColor)
                  .accessibilityHidden(true)
              }
            }
            .frame(minWidth: ControlHeight.lg, minHeight: ControlHeight.lg)
            .contentShape(Circle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(
            Text(
              "\(String(localized: gradient.localizedName)) background",
              comment: "Accessibility label for avatar gradient swatch — variable is the localized gradient name."
            )
          )
          .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
      }
      .padding(.horizontal, Space.xxl)
    }
  }

  // MARK: - Photo Controls

  private var photoControls: some View {
    VStack(spacing: Space.lg) {
      PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
        HStack(spacing: Space.sm) {
          Image(systemName: "photo.on.rectangle")
            .catbirdSymbol(.row)
            .accessibilityHidden(true)
          if selectedPhoto == nil {
            Text("Choose Photo from Library", comment: "Button to select an avatar photo from the user's photo library.")
          } else {
            Text("Choose Another Photo", comment: "Button to replace the currently selected avatar photo.")
          }
        }
      }
      .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
      .padding(.horizontal, Space.xxl)
      .onChange(of: selectedPhotoItem) { _, newItem in
        Task {
          guard let newItem else { return }
          if let data = try? await newItem.loadTransferable(type: Data.self) {
            let downsampledCGImage = await Task.detached(priority: .userInitiated) {
              Self.downsampleAvatarCGImage(
                data: data,
                maxPixelSize: CGFloat(OnboardingAvatarRenderer.exportPixelSize)
              )
            }.value
            await MainActor.run {
              if let downsampledCGImage {
                selectedPhoto = Self.platformImage(from: downsampledCGImage)
              } else {
                selectedPhoto = PlatformImage(data: data)
              }
            }
          }
        }
      }
    }
  }

  // MARK: - Helpers

  private func seedInitialsIfNeeded(useFallbackIfEmpty: Bool) {
    guard !hasEditedInitials else { return }
    let derived = derivedProfileInitials
    if !derived.isEmpty {
      customInitials = derived
    } else if useFallbackIfEmpty && customInitials.isEmpty {
      customInitials = Self.fallbackInitials
    }
  }

  // MARK: - Save Action

  private func saveAndContinue() {
    guard willUpload else {
      onContinue()
      return
    }
    guard let client = appState.atProtoClient else {
      logger.warning("No ATProtoClient available; advancing onboarding")
      onContinue()
      return
    }

    isUploading = true
    uploadErrorMessage = nil

    let photoCGImage: CGImage? = {
      guard avatarMode == .photo, let photo = selectedPhoto else { return nil }
      #if os(iOS)
      return photo.cgImage
      #elseif os(macOS)
      return photo.cgImage(forProposedRect: nil, context: nil, hints: nil)
      #endif
    }()
    let fallbackPhotoData: Data? = (avatarMode == .photo && photoCGImage == nil)
      ? selectedPhoto?.jpegData(compressionQuality: 0.85)
      : nil
    let artwork = (avatarMode != .photo) ? currentArtwork : nil

    Task {
      do {
        let imageData = try await Task.detached(priority: .userInitiated) { () -> Data in
          if let photoCGImage,
             let jpeg = OnboardingAvatarRenderer.encode(cgImage: photoCGImage, utType: .jpeg, quality: 0.85)
          {
            return jpeg
          }
          if let fallbackPhotoData {
            return fallbackPhotoData
          }
          if let artwork,
             let rendered = OnboardingAvatarRenderer.renderImageData(for: artwork)
          {
            return rendered
          }
          throw NSError(
            domain: "OnboardingAvatar",
            code: 400,
            userInfo: [NSLocalizedDescriptionKey: "Failed to render avatar image"]
          )
        }.value

        let profileVM = ProfileViewModel(
          client: client,
          userDID: appState.userDID,
          currentUserDID: appState.userDID
        )

        let blob = try await profileVM.uploadImageBlob(imageData)
        try await profileVM.updateProfile(avatar: blob)

        await MainActor.run {
          isUploading = false
          hasSavedAvatar = true
          logger.info("Successfully updated avatar in onboarding")
          onContinue()
        }
      } catch {
        await MainActor.run {
          isUploading = false
          uploadErrorMessage = UserFacingError.message(
            for: error,
            action: String(
              localized: "save your profile picture",
              comment: "Action phrase in error message when saving onboarding avatar fails."
            )
          )
          logger.error("Avatar upload failed: \(error)")
        }
      }
    }
  }

  // MARK: - Image Processing Helper

  private static func downsampleAvatarCGImage(
    data: Data,
    maxPixelSize: CGFloat = CGFloat(OnboardingAvatarRenderer.exportPixelSize)
  ) -> CGImage? {
    let options: [CFString: Any] = [
      kCGImageSourceShouldCache: false,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
      return nil
    }
    let downsampleOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary)
  }

  private static func platformImage(from cgImage: CGImage) -> PlatformImage {
    #if os(iOS)
    return PlatformImage(cgImage: cgImage)
    #else
    // A zero size makes NSImage use the thumbnail's pixel dimensions.
    return PlatformImage(cgImage: cgImage, size: .zero)
    #endif
  }
}
