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
  #if os(iOS)
  @Environment(MediaZoomCoordinator.self) private var environmentMediaZoom: MediaZoomCoordinator?
  @State private var instanceScopeID = UUID().uuidString

  private var resolvedMediaZoom: MediaZoomCoordinator {
    environmentMediaZoom ?? .shared
  }

  private func mediaItemID(forIndex index: Int) -> String {
    MediaViewerItem.itemID(scopeID: instanceScopeID, index: index)
  }
  #elseif os(macOS)
  @State private var selectedImage: AppBskyEmbedImages.ViewImage?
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
  #endif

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
    .modifier(macOSImageViewerSheetModifier)
    .deferredPresentations(when: altTextPreviewImage != nil) { anchor in
      anchor.popover(item: $altTextPreviewImage) { image in
        AltTextPreviewView(altText: image.alt)
      }
    }
  }

  private var macOSImageViewerSheetModifier: some ViewModifier {
    #if os(macOS)
    MacOSImageGridSheetModifier(
      viewImages: viewImages,
      selectedImage: $selectedImage,
      currentIndex: $currentIndex,
      lastViewedIndex: $lastViewedIndex,
      activeTransitionID: $activeTransitionID,
      imageTransition: imageTransition,
      transitionID: transitionID(forIndex:)
    )
    #else
    EmptyModifier.identity
    #endif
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
  private func openViewer(
    for viewImage: AppBskyEmbedImages.ViewImage,
    index: Int,
    targetSize: CGSize? = nil
  ) {
    #if os(iOS)
    let items = MediaViewerItem.makeItems(from: viewImages, scopeID: instanceScopeID)
    var placeholders: [String: UIImage] = [:]
    if let targetSize,
       items.indices.contains(index),
       let thumbURL = URL(string: viewImage.thumb.uriString()) {
      let req = ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: targetSize)
      if let cached = ImageLoadingManager.cachedImage(for: req) {
        placeholders[items[index].id] = cached
      }
    }
    let viewerTheme = MediaZoomCoordinator.defaultDarkViewerTheme(
      accent: appState.themeManager.currentAccentColor
    )
    resolvedMediaZoom.presentViewer(
      items: items,
      initialIndex: index,
      placeholderImages: placeholders,
      fontManager: appState.fontManager,
      theme: viewerTheme
    )
    #elseif os(macOS)
    currentIndex = index
    lastViewedIndex = index
    selectedImage = viewImage
    activeTransitionID = transitionID(forIndex: index)
    #endif
  }

  @ViewBuilder
  private func imageView(
    for viewImage: AppBskyEmbedImages.ViewImage, index: Int, width: CGFloat, height: CGFloat
  ) -> some View {
    let safeWidth = max(1, width)
    let safeHeight = max(1, height)
    let slotSize = CGSize(width: safeWidth, height: safeHeight)

    ZStack {
      Rectangle()
        .fill(Color.gray.opacity(0.1))
        .frame(width: safeWidth, height: safeHeight)

      let thumbURL = URL(string: viewImage.thumb.uriString()) ?? URL(string: "about:blank")!
      let request = ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: slotSize)

      if let cached = ImageLoadingManager.cachedImage(for: request) {
        Image(platformImage: cached)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .frame(width: safeWidth, height: safeHeight)
          .clipped()
          .modifier(StrongBlurOverlayModifier(isBlurred: isBlurred, cornerRadius: nil))
          .contentShape(Rectangle())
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
    .modifier(zoomSourceModifier(forIndex: index, isSingleImage: false))
    .overlay(alignment: .bottomTrailing) {
      if !isBlurred {
        altBadge(for: viewImage)
          .padding(Space.xs)
      }
    }
    .imagePreviewContextMenu(viewImage, isEnabled: !isBlurred) {
      openViewer(for: viewImage, index: index, targetSize: slotSize)
    }
    .onTapGesture {
      if shouldBlur {
        isBlurred.toggle()
      } else {
        openViewer(for: viewImage, index: index, targetSize: slotSize)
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

    GeometryReader { geometry in
      let safeWidth = max(1, geometry.size.width)
      let height = max(1, safeWidth / aspectRatio)
      let slotSize = CGSize(width: safeWidth, height: height)

      ZStack {
        embedCornerRadius.shape
          .fill(Color.gray.opacity(0.1))
          .frame(maxWidth: .infinity)
          .frame(height: height)

        let thumbURL = URL(string: viewImage.thumb.uriString()) ?? URL(string: "about:blank")!
        let request = ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: slotSize)

        if let cached = ImageLoadingManager.cachedImage(for: request) {
          Image(platformImage: cached)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .catbirdClip(embedCornerRadius)
            .modifier(StrongBlurOverlayModifier(isBlurred: isBlurred, cornerRadius: embedCornerRadius))
            .contentShape(Rectangle())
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
      .modifier(zoomSourceModifier(forIndex: 0, isSingleImage: true))
      .overlay(alignment: .bottomTrailing) {
        if !isBlurred {
          altBadge(for: viewImage)
            .padding(Space.sm)
        }
      }
      .imagePreviewContextMenu(viewImage, isEnabled: !isBlurred) {
        openViewer(for: viewImage, index: 0, targetSize: slotSize)
      }
      .onTapGesture {
        if shouldBlur {
          isBlurred.toggle()
        } else {
          openViewer(for: viewImage, index: 0, targetSize: slotSize)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(accessibilityLabel(for: viewImage, index: 0))
      .accessibilityAddTraits([.isImage, .isButton])
      .accessibilityHint(imageAccessibilityHint)
    }
    .aspectRatio(aspectRatio, contentMode: .fit)
  }

  private func zoomSourceModifier(forIndex index: Int, isSingleImage: Bool) -> some ViewModifier {
    #if os(iOS)
    ImageGridZoomSourceModifier(
      id: mediaItemID(forIndex: index),
      clipShape: isSingleImage ? .radius(embedCornerRadius) : .square,
      coordinator: resolvedMediaZoom
    )
    #else
    EmptyModifier.identity
    #endif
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
  typealias PresentationMode = AltTextPresentationMode
  let altText: String
  var presentationMode: PresentationMode = .popover

  var body: some View {
    ScrollView {
      Text(altText)
        .appBody()
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
    .modifier(AltTextPresentationModifier(mode: presentationMode))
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

private struct ImageGridZoomSourceModifier: ViewModifier {
  let id: String
  let clipShape: MediaZoomSourceClipShape
  let coordinator: MediaZoomCoordinator

  func body(content: Content) -> some View {
    content.mediaZoomSource(id: id, clipShape: clipShape, coordinator: coordinator)
  }
}
#elseif os(macOS)
private struct MacOSImageGridSheetModifier: ViewModifier {
  let viewImages: [AppBskyEmbedImages.ViewImage]
  @Binding var selectedImage: AppBskyEmbedImages.ViewImage?
  @Binding var currentIndex: Int
  @Binding var lastViewedIndex: Int
  @Binding var activeTransitionID: String?
  let imageTransition: Namespace.ID
  let transitionID: (Int) -> String

  func body(content: Content) -> some View {
    content.sheet(item: $selectedImage) { initialImage in
      NavigationStack {
        EnhancedImageViewer(
          images: viewImages,
          initialImageId: initialImage.id,
          currentIndex: Binding(
            get: { currentIndex },
            set: { newIndex in
              currentIndex = newIndex
              lastViewedIndex = newIndex
              activeTransitionID = transitionID(newIndex)
            }
          ),
          isPresented: .init(
            get: { selectedImage != nil },
            set: { newValue in
              if !newValue {
                activeTransitionID = transitionID(lastViewedIndex)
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
        activeTransitionID = transitionID(currentIndex)
      }
    }
  }
}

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

// MARK: - EnhancedImageViewer (macOS)
struct EnhancedImageViewer: View {
  let images: [AppBskyEmbedImages.ViewImage]
  let initialImageId: String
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

  private let logger = Logger(subsystem: "blue.catbird", category: "EnhancedImageViewer")
  @State private var pagerViewControllers: [Int: NSViewController] = [:]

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
    _liveTextSupported = State(initialValue: false)
  }

  var body: some View {
    GeometryReader { _ in
      ZStack {
        Color.black
          .opacity(opacity)
          .ignoresSafeArea()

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
        .onTapGesture {
          Motion.withAnimation(.instant, reduceMotion: reduceMotion) {
            showControls.toggle()
            showAltText = showControls
            if !showAltText {
              isAltTextExpanded = false
            }
          }
        }
        .id("tabview-\(images.count)")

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

        if showAltText && !images[currentIndex].alt.isEmpty {
          VStack {
            Spacer()
            ExpandableAltTextCaption(
              text: images[currentIndex].alt,
              isExpanded: $isAltTextExpanded
            )
            .opacity(opacity)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .padding(.bottom, Space.lg)
          }
        }
      }
      .background(Color.black)
      .task {
        let urls = images.compactMap { $0.fullsize.url }
        await ImageLoadingManager.shared.prefetchImages(urls: urls)
      }
    }
  }
}
#endif

// MARK: - View Modifiers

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

// MARK: - Zoomable Image View Controller (MLS Chat Image Viewer)
#if os(iOS)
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
