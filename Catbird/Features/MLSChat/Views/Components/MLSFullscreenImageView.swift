import SwiftUI
import CatbirdMLSCore
import Petrel
import PetrelCatbird

#if os(iOS)
import VisionKit
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Fullscreen image viewer for MLS chat images.
/// Reuses ZoomableImageViewController from ViewImageGridView for consistent zoom behavior.
/// Starts with thumbnail for instant presentation, then asynchronously decodes
/// full-resolution original from disk cache or network so zoom, Live Text, and sharing
/// retain full quality.
struct MLSFullscreenImageView: View {
  let thumbnail: PlatformImage
  let imageEmbed: MLSImageEmbed?
  let userDID: String
  let conversationID: String?
  let altText: String?
  /// Closes the viewer when a UIKit controller presented it. Without it the
  /// viewer closes through SwiftUI's dismiss action.
  let onClose: (() -> Void)?

  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @State private var fullImage: PlatformImage?
  @State private var showControls = true
  @State private var isAltTextExpanded = false
  @State private var liveTextEnabled = false
  #if os(iOS)
  @State private var liveTextSupported = ImageAnalyzer.isSupported
  #else
  @State private var liveTextSupported = false
  #endif

  init(
    thumbnail: PlatformImage,
    imageEmbed: MLSImageEmbed? = nil,
    userDID: String = "",
    conversationID: String? = nil,
    altText: String? = nil,
    onClose: (() -> Void)? = nil
  ) {
    self.thumbnail = thumbnail
    self.imageEmbed = imageEmbed
    self.userDID = userDID
    self.conversationID = conversationID
    self.altText = altText ?? imageEmbed?.altText
    self.onClose = onClose
  }

  private var displayImage: PlatformImage {
    fullImage ?? thumbnail
  }

  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()

      #if os(iOS)
      MLSZoomableUIImageWrapper(
        uiImage: displayImage,
        altText: altText,
        liveTextEnabled: $liveTextEnabled,
        liveTextSupported: liveTextSupported
      )
      .ignoresSafeArea()
      .onTapGesture {
        withAnimation { showControls.toggle() }
      }
      #else
      Image(nsImage: displayImage)
        .resizable()
        .aspectRatio(contentMode: .fit)
        .onTapGesture {
          withAnimation { showControls.toggle() }
        }
      #endif

      if showControls {
        controlsOverlay
      }
    }
    #if os(iOS)
    .statusBarHidden(!showControls)
    #endif
    .accessibilityAction(.escape) { close() }
    .task {
      await loadFullResolutionImage()
    }
  }

  // MARK: - Full Resolution Loading

  private func loadFullResolutionImage() async {
    guard let imageEmbed else { return }
    let effectiveDID = userDID.isEmpty ? appState.userDID : userDID

    // 1. Check disk cache first for full-resolution original, decoded off @MainActor
    if let originalData = await MLSImageCache.shared.getOriginalData(blobId: imageEmbed.blobId, userDID: effectiveDID),
       let decoded = await MLSImageCache.shared.decodeFullResolution(from: originalData) {
      guard !Task.isCancelled else { return }
      fullImage = decoded.makePlatformImage()
      return
    }

    // 2. On disk miss, download and decrypt via Space-credentialed read relay (I14, D1)
    do {
      let cacheRevision = await MLSImageCache.shared.revision(for: effectiveDID)
      let fetchResult = try await MLSSpaceBlobLocator.fetchEncryptedBlob(
        blobId: imageEmbed.blobId,
        using: appState.client,
        actorDeviceId: appState.resolvedMLSDeviceID(),
        coordinator: appState.mlsCoordinator,
        conversationID: conversationID,
        environment: MLSSpaceBlobLocator.mlsEnvironment(for: effectiveDID)
      )
      guard !Task.isCancelled else { return }

      guard (200...299).contains(fetchResult.responseCode), let ciphertext = fetchResult.data else {
        return
      }

      let plaintext = try await BlobCrypto.decryptAsync(
        ciphertext: ciphertext,
        key: imageEmbed.key,
        iv: imageEmbed.iv,
        expectedSHA256: imageEmbed.sha256
      )

      guard !Task.isCancelled else { return }
      guard await MLSImageCache.shared.put(
        blobId: imageEmbed.blobId,
        userDID: effectiveDID,
        imageData: plaintext,
        expectedRevision: cacheRevision
      ) else { return }

      guard !Task.isCancelled else { return }
      if let decodedOriginal = await MLSImageCache.shared.decodeFullResolution(from: plaintext) {
        guard !Task.isCancelled else { return }
        fullImage = decodedOriginal.makePlatformImage()
      }
    } catch {
      // Retain thumbnail display on download/decrypt failure
    }
  }

  // MARK: - Controls

  @ViewBuilder
  private var controlsOverlay: some View {
    VStack {
      // Top bar
      HStack(spacing: Space.xs) {
        Spacer()

        if liveTextSupported {
          CatbirdIconButton(
            systemImage: liveTextEnabled ? "text.viewfinder.fill" : "text.viewfinder",
            label: "Toggle Live Text",
            size: .md,
            style: .glass
          ) {
            self.liveTextEnabled.toggle()
          }
        }

        CatbirdIconButton(
          systemImage: "square.and.arrow.up",
          label: "Share image",
          size: .md,
          style: .glass
        ) {
          self.shareImage()
        }

        CatbirdIconButton(
          systemImage: "xmark",
          label: "Close image viewer",
          size: .md,
          style: .glass
        ) {
          self.close()
        }
      }
      .catbirdForcedDarkTheme()
      .padding(.horizontal, Space.sm)
      .background(
        LinearGradient(
          colors: [.black.opacity(0.5), .clear],
          startPoint: .top,
          endPoint: .bottom
        )
        .ignoresSafeArea(edges: .top)
      )

      Spacer()

      // Alt text at bottom
      if let alt = altText, !alt.isEmpty {
        ExpandableAltTextCaption(
          text: alt,
          isExpanded: $isAltTextExpanded,
          alignment: .leading
        )
        .padding(.bottom, 16)
      }
    }
  }

  private func close() {
    if let onClose {
      onClose()
    } else {
      dismiss()
    }
  }

  // MARK: - Share

  private func shareImage() {
    let imageToShare = displayImage
    #if os(iOS)
    guard let imageData = imageToShare.jpegData(compressionQuality: 0.95) else { return }

    let tempURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("\(UUID().uuidString).jpg")

    do {
      try imageData.write(to: tempURL)

      guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
            let window = windowScene.windows.first(where: { $0.isKeyWindow }),
            let rootVC = window.rootViewController?.topmostPresentedViewController()
      else { return }

      let activityVC = UIActivityViewController(
        activityItems: [tempURL],
        applicationActivities: nil
      )

      if let popover = activityVC.popoverPresentationController {
        popover.sourceView = rootVC.view
        popover.sourceRect = CGRect(
          x: rootVC.view.bounds.midX,
          y: rootVC.view.bounds.midY,
          width: 0, height: 0
        )
        popover.permittedArrowDirections = []
      }

      rootVC.present(activityVC, animated: true)

      DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
        try? FileManager.default.removeItem(at: tempURL)
      }
    } catch {}
    #else
    guard let imageData = imageToShare.jpegImageData(compressionQuality: 0.95) else { return }

    let tempURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("\(UUID().uuidString).jpg")

    do {
      try imageData.write(to: tempURL)
      NSWorkspace.shared.activateFileViewerSelecting([tempURL])
    } catch {}
    #endif
  }
}

