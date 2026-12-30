//
//  GalleryEmbedView.swift
//  Catbird
//
//  Renders app.bsky.embed.gallery embeds. Posts with 1-4 photos reuse the
//  existing image grid; posts with 5+ photos render a horizontal free-scrolling
//  carousel matching the official app's behavior.
//

import NukeUI
import Petrel
import SwiftUI
#if os(iOS)
  import UIKit
#endif

struct GalleryEmbedView: View {
  let gallery: AppBskyEmbedGallery.View
  let shouldBlur: Bool
  var visibilityContext: PostVisibilityContext = .public
  var authorDID: DID? = nil
  @State private var isBlurred: Bool
  #if os(iOS)
  @Environment(MediaZoomCoordinator.self) private var environmentMediaZoom: MediaZoomCoordinator?
  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.fontManager) private var fontManager
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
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
        activeTransitionID = mappedImages[safe: currentIndex]?.id
      }
    }
  }
  @State private var lastViewedIndex: Int = 0
  @State private var activeTransitionID: String?
  @Namespace private var imageTransition
  #endif
  @Environment(\.embedCornerRadius) private var embedCornerRadius
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @State private var scrolledIndex: Int? = 0

  // MARK: - Constants
  private static let itemSpacing: CGFloat = Space.sm
  private static let minItemAspectRatio: CGFloat = 2.0 / 3.0
  private static let maxItemAspectRatio: CGFloat = 3.0 / 2.0
  static let compactCarouselHeight: CGFloat = 200
  static let regularCarouselHeight: CGFloat = 300

  init(gallery: AppBskyEmbedGallery.View, shouldBlur: Bool) {
    self.gallery = gallery
    self.shouldBlur = shouldBlur
    self.visibilityContext = .public
    self.authorDID = nil
    self._isBlurred = State(initialValue: shouldBlur)
  }

  init(
    gallery: AppBskyEmbedGallery.View,
    shouldBlur: Bool,
    visibilityContext: PostVisibilityContext,
    authorDID: DID? = nil
  ) {
    self.gallery = gallery
    self.shouldBlur = shouldBlur
    self.visibilityContext = visibilityContext
    self.authorDID = authorDID
    self._isBlurred = State(initialValue: shouldBlur)
  }

  // MARK: - Image Extraction

  /// Gallery items narrowed to the known view-image case.
  private var galleryImages: [AppBskyEmbedGallery.ViewImage] {
    gallery.items.compactMap {
      if case .appBskyEmbedGalleryViewImage(let img) = $0 { return img } else { return nil }
    }
  }

  /// Gallery images mapped onto the images-embed shape so the grid and
  /// fullscreen viewer can be reused unchanged.
  private var mappedImages: [AppBskyEmbedImages.ViewImage] {
    galleryImages.map {
      AppBskyEmbedImages.ViewImage(
        thumb: $0.thumbnail,
        fullsize: $0.fullsize,
        alt: $0.alt,
        aspectRatio: $0.aspectRatio
      )
    }
  }

  private var carouselHeight: CGFloat {
    #if os(iOS)
    return horizontalSizeClass == .regular ? Self.regularCarouselHeight : Self.compactCarouselHeight
    #else
    return Self.regularCarouselHeight
    #endif
  }

  // MARK: - Body

  var body: some View {
    let images = mappedImages
    Group {
      if images.isEmpty {
        EmptyView()
      } else if images.count <= 4 {
        if case .circle(let circle) = visibilityContext {
          circleGrid(images: images, circle: circle)
        } else {
          // Counts 1-4 behave exactly like the images embed (grid + lightbox + blur)
          ViewImageGridView(viewImages: images, shouldBlur: shouldBlur)
        }
      } else {
        carousel(images: images)
      }
    }
  }

  // MARK: - Carousel (5+ items)

  @ViewBuilder
  private func carousel(images: [AppBskyEmbedImages.ViewImage]) -> some View {
    let height = carouselHeight

    ScrollViewReader { proxy in
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(spacing: Self.itemSpacing) {
          ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
            carouselItem(image: image, index: index, allImages: images, height: height)
              .id(index)
          }
        }
        .scrollTargetLayout()
      }
      .scrollPosition(id: $scrolledIndex)
      .frame(height: height)
      .fixedSize(horizontal: false, vertical: true)
      .overlay(alignment: .bottomTrailing) {
        if images.count > 1 {
          GalleryScrubberCapsule(
            currentIndex: clampedCarouselIndex(count: images.count),
            totalCount: images.count
          ) { targetIndex in
            scrollCarousel(to: targetIndex, count: images.count, proxy: proxy)
          }
          .padding(Space.sm)
        }
      }
    }
    .modifier(macOSGallerySheetModifier(images: images))
  }

  private func clampedCarouselIndex(count: Int) -> Int {
    guard count > 0 else { return 0 }
    return min(max(scrolledIndex ?? 0, 0), count - 1)
  }

  private func scrollCarousel(to index: Int, count: Int, proxy: ScrollViewProxy) {
    guard count > 0 else { return }
    let clamped = min(max(index, 0), count - 1)
    guard clamped != clampedCarouselIndex(count: count) else { return }
    let reduceMotion = AccessibilityAccommodationPolicy.isEnabled(
      system: systemReduceMotion,
      app: accessibilityPolicy.reduceMotion
    )
    Motion.withAnimation(MotionIntent.gesture, reduceMotion: reduceMotion) {
      scrolledIndex = clamped
      proxy.scrollTo(clamped, anchor: .leading)
    }
  }

  private func macOSGallerySheetModifier(images: [AppBskyEmbedImages.ViewImage]) -> some ViewModifier {
    #if os(macOS)
    MacOSGallerySheetModifier(
      images: images,
      selectedImage: $selectedImage,
      currentIndex: $currentIndex,
      lastViewedIndex: $lastViewedIndex,
      activeTransitionID: $activeTransitionID,
      imageTransition: imageTransition
    )
    #else
    EmptyModifier.identity
    #endif
  }

  private func openCarouselViewer(
    images: [AppBskyEmbedImages.ViewImage],
    image: AppBskyEmbedImages.ViewImage,
    index: Int,
    itemSize: CGSize
  ) {
    #if os(iOS)
    let items = MediaViewerItem.makeItems(from: images, scopeID: instanceScopeID)
    var placeholders: [String: UIImage] = [:]
    if items.indices.contains(index),
       let thumbURL = URL(string: image.thumb.uriString()) {
      let request = ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: itemSize)
      if let cached = ImageLoadingManager.cachedImage(for: request) {
        placeholders[items[index].id] = cached
      }
    }
    let resolvedFontManager = appState?.fontManager ?? fontManager
    let accent = appState?.themeManager.currentAccentColor ?? .catbird
    let viewerTheme = MediaZoomCoordinator.defaultDarkViewerTheme(accent: accent)
    resolvedMediaZoom.presentViewer(
      items: items,
      initialIndex: index,
      placeholderImages: placeholders,
      fontManager: resolvedFontManager,
      theme: viewerTheme
    )
    #elseif os(macOS)
    currentIndex = index
    lastViewedIndex = index
    selectedImage = image
    activeTransitionID = image.id
    #endif
  }

  private func carouselZoomSourceModifier(forIndex index: Int) -> some ViewModifier {
    #if os(iOS)
    GalleryZoomSourceModifier(
      id: mediaItemID(forIndex: index),
      cornerRadius: embedCornerRadius,
      coordinator: resolvedMediaZoom
    )
    #else
    EmptyModifier.identity
    #endif
  }

  struct AccessibilityPresentation: Equatable, Sendable {
    let stateValue: String?
    let hint: String
  }

  /// Resolves VoiceOver value and hint for a gallery image based on content-warning blur state.
  static func accessibilityPresentation(
    shouldBlur: Bool,
    isBlurred: Bool
  ) -> AccessibilityPresentation {
    let stateValue: String? =
      shouldBlur
      ? (isBlurred ? CatbirdAccessibilityCopy.hiddenImageState : CatbirdAccessibilityCopy.visibleImageState)
      : nil
    let hint =
      isBlurred
      ? CatbirdAccessibilityCopy.revealHiddenImageHint
      : CatbirdAccessibilityCopy.openImageFullscreenHint
    return AccessibilityPresentation(stateValue: stateValue, hint: hint)
  }

  private func activateCarouselItem(
    images: [AppBskyEmbedImages.ViewImage],
    image: AppBskyEmbedImages.ViewImage,
    index: Int,
    itemSize: CGSize
  ) {
    if isBlurred {
      isBlurred = false
    } else {
      openCarouselViewer(images: images, image: image, index: index, itemSize: itemSize)
    }
  }

  @ViewBuilder
  private func carouselItem(
    image: AppBskyEmbedImages.ViewImage, index: Int, allImages: [AppBskyEmbedImages.ViewImage], height: CGFloat
  ) -> some View {
    let total = allImages.count
    let itemSize = carouselItemSize(for: image, height: height)
    let accessibility = Self.accessibilityPresentation(shouldBlur: shouldBlur, isBlurred: isBlurred)

    carouselItemMedia(image: image, index: index, size: itemSize)
      .frame(width: itemSize.width, height: itemSize.height)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(carouselItemAccessibilityLabel(image: image, index: index, total: total))
      .accessibilityAddTraits([.isImage, .isButton])
      .accessibilityValue(accessibility.stateValue ?? "")
      .accessibilityHint(accessibility.hint)
      .accessibilityAction {
        activateCarouselItem(images: allImages, image: image, index: index, itemSize: itemSize)
      }
      .accessibilityAction(
        named: Text(
          isBlurred
            ? CatbirdAccessibilityCopy.revealImageAction
            : CatbirdAccessibilityCopy.openFullscreenAction
        )
      ) {
        activateCarouselItem(images: allImages, image: image, index: index, itemSize: itemSize)
      }
      .modifier(
        GalleryHideImageActionModifier(
          isEnabled: shouldBlur && !isBlurred,
          action: { isBlurred = true }
        )
      )
      .imagePreviewContextMenu(image, isEnabled: !isBlurred && visibilityContext == .public) {
        openCarouselViewer(images: allImages, image: image, index: index, itemSize: itemSize)
      }
      .onTapGesture {
        activateCarouselItem(images: allImages, image: image, index: index, itemSize: itemSize)
      }
      .onAppear {
        prefetchUpcomingImages(after: index, in: allImages)
      }
  }

  // MARK: - Circle Grid

  @ViewBuilder
  private func circleGrid(images: [AppBskyEmbedImages.ViewImage], circle: CircleSummary) -> some View {
    Group {
      if images.count == 1, let first = images.first {
        CircleMediaView(
          viewImage: first,
          circle: circle,
          authorDID: authorDID,
          cornerRadius: ConcentricCornerRadius.flushInnerCorner,
          shouldBlur: shouldBlur
        )
      } else {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: Space.hairline) {
          ForEach(Array(images.enumerated()), id: \.element.id) { _, img in
            CircleMediaView(
              viewImage: img,
              circle: circle,
              authorDID: authorDID,
              cornerRadius: ConcentricCornerRadius.flushInnerCorner,
              shouldBlur: shouldBlur
            )
            .frame(minHeight: 120)
          }
        }
      }
    }
    .catbirdClip(embedCornerRadius)
  }
}

