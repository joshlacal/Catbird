//
//  CircleMediaView.swift
//  Catbird
//

import Petrel
import PetrelCatbird
import SwiftUI

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

/// SwiftUI view that renders authenticated Circle images via `CircleMediaLoader`.
///
/// Used exclusively for Circle image embeds and galleries. Public Nuke/CDN
/// loading remains unchanged for public feeds.
struct CircleMediaView: View {
  let space: SpaceRef
  let authorDID: DID
  let cid: CID
  let altText: String?
  let aspectRatio: CGFloat?
  let contentMode: ContentMode
  let cornerRadius: CGFloat
  let shouldBlur: Bool

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.displayScale) private var displayScale: CGFloat
  @State private var platformImage: PlatformImage?
  @State private var renderedAccountDID: String?
  @State private var hasError = false
  @State private var targetBucket: Int?
  @State private var renderedBucket: Int = 0
  @State private var lifecycleGeneration = 0
  @State private var isRetired = false
  @State private var isRevealed = false

  private static let pixelBuckets = [120, 240, 360, 480, 720, 960, 1280, 1920]

  init(
    space: SpaceRef,
    authorDID: DID,
    cid: CID,
    altText: String? = nil,
    aspectRatio: CGFloat? = nil,
    contentMode: ContentMode = .fill,
    cornerRadius: CGFloat = Radius.md.value,
    shouldBlur: Bool = false
  ) {
    self.space = space
    self.authorDID = authorDID
    self.cid = cid
    self.altText = altText
    self.aspectRatio = aspectRatio
    self.contentMode = contentMode
    self.cornerRadius = cornerRadius
    self.shouldBlur = shouldBlur
  }

  /// Convenience initializer extracting Space and CID from ViewImage and CircleSummary.
  init?(
    viewImage: AppBskyEmbedImages.ViewImage,
    circle: CircleSummary,
    authorDID: DID?,
    contentMode: ContentMode = .fill,
    cornerRadius: CGFloat = Radius.md.value,
    shouldBlur: Bool = false
  ) {
    guard let authorDID else { return nil }
    self.space = circle.uri
    self.authorDID = authorDID
    self.altText = viewImage.alt.isEmpty ? nil : viewImage.alt
    self.contentMode = contentMode
    self.cornerRadius = cornerRadius
    self.shouldBlur = shouldBlur

    if let ratio = viewImage.aspectRatio, ratio.height > 0 {
      self.aspectRatio = CGFloat(ratio.width) / CGFloat(ratio.height)
    } else {
      self.aspectRatio = nil
    }

    // Extract CID from thumb or fullsize URI
    let cidString = Self.extractCID(from: viewImage.fullsize.uriString()) ?? Self.extractCID(from: viewImage.thumb.uriString())
    guard let cidString else { return nil }
    guard let cid = try? CID.parse(cidString) else { return nil }
    self.cid = cid
  }

  private var resolvedClipRadius: Radius? {
    cornerRadius > 0 ? Radius.nearest(to: cornerRadius) : nil
  }

  private var isBlurredOverlayVisible: Bool {
    shouldBlur && !isRevealed
  }

  private var canRetryLoad: Bool {
    appState.circleSupportsImages && !isRetired
  }

  var body: some View {
    applyClip(
      ZStack {
        if !appState.circleSupportsImages || isRetired {
          errorPlaceholderView
        } else if let platformImage, renderedAccountDID == appState.userDID {
          imageView(platformImage)
        } else if hasError {
          errorPlaceholderView
        } else {
          loadingView
        }
      }
      .catbirdAnimation(Motion.enter, value: isRevealed)
    )
    .onChange(of: appState.userDID) { _, _ in
      lifecycleGeneration += 1
      platformImage = nil
      renderedAccountDID = nil
      renderedBucket = 0
      hasError = false
      isRevealed = false
    }
    .onChange(of: appState.circleSupportsImages) { _, supported in
      if !supported { lifecycleGeneration += 1; platformImage = nil; renderedBucket = 0 }
    }
    .onReceive(NotificationCenter.default.publisher(for: .circleDeleted)) { notification in
      guard notification.userInfo?["accountDID"] as? String == appState.userDID,
            notification.userInfo?["spaceURI"] as? String == space.uriString() else { return }
      lifecycleGeneration += 1
      isRetired = true
      platformImage = nil
      hasError = true
    }
    .onReceive(NotificationCenter.default.publisher(for: .circleAccountInvalidated)) { notification in
      guard notification.userInfo?["accountDID"] as? String == appState.userDID else { return }
      lifecycleGeneration += 1
      platformImage = nil
      hasError = true
    }
    .onGeometryChange(for: CGSize.self) { proxy in
      proxy.size
    } action: { newSize in
      guard newSize.width > 0, newSize.height > 0 else { return }
      let maxDim = max(newSize.width, newSize.height) * displayScale
      let bucket = Self.bucket(for: maxDim)
      if let current = targetBucket {
        if bucket > current {
          targetBucket = bucket
        }
      } else {
        targetBucket = bucket
      }
    }
    .task(id: "\(appState.userDID)|\(appState.circleSupportsImages)|\(space.description)|\(authorDID.description)|\(cid.description)|\(targetBucket?.description ?? "nil")") {
      guard let targetBucket else { return }
      await loadImage(bucket: targetBucket)
    }
  }
}

extension CircleMediaView {
  @ViewBuilder
  private func applyClip<Content: View>(_ content: Content) -> some View {
    if let radius = resolvedClipRadius {
      content.catbirdClip(radius)
    } else {
      content.clipped()
    }
  }

