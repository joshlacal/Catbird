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

struct GalleryEmbedView: View {
  let gallery: AppBskyEmbedGallery.View
  let shouldBlur: Bool
  var visibilityContext: PostVisibilityContext = .public
  var authorDID: DID? = nil
  @State private var isBlurred: Bool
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
  @Environment(\.embedCornerRadius) private var embedCornerRadius

  #if os(iOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  #endif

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

    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(spacing: Self.itemSpacing) {
        ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
          carouselItem(image: image, index: index, allImages: images, height: height)
        }
      }
    }
    .frame(height: height)
    .fixedSize(horizontal: false, vertical: true)
#if os(iOS)
    .fullScreenCover(item: $selectedImage) { initialImage in
      viewerContent(images: images, initialImage: initialImage)
    }
#elseif os(macOS)
    .sheet(item: $selectedImage) { initialImage in
      viewerContent(images: images, initialImage: initialImage)
    }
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
    let stateValue: String? = shouldBlur
      ? (isBlurred ? CatbirdAccessibilityCopy.hiddenImageState : CatbirdAccessibilityCopy.visibleImageState)
      : nil
    let hint = isBlurred
      ? CatbirdAccessibilityCopy.revealHiddenImageHint
      : CatbirdAccessibilityCopy.openImageFullscreenHint
    return AccessibilityPresentation(stateValue: stateValue, hint: hint)
  }

  private func openFullscreen(image: AppBskyEmbedImages.ViewImage, at index: Int) {
    currentIndex = index
    lastViewedIndex = index
    selectedImage = image
    activeTransitionID = image.id
  }

  @ViewBuilder
  private func carouselItem(
    image: AppBskyEmbedImages.ViewImage, index: Int, allImages: [AppBskyEmbedImages.ViewImage], height: CGFloat
  ) -> some View {
    let total = allImages.count
    let rawAspectRatio: CGFloat = {
      guard let ratio = image.aspectRatio, ratio.height > 0 else { return 1 }
      return CGFloat(ratio.width) / CGFloat(ratio.height)
    }()
    let aspectRatio = min(max(rawAspectRatio, Self.minItemAspectRatio), Self.maxItemAspectRatio)
    let width = height * aspectRatio
    let accessibility = Self.accessibilityPresentation(shouldBlur: shouldBlur, isBlurred: isBlurred)

    ZStack(alignment: .topTrailing) {
      embedCornerRadius.shape
        .fill(Color.gray.opacity(0.1))
        .frame(width: width, height: height)

      let thumbURL = URL(string: image.thumb.uriString()) ?? URL(string: "about:blank")!
      let request = ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: CGSize(width: width, height: height))

      if case .circle(let circle) = visibilityContext {
        CircleMediaView(
          viewImage: image,
          circle: circle,
          authorDID: authorDID,
          cornerRadius: ConcentricCornerRadius.flushInnerCorner,
          shouldBlur: isBlurred
        )
        .frame(width: width, height: height)
        .catbirdClip(embedCornerRadius)
      } else if let cached = ImageLoadingManager.shared.pipeline.cache[request]?.image {
        Image(platformImage: cached)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .frame(width: width, height: height)
          .catbirdClip(embedCornerRadius)
          .modifier(StrongBlurOverlayModifier(isBlurred: isBlurred, cornerRadius: embedCornerRadius))
          .contentShape(embedCornerRadius.shape)
          .matchedTransitionSource(id: image.id, in: imageTransition) { source in
            source
              .clipShape(embedCornerRadius.shape)
          }
      } else {
        LazyImage(request: request) { state in
          if let loadedImage = state.image {
            loadedImage
              .resizable()
              .aspectRatio(contentMode: .fill)
              .frame(width: width, height: height)
              .catbirdClip(embedCornerRadius)
              .modifier(StrongBlurOverlayModifier(isBlurred: isBlurred, cornerRadius: embedCornerRadius))
              .contentShape(embedCornerRadius.shape)
              .matchedTransitionSource(id: image.id, in: imageTransition) { source in
                source
                  .clipShape(embedCornerRadius.shape)
              }
          } else if state.error != nil {
            Image(systemName: "photo")
              .aspectRatio(contentMode: .fit)
              .frame(width: width * 0.3, height: height * 0.3)
              .foregroundStyle(.secondary)
          } else {
            ProgressView()
              .scaleEffect(0.7)
          }
        }
        .pipeline(ImageLoadingManager.shared.pipeline)
      }
      if total > 1 {
        Text(verbatim: "\(index + 1)/\(total)")
          .appFont(AppTextRole.caption2.weight(.medium))
          .foregroundStyle(.white)
          .padding(.horizontal, Space.sm)
          .padding(.vertical, Space.hairline)
          .background(Color.black.opacity(0.55), in: Radius.capsule)
          .padding(Space.xs)
          .allowsHitTesting(false)
      }
    }
    .frame(width: width, height: height)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      image.alt.isEmpty
        ? String(
          localized: "Image \(index + 1) of \(total)",
          comment: "Fallback accessibility label for a gallery image without alt text — first variable is current image number, second is total images"
        )
        : image.alt
    )
    .accessibilityAddTraits([.isImage, .isButton])
    .accessibilityValue(accessibility.stateValue ?? "")
    .accessibilityHint(accessibility.hint)
    .accessibilityAction {
      if isBlurred {
        isBlurred = false
      } else {
        openFullscreen(image: image, at: index)
      }
    }
    .accessibilityAction(
      named: Text(
        isBlurred
          ? CatbirdAccessibilityCopy.revealImageAction
          : CatbirdAccessibilityCopy.openFullscreenAction
      )
    ) {
      if isBlurred {
        isBlurred = false
      } else {
        openFullscreen(image: image, at: index)
      }
    }
    .modifier(
      GalleryHideImageActionModifier(
        isEnabled: shouldBlur && !isBlurred,
        action: { isBlurred = true }
      )
    )
    .imagePreviewContextMenu(image, isEnabled: !isBlurred && visibilityContext == .public) {
      openFullscreen(image: image, at: index)
    }
    .onTapGesture {
      if isBlurred {
        isBlurred = false
      } else {
        openFullscreen(image: image, at: index)
      }
    }
    .onAppear {
      let nextIndices = [index + 1, index + 2]
      let urlsToPrefetch = nextIndices.compactMap { idx -> URL? in
        guard let nextImage = allImages[safe: idx] else { return nil }
        return URL(string: nextImage.thumb.uriString())
      }
      if !urlsToPrefetch.isEmpty {
        Task {
          await ImageLoadingManager.shared.startPrefetching(urls: urlsToPrefetch)
        }
      }
    }
  }

  // MARK: - Fullscreen Viewer

  @ViewBuilder
  private func viewerContent(
    images: [AppBskyEmbedImages.ViewImage], initialImage: AppBskyEmbedImages.ViewImage
  ) -> some View {
    // Derive the start index from the presented item itself: the cover content
    // is built with view closures captured from the pre-tap render, so reading
    // currentIndex here races the @State write from the tap handler and the
    // viewer can open on the wrong page (header/alt showing item 1).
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
#if os(iOS)
    .ignoresSafeArea()
    .navigationTransition(
      .zoom(sourceID: images[safe: index]?.id ?? "", in: namespace)
    )
#endif
  }
}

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