/// Locks the initial drag direction on the gallery scrubber so vertical feed scrolling
/// starting on the capsule is never swallowed or turned into a horizontal scrub.
enum GalleryScrubberDrag: Equatable, Sendable {
  static let threshold: CGFloat = 8
  static let pointsPerStep: CGFloat = 18

  case undecided
  case scrolling
  case scrubbing(originIndex: Int)

  var isScrubbing: Bool {
    if case .scrubbing = self { return true }
    return false
  }

  mutating func begin(translation: CGSize, originIndex: Int) {
    guard self == .undecided else { return }
    let horizontal = abs(translation.width)
    let vertical = abs(translation.height)
    guard max(horizontal, vertical) >= Self.threshold else { return }
    self = horizontal > vertical * 1.2 ? .scrubbing(originIndex: originIndex) : .scrolling
  }

  func targetIndex(translationWidth: CGFloat, totalCount: Int) -> Int? {
    guard case .scrubbing(let originIndex) = self, totalCount > 0 else { return nil }
    let stepDelta = Int((translationWidth / Self.pointsPerStep).rounded())
    return min(max(originIndex + stepDelta, 0), totalCount - 1)
  }

  mutating func reset() {
    self = .undecided
  }
}

private struct GalleryScrubberCapsule: View {
  let currentIndex: Int
  let totalCount: Int
  let onSelectIndex: (Int) -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var dragState = GalleryScrubberDrag.undecided
  @GestureState private var trackingDrag = false

