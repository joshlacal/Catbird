//
//  ViewImagesGridView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 6/30/24.
//

import Nuke
import NukeUI
import Petrel
import SwiftUI
import OSLog
#if os(iOS)
import VisionKit
import UIKit
import LazyPager
#elseif os(macOS)
import AppKit
#endif

// MARK: - Logging Setup
// private let logger = Logger(subsystem: "blue.catbird", category: "ViewImageGridView")

// MARK: - ViewImageGridView Implementation
struct ViewImageGridView: View {
  let viewImages: [AppBskyEmbedImages.ViewImage]
  let shouldBlur: Bool
  @State private var isBlurred: Bool
  @Environment(AppState.self) private var appState
  @Environment(\.embedCornerRadius) private var embedCornerRadius
  @State private var altTextPreviewImage: AppBskyEmbedImages.ViewImage?
  @State private var selectedImage: AppBskyEmbedImages.ViewImage? {
    didSet {
//      logger.debug("🖼️ selectedImage changed: was \(String(describing: oldValue?.id)), now \(String(describing: selectedImage?.id))")
    }
  }
  @State private var currentIndex: Int = 0 {
    didSet {
      if selectedImage != nil {
        activeTransitionID = transitionID(forIndex: currentIndex)
      }
    }
  }
  @Namespace private var imageTransition
  
  @State private var activeTransitionID: String?
  @State private var lastViewedIndex: Int = 0

  private func transitionID(forIndex index: Int) -> String {
    guard viewImages.indices.contains(index) else { return "" }
    return "\(index)-\(viewImages[index].id)"
  }

  init(viewImages: [AppBskyEmbedImages.ViewImage], shouldBlur: Bool) {
    self.viewImages = viewImages
    self.shouldBlur = shouldBlur
    self._isBlurred = State(initialValue: shouldBlur)
//    logger.debug("⚙️ ViewImageGridView initialized with \(viewImages.count) images")
//    for (index, image) in viewImages.enumerated() {
//      logger.debug("   Image \(index): ID=\(image.id)")
//    }
  }

  /// The rendered grid ratio, also used by moderation covers before images load.
  static func layoutAspectRatio(for images: [AppBskyEmbedImages.ViewImage]) -> CGFloat {
    guard images.count == 1, let image = images.first else { return 1.667 }
    let rawRatio: CGFloat = image.aspectRatio.flatMap { ratio -> CGFloat? in
      guard ratio.width > 0, ratio.height > 0 else { return nil }
      return CGFloat(ratio.width) / CGFloat(ratio.height)
    } ?? (16 / 9)
    // Tall images center-crop to 3:4 so a single post cannot fill the screen.
    return max(rawRatio, 0.75)
  }

  var body: some View {
    VStack(spacing: 0) {  // Use VStack with zero spacing to better control dimensions
      if viewImages.count == 1 {
        singleImageLayout(viewImages[0])
      } else {
        GeometryReader { geometry in
          Group {
            switch viewImages.count {
            case 2:
              twoImageLayout(geometry: geometry)
            case 3:
              threeImageLayout(geometry: geometry)
            case 4:
              fourImageLayout(geometry: geometry)
            default:
              EmptyView()
            }
          }
        }
        // Force a max height for multi-image layouts to prevent large layout jumps
        .aspectRatio(Self.layoutAspectRatio(for: viewImages), contentMode: .fit)
        .catbirdClip(embedCornerRadius)
      }
    }
    // Use fixed sizing to prevent layout jumps
    .fixedSize(horizontal: false, vertical: true)
#if os(iOS)
    .fullScreenCover(item: $selectedImage) { initialImage in
      NavigationStack {
        EnhancedImageViewer(
          images: viewImages,
          initialImageId: initialImage.id,
          // Create a proper binding to ensure we track index changes
          currentIndex: Binding(
            get: {
//              logger.debug("🔍 EnhancedImageViewer currentIndex getter - returning: \(currentIndex)")
              return currentIndex
            },
            set: { newIndex in
              currentIndex = newIndex
              lastViewedIndex = newIndex
              activeTransitionID = transitionID(forIndex: newIndex)
            }
          ),
          isPresented: .init(
            get: {
              let isPresented = selectedImage != nil
              return isPresented
            },
            set: { newValue in
              if !newValue {
                activeTransitionID = transitionID(forIndex: lastViewedIndex)
                DispatchQueue.main.async {
                  selectedImage = nil
                }
              }
            }
          ),
          namespace: imageTransition
        )
      }
      .ignoresSafeArea()
#if os(iOS)
      .navigationTransition(.zoom(sourceID: activeTransitionID ?? transitionID(forIndex: currentIndex), in: imageTransition))
#endif
      .onAppear {
        activeTransitionID = transitionID(forIndex: currentIndex)
      }
      .onDisappear {
//        logger.debug("🔚 fullScreenCover disappeared. Final transition ID: \(String(describing: activeTransitionID)), lastViewedIndex: \(lastViewedIndex)")
      }
    }
#elseif os(macOS)
    .sheet(item: $selectedImage) { initialImage in
      NavigationStack {
        EnhancedImageViewer(
          images: viewImages,
          initialImageId: initialImage.id,
          // Create a proper binding to ensure we track index changes
          currentIndex: Binding(
            get: {
              return currentIndex
            },
            set: { newIndex in
              currentIndex = newIndex
              lastViewedIndex = newIndex
              // Store the ID of the current image for transitions
              activeTransitionID = transitionID(forIndex: newIndex)
            }
          ),
          isPresented: .init(
            get: {
              let isPresented = selectedImage != nil
              return isPresented
            },
            set: { newValue in
              if !newValue {
                // Remember the current transition ID before dismissal
                activeTransitionID = transitionID(forIndex: lastViewedIndex)
                
                // Delay the dismissal slightly to ensure the transition ID is properly set
                DispatchQueue.main.async {
                  selectedImage = nil
                }
              }
            }
          ),
          namespace: imageTransition
        )
      }
      .onAppear {
        activeTransitionID = transitionID(forIndex: currentIndex)
      }
    }
#endif
    .deferredPresentations(when: altTextPreviewImage != nil) { anchor in
      anchor.popover(item: $altTextPreviewImage) { image in
        AltTextPreviewView(altText: image.alt)
      }
    }
  }

