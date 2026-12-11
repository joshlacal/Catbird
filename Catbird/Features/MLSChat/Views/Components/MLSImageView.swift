import CatbirdMLSCore
import OSLog
import Petrel
import PetrelCatbird
import SensitiveContentAnalysis
import SwiftUI

private let mlsImageViewLogger = Logger(subsystem: "blue.catbird", category: "MLSImageView")

/// Renders an image embed in an MLS chat message.
/// Handles: placeholder -> download -> decrypt -> cache -> display.
struct MLSImageView: View {
  let imageEmbed: MLSImageEmbed
  let conversationID: String?

  @Environment(AppState.self) private var appState
  @State private var image: PlatformImage?
  @State private var loadState: LoadState = .idle
  @State private var analysisResult: ImageAnalysisResult = .notAvailable
  @State private var isRevealed = false
  @State private var showSensitiveModal = false
  @State private var showFullscreen = false
  @Namespace private var imageTransition
  @Environment(\.mlsChatImageViewerPresenter) private var viewerPresenter
  #if os(iOS)
  @State private var zoomAnchorBox = MLSChatZoomAnchorBox()
  #endif

  /// Whether the user is allowed to reveal sensitive content.
  /// Controlled by whether adult content is enabled in moderation preferences.
  @MainActor
  private var canRevealSensitiveContent: Bool {
    appState.isAdultContentEnabled
  }

  /// Aspect ratio from the embed metadata. Used only for the placeholder —
  /// the loaded image uses its actual decoded dimensions, since metadata is
  /// occasionally wrong (e.g. EXIF rotation not applied at upload time).
  private var metadataAspectRatio: CGFloat {
    ChatMediaAspect.placeholder(width: imageEmbed.width, height: imageEmbed.height)
  }

  /// Maximum image dimensions within the bubble. Bubble width is 280 and
  /// media-only bubbles draw the image edge-to-edge (no padding), so the
  /// image fills the full bubble width.
  private let maxImageWidth: CGFloat = 280
  private let maxImageHeight: CGFloat = 400
  /// Maximum pixel dimension for decoded chat thumbnail bitmaps in memory.
  private let thumbnailMaxPixelSize: CGFloat = 800
  /// Corner radius matches the bubble in `UnifiedMessageBubble` so the image
  /// surface IS the bubble surface (no padding ring).
  private let bubbleCornerRadius: CGFloat = 18
  /// Placeholder dimensions derived from (clamped) metadata.
  private var placeholderSize: CGSize {
    fittedSize(forAspectRatio: metadataAspectRatio)
  }

  /// Display size for a loaded image: the placeholder's size, so the row does
  /// not move when the picture arrives, unless the decoded image contradicts
  /// the metadata's orientation (see `ChatMediaAspect.loaded`).
  private func loadedDisplaySize(for image: PlatformImage) -> CGSize {
    fittedSize(forAspectRatio: ChatMediaAspect.loaded(
      width: imageEmbed.width, height: imageEmbed.height, decoded: image.size))
  }

  /// Fits an aspect ratio inside the (maxImageWidth × maxImageHeight) box,
  /// returning the exact display dimensions (no SwiftUI aspectRatio trickery).
  private func fittedSize(forAspectRatio ratio: CGFloat) -> CGSize {
    let safeRatio = ratio > 0 ? ratio : 1.0
    let widthBound = maxImageWidth
    let heightForWidth = widthBound / safeRatio
    if heightForWidth <= maxImageHeight {
      return CGSize(width: widthBound, height: heightForWidth)
    }
    return CGSize(width: maxImageHeight * safeRatio, height: maxImageHeight)
  }

  enum LoadState {
    case idle
    case loading
    case loaded
    case expired
    case error(String)
  }

  var body: some View {
    Group {
      switch loadState {
      case .idle, .loading:
        placeholder
          .overlay {
            if case .loading = loadState {
              ProgressView()
            }
          }

      case .loaded:
        if let image {
          loadedImageView(image)
        }

      case .expired:
        expiredView

      case .error(let message):
        errorView(message)
      }
    }
    .task { await loadImage() }
  }

  // MARK: - Placeholder