  var body: some View {
    HStack(spacing: Space.xs) {
      Image(systemName: "chevron.left")
        .appFont(AppTextRole.caption2.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)

      Text(verbatim: "\(currentIndex + 1) / \(totalCount)")
        .appFont(AppTextRole.caption2.weight(.semibold))
        .monospacedDigit()
        .foregroundStyle(theme.text(.primary))

      Image(systemName: "chevron.right")
        .appFont(AppTextRole.caption2.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)
    }
    .padding(.horizontal, Space.sm)
    .padding(.vertical, Space.xs)
    .catbirdGlass(.regular, interactive: true)
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .contentShape(Rectangle())
    .simultaneousGesture(interactionGesture)
    .onChange(of: trackingDrag) { _, active in
      // SwiftUI resets GestureState without calling onEnded when vertical feed scrolling wins.
      if !active { dragState.reset() }
    }
    .onDisappear {
      dragState.reset()
    }
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(
      String(
        localized: "Gallery scrubber",
        comment: "Accessibility label for the interactive photo gallery scrubber"
      )
    )
    .accessibilityValue(
      String(
        localized: "Image \(currentIndex + 1) of \(totalCount)",
        comment: "Current image position announced by the gallery scrubber"
      )
    )
    .accessibilityHint(
      String(
        localized: "Double-tap to advance, or swipe up or down to scrub between photos.",
        comment: "Accessibility hint for the interactive photo gallery scrubber"
      )
    )
    .accessibilityAction {
      advanceToNext()
    }
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment:
        selectIndex(currentIndex + 1)
      case .decrement:
        selectIndex(currentIndex - 1)
      @unknown default:
        break
      }
    }
  }

  private var interactionGesture: some Gesture {
    let scrub = DragGesture(minimumDistance: GalleryScrubberDrag.threshold)
      .updating($trackingDrag) { _, active, _ in active = true }
      .onChanged { value in
        if dragState == .undecided {
          dragState.begin(translation: value.translation, originIndex: currentIndex)
        }
        guard dragState.isScrubbing,
          let target = dragState.targetIndex(
            translationWidth: value.translation.width,
            totalCount: totalCount
          )
        else {
          return
        }
        if target != currentIndex {
          selectIndex(target)
        }
      }
      .onEnded { _ in
        dragState.reset()
      }

    let tap = TapGesture().onEnded {
      advanceToNext()
    }

    return scrub.exclusively(before: tap)
  }

  private func advanceToNext() {
    guard totalCount > 1 else { return }
    let next = (currentIndex + 1) % totalCount
    selectIndex(next)
  }

  private func selectIndex(_ index: Int) {
    guard totalCount > 0 else { return }
    let clamped = min(max(index, 0), totalCount - 1)
    guard clamped != currentIndex else { return }
    triggerSelectionHaptic()
    onSelectIndex(clamped)
  }

  private func triggerSelectionHaptic() {
    #if os(iOS)
      PlatformHaptics.selection()
    #endif
  }
}