  @ViewBuilder
  private func altBadge(for image: AppBskyEmbedImages.ViewImage) -> some View {
    if !image.alt.isEmpty {
      let isLarge = appState.appSettings.largerAltTextBadges
      Button {
        altTextPreviewImage = image
      } label: {
        MediaBadgeLabel(
          text: String(localized: "ALT", comment: "Short badge on an image indicating an alt-text description is available"),
          isLarge: isLarge
        )
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Alt text available")
      .accessibilityHint("Double tap to view description")
    }
  }

  /// Opens the fullscreen viewer on `viewImage` at `index`, as a tap does.
  private func openViewer(for viewImage: AppBskyEmbedImages.ViewImage, index: Int) {
    currentIndex = index
    lastViewedIndex = index
    selectedImage = viewImage
    activeTransitionID = transitionID(forIndex: index)
  }

  @ViewBuilder
  private func imageView(
    for viewImage: AppBskyEmbedImages.ViewImage, index: Int, width: CGFloat, height: CGFloat
  ) -> some View {
    let sourceID = transitionID(forIndex: index)
    let safeWidth = max(1, width)
    let safeHeight = max(1, height)

    ZStack {
      Rectangle()
        .fill(Color.gray.opacity(0.1))
        .frame(width: safeWidth, height: safeHeight)

      let thumbURL = URL(string: viewImage.thumb.uriString()) ?? URL(string: "about:blank")!
      let request = ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: CGSize(width: safeWidth, height: safeHeight))

      if let cached = ImageLoadingManager.cachedImage(for: request) {
        Image(platformImage: cached)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .frame(width: safeWidth, height: safeHeight)
          .clipped()
          .modifier(StrongBlurOverlayModifier(isBlurred: isBlurred, cornerRadius: nil))
          .contentShape(Rectangle())
          .matchedTransitionSource(id: sourceID, in: imageTransition)
      } else {
        LazyImage(request: request) { state in
          if let image = state.image {
            image
              .resizable()
              .aspectRatio(contentMode: .fill)
              .frame(width: safeWidth, height: safeHeight)
              .clipped()
              .modifier(StrongBlurOverlayModifier(isBlurred: isBlurred, cornerRadius: nil))
              .contentShape(Rectangle())
              .matchedTransitionSource(id: sourceID, in: imageTransition)
          } else if state.error != nil {
            Image(systemName: "photo")
              .aspectRatio(contentMode: .fit)
              .frame(width: safeWidth * 0.3, height: safeHeight * 0.3)
              .foregroundStyle(.secondary)
          }
        }
        .pipeline(ImageLoadingManager.shared.pipeline)
      }
    }
    .frame(width: safeWidth, height: safeHeight)
    .overlay(alignment: .bottomTrailing) {
      if !isBlurred {
        altBadge(for: viewImage)
          .padding(Space.xs)
      }
    }
    .imagePreviewContextMenu(viewImage, isEnabled: !isBlurred) {
      openViewer(for: viewImage, index: index)
    }
    .onTapGesture {
      if shouldBlur {
        isBlurred.toggle()
      } else {
        openViewer(for: viewImage, index: index)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel(for: viewImage, index: index))
    .accessibilityAddTraits([.isImage, .isButton])
    .accessibilityHint(imageAccessibilityHint)
  }

  private var imageAccessibilityHint: String {
    guard shouldBlur else {
      return String(localized: "Opens image viewer", comment: "Accessibility hint for tapping an image in a post")
    }
    return isBlurred
      ? String(localized: "Shows the hidden image", comment: "Accessibility hint when tapping a blurred image")
      : String(localized: "Hides the image", comment: "Accessibility hint when tapping a revealed sensitive image")
  }

  /// The author's alt text when there is one, otherwise the image's position.
  private func accessibilityLabel(for viewImage: AppBskyEmbedImages.ViewImage, index: Int) -> String {
    let position = index + 1
    let count = viewImages.count
    if isBlurred {
      return String(
        localized: "Hidden image, Image \(position) of \(count)",
        comment: "Accessibility label for a blurred image — first variable is current image number, second is total images"
      )
    }
    let alt = viewImage.alt.trimmingCharacters(in: .whitespacesAndNewlines)
    if alt.isEmpty {
      return String(
        localized: "Image \(position) of \(count)",
        comment: "Fallback accessibility label for an image without alt text — first variable is current image number, second is total images"
      )
    }
    return alt
  }

  @ViewBuilder
  private func singleImageLayout(_ viewImage: AppBskyEmbedImages.ViewImage) -> some View {
    let aspectRatio = Self.layoutAspectRatio(for: [viewImage])
    let sourceID = transitionID(forIndex: 0)

    GeometryReader { geometry in
      let safeWidth = max(1, geometry.size.width)
      let height = max(1, safeWidth / aspectRatio)

      ZStack {
        embedCornerRadius.shape
          .fill(Color.gray.opacity(0.1))
          .frame(maxWidth: .infinity)
          .frame(height: height)

        let thumbURL = URL(string: viewImage.thumb.uriString()) ?? URL(string: "about:blank")!
        let request = ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: CGSize(width: safeWidth, height: height))

        if let cached = ImageLoadingManager.cachedImage(for: request) {
          Image(platformImage: cached)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .catbirdClip(embedCornerRadius)
            .modifier(StrongBlurOverlayModifier(isBlurred: isBlurred, cornerRadius: embedCornerRadius))
            .contentShape(Rectangle())
            .matchedTransitionSource(id: sourceID, in: imageTransition) { source in
              source
                .clipShape(embedCornerRadius.shape)
            }
        } else {
          LazyImage(request: request) { state in
            if let image = state.image {
              image
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .catbirdClip(embedCornerRadius)
                .modifier(StrongBlurOverlayModifier(isBlurred: isBlurred, cornerRadius: embedCornerRadius))
                .contentShape(Rectangle())
                .matchedTransitionSource(id: sourceID, in: imageTransition) { source in
                  source
                    .clipShape(embedCornerRadius.shape)
                }
            } else if state.error != nil {
              Image(systemName: "photo")
                .aspectRatio(contentMode: .fit)
                .frame(width: safeWidth * 0.3, height: height * 0.3)
                .foregroundStyle(.secondary)
            }
          }
          .pipeline(ImageLoadingManager.shared.pipeline)
        }
      }
      .frame(maxWidth: .infinity)
      .frame(height: height)
      .overlay(alignment: .bottomTrailing) {
        if !isBlurred {
          altBadge(for: viewImage)
            .padding(Space.sm)
        }
      }
      .imagePreviewContextMenu(viewImage, isEnabled: !isBlurred) {
        openViewer(for: viewImage, index: 0)
      }
      .onTapGesture {
        if shouldBlur {
          isBlurred.toggle()
        } else {
          openViewer(for: viewImage, index: 0)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(accessibilityLabel(for: viewImage, index: 0))
      .accessibilityAddTraits([.isImage, .isButton])
      .accessibilityHint(imageAccessibilityHint)
    }
    .aspectRatio(aspectRatio, contentMode: .fit)
  }

  @ViewBuilder
  private func twoImageLayout(geometry: GeometryProxy) -> some View {
    let gap = Space.hairline
    let halfWidth = max(1, (geometry.size.width - gap) / 2)
    let fullHeight = max(1, geometry.size.height)

    HStack(spacing: gap) {
      imageView(for: viewImages[0], index: 0, width: halfWidth, height: fullHeight)
      imageView(for: viewImages[1], index: 1, width: halfWidth, height: fullHeight)
    }
    .layoutPriority(1)
  }

  @ViewBuilder
  private func threeImageLayout(geometry: GeometryProxy) -> some View {
    let gap = Space.hairline
    let halfWidth = max(1, (geometry.size.width - gap) / 2)
    let fullHeight = max(1, geometry.size.height)
    let halfHeight = max(1, (geometry.size.height - gap) / 2)

    HStack(spacing: gap) {
      imageView(for: viewImages[0], index: 0, width: halfWidth, height: fullHeight)

      VStack(spacing: gap) {
        imageView(for: viewImages[1], index: 1, width: halfWidth, height: halfHeight)
        imageView(for: viewImages[2], index: 2, width: halfWidth, height: halfHeight)
      }
    }
    .layoutPriority(1)
  }

  @ViewBuilder
  private func fourImageLayout(geometry: GeometryProxy) -> some View {
    let gap = Space.hairline
    let halfWidth = max(1, (geometry.size.width - gap) / 2)
    let halfHeight = max(1, (geometry.size.height - gap) / 2)

    VStack(spacing: gap) {
      HStack(spacing: gap) {
        imageView(for: viewImages[0], index: 0, width: halfWidth, height: halfHeight)
        imageView(for: viewImages[1], index: 1, width: halfWidth, height: halfHeight)
      }
      HStack(spacing: gap) {
        imageView(for: viewImages[2], index: 2, width: halfWidth, height: halfHeight)
        imageView(for: viewImages[3], index: 3, width: halfWidth, height: halfHeight)
      }
    }
    .layoutPriority(1)
  }
}

struct AltTextPreviewView: View {
  let altText: String

  var body: some View {
    ScrollView {
      Text(altText)
        .appBody()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
    .frame(minWidth: 240, idealWidth: 320, maxWidth: 400, minHeight: 80, idealHeight: 160, maxHeight: 320)
    #if os(iOS)
    .presentationCompactAdaptation(.popover)
    #endif
    .accessibilityLabel("Alt text")
    .accessibilityValue(altText)
  }
}

// MARK: - ImageViewerItemView with VisionKit Support
#if os(iOS)
/// Captures the initiating view weakly so delayed presentation cannot migrate to another window.
@MainActor
final class ImageSharePresentationOrigin {
  private weak var sourceView: UIView?
  private weak var window: UIWindow?

  init?(sourceView: UIView) {
    guard let window = sourceView.window else { return nil }
    self.sourceView = sourceView
    self.window = window
  }

  func resolve() -> (sourceView: UIView, presenter: UIViewController)? {
    guard let sourceView, let window,
          sourceView.window === window, !window.isHidden else { return nil }

    var responder: UIResponder? = sourceView
    var owningController: UIViewController?
    while let current = responder {
      if let controller = current as? UIViewController,
         controller.viewIfLoaded?.window === window {
        owningController = controller
        break
      }
      responder = current.next
    }

    guard var presenter = owningController ?? window.rootViewController else { return nil }
    while let presented = presenter.presentedViewController {
      guard !presented.isBeingDismissed else { return nil }
      presenter = presented
    }
    guard presenter.viewIfLoaded?.window === window,
          !presenter.isBeingDismissed, !presenter.isBeingPresented else { return nil }
    return (sourceView, presenter)
  }
}

private struct ImageViewerShareItem: Identifiable {
  let id = UUID()
  let url: URL
}

private struct ImageViewerActivitySheet: UIViewControllerRepresentable {
  let imageURL: URL

  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [imageURL], applicationActivities: nil)
  }

  func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct ImageViewerItemView: UIViewRepresentable {
  let image: AppBskyEmbedImages.ViewImage
  @Binding var liveTextEnabled: Bool
  var liveTextSupported: Bool
  @Environment(\.displayScale) var displayScale
  
  private let logger = Logger(subsystem: "blue.catbird", category: "ImageViewerItemView")
  
  func makeUIView(context: Context) -> UIView {
    let containerView = UIView()
    containerView.backgroundColor = .clear

    let imageView = UIImageView()
    imageView.contentMode = .scaleAspectFit
    imageView.backgroundColor = .clear
    imageView.translatesAutoresizingMaskIntoConstraints = false

    containerView.addSubview(imageView)
    NSLayoutConstraint.activate([
      imageView.topAnchor.constraint(equalTo: containerView.topAnchor),
      imageView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
      imageView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
      imageView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor)
    ])

    // Set up the image analysis interaction if supported
    if liveTextSupported {
      let imageAnalysisInteraction = ImageAnalysisInteraction()
      imageView.addInteraction(imageAnalysisInteraction)
      context.coordinator.imageAnalysisInteraction = imageAnalysisInteraction

      // Configure initial state
      imageAnalysisInteraction.preferredInteractionTypes = .automatic

      // Only set analysis when liveTextEnabled is true
      if liveTextEnabled {
        context.coordinator.enableLiveText()
      }
    }

    // Add long press gesture for share sheet
    let longPressGesture = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
    containerView.addGestureRecognizer(longPressGesture)

    // Set up accessibility
    containerView.isAccessibilityElement = true
    containerView.accessibilityLabel = image.alt.isEmpty
      ? String(localized: "Image", comment: "Fallback accessibility label for an image without alt text")
      : image.alt
    containerView.accessibilityTraits = .image

    // Add accessibility actions for navigation
    containerView.accessibilityCustomActions = [
      UIAccessibilityCustomAction(
        name: String(localized: "Next Image", comment: "VoiceOver custom action to advance to the next image"),
        target: context.coordinator,
        selector: #selector(Coordinator.nextImage)
      ),
      UIAccessibilityCustomAction(
        name: String(localized: "Previous Image", comment: "VoiceOver custom action to return to the previous image"),
        target: context.coordinator,
        selector: #selector(Coordinator.previousImage)
      ),
      UIAccessibilityCustomAction(
        name: String(localized: "Close Image Viewer", comment: "VoiceOver custom action to dismiss the fullscreen image viewer"),
        target: context.coordinator,
        selector: #selector(Coordinator.closeViewer)
      )
    ]

    context.coordinator.imageView = imageView
    context.coordinator.containerView = containerView

    // Load the image
    loadImage(into: imageView, context: context)

    return containerView
  }
  
  func updateUIView(_ uiView: UIView, context: Context) {
    // Update live text state if needed
    if liveTextSupported {
      if liveTextEnabled {
        context.coordinator.enableLiveText()
      } else {
        context.coordinator.disableLiveText()
      }
    }
  }
  
  func makeCoordinator() -> Coordinator {
    Coordinator(self)
  }
  
  private func loadImage(into imageView: UIImageView, context: Context) {
    guard let imageUrl = URL(string: image.fullsize.uriString()) else { return }

    // Use the shared pipeline to load the image
    ImageLoadingManager.shared.pipeline.loadImage(
      with: imageUrl,
      completion: { result in
        if case .success(let response) = result {
          imageView.image = response.image
          context.coordinator.currentImage = response.image
          
          // If live text is enabled, analyze the image
          if self.liveTextEnabled && self.liveTextSupported {
            context.coordinator.enableLiveText()
          }
        }
      }
    )
  }
  
  @MainActor
  class Coordinator: NSObject {
    private let parent: ImageViewerItemView
    var imageView: UIImageView?
    weak var containerView: UIView?
    var currentImage: UIImage?
    var imageAnalysisInteraction: ImageAnalysisInteraction?
    private var imageAnalyzer = ImageAnalyzer()
    private var isAnalyzing = false

    init(_ parent: ImageViewerItemView) {
      self.parent = parent
    }

    func enableLiveText() {
      guard let currentImage = currentImage,
            let imageAnalysisInteraction = imageAnalysisInteraction,
            !isAnalyzing,
            parent.liveTextSupported else { return }

      isAnalyzing = true

      // Analyze the image on a background thread
      Task {
        do {
          let configuration = ImageAnalyzer.Configuration([.text, .machineReadableCode, .visualLookUp])
          let analysis = try await imageAnalyzer.analyze(currentImage, configuration: configuration)
          await MainActor.run {
            imageAnalysisInteraction.analysis = analysis
            imageAnalysisInteraction.preferredInteractionTypes = .automatic
            isAnalyzing = false
          }
        } catch {
          await MainActor.run {
            parent.logger.error("Error analyzing image: \(error.localizedDescription)")
            isAnalyzing = false
          }
        }
      }
    }

    func disableLiveText() {
      // Disable live text by clearing the analysis
      Task { @MainActor in
        imageAnalysisInteraction?.analysis = nil
      }
    }

    @objc func handleLongPress(_ gestureRecognizer: UILongPressGestureRecognizer) {
      guard gestureRecognizer.state == .began, let currentImage = currentImage else { return }

      shareImage(currentImage)
    }

    // MARK: - Accessibility Actions

    @objc func nextImage() -> Bool {
      // Post a notification that will be handled by the parent view
      NotificationCenter.default.post(
        name: Notification.Name("LazyPagerNextImage"),
        object: nil
      )

      // Announce the navigation to the user
      UIAccessibility.post(
        notification: .announcement,
        argument: String(localized: "Moving to next image", comment: "VoiceOver announcement when navigating to the next image")
      )

      return true
    }

    @objc func previousImage() -> Bool {
      // Post a notification that will be handled by the parent view
      NotificationCenter.default.post(
        name: Notification.Name("LazyPagerPreviousImage"),
        object: nil
      )

      // Announce the navigation to the user
      UIAccessibility.post(
        notification: .announcement,
        argument: String(localized: "Moving to previous image", comment: "VoiceOver announcement when navigating to the previous image")
      )

      return true
    }

    @objc func closeViewer() -> Bool {
      // Post a notification that will be handled by the parent view
      NotificationCenter.default.post(
        name: Notification.Name("LazyPagerCloseViewer"),
        object: nil
      )

      UIAccessibility.post(
        notification: .announcement,
        argument: String(localized: "Closing image viewer", comment: "VoiceOver announcement when closing the image viewer")
      )

      return true
    }
    
    func shareImage(_ image: UIImage) {
      guard let containerView,
            let origin = ImageSharePresentationOrigin(sourceView: containerView) else { return }
      // Create temporary URL for the image to share
      if let imageData = image.jpegData(compressionQuality: 0.9) {
        let tempDirectoryURL = FileManager.default.temporaryDirectory
        let imageName = UUID().uuidString
        let imageURL = tempDirectoryURL.appendingPathComponent("\(imageName).jpg")
        
        do {
          try imageData.write(to: imageURL)
          
          // Use UIActivityViewController with the URL
          let activityViewController = UIActivityViewController(
            activityItems: [imageURL],
            applicationActivities: nil
          )
          
          DispatchQueue.main.async {
            // Re-resolve after the queue hop: the image view may have moved or disappeared.
            guard let context = origin.resolve() else { return }
            if let popover = activityViewController.popoverPresentationController {
              popover.sourceView = context.sourceView
              popover.sourceRect = CGRect(
                x: context.sourceView.bounds.midX,
                y: context.sourceView.bounds.midY,
                width: 0,
                height: 0
              )
              popover.permittedArrowDirections = []
            }
            context.presenter.present(activityViewController, animated: true)
          }

          // Clean up the temporary file after a delay
          DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            try? FileManager.default.removeItem(at: imageURL)
          }
        } catch {
          parent.logger.error("Failed to save image for sharing: \(error.localizedDescription)")
        }
      }
    }
  }
}
#elseif os(macOS)
// macOS version - simplified without VisionKit support
struct ImageViewerItemView: View {
  let image: AppBskyEmbedImages.ViewImage
  @Binding var liveTextEnabled: Bool
  var liveTextSupported: Bool
  @Environment(\.displayScale) var displayScale
  