  @ViewBuilder
  private var placeholder: some View {
    let size = placeholderSize
    RoundedRectangle(cornerRadius: bubbleCornerRadius, style: .continuous)
      .fill(.quaternary)
      .frame(width: size.width, height: size.height)
  }

  // MARK: - Loaded Image

  @ViewBuilder
  private func loadedImageView(_ platformImg: PlatformImage) -> some View {
    switch tapCover {
    case .blurred(revealed: false):
      sensitiveBlurView(platformImg)
    case .described(revealed: false):
      sensitiveModalView(platformImg)
    default:
      tappableImage(platformImg)
    }
  }

  /// The decoded image, which opens the full-screen viewer on tap.
  ///
  /// A `Button` rather than a tap gesture: the bubble around it carries its own
  /// tap and double-tap gestures, and a button always takes its tap first. The
  /// message's hold menu still opens from a long press on the image.
  @ViewBuilder
  private func tappableImage(_ platformImg: PlatformImage) -> some View {
    let size = loadedDisplaySize(for: platformImg)
    Button {
      openViewer(platformImg)
    } label: {
      tappableImageContent(platformImg)
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: bubbleCornerRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: bubbleCornerRadius, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(imageAccessibilityLabel)
    .accessibilityHint(Text(
      "Opens the image full screen",
      comment: "Accessibility hint on an image in a chat message."
    ))
    .accessibilityIdentifier("chat.image")
    .matchedTransitionSource(id: imageEmbed.blobId, in: imageTransition) { source in
      source.clipShape(RoundedRectangle(cornerRadius: bubbleCornerRadius, style: .continuous))
    }
    .modifier(MLSImageViewerFallbackPresentation(
      isPresented: $showFullscreen,
      thumbnail: platformImg,
      imageEmbed: imageEmbed,
      userDID: appState.userDID,
      conversationID: conversationID,
      transition: imageTransition
    ))
  }

  private var imageAccessibilityLabel: Text {
    if let alt = imageEmbed.altText, !alt.isEmpty {
      return Text(verbatim: alt)
    }
    return Text("Image", comment: "Accessibility label for an image in a chat message that has no alt text.")
  }

  @ViewBuilder
  private func tappableImageContent(_ platformImg: PlatformImage) -> some View {
    #if os(iOS)
    if viewerPresenter != nil {
      MLSChatZoomAnchorImageView(
        image: platformImg,
        blobId: imageEmbed.blobId,
        anchorBox: zoomAnchorBox
      )
    } else {
      platformSwiftUIImage(platformImg)
        .resizable()
        .scaledToFill()
    }
    #else
    platformSwiftUIImage(platformImg)
      .resizable()
      .scaledToFill()
    #endif
  }

  /// Hands the image to the transcript's presenter when there is one, and
  /// otherwise presents the viewer from this view.
  private func openViewer(_ platformImg: PlatformImage) {
    guard MLSChatImageTapPolicy.opensViewer(display: tapDisplay, cover: tapCover) else { return }
    if let viewerPresenter {
      #if os(iOS)
      let zoomSource = zoomAnchorBox.makeZoomSource(expectedBlobId: imageEmbed.blobId)
      viewerPresenter(MLSChatImageViewerRequest(
        thumbnail: platformImg,
        imageEmbed: imageEmbed,
        conversationID: conversationID,
        zoomSource: zoomSource
      ))
      #else
      viewerPresenter(MLSChatImageViewerRequest(
        thumbnail: platformImg,
        imageEmbed: imageEmbed,
        conversationID: conversationID
      ))
      #endif
    } else {
      showFullscreen = true
    }
  }

  private var tapDisplay: MLSChatImageTapPolicy.Display {
    switch loadState {
    case .idle, .loading:
      return .placeholder
    case .loaded:
      return image == nil ? .placeholder : .loaded
    case .expired:
      return .expired
    case .error:
      return .failed
    }
  }

  private var tapCover: MLSChatImageTapPolicy.Cover {
    switch analysisResult {
    case .sensitive(let policy):
      return policy == .simpleInterventions
        ? .blurred(revealed: isRevealed)
        : .described(revealed: isRevealed)
    default:
      return .none
    }
  }

  // MARK: - Platform Image Helper

  private func platformSwiftUIImage(_ img: PlatformImage) -> Image {
    #if os(iOS)
    Image(uiImage: img)
    #else
    Image(nsImage: img)
    #endif
  }

  // MARK: - Sensitive Content (Simple Interventions)

  /// The blurred image with its Show button. Once shown, the image is the
  /// ordinary tappable image.
  @ViewBuilder
  private func sensitiveBlurView(_ platformImg: PlatformImage) -> some View {
    let size = loadedDisplaySize(for: platformImg)
    ZStack {
      platformSwiftUIImage(platformImg)
        .resizable()
        .scaledToFill()
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: bubbleCornerRadius, style: .continuous))
        .blur(radius: 30)

      VStack(spacing: 8) {
        Image(systemName: "eye.slash.fill")
          .appFont(AppTextRole.title2)
        Text("This may contain sensitive content")
          .appFont(AppTextRole.caption)
        if canRevealSensitiveContent {
          Button("Show") {
            withAnimation { isRevealed = true }
          }
          .buttonStyle(.catbird(.primary, size: .sm))
        }
      }
      .foregroundStyle(.white)
    }
    .contentShape(RoundedRectangle(cornerRadius: bubbleCornerRadius, style: .continuous))
  }

  // MARK: - Sensitive Content (Descriptive Interventions)

  @ViewBuilder
  private func sensitiveModalView(_ platformImg: PlatformImage) -> some View {
    let size = loadedDisplaySize(for: platformImg)
    Button {
      showSensitiveModal = true
    } label: {
      VStack(spacing: 8) {
        Image(systemName: "eye.slash.fill")
          .appFont(AppTextRole.title2)
        Text("This image may not be appropriate")
          .appFont(AppTextRole.caption)
        Text("Tap to learn more")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(.secondary)
      }
      .frame(width: size.width, height: size.height)
      .background(.quaternary, in: RoundedRectangle(cornerRadius: bubbleCornerRadius, style: .continuous))
    }
    .sheet(isPresented: $showSensitiveModal) {
      SensitiveContentModalView(
        image: platformImg,
        canReveal: canRevealSensitiveContent,
        onReveal: { isRevealed = true; showSensitiveModal = false },
        onDismiss: { showSensitiveModal = false }
      )
    }
  }

  // MARK: - Expired

  @ViewBuilder
  private var expiredView: some View {
    let size = placeholderSize
    VStack(spacing: 4) {
      Image(systemName: "photo.badge.exclamationmark")
        .appFont(AppTextRole.title2)
        .foregroundStyle(.secondary)
      Text("Image no longer available")
        .appFont(AppTextRole.caption)
        .foregroundStyle(.secondary)
      if let alt = imageEmbed.altText {
        Text(alt)
          .appFont(AppTextRole.caption2)
          .foregroundStyle(.tertiary)
      }
    }
    .frame(width: size.width, height: size.height)
    .background(.quaternary, in: RoundedRectangle(cornerRadius: bubbleCornerRadius, style: .continuous))
  }

  // MARK: - Error

  @ViewBuilder
  private func errorView(_ message: String) -> some View {
    let size = placeholderSize
    Button {
      Task { await loadImage() }
    } label: {
      VStack(spacing: 4) {
        Image(systemName: "exclamationmark.triangle")
          .appFont(AppTextRole.title2)
          .foregroundStyle(.secondary)
        Text(message)
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
        Text("Tap to retry")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(.tertiary)
      }
      .frame(width: size.width, height: size.height)
      .background(.quaternary, in: RoundedRectangle(cornerRadius: bubbleCornerRadius, style: .continuous))
    }
    .buttonStyle(.plain)
  }

  // MARK: - Diagnostics

  /// Logs metadata-vs-actual dimensions for an image. If the aspect ratios
  /// disagree the bubble will mis-size — that's the empty-space-below symptom.
  private func logImageDimensions(decoded: PlatformImage, source: String, payloadBytes: Int? = nil) {
    let metaW = imageEmbed.width
    let metaH = imageEmbed.height
    let metaRatio = CGFloat(max(metaW, 1)) / CGFloat(max(metaH, 1))

    let actualPointW = decoded.size.width
    let actualPointH = decoded.size.height
    let scale = decoded.imageScale
    let actualPixelW = actualPointW * scale
    let actualPixelH = actualPointH * scale
    let actualRatio = actualPointW / max(actualPointH, 1)

    let placeholder = placeholderSize
    let display = loadedDisplaySize(for: decoded)

    let mismatched = abs(metaRatio - actualRatio) > 0.05
    let bytesNote = payloadBytes.map { " bytes=\($0)" } ?? ""

    let message =
      "blob=\(imageEmbed.blobId) src=\(source)\(bytesNote) " +
      "meta=\(metaW)x\(metaH) ratio=\(String(format: "%.3f", metaRatio)) " +
      "actual=\(Int(actualPixelW))x\(Int(actualPixelH))px (\(Int(actualPointW))x\(Int(actualPointH))pt @\(scale)x) " +
      "ratio=\(String(format: "%.3f", actualRatio)) " +
      "placeholder=\(Int(placeholder.width))x\(Int(placeholder.height)) " +
      "display=\(Int(display.width))x\(Int(display.height)) " +
      "contentType=\(imageEmbed.contentType)"

    if mismatched {
      mlsImageViewLogger.warning("ASPECT MISMATCH \(message, privacy: .public)")
    } else {
      mlsImageViewLogger.debug("\(message, privacy: .public)")
    }
  }

  // MARK: - Loading

  private func loadImage() async {
    let userDID = appState.userDID
    // Check thumbnail cache first (partitioned by user DID)
    if let cached = await MLSImageCache.shared.getThumbnail(
      blobId: imageEmbed.blobId,
      userDID: userDID,
      maxPixelSize: thumbnailMaxPixelSize
    ) {
      image = cached
      logImageDimensions(decoded: cached, source: "cache-thumbnail")
      // Run SCA on cached image too (respects app-level toggle and uses memoized verdict)
      #if os(iOS)
      let cgImage = cached.cgImage
      #else
      let cgImage = cached.cgImage(forProposedRect: nil, context: nil, hints: nil)
      #endif
      if appState.appSettings.sensitiveContentScanningEnabled, let cgImage {
        analysisResult = await ImageContentAnalyzer.shared.analyze(
          cgImage,
          accountDID: userDID,
          blobId: imageEmbed.blobId
        )
      }
      loadState = .loaded
      return
    }

    loadState = .loading

    do {
      let cacheRevision = await MLSImageCache.shared.revision(for: userDID)
      let fetchResult = try await MLSSpaceBlobLocator.fetchEncryptedBlob(
        blobId: imageEmbed.blobId,
        using: appState.client,
        actorDeviceId: appState.resolvedMLSDeviceID(),
        coordinator: appState.mlsCoordinator,
        conversationID: conversationID,
        environment: MLSSpaceBlobLocator.mlsEnvironment(for: userDID)
      )
      guard !Task.isCancelled else { return }

      guard (200...299).contains(fetchResult.responseCode), let ciphertext = fetchResult.data else {
        mlsImageViewLogger.error(
          "Encrypted image fetch returned HTTP \(fetchResult.responseCode) for blob=\(imageEmbed.blobId, privacy: .private)"
        )
        if fetchResult.responseCode == 404 {
          loadState = .expired
        } else {
          loadState = .error(String(localized: "Could not load image"))
        }
        return
      }

      // Decrypt off @MainActor
      let plaintext = try await BlobCrypto.decryptAsync(
        ciphertext: ciphertext,
        key: imageEmbed.key,
        iv: imageEmbed.iv,
        expectedSHA256: imageEmbed.sha256
      )

      // Write original decrypted bytes to disk cache
      guard !Task.isCancelled else { return }
      let cacheAcceptedImage = await MLSImageCache.shared.put(
        blobId: imageEmbed.blobId,
        userDID: userDID,
        imageData: plaintext,
        expectedRevision: cacheRevision
      )
      guard !Task.isCancelled else { return }
      guard cacheAcceptedImage else {
        // A purge invalidated this load. Retry must fetch with a fresh revision.
        loadState = .error(String(localized: "Could not load image"))
        return
      }

      // Decode and retain downsampled thumbnail
      guard let thumbnail = await MLSImageCache.shared.getThumbnail(
        blobId: imageEmbed.blobId,
        userDID: userDID,
        maxPixelSize: thumbnailMaxPixelSize,
        knownData: plaintext,
        expectedRevision: cacheRevision
      ) else {
        loadState = .error(String(localized: "Invalid image data", comment: "Error when a decrypted image attachment cannot be decoded"))
        return
      }

      logImageDimensions(decoded: thumbnail, source: "network-thumbnail", payloadBytes: plaintext.count)

      // SensitiveContentAnalysis check (respects app-level toggle and uses memoized verdict)
      #if os(iOS)
      if appState.appSettings.sensitiveContentScanningEnabled, let cgImage = thumbnail.cgImage {
        analysisResult = await ImageContentAnalyzer.shared.analyze(
          cgImage,
          accountDID: userDID,
          blobId: imageEmbed.blobId
        )
      }
      #else
      if appState.appSettings.sensitiveContentScanningEnabled,
         let cgImage = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil) {
        analysisResult = await ImageContentAnalyzer.shared.analyze(
          cgImage,
          accountDID: userDID,
          blobId: imageEmbed.blobId
        )
      }
      #endif

      image = thumbnail
      loadState = .loaded
    } catch is CancellationError {
      return
    } catch is BlobCryptoError {
      mlsImageViewLogger.error("Encrypted image decrypt/hash verification failed for blob=\(imageEmbed.blobId, privacy: .private)")
      loadState = .error(String(localized: "Image could not be verified", comment: "Error when an encrypted image attachment fails cryptographic verification"))
    } catch MLSSpaceBlobLocatorError.cidMismatch {
      mlsImageViewLogger.error("Encrypted image CID verification failed for blob=\(imageEmbed.blobId, privacy: .private)")
      loadState = .error(String(localized: "Image could not be verified", comment: "Error when an encrypted image attachment fails cryptographic verification"))
    } catch {
      guard !Task.isCancelled else { return }
      mlsImageViewLogger.error("Encrypted image load failed: \(error.localizedDescription, privacy: .public)")
      loadState = .error(String(localized: "Could not load image"))
    }
  }
}