extension GalleryEmbedView {
  fileprivate func carouselItemSize(for image: AppBskyEmbedImages.ViewImage, height: CGFloat) -> CGSize {
    let rawAspectRatio: CGFloat = {
      guard let ratio = image.aspectRatio, ratio.height > 0 else { return 1 }
      return CGFloat(ratio.width) / CGFloat(ratio.height)
    }()
    let aspectRatio = min(max(rawAspectRatio, Self.minItemAspectRatio), Self.maxItemAspectRatio)
    return CGSize(width: height * aspectRatio, height: height)
  }

  fileprivate func carouselItemAccessibilityLabel(
    image: AppBskyEmbedImages.ViewImage,
    index: Int,
    total: Int
  ) -> String {
    guard image.alt.isEmpty else { return image.alt }
    return String(
      localized: "Image \(index + 1) of \(total)",
      comment: "Fallback label for a gallery image without alt text (current index, total)"
    )
  }

  @ViewBuilder
  fileprivate func carouselItemMedia(
    image: AppBskyEmbedImages.ViewImage,
    index: Int,
    size: CGSize
  ) -> some View {
    ZStack(alignment: .topTrailing) {
      embedCornerRadius.shape
        .fill(theme.surface(.card))
        .frame(width: size.width, height: size.height)

      if case .circle(let circle) = visibilityContext {
        CircleMediaView(
          viewImage: image,
          circle: circle,
          authorDID: authorDID,
          cornerRadius: ConcentricCornerRadius.flushInnerCorner,
          shouldBlur: isBlurred
        )
        .frame(width: size.width, height: size.height)
        .catbirdClip(embedCornerRadius)
      } else {
        let thumbURL = URL(string: image.thumb.uriString()) ?? URL(string: "about:blank")!
        carouselImageContent(thumbURL: thumbURL, size: size)
          .frame(width: size.width, height: size.height)
          .modifier(carouselZoomSourceModifier(forIndex: index))
      }
    }
  }