  private let logger = Logger(subsystem: "blue.catbird", category: "ImageViewerItemView")
  
  var body: some View {
    AsyncImage(url: image.fullsize.url) { phase in
      switch phase {
      case .empty:
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      case .success(let image):
        image
          .resizable()
          .aspectRatio(contentMode: .fit)
          .clipped()
      case .failure(_):
        Image(systemName: "photo")
          .foregroundColor(.gray)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      @unknown default:
        EmptyView()
      }
    }
    .accessibilityLabel(
      image.alt.isEmpty
        ? String(localized: "Image", comment: "Fallback accessibility label for an image without alt text")
        : image.alt
    )
  }
}
#endif

// MARK: - EnhancedImageViewer
struct EnhancedImageViewer: View {
  let images: [AppBskyEmbedImages.ViewImage]
  let initialImageId: String // Store the initial image ID
  @Binding var currentIndex: Int
  @Binding var isPresented: Bool
  var namespace: Namespace.ID?
  let usesNativeZoomDismiss: Bool
  let placeholderImages: [String: PlatformImage]
  @State private var showAltText = true
  @State private var isAltTextExpanded = false
  @State private var opacity: CGFloat = 1
  @State private var showControls = true
  @State private var liveTextSupported = false
  @State private var liveTextEnabled = false
  @Environment(\.horizontalSizeClass) var horizontalSizeClass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  
  // Log for tracking state changes
  private let logger = Logger(subsystem: "blue.catbird", category: "EnhancedImageViewer")
  