#if os(iOS)
@MainActor
private final class MLSChatZoomAnchorBox {
  weak var imageView: MLSChatTaggedZoomImageView?

  func makeZoomSource(expectedBlobId: String) -> NativeRowMediaZoomSource {
    NativeRowMediaZoomSource { [weak self] _ in
      guard let view = self?.imageView, view.blobId == expectedBlobId else { return nil }
      return view
    }
  }
}

private final class MLSChatTaggedZoomImageView: UIImageView {
  var blobId: String = ""
}

private struct MLSChatZoomAnchorImageView: UIViewRepresentable {
  let image: UIImage
  let blobId: String
  let anchorBox: MLSChatZoomAnchorBox

  func makeUIView(context: Context) -> MLSChatTaggedZoomImageView {
    let view = MLSChatTaggedZoomImageView()
    view.contentMode = .scaleAspectFill
    view.clipsToBounds = true
    view.isUserInteractionEnabled = false
    view.applyCatbirdCornerRadius(.lg)
    view.blobId = blobId
    view.image = image
    anchorBox.imageView = view
    return view
  }

  func updateUIView(_ uiView: MLSChatTaggedZoomImageView, context: Context) {
    if uiView.image !== image {
      uiView.image = image
    }
    if uiView.blobId != blobId {
      uiView.blobId = blobId
    }
    anchorBox.imageView = uiView
  }
}
#endif

// MARK: - Fallback Presentation

/// Presents the viewer from the image view itself, for hosts that do not set
/// `mlsChatImageViewerPresenter`.
private struct MLSImageViewerFallbackPresentation: ViewModifier {
  @Binding var isPresented: Bool
  let thumbnail: PlatformImage
  let imageEmbed: MLSImageEmbed
  let userDID: String
  let conversationID: String?
  let transition: Namespace.ID

  func body(content: Content) -> some View {
    #if os(iOS)
    content.fullScreenCover(isPresented: $isPresented) {
      viewer
        .navigationTransition(.zoom(sourceID: imageEmbed.blobId, in: transition))
    }
    #else
    content.sheet(isPresented: $isPresented) {
      viewer
    }
    #endif
  }

  private var viewer: MLSFullscreenImageView {
    MLSFullscreenImageView(
      thumbnail: thumbnail,
      imageEmbed: imageEmbed,
      userDID: userDID,
      conversationID: conversationID
    )
  }
}