  @ViewBuilder
  fileprivate func carouselImageContent(thumbURL: URL, size: CGSize) -> some View {
    let request = ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: size)
    if let cached = ImageLoadingManager.shared.pipeline.cache[request]?.image {
      Image(platformImage: cached)
        .resizable()
        .scaledToFill()
        .frame(width: size.width, height: size.height)
        .catbirdClip(embedCornerRadius)
        .modifier(StrongBlurOverlayModifier(isBlurred: isBlurred, cornerRadius: embedCornerRadius))
        .contentShape(embedCornerRadius.shape)
    } else {
      LazyImage(request: request) { state in
        if let loadedImage = state.image {
          loadedImage
            .resizable()
            .scaledToFill()
            .frame(width: size.width, height: size.height)
            .catbirdClip(embedCornerRadius)
            .modifier(StrongBlurOverlayModifier(isBlurred: isBlurred, cornerRadius: embedCornerRadius))
            .contentShape(embedCornerRadius.shape)
        } else if state.error != nil {
          Image(systemName: "photo")
            .scaledToFit()
            .frame(width: size.width * 0.3, height: size.height * 0.3)
            .foregroundStyle(.secondary)
        } else {
          ProgressView()
            .scaleEffect(0.7)
        }
      }
      .pipeline(ImageLoadingManager.shared.pipeline)
    }
  }

  fileprivate func prefetchUpcomingImages(after index: Int, in allImages: [AppBskyEmbedImages.ViewImage]) {
    let urlsToPrefetch = [index + 1, index + 2].compactMap { idx -> URL? in
      guard let nextImage = allImages[safe: idx] else { return nil }
      return URL(string: nextImage.thumb.uriString())
    }
    guard !urlsToPrefetch.isEmpty else { return }
    Task {
      await ImageLoadingManager.shared.startPrefetching(urls: urlsToPrefetch)
    }
  }
}

#if os(iOS)
private struct GalleryZoomSourceModifier: ViewModifier {
  let id: String
  let cornerRadius: Radius
  let coordinator: MediaZoomCoordinator

  func body(content: Content) -> some View {
    content.mediaZoomSource(id: id, cornerRadius: cornerRadius, coordinator: coordinator)
  }
}
#elseif os(macOS)
private struct MacOSGallerySheetModifier: ViewModifier {
  let images: [AppBskyEmbedImages.ViewImage]
  @Binding var selectedImage: AppBskyEmbedImages.ViewImage?
  @Binding var currentIndex: Int
  @Binding var lastViewedIndex: Int
  @Binding var activeTransitionID: String?
  let imageTransition: Namespace.ID

  func body(content: Content) -> some View {
    content.sheet(item: $selectedImage) { initialImage in
      let startIndex = images.firstIndex { $0.id == initialImage.id } ?? 0
      GalleryViewerHost(
        images: images,
        initialIndex: startIndex,
        namespace: imageTransition,
        onIndexChange: { newIndex in
          currentIndex = newIndex
          lastViewedIndex = newIndex
          activeTransitionID = images[safe: newIndex]?.id
        },
        onDismiss: {
          DispatchQueue.main.async {
            selectedImage = nil
          }
        }
      )
      .onAppear {
        activeTransitionID = initialImage.id
      }
    }
  }
}

/// Hosts EnhancedImageViewer with its own page index seeded at presentation,
/// so the open page does not depend on parent @State writes propagating into
/// the cover's captured closures.
private struct GalleryViewerHost: View {
  let images: [AppBskyEmbedImages.ViewImage]
  let initialIndex: Int
  let namespace: Namespace.ID
  let onIndexChange: (Int) -> Void
  let onDismiss: () -> Void

  @State private var index: Int
  @State private var isPresented = true

  init(
    images: [AppBskyEmbedImages.ViewImage],
    initialIndex: Int,
    namespace: Namespace.ID,
    onIndexChange: @escaping (Int) -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.images = images
    self.initialIndex = initialIndex
    self.namespace = namespace
    self.onIndexChange = onIndexChange
    self.onDismiss = onDismiss
    self._index = State(initialValue: initialIndex)
  }

  var body: some View {
    NavigationStack {
      EnhancedImageViewer(
        images: images,
        initialImageId: images[safe: initialIndex]?.id ?? "",
        currentIndex: Binding(
          get: { index },
          set: { newIndex in
            index = newIndex
            onIndexChange(newIndex)
          }
        ),
        isPresented: Binding(
          get: { isPresented },
          set: { newValue in
            if !newValue {
              isPresented = false
              onDismiss()
            }
          }
        ),
        namespace: namespace
      )
    }
  }
}
#endif

private struct GalleryHideImageActionModifier: ViewModifier {
  let isEnabled: Bool
  let action: () -> Void

  @ViewBuilder
  func body(content: Content) -> some View {
    if isEnabled {
      content.accessibilityAction(named: Text(CatbirdAccessibilityCopy.hideImageAction), action)
    } else {
      content
    }
  }
}