  // Reference to current view controllers
  #if os(iOS)
  @State private var pagerViewControllers: [Int: UIViewController] = [:]
  @State private var imageShareItem: ImageViewerShareItem?
  @State private var shareLoadTask: Task<Void, Never>?
  @State private var shareRequestID: UUID?
  #elseif os(macOS)
  @State private var pagerViewControllers: [Int: NSViewController] = [:]
  #endif

  init(
    images: [AppBskyEmbedImages.ViewImage],
    initialImageId: String,
    currentIndex: Binding<Int>,
    isPresented: Binding<Bool>,
    namespace: Namespace.ID? = nil,
    usesNativeZoomDismiss: Bool = false,
    placeholderImages: [String: PlatformImage] = [:]
  ) {
    self.images = images
    self.initialImageId = initialImageId
    self._currentIndex = currentIndex
    self._isPresented = isPresented
    self.namespace = namespace
    self.usesNativeZoomDismiss = usesNativeZoomDismiss
    self.placeholderImages = placeholderImages
    
    // Check if Live Text is supported on this device
    #if os(iOS)
    _liveTextSupported = State(initialValue: ImageAnalyzer.isSupported)
    #else
    _liveTextSupported = State(initialValue: false)
    #endif
    
    // Initialize with the correct index based on the initial image ID
    if images.firstIndex(where: { $0.id == initialImageId }) != nil {
//      logger.debug("⚙️ EnhancedImageViewer initialized with initial image ID: \(initialImageId)")
    } else {
//      logger.debug("⚠️ EnhancedImageViewer could not find initial image ID: \(initialImageId)")
    }
  }

