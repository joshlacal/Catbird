import Foundation
import ImageIO
import OSLog
import Petrel
import PhotosUI
import SwiftUI

/// Step 1 of Welcome Onboarding: quick profile avatar setup via icon/palette builder or photo upload,
/// built 100% on Catbird Design System (`Core/UI/Kit/`) tokens and primitives.
public struct OnboardingAvatarStep: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let onContinue: () -> Void
  let onSkip: () -> Void

  @State private var avatarMode: AvatarCreationMode = .sticker
  @State private var selectedPhotoItem: PhotosPickerItem?
  @State private var selectedPhoto: UIImage?
  @State private var selectedSymbol: String = "bird.fill"
  @State private var selectedPalette: AccentColorOption = .catbird
  /// Becomes true once the person picks an icon or palette, so an existing avatar is never replaced by default.
  @State private var hasCustomizedSticker: Bool = false

  @State private var isUploading: Bool = false
  @State private var uploadErrorMessage: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "OnboardingAvatarStep")

  enum AvatarCreationMode: String, CaseIterable, Identifiable {
    case sticker
    case photo

    var id: String { rawValue }

    var localizedTitle: LocalizedStringResource {
      switch self {
      case .sticker:
        LocalizedStringResource("Design Avatar", comment: "Onboarding mode option to create an icon-based avatar.")
      case .photo:
        LocalizedStringResource("Upload Photo", comment: "Onboarding mode option to upload a profile photo.")
      }
    }

    var symbolName: String {
      switch self {
      case .sticker: "sparkles"
      case .photo: "photo.on.rectangle"
      }
    }
  }

  private let availableSymbols = [
    "bird.fill", "cat.fill", "dog.fill", "sparkles",
    "star.fill", "heart.fill", "flame.fill", "bolt.fill",
    "moon.stars.fill", "sun.max.fill", "leaf.fill", "paintbrush.fill",
    "music.note", "camera.fill", "crown.fill", "globe.americas.fill",
  ]

  private let symbolNames: [String: LocalizedStringResource] = [
    "bird.fill": LocalizedStringResource("Bird", comment: "Avatar icon name."),
    "cat.fill": LocalizedStringResource("Cat", comment: "Avatar icon name."),
    "dog.fill": LocalizedStringResource("Dog", comment: "Avatar icon name."),
    "sparkles": LocalizedStringResource("Sparkles", comment: "Avatar icon name."),
    "star.fill": LocalizedStringResource("Star", comment: "Avatar icon name."),
    "heart.fill": LocalizedStringResource("Heart", comment: "Avatar icon name."),
    "flame.fill": LocalizedStringResource("Flame", comment: "Avatar icon name."),
    "bolt.fill": LocalizedStringResource("Lightning Bolt", comment: "Avatar icon name."),
    "moon.stars.fill": LocalizedStringResource("Moon and Stars", comment: "Avatar icon name."),
    "sun.max.fill": LocalizedStringResource("Sun", comment: "Avatar icon name."),
    "leaf.fill": LocalizedStringResource("Leaf", comment: "Avatar icon name."),
    "paintbrush.fill": LocalizedStringResource("Paintbrush", comment: "Avatar icon name."),
    "music.note": LocalizedStringResource("Music Note", comment: "Avatar icon name."),
    "camera.fill": LocalizedStringResource("Camera", comment: "Avatar icon name."),
    "crown.fill": LocalizedStringResource("Crown", comment: "Avatar icon name."),
    "globe.americas.fill": LocalizedStringResource("Globe", comment: "Avatar icon name."),
  ]

  public init(onContinue: @escaping () -> Void, onSkip: @escaping () -> Void) {
    self.onContinue = onContinue
    self.onSkip = onSkip
  }

  private var existingAvatarURL: URL? {
    appState.currentUserProfile?.finalAvatarURL()
  }

  private var willUpload: Bool {
    if avatarMode == .photo { return selectedPhoto != nil }
    return existingAvatarURL == nil || hasCustomizedSticker
  }

  private var primaryButtonTitle: LocalizedStringResource {
    if isUploading {
      return LocalizedStringResource("Saving…", comment: "Progress button label while uploading onboarding avatar.")
    }
    return willUpload
      ? LocalizedStringResource("Save & Continue", comment: "Button to upload selected onboarding avatar and advance.")
      : LocalizedStringResource("Continue", comment: "Button to advance onboarding without uploading a new avatar.")
  }

  private func resolvedPaletteTheme(_ palette: AccentColorOption) -> CatbirdThemeColors {
    CatbirdThemeColors.resolve(
      colorScheme: theme.colorScheme,
      darkThemeMode: theme.darkThemeMode,
      accent: palette,
      isHighContrast: theme.isHighContrast
    )
  }

  public var body: some View {
    ScrollView {
      VStack(spacing: Space.xl) {
        headerSection

        avatarPreview
          .frame(width: AvatarSize.xxl, height: AvatarSize.xxl)
          .catbirdElevation(.raised)

        modeSelectorBar

        if avatarMode == .sticker {
          stickerControls
        } else {
          photoControls
        }

        if let error = uploadErrorMessage {
          CatbirdNotice(
            tone: .danger,
            message: Text(error),
            actionTitle: Text("Try Again"),
            action: { saveAndContinue() }
          )
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)
      .padding(.bottom, Space.xxl)
      .frame(maxWidth: 640)
      .frame(maxWidth: .infinity)
    }
    .safeAreaInset(edge: .bottom) {
      bottomActionDock
    }
    .catbirdAnimation(Motion.enter, value: avatarMode)
  }

  // MARK: - Header & Mode Selector

  private var headerSection: some View {
    VStack(spacing: Space.sm) {
      Text("Add a Profile Picture")
        .appFont(AppTextRole.title2.weight(.bold))
        .foregroundStyle(theme.text(.primary))
        .multilineTextAlignment(.center)

      Text("Choose a photo or craft an icon avatar. You can change this anytime.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .multilineTextAlignment(.center)
    }
  }

  private var modeSelectorBar: some View {
    HStack(spacing: Space.sm) {
      ForEach(AvatarCreationMode.allCases) { mode in
        CatbirdChip(
          title: Text(mode.localizedTitle),
          systemImage: mode.symbolName,
          isSelected: avatarMode == mode,
          size: .md,
          action: {
            Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
              avatarMode = mode
            }
          }
        )
      }
    }
  }

  // MARK: - Avatar Preview

  @ViewBuilder
  private var avatarPreview: some View {
    if avatarMode == .photo, let selectedPhoto {
      Image(platformImage: selectedPhoto)
        .resizable()
        .scaledToFill()
        .frame(width: AvatarSize.xxl, height: AvatarSize.xxl)
        .clipShape(Circle())
        .overlay {
          Circle().strokeBorder(theme.border(.prominent), lineWidth: Space.hairline)
        }
    } else if avatarMode == .sticker, !hasCustomizedSticker, let existingAvatarURL {
      CatbirdAvatar(
        url: existingAvatarURL,
        displayName: appState.currentUserProfile?.displayName,
        handle: appState.currentUserProfile?.handle.description,
        size: AvatarSize.xxl,
        did: appState.userDID
      )
      .overlay {
        Circle().strokeBorder(theme.border(.subtle), lineWidth: Space.hairline)
      }
      .accessibilityLabel(Text("Your current profile picture", comment: "Accessibility label for existing user avatar."))
    } else {
      let paletteTheme = resolvedPaletteTheme(selectedPalette)
      Circle()
        .fill(paletteTheme.accentChrome)
        .overlay {
          Image(systemName: selectedSymbol)
            .appFont(size: AvatarSize.md, weight: .semibold, relativeTo: .largeTitle)
            .foregroundStyle(paletteTheme.onAccent)
        }
        .overlay {
          Circle().strokeBorder(theme.border(.prominent), lineWidth: Space.hairline)
        }
    }
  }

  // MARK: - Sticker Controls

  private var stickerControls: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdSectionHeader("Choose an Icon")

        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: Space.sm), count: 4),
          spacing: Space.sm
        ) {
          ForEach(availableSymbols, id: \.self) { symbol in
            let isSelected = selectedSymbol == symbol
            Button {
              selectedSymbol = symbol
              hasCustomizedSticker = true
            } label: {
              Image(systemName: symbol)
                .appFont(AppTextRole.title3.weight(.semibold))
                .foregroundStyle(isSelected ? theme.accentText : theme.text(.primary))
                .frame(maxWidth: .infinity, minHeight: ControlHeight.lg)
                .catbirdCard(isSelected ? .notice(.accent) : .embed, radius: .md)
                .overlay {
                  if isSelected {
                    Radius.md.shape.strokeBorder(theme.accentChrome, lineWidth: Space.hairline)
                  }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
              Text(symbolNames[symbol] ?? LocalizedStringResource("Icon", comment: "Fallback accessibility label for an avatar icon."))
            )
            .accessibilityAddTraits(isSelected ? .isSelected : [])
          }
        }
      }

      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdSectionHeader("Choose a Palette")

        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: Space.sm), count: 7),
          spacing: Space.sm
        ) {
          ForEach(AccentColorOption.allCases, id: \.rawValue) { palette in
            let swatchTheme = resolvedPaletteTheme(palette)
            let isSelected = selectedPalette == palette
            Button {
              selectedPalette = palette
              hasCustomizedSticker = true
            } label: {
              Circle()
                .fill(swatchTheme.accentChrome)
                .frame(width: ControlHeight.md, height: ControlHeight.md)
                .overlay {
                  if isSelected {
                    Image(systemName: "checkmark")
                      .appFont(AppTextRole.footnote.weight(.bold))
                      .foregroundStyle(swatchTheme.onAccent)
                  }
                }
                .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
              Text("\(palette.displayName) palette", comment: "Accessibility label for avatar palette swatch.")
            )
            .accessibilityAddTraits(isSelected ? .isSelected : [])
          }
        }
      }
    }
    .padding(Space.lg)
    .catbirdCard(.panel)
  }

  // MARK: - Photo Controls

  private var photoControls: some View {
    VStack(spacing: Space.md) {
      PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
        HStack(spacing: Space.sm) {
          Image(systemName: "photo.on.rectangle")
          if selectedPhoto == nil {
            Text("Choose Photo from Library", comment: "Button to select an avatar photo from the user's photo library.")
          } else {
            Text("Choose Another Photo", comment: "Button to replace the currently selected avatar photo.")
          }
        }
      }
      .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
      .onChange(of: selectedPhotoItem) { _, newItem in
        Task {
          guard let newItem else { return }
          if let data = try? await newItem.loadTransferable(type: Data.self) {
            let downsampled = await Task.detached(priority: .userInitiated) {
              Self.downsampleAvatar(data: data, maxPixelSize: 1000)
            }.value
            if let downsampled {
              await MainActor.run {
                selectedPhoto = downsampled
              }
            }
          }
        }
      }
    }
    .padding(Space.lg)
    .catbirdCard(.panel)
  }

  // MARK: - Bottom Action Dock

  private var bottomActionDock: some View {
    VStack(spacing: Space.sm) {
      Button(action: saveAndContinue) {
        Text(primaryButtonTitle)
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isUploading))
      .disabled(avatarMode == .photo && selectedPhoto == nil)
      .accessibilityIdentifier("onboarding.avatar.continue")

      Button("Skip for Now") {
        onSkip()
      }
      .buttonStyle(.catbird(.quiet, size: .sm))
      .disabled(isUploading)
      .accessibilityIdentifier("onboarding.avatar.skip")
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.md)
    .catbirdGlass(.regular, in: Radius.xl.shape)
    .padding(.horizontal, Space.md)
    .padding(.bottom, Space.sm)
  }

  // MARK: - Save & Rasterization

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

    Task {
      do {
        let photo = (avatarMode == .photo) ? selectedPhoto : nil
        let stickerData = (avatarMode != .photo) ? renderStickerImage() : nil

        let imageData = try await Task.detached(priority: .userInitiated) { () -> Data in
          if let photo, let jpeg = photo.jpegData(compressionQuality: 0.85) {
            return jpeg
          }
          if let stickerData {
            return stickerData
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
          logger.info("Successfully updated avatar in onboarding")
          onContinue()
        }
      } catch {
        await MainActor.run {
          isUploading = false
          uploadErrorMessage = UserFacingError.message(
            for: error,
            action: String(localized: "save your profile picture", comment: "Action phrase in error message when saving onboarding avatar fails.")
          )
          logger.error("Avatar upload failed: \(error)")
        }
      }
    }
  }

  @MainActor
  private func renderStickerImage() -> Data? {
    let paletteTheme = CatbirdThemeColors.resolve(colorScheme: .light, accent: selectedPalette)
    let size = CGSize(width: 512, height: 512)
    #if os(iOS)
    let uiRenderer = UIGraphicsImageRenderer(size: size)
    let image = uiRenderer.image { ctx in
      let bgColor = UIColor(paletteTheme.accentChrome)
      let fgColor = UIColor(paletteTheme.onAccent)
      bgColor.setFill()
      ctx.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size))

      let config = UIImage.SymbolConfiguration(pointSize: 220, weight: .semibold)
      if let symbolImage = UIImage(systemName: selectedSymbol, withConfiguration: config)?
        .withTintColor(fgColor, renderingMode: .alwaysOriginal) {
        let origin = CGPoint(
          x: (size.width - symbolImage.size.width) / 2,
          y: (size.height - symbolImage.size.height) / 2
        )
        symbolImage.draw(at: origin)
      }
    }
    return image.pngData()
    #elseif os(macOS)
    let stickerView = Circle()
      .fill(paletteTheme.accentChrome)
      .frame(width: size.width, height: size.height)
      .overlay {
        Image(systemName: selectedSymbol)
          .resizable()
          .scaledToFit()
          .foregroundStyle(paletteTheme.onAccent)
          .padding(Space.x6l * 2)
      }
    let renderer = ImageRenderer(content: stickerView)
    renderer.scale = 1.0
    return renderer.nsImage?.pngImageData()
    #endif
  }

  private static func downsampleAvatar(data: Data, maxPixelSize: CGFloat = 1000) -> UIImage? {
    let options: [CFString: Any] = [
      kCGImageSourceShouldCache: false,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
      return UIImage(data: data)
    }
    let downsampleOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) else {
      return UIImage(data: data)
    }
    #if os(iOS)
    return UIImage(cgImage: cgImage)
    #else
    return UIImage(cgImage: cgImage, size: .zero)
    #endif
  }
}