#if os(iOS)
extension ZoomableImageViewController {
  /// Updates the displayed image with full-resolution original, preserving zoom/scroll position
  /// and re-running Live Text analysis if supported.
  @MainActor
  func updateImage(_ newImage: UIImage) {
    loadViewIfNeeded()
    guard let scrollView = view.subviews.compactMap({ $0 as? UIScrollView }).first,
          let imageView = scrollView.subviews.compactMap({ $0 as? UIImageView }).first else {
      return
    }

    // Avoid re-running work for the same decoded image.
    if let current = imageView.image {
      if current === newImage { return }
      if current.size == newImage.size,
         let currentCG = current.cgImage,
         let newCG = newImage.cgImage,
         currentCG === newCG {
        return
      }
    }

    let currentZoomScale = scrollView.zoomScale
    let currentContentOffset = scrollView.contentOffset

    let hadPlaceholder = imageView.image != nil
    if hadPlaceholder {
      UIView.transition(
        with: imageView,
        duration: 0.2,
        options: [.transitionCrossDissolve, .allowUserInteraction],
        animations: {
          imageView.image = newImage
        },
        completion: { _ in
          scrollView.zoomScale = currentZoomScale
          scrollView.contentOffset = currentContentOffset
        }
      )
    } else {
      imageView.image = newImage
    }

    scrollView.zoomScale = currentZoomScale
    scrollView.contentOffset = currentContentOffset

    // Trigger Live Text analysis if interaction exists
    if let interaction = imageView.interactions.compactMap({ $0 as? ImageAnalysisInteraction }).first {
      Task {
        do {
          let analyzer = ImageAnalyzer()
          let configuration = ImageAnalyzer.Configuration([.text, .machineReadableCode])
          let analysis = try await analyzer.analyze(newImage, configuration: configuration)
          await MainActor.run {
            interaction.analysis = analysis
          }
        } catch {
          print("Failed to analyze image: \(error)")
        }
      }
    }
  }
}

private struct MLSZoomableUIImageWrapper: UIViewControllerRepresentable {
  let uiImage: UIImage
  let altText: String?
  @Binding var liveTextEnabled: Bool
  var liveTextSupported: Bool

  func makeUIViewController(context: Context) -> ZoomableImageViewController {
    ZoomableImageViewController(
      uiImage: uiImage,
      altText: altText,
      liveTextSupported: liveTextSupported,
      disablePanAtMinimumZoom: true
    )
  }

  func updateUIViewController(_ uiViewController: ZoomableImageViewController, context: Context) {
    uiViewController.updateImage(uiImage)
    uiViewController.updateLiveText(enabled: liveTextEnabled)
  }
}
#endif