  var body: some View {
    GeometryReader { _ in
      ZStack {
        Color.black
          .opacity(opacity)
          .ignoresSafeArea()

#if os(iOS)
        if usesNativeZoomDismiss {
          NativeZoomImagePagerView(
            images: images,
            placeholderImages: placeholderImages,
            currentIndex: $currentIndex,
            liveTextEnabled: $liveTextEnabled,
            liveTextSupported: liveTextSupported,
            onSingleTap: {
              Motion.withAnimation(.enter, reduceMotion: reduceMotion) {
                showControls.toggle()
                showAltText = showControls
                if !showAltText {
                  isAltTextExpanded = false
                }
              }
            }
          )
          .ignoresSafeArea()
          .id("native-pager-\(images.count)")
        } else {
          LazyPager(data: images, page: $currentIndex) { image in
            let isCurrent = images.firstIndex(where: { $0.id == image.id }) == currentIndex
            ZoomableImageWrapper(
              image: image,
              placeholderImage: placeholderImages[image.id],
              liveTextEnabled: $liveTextEnabled,
              liveTextSupported: liveTextSupported,
              isCurrentPage: isCurrent
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel(image.alt)
            .accessibilityAddTraits(.isImage)
            .accessibilityValue("Image \(currentIndex + 1) of \(images.count)")
          }
          .onTap {
            withAnimation {
              showControls.toggle()
              showAltText = showControls

              if !showAltText {
                isAltTextExpanded = false
              }
            }
          }
          .settings { config in
            config.preloadAmount = 1
            config.dismissVelocity = 1.5
            config.dismissTriggerOffset = 1
            config.dismissAnimationLength = 0.3
            config.fullFadeOnDragAt = 0.3
            config.pinchGestureEnableOffset = 15
            config.shouldCancelSwiftUIAnimationsOnDismiss = false
          }
          .onDismiss(backgroundOpacity: $opacity) {
            isPresented = false
          }
          .id("pager-\(images.count)")
        }
#else
        // macOS: Simple TabView-based image viewer
        TabView(selection: $currentIndex) {
          ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
            ImageViewerItemView(
              image: image,
              liveTextEnabled: $liveTextEnabled,
              liveTextSupported: liveTextSupported
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel(image.alt)
            .accessibilityAddTraits(.isImage)
            .accessibilityValue("Image \(index + 1) of \(images.count)")
            .tag(index)
          }
        }
#if os(iOS)
        .tabViewStyle(.page(indexDisplayMode: .never))
#endif
        .onTapGesture {
          withAnimation {
            showControls.toggle()
            showAltText = showControls
            if !showAltText {
              isAltTextExpanded = false
            }
          }
        }
        .id("tabview-\(images.count)")
#endif

        // Invisible navigation buttons for VoiceOver
        VStack {
          HStack {
            // Previous image button
            Button(action: {
              if currentIndex > 0 {
                currentIndex -= 1
              }
            }) {
              Image(systemName: "chevron.backward")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .disabled(currentIndex <= 0)
            .accessibilityLabel("Previous image")
            .accessibilityHint(currentIndex > 0 ? "Navigate to previous image" : "This is the first image")

            Spacer()

            // Close button
            Button(action: {
              isPresented = false
            }) {
              Image(systemName: "xmark")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Close image viewer")

            Spacer()

            // Next image button
            Button(action: {
              if currentIndex < images.count - 1 {
                currentIndex += 1
              }
            }) {
              Image(systemName: "chevron.forward")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .disabled(currentIndex >= images.count - 1)
            .accessibilityLabel("Next image")
            .accessibilityHint(currentIndex < images.count - 1 ? "Navigate to next image" : "This is the last image")
          }
          .padding(.horizontal)
          .padding(.top, 44)
        }
        #if os(iOS)
        .allowsHitTesting(UIAccessibility.isVoiceOverRunning)
        #endif
        .opacity(0) // Invisible but available to VoiceOver

        // Header (title, controls, and close button)
        if showControls {
          VStack {
            HStack {
              Text(
                "\(currentIndex + 1) of \(images.count)",
                comment: "Image viewer header counter — first variable is current image number, second is total images"
              )
                .foregroundStyle(.white)
                .padding(.leading)

              Spacer()

              // Live Text button - only show if supported
              if liveTextSupported {
                Button {
                  self.liveTextEnabled.toggle()
                } label: {
                  Image(systemName: liveTextEnabled ? "text.viewfinder.fill" : "text.viewfinder")
                    .appFont(AppTextRole.title2)
                    .foregroundStyle(.white)
                    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                    .contentShape(Rectangle())
                }
                .padding(.trailing, Space.xs)
              }

              // Share button
              Button {
                self.shareCurrentImage()
              } label: {
                Image(systemName: "square.and.arrow.up")
                  .appFont(AppTextRole.title2)
                  .foregroundStyle(.white)
                  .offset(y: -3)
                  .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                  .contentShape(Rectangle())
              }
              .accessibilityLabel("Share image")
              .padding(.trailing, Space.xs)

              Button {
                self.isPresented = false
              } label: {
                Image(systemName: "xmark")
                  .foregroundStyle(.white)
                  .appFont(AppTextRole.title2)
                  .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                  .contentShape(Rectangle())
              }
              .accessibilityLabel("Close image viewer")
              .padding(.trailing, Space.xs)

            }
            .background(
              LinearGradient(
                colors: [.black.opacity(0.6), .clear],
                startPoint: .top,
                endPoint: .bottom
              )
            )
            .opacity(opacity)

            Spacer()
          }
        }
        
        // Alt text view at bottom
        if showAltText && !images[currentIndex].alt.isEmpty {
          VStack {
            Spacer()
            altTextView
              .opacity(opacity)
              .transition(.move(edge: .bottom).combined(with: .opacity))
              .padding(.bottom, 16) // Standard padding since controls are now at the top
          }
        }
        
      }
      .background(Color.black)
#if os(iOS)
      .sheet(item: $imageShareItem) { item in
        ImageViewerActivitySheet(imageURL: item.url)
      }
#endif
      // Use a dynamic sourceID based on the current index when SwiftUI owns the zoom transition.
      // When presented via UIKit's `preferredTransition = .zoom`, `namespace` is `nil` so the
      // UIKit zoom transition owns both presentation and dismissal without conflict.
      .modifier(EnhancedImageViewerZoomModifier(
        sourceID: images[safe: currentIndex]?.id ?? initialImageId,
        namespace: namespace
      ))
      .task {
        await prefetchFullSizeImages()
      }
      .onAppear {
        setupNotificationHandlers()
      }
      .onDisappear {
        removeNotificationHandlers()
        #if os(iOS)
        cancelImageShareLoad()
        #endif
      }
      .onChange(of: currentIndex) { _, newValue in
        #if os(iOS)
        cancelImageShareLoad()
        // Announce the image change to VoiceOver
        if UIAccessibility.isVoiceOverRunning {
          let imageCount = images.count
          let announcement = String(
            localized: "Image \(newValue + 1) of \(imageCount)",
            comment: "Fallback accessibility label for an image without alt text — first variable is current image number, second is total images"
          )

          if let alt = images[safe: newValue]?.alt, !alt.isEmpty {
            UIAccessibility.post(
              notification: .announcement,
              argument: "\(announcement). \(alt)"
            )
          } else {
            UIAccessibility.post(
              notification: .announcement,
              argument: announcement
            )
          }

          // Post page scrolled notification for better VoiceOver feedback
          UIAccessibility.post(
            notification: .pageScrolled,
            argument: announcement
          )
        }
        #endif
      }
    }
  }

  private var altTextView: some View {
    ExpandableAltTextCaption(
      text: images[currentIndex].alt,
      isExpanded: $isAltTextExpanded
    )
  }

  private func prefetchFullSizeImages() async {
    let urls = images.compactMap { $0.fullsize.url }
    let manager = ImageLoadingManager.shared
    await manager.prefetchImages(urls: urls)
  }
  
#if os(iOS)
  private func shareCurrentImage() {
    guard let image = images[safe: currentIndex],
          let imageURL = image.fullsize.url else { return }
    cancelImageShareLoad()
    let requestID = UUID()
    let imageID = image.id
    shareRequestID = requestID
    shareLoadTask = Task { @MainActor in
      defer {
        if self.shareRequestID == requestID {
          self.shareLoadTask = nil
          self.shareRequestID = nil
        }
      }
      do {
        let image = try await ImageLoadingManager.shared.pipeline.image(for: imageURL)
        try Task.checkCancellation()
        guard self.shareRequestID == requestID, self.isPresented,
              self.images[safe: self.currentIndex]?.id == imageID else { return }
        self.shareImage(image)
      } catch is CancellationError {
        // Closing or paging the viewer cancels this presentation request.
      } catch {
        self.logger.error("Failed to load image for sharing: \(error.localizedDescription)")
      }
    }
  }

  private func cancelImageShareLoad() {
    shareRequestID = nil
    shareLoadTask?.cancel()
    shareLoadTask = nil
  }
#else
  private func shareCurrentImage() {
    // macOS sharing not implemented yet
    logger.info("Image sharing on macOS not yet implemented")
  }
#endif
  
#if os(iOS)
  private func shareImage(_ image: UIImage) {
    guard let imageData = image.jpegData(compressionQuality: 0.9) else { return }

    let tempDirectoryURL = FileManager.default.temporaryDirectory
    let imageName = UUID().uuidString
    let imageURL = tempDirectoryURL.appendingPathComponent("\(imageName).jpg")

    do {
      try imageData.write(to: imageURL)

      imageShareItem = ImageViewerShareItem(url: imageURL)

      // Clean up temp file after sharing
      DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
        try? FileManager.default.removeItem(at: imageURL)
      }
    } catch {
      logger.error("Failed to save image for sharing: \(error.localizedDescription)")
    }
  }
#elseif os(macOS)
  private func shareImage(_ image: NSImage, from viewController: NSViewController) {
    guard let tiffData = image.tiffRepresentation,
          let bitmapRep = NSBitmapImageRep(data: tiffData),
          let imageData = bitmapRep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else { return }

    let tempDirectoryURL = FileManager.default.temporaryDirectory
    let imageName = UUID().uuidString
    let imageURL = tempDirectoryURL.appendingPathComponent("\(imageName).jpg")

    do {
      try imageData.write(to: imageURL)

      // macOS sharing would use NSSharingService or similar
      logger.info("Image sharing on macOS not yet implemented")

      // Clean up temp file after sharing
      DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
        try? FileManager.default.removeItem(at: imageURL)
      }
    } catch {
      logger.error("Failed to save image for sharing: \(error.localizedDescription)")
    }
  }
#endif

  // MARK: - Notification Handlers

  private func setupNotificationHandlers() {
    // Reserved for future notification-based interactions
  }

  private func removeNotificationHandlers() {
    // Reserved for future notification-based interactions
  }
}

// MARK: - View Modifiers

private struct EnhancedImageViewerZoomModifier: ViewModifier {
  let sourceID: String
  let namespace: Namespace.ID?

  func body(content: Content) -> some View {
    #if os(iOS)
    if let namespace {
      content.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
    } else {
      content
    }
    #else
    content
    #endif
  }
}

struct BlurOverlayModifier: ViewModifier {
  let isBlurred: Bool

  func body(content: Content) -> some View {
    content.overlay(
      Group {
        if isBlurred {
          Text("Sensitive Content")
            .foregroundColor(.white)
            .padding(Space.xs)
            .background(Color.black.opacity(0.7), in: Radius.sm.shape)
        }
      }
    )
  }
}

struct StrongBlurOverlayModifier: ViewModifier {
  let isBlurred: Bool
  let cornerRadius: Radius?
  
  func body(content: Content) -> some View {
    content.overlay(
      Group {
        if isBlurred {
          blurOverlay(for: content)
        }
      }
    )
  }
  
  private func blurOverlay(for content: Content) -> some View {
    let blurredBackground = content
      .blur(radius: 50)
      .scaleEffect(1.2)
      .clipped()
    
    let overlayBase = Rectangle()
      .fill(Color.clear)
      .background(blurredBackground)
      .overlay { Color.black.opacity(0.3) }

    return Group {
      if let cornerRadius {
        overlayBase.catbirdClip(cornerRadius)
      } else {
        overlayBase.clipped()
      }
    }
    .overlay(
      VStack {
        Image(systemName: "eye.slash.fill")
          .font(.title2)
          .foregroundColor(.white)
        Text("Sensitive Content")
          .font(.caption)
          .fontWeight(.medium)
          .foregroundColor(.white)
        Text("Tap to reveal")
          .font(.caption2)
          .foregroundColor(.white.opacity(0.8))
      }
      .padding(Space.sm)
      .background(
        Radius.sm.shape
          .fill(Color.black.opacity(0.6))
      )
    )
  }
}

// MARK: - Helper Extensions

extension AppBskyEmbedImages.ViewImage: @retroactive Identifiable {
  public var id: String {
    fullsize.uriString()
  }
}

// MARK: - Array Extension for Safe Index Access
extension Array {
  subscript(safe index: Index) -> Element? {
    return indices.contains(index) ? self[index] : nil
  }
}

// MARK: - Zoomable Image Wrapper (UIScrollView-based)
#if os(iOS)
struct ZoomableImageWrapper: UIViewControllerRepresentable {
  let image: AppBskyEmbedImages.ViewImage
  var placeholderImage: UIImage? = nil
  @Binding var liveTextEnabled: Bool
  var liveTextSupported: Bool
  var isCurrentPage: Bool = false

  func makeUIViewController(context: Context) -> ZoomableImageViewController {
    let controller = ZoomableImageViewController(
      image: image,
      placeholderImage: placeholderImage,
      liveTextEnabled: liveTextEnabled,
      liveTextSupported: liveTextSupported
    )
    controller.setCurrentPage(isCurrentPage)
    return controller
  }

  func updateUIViewController(_ uiViewController: ZoomableImageViewController, context: Context) {
    uiViewController.updateLiveText(enabled: liveTextEnabled)
    uiViewController.setCurrentPage(isCurrentPage)
  }
}

/// Native `UIPageViewController` pager used when UIKit's `UIViewController.Transition.zoom`
/// owns presentation and interactive dismissal. Unlike `LazyPager`'s `ZoomableView` (whose
/// pan gesture intercepts all vertical swipes), `UIPageViewController` only handles horizontal
/// paging between pages, letting UIKit's fluid swipe-down, leading-edge, and pinch-out zoom
/// dismissals run unobstructed.
private struct NativeZoomImagePagerView: UIViewControllerRepresentable {
  let images: [AppBskyEmbedImages.ViewImage]
  let placeholderImages: [String: UIImage]
  @Binding var currentIndex: Int
  @Binding var liveTextEnabled: Bool
  let liveTextSupported: Bool
  let onSingleTap: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  func makeUIViewController(context: Context) -> UIPageViewController {
    let pageVC = UIPageViewController(
      transitionStyle: .scroll,
      navigationOrientation: .horizontal,
      options: [.interPageSpacing: 20]
    )
    pageVC.view.backgroundColor = .clear
    pageVC.delegate = context.coordinator
    pageVC.dataSource = images.count > 1 ? context.coordinator : nil
    configureInternalScrollView(in: pageVC, allowHorizontalPaging: images.count > 1)

    let clamped = clampedIndex(currentIndex)
    context.coordinator.displayedIndex = clamped
    if let initialVC = context.coordinator.controller(at: clamped) {
      pageVC.setViewControllers([initialVC], direction: .forward, animated: false)
    }
    return pageVC
  }

  func updateUIViewController(_ pageVC: UIPageViewController, context: Context) {
    let coordinator = context.coordinator
    coordinator.parent = self
    pageVC.dataSource = images.count > 1 ? coordinator : nil
    configureInternalScrollView(in: pageVC, allowHorizontalPaging: images.count > 1)

    let clamped = clampedIndex(currentIndex)
    for (index, vc) in coordinator.cachedControllers {
      vc.updateLiveText(enabled: liveTextEnabled)
      vc.setCurrentPage(index == clamped)
      vc.onSingleTap = onSingleTap
    }

    let visibleIndex = (pageVC.viewControllers?.first as? ZoomableImageViewController)?.pageIndex
    if visibleIndex != clamped, let targetVC = coordinator.controller(at: clamped) {
      let direction: UIPageViewController.NavigationDirection =
        (visibleIndex ?? coordinator.displayedIndex) <= clamped ? .forward : .reverse
      coordinator.displayedIndex = clamped
      pageVC.setViewControllers([targetVC], direction: direction, animated: visibleIndex != nil)
      coordinator.pruneCache(around: clamped)
    }
  }

  private func clampedIndex(_ index: Int) -> Int {
    guard !images.isEmpty else { return 0 }
    return min(max(0, index), images.count - 1)
  }

  private func configureInternalScrollView(
    in pageVC: UIPageViewController,
    allowHorizontalPaging: Bool
  ) {
    for subview in pageVC.view.subviews {
      if let scrollView = subview as? UIScrollView {
        scrollView.isScrollEnabled = allowHorizontalPaging
        scrollView.alwaysBounceVertical = false
      }
    }
  }

  @MainActor
  final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    var parent: NativeZoomImagePagerView
    var cachedControllers: [Int: ZoomableImageViewController] = [:]
    var displayedIndex: Int = 0

    init(parent: NativeZoomImagePagerView) {
      self.parent = parent
    }

    func controller(at index: Int) -> ZoomableImageViewController? {
      guard parent.images.indices.contains(index) else { return nil }
      if let existing = cachedControllers[index] {
        existing.updateLiveText(enabled: parent.liveTextEnabled)
        existing.setCurrentPage(index == parent.currentIndex)
        existing.onSingleTap = parent.onSingleTap
        return existing
      }
      let image = parent.images[index]
      let vc = ZoomableImageViewController(
        image: image,
        placeholderImage: parent.placeholderImages[image.id],
        liveTextEnabled: parent.liveTextEnabled,
        liveTextSupported: parent.liveTextSupported,
        disablePanAtMinimumZoom: true,
        onSingleTap: parent.onSingleTap
      )
      vc.pageIndex = index
      vc.totalPageCount = parent.images.count
      vc.setCurrentPage(index == parent.currentIndex)
      cachedControllers[index] = vc
      return vc
    }

    func pruneCache(around center: Int) {
      for key in cachedControllers.keys where abs(key - center) > 2 {
        cachedControllers.removeValue(forKey: key)
      }
    }

    func pageViewController(
      _ pageViewController: UIPageViewController,
      viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
      guard let zoomVC = viewController as? ZoomableImageViewController else { return nil }
      return controller(at: zoomVC.pageIndex - 1)
    }

    func pageViewController(
      _ pageViewController: UIPageViewController,
      viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
      guard let zoomVC = viewController as? ZoomableImageViewController else { return nil }
      return controller(at: zoomVC.pageIndex + 1)
    }

    func pageViewController(
      _ pageViewController: UIPageViewController,
      didFinishAnimating finished: Bool,
      previousViewControllers: [UIViewController],
      transitionCompleted completed: Bool
    ) {
      guard completed,
            let currentVC = pageViewController.viewControllers?.first as? ZoomableImageViewController else {
        return
      }
      for previous in previousViewControllers {
        (previous as? ZoomableImageViewController)?.resetZoomToMinimum()
      }
      let newIndex = currentVC.pageIndex
      displayedIndex = newIndex
      if parent.currentIndex != newIndex {
        parent.currentIndex = newIndex
      }
      for (index, vc) in cachedControllers {
        vc.setCurrentPage(index == newIndex)
      }
      pruneCache(around: newIndex)
    }
  }
}

class ZoomableImageViewController: UIViewController, UIScrollViewDelegate {
  private let scrollView = UIScrollView()
  private let imageView = UIImageView()
  private let activityIndicator = UIActivityIndicatorView(style: .medium)
  private let accessibilityAltText: String
  private let liveTextSupported: Bool
  private var liveTextEnabled: Bool
  private(set) var isCurrentPage: Bool = false
  private let disablePanAtMinimumZoom: Bool
  var onSingleTap: (() -> Void)?
  var pageIndex: Int = 0
  var totalPageCount: Int = 1 {
    didSet {
      updateAccessibilityPageValue()
    }
  }
  private var imageAnalysisInteraction: ImageAnalysisInteraction?
  private var cachedAnalysis: ImageAnalysis?
  private var fullsizeImage: UIImage?
  private var isAnalyzing = false
  private var spinnerWorkItem: DispatchWorkItem?
  private var didReceiveFullsize = false