  @ViewBuilder
  private func imageView(_ img: PlatformImage) -> some View {
    let labelText = altText.map { Text(verbatim: $0) }
      ?? Text("Circle image", comment: "Fallback accessibility label for an image in a private Circle when no alt text was provided.")
    ZStack {
      platformRenderedImage(img)
        .resizable()
        .aspectRatio(aspectRatio, contentMode: contentMode)
        .blur(radius: isBlurredOverlayVisible ? Space.xl : 0)
        .accessibilityLabel(labelText)
        .accessibilityAddTraits(.isImage)

      if isBlurredOverlayVisible {
        blurOverlayView
      }
    }
  }

  private func platformRenderedImage(_ img: PlatformImage) -> Image {
    #if os(iOS)
      Image(uiImage: img)
    #elseif os(macOS)
      Image(nsImage: img)
    #endif
  }

  private var blurOverlayView: some View {
    Button {
      isRevealed = true
    } label: {
      VStack(spacing: Space.xs) {
        Image(systemName: "eye.fill")
          .appFont(AppTextRole.headline)
          .foregroundStyle(catbirdTheme.text(.primary))
          .accessibilityHidden(true)
        Text("Tap to reveal", comment: "Button label over a blurred private Circle image to reveal it.")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
      .catbirdGlass(.regular, in: Radius.md.shape, interactive: true)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      Text("Blurred Circle image", comment: "Accessibility label for a hidden Circle image overlay.")
    )
    .accessibilityHint(
      Text("Double-tap to reveal this image", comment: "Accessibility hint for revealing a blurred Circle image.")
    )
    .accessibilityAction(
      named: Text("Reveal image", comment: "VoiceOver custom action to reveal a blurred Circle image.")
    ) {
      isRevealed = true
    }
  }

  private var loadingView: some View {
    Rectangle()
      .fill(catbirdTheme.surface(.card))
      .catbirdShimmer()
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .accessibilityLabel(
        Text("Loading Circle image", comment: "Accessibility label while an encrypted Circle image is loading.")
      )
  }

  @ViewBuilder
  private var errorPlaceholderView: some View {
    if canRetryLoad {
      Button {
        let bucket = targetBucket ?? 360
        Task {
          await loadImage(bucket: bucket)
        }
      } label: {
        ZStack {
          Rectangle()
            .fill(catbirdTheme.surface(.card))
          VStack(spacing: Space.xs) {
            Image(systemName: "arrow.clockwise")
              .appFont(AppTextRole.title3)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .accessibilityHidden(true)
            Text("Tap to retry", comment: "Caption shown when a private Circle image fails to load and can be retried.")
              .appFont(AppTextRole.caption)
              .foregroundStyle(catbirdTheme.text(.secondary))
          }
          .padding(Space.sm)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text("Image failed to load", comment: "Accessibility label for a failed Circle image placeholder.")
      )
      .accessibilityHint(
        Text(
          "Double-tap to retry loading this image",
          comment: "Accessibility hint for retrying a failed Circle image."
        )
      )
      .accessibilityAction(
        named: Text("Retry image", comment: "VoiceOver custom action to retry loading a failed Circle image.")
      ) {
        let bucket = targetBucket ?? 360
        Task {
          await loadImage(bucket: bucket)
        }
      }
    } else {
      ZStack {
        Rectangle()
          .fill(catbirdTheme.surface(.card))
        Image(systemName: "photo")
          .appFont(AppTextRole.title2)
          .foregroundStyle(catbirdTheme.text(.secondary))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func loadImage(bucket: Int) async {
    guard appState.circleSupportsImages, !isRetired else { return }
    let requestGeneration = lifecycleGeneration
    let accountDID = appState.userDID
    guard platformImage == nil || renderedAccountDID != accountDID || bucket > renderedBucket else { return }
    hasError = false

    do {
      // Encrypted Circles serve ciphertext: decrypt with the key from the
      // opened post, and never try to decode a blob without one.
      var keyRef: CircleMediaKeyRef?
      if space.spaceType == CircleConfiguration.encryptedSpaceType {
        keyRef = await CircleMediaLoader.shared.registeredKey(
          accountDID: accountDID, space: space, authorDID: authorDID, cid: cid
        )
        guard keyRef != nil else { throw CircleMediaError.decryptionFailed }
      }
      let image = try await CircleMediaLoader.shared.image(
        accountDID: accountDID,
        space: space,
        authorDID: authorDID,
        cid: cid,
        targetBucket: bucket,
        service: appState.circleService,
        decryptWith: keyRef
      )
      guard !Task.isCancelled, lifecycleGeneration == requestGeneration, appState.userDID == accountDID else { return }
      self.renderedAccountDID = accountDID
      self.platformImage = image
      self.renderedBucket = bucket
    } catch {
      guard !Task.isCancelled, lifecycleGeneration == requestGeneration, appState.userDID == accountDID else { return }
      if platformImage == nil {
        hasError = true
      }
    }
  }

  static func bucket(for maxPixelDimension: CGFloat) -> Int {
    guard maxPixelDimension > 0 else { return 360 }
    let target = Int(ceil(maxPixelDimension))
    return pixelBuckets.first(where: { $0 >= target }) ?? max(target, 1920)
  }

  private static func extractCID(from uriString: String) -> String? {
    if uriString.hasPrefix("cid:") {
      return String(uriString.dropFirst(4))
    }
    if let url = URL(string: uriString),
       let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      if let cidParam = components.queryItems?.first(where: { $0.name == "cid" })?.value {
        return cidParam
      }
      let lastComponent = url.lastPathComponent
      if lastComponent.hasPrefix("baf") || lastComponent.hasPrefix("zd") {
        return lastComponent
      }
    }
    if uriString.hasPrefix("baf") || uriString.hasPrefix("zd") {
      return uriString
    }
    return nil
  }
}