  var displayedImageSize: CGSize? {
    let size = (fullsizeImage ?? imageView.image)?.size
    guard let size, size.width > 0, size.height > 0 else { return nil }
    return size
  }

  var scrollViewForTesting: UIScrollView { scrollView }

  private static let viewerLogger = Logger(subsystem: "blue.catbird", category: "ZoomableImageViewer")
  private static let sharedAnalyzer = ImageAnalyzer()

  private let imageSource: ImageSource

  enum ImageSource {
    /// Full-size URL with an optional thumbnail URL and already-decoded placeholder shown while the full size loads.
    case url(fullsize: URL, thumbnail: URL?, placeholder: UIImage?)
    case loaded(UIImage)
  }

  init(
    image: AppBskyEmbedImages.ViewImage,
    placeholderImage: UIImage? = nil,
    liveTextEnabled: Bool,
    liveTextSupported: Bool,
    disablePanAtMinimumZoom: Bool = false,
    onSingleTap: (() -> Void)? = nil
  ) {
    let fullsize = URL(string: image.fullsize.uriString()) ?? URL(string: "about:blank")!
    let thumbnail = URL(string: image.thumb.uriString())
    self.imageSource = .url(fullsize: fullsize, thumbnail: thumbnail, placeholder: placeholderImage)
    self.accessibilityAltText = image.alt
    self.liveTextEnabled = liveTextEnabled
    self.liveTextSupported = liveTextSupported
    self.disablePanAtMinimumZoom = disablePanAtMinimumZoom
    self.onSingleTap = onSingleTap
    super.init(nibName: nil, bundle: nil)
  }

  init(
    uiImage: UIImage,
    altText: String?,
    liveTextEnabled: Bool = false,
    liveTextSupported: Bool,
    disablePanAtMinimumZoom: Bool = false,
    onSingleTap: (() -> Void)? = nil
  ) {
    self.imageSource = .loaded(uiImage)
    self.accessibilityAltText = altText ?? String(localized: "Image", comment: "Fallback accessibility label for an image without alt text")
    self.liveTextEnabled = liveTextEnabled
    self.liveTextSupported = liveTextSupported
    self.disablePanAtMinimumZoom = disablePanAtMinimumZoom
    self.onSingleTap = onSingleTap
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  deinit {
    spinnerWorkItem?.cancel()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    setupScrollView()
    setupImageView()
    setupActivityIndicator()
    loadImage()

    if liveTextSupported {
      setupLiveText()
    }
  }

  private func setupScrollView() {
    scrollView.delegate = self
    scrollView.minimumZoomScale = 1.0
    scrollView.maximumZoomScale = 4.0
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.showsVerticalScrollIndicator = false
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.translatesAutoresizingMaskIntoConstraints = false

    view.addSubview(scrollView)
    NSLayoutConstraint.activate([
      scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
    ])

    let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
    doubleTap.numberOfTapsRequired = 2
    scrollView.addGestureRecognizer(doubleTap)

    if onSingleTap != nil {
      let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
      singleTap.numberOfTapsRequired = 1
      singleTap.require(toFail: doubleTap)
      scrollView.addGestureRecognizer(singleTap)
    }

    syncPanGestureAvailability()
  }

  private func setupImageView() {
    imageView.contentMode = .scaleAspectFit
    imageView.isUserInteractionEnabled = true
    imageView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(imageView)

    NSLayoutConstraint.activate([
      imageView.topAnchor.constraint(equalTo: scrollView.topAnchor),
      imageView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
      imageView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
      imageView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
      imageView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
      imageView.heightAnchor.constraint(equalTo: scrollView.heightAnchor)
    ])

    imageView.isAccessibilityElement = true
    imageView.accessibilityLabel = accessibilityAltText.isEmpty
      ? String(localized: "Image", comment: "Fallback accessibility label for an image without alt text")
      : accessibilityAltText
    imageView.accessibilityTraits = .image
    updateAccessibilityPageValue()
  }

  private func updateAccessibilityPageValue() {
    guard totalPageCount > 0 else { return }
    imageView.accessibilityValue = "Image \(pageIndex + 1) of \(totalPageCount)"
  }

  private func setupActivityIndicator() {
    activityIndicator.color = .white
    activityIndicator.hidesWhenStopped = true
    activityIndicator.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(activityIndicator)

    NSLayoutConstraint.activate([
      activityIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      activityIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor)
    ])
  }

  private func setupLiveText() {
    let interaction = ImageAnalysisInteraction()
    imageView.addInteraction(interaction)
    interaction.preferredInteractionTypes = liveTextEnabled ? .automatic : []
    self.imageAnalysisInteraction = interaction
  }

  private func loadImage() {
    switch imageSource {
    case .loaded(let uiImage):
      imageView.image = uiImage
      fullsizeImage = uiImage
      didReceiveFullsize = true
      if liveTextSupported && liveTextEnabled && isCurrentPage {
        triggerAnalysisIfNeeded()
      }

    case .url(let fullsize, let thumbnail, let placeholder):
      let pipeline = ImageLoadingManager.shared.pipeline

      if let placeholder {
        imageView.image = placeholder
      } else if let thumbnail {
        if let cached = pipeline.cache[ImageRequest(url: thumbnail)]?.image {
          imageView.image = cached
        } else {
          let probeSizes: [CGFloat] = [300, 400, 200, 600, 800]
          for size in probeSizes {
            let thumbReq = ImageLoadingManager.thumbnailRequest(for: thumbnail, targetSize: CGSize(width: size, height: size))
            if let cached = pipeline.cache[thumbReq]?.image {
              imageView.image = cached
              break
            }
            let resizeReq = ImageLoadingManager.imageRequest(for: thumbnail, targetSize: CGSize(width: size, height: size))
            if let cached = pipeline.cache[resizeReq]?.image {
              imageView.image = cached
              break
            }
          }
        }
      }

      if imageView.image == nil {
        scheduleSpinner()
      }

      if let thumbnail, imageView.image == nil {
        Task { [weak self] in
          guard let image = try? await pipeline.image(for: thumbnail) else { return }
          await MainActor.run {
            guard let self, !self.didReceiveFullsize else { return }
            self.imageView.image = image
          }
        }
      }

      Task { [weak self] in
        do {
          let loadedImage = try await pipeline.image(for: fullsize)
          await MainActor.run {
            guard let self else { return }
            self.didReceiveFullsize = true
            self.cancelSpinner()
            self.setFullsizeImage(loadedImage)
          }
        } catch {
          await MainActor.run {
            guard let self else { return }
            self.cancelSpinner()
          }
          Self.viewerLogger.error("Failed to load fullsize image: \(error.localizedDescription)")
        }
      }
    }
  }

  private func scheduleSpinner() {
    let work = DispatchWorkItem { [weak self] in
      guard let self, !self.didReceiveFullsize else { return }
      self.activityIndicator.startAnimating()
    }
    spinnerWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
  }

  private func cancelSpinner() {
    spinnerWorkItem?.cancel()
    spinnerWorkItem = nil
    activityIndicator.stopAnimating()
  }

  private func setFullsizeImage(_ image: UIImage) {
    self.fullsizeImage = image
    let hadPlaceholder = imageView.image != nil
    if hadPlaceholder {
      UIView.transition(
        with: imageView,
        duration: 0.2,
        options: [.transitionCrossDissolve, .allowUserInteraction],
        animations: { [imageView] in imageView.image = image },
        completion: nil
      )
    } else {
      imageView.image = image
    }
    if liveTextSupported && liveTextEnabled && isCurrentPage {
      triggerAnalysisIfNeeded()
    }
  }

  private func analyzeImage(_ image: UIImage, interaction: ImageAnalysisInteraction) {
    guard !isAnalyzing else { return }
    isAnalyzing = true
    Task { [weak self] in
      defer {
        Task { @MainActor [weak self] in
          self?.isAnalyzing = false
        }
      }
      do {
        let configuration = ImageAnalyzer.Configuration([.text, .machineReadableCode])
        let analysis = try await Self.sharedAnalyzer.analyze(image, configuration: configuration)
        await MainActor.run {
          guard let self else { return }
          self.cachedAnalysis = analysis
          if self.liveTextEnabled {
            interaction.analysis = analysis
          }
        }
      } catch {
        Self.viewerLogger.error("Failed to analyze image: \(error.localizedDescription)")
      }
    }
  }

  func updateLiveText(enabled: Bool) {
    guard liveTextSupported else { return }
    liveTextEnabled = enabled
    imageAnalysisInteraction?.preferredInteractionTypes = enabled ? .automatic : []
    if enabled {
      triggerAnalysisIfNeeded()
    }
  }

  func setCurrentPage(_ isCurrent: Bool) {
    isCurrentPage = isCurrent
    if isCurrent && liveTextEnabled {
      triggerAnalysisIfNeeded()
    }
  }

  private func triggerAnalysisIfNeeded() {
    guard liveTextSupported, liveTextEnabled, isCurrentPage, !isAnalyzing else { return }
    guard let image = fullsizeImage ?? imageView.image else { return }
    guard let interaction = imageAnalysisInteraction else { return }
    if let cached = cachedAnalysis {
      interaction.analysis = cached
      return
    }
    analyzeImage(image, interaction: interaction)
  }

  @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
    onSingleTap?()
  }

  @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
    if scrollView.zoomScale > scrollView.minimumZoomScale {
      scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
    } else {
      let location = gesture.location(in: imageView)
      let zoomRect = CGRect(
        x: location.x - 50,
        y: location.y - 50,
        width: 100,
        height: 100
      )
      scrollView.zoom(to: zoomRect, animated: true)
    }
  }

  func resetZoomToMinimum() {
    guard isViewLoaded else { return }
    if scrollView.zoomScale > scrollView.minimumZoomScale {
      scrollView.setZoomScale(scrollView.minimumZoomScale, animated: false)
    }
    syncPanGestureAvailability()
  }

  private func syncPanGestureAvailability() {
    guard disablePanAtMinimumZoom else { return }
    let isZoomedIn = scrollView.zoomScale > scrollView.minimumZoomScale + 0.01
    scrollView.panGestureRecognizer.isEnabled = isZoomedIn
  }

  func viewForZooming(in scrollView: UIScrollView) -> UIView? {
    return imageView
  }

  func scrollViewDidZoom(_ scrollView: UIScrollView) {
    let offsetX = max((scrollView.bounds.width - scrollView.contentSize.width) * 0.5, 0)
    let offsetY = max((scrollView.bounds.height - scrollView.contentSize.height) * 0.5, 0)
    scrollView.contentInset = UIEdgeInsets(top: offsetY, left: offsetX, bottom: offsetY, right: offsetX)
    syncPanGestureAvailability()
  }

  func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
    syncPanGestureAvailability()
  }
}

/// SwiftUI wrapper for displaying a UIImage with pinch-to-zoom, reusing ZoomableImageViewController.
struct ZoomableUIImageWrapper: UIViewControllerRepresentable {
  let uiImage: UIImage
  let altText: String?
  @Binding var liveTextEnabled: Bool
  var liveTextSupported: Bool

  func makeUIViewController(context: Context) -> ZoomableImageViewController {
    ZoomableImageViewController(
      uiImage: uiImage,
      altText: altText,
      liveTextEnabled: liveTextEnabled,
      liveTextSupported: liveTextSupported
    )
  }

  func updateUIViewController(_ uiViewController: ZoomableImageViewController, context: Context) {
    uiViewController.updateLiveText(enabled: liveTextEnabled)
  }
}
#endif

#if DEBUG
#Preview("Image Grid") {
  AsyncPreviewContent { appState in
    ImageGridPreviewLoader(appState: appState)
  }
}

private struct ImageGridPreviewLoader: View {
  let appState: AppState
  @State private var images: [AppBskyEmbedImages.ViewImage]?

  var body: some View {
    Group {
      if let images {
        ViewImageGridView(viewImages: images, shouldBlur: false)
          .frame(height: 300)
      } else {
        ProgressView("Loading images…")
      }
    }
    .task {
      if let data = await PreviewData.firstPostWithImages(from: appState) {
        images = data.images
      }
    }
  }
}
#endif
