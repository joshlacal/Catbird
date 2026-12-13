#if os(iOS)
  import AVFoundation
  import OSLog
  import UIKit
  #if canImport(VisionKit)
    import VisionKit
  #endif

  private let zoomPageLogger = Logger(subsystem: "blue.catbird", category: "ZoomableMediaPage")

  // MARK: - Single Zoomable Page (1x Pan-Gated UIScrollView + Live Text)

  @MainActor
  final class ZoomableMediaPageViewController: UIViewController {
    let pageIndex: Int
    private let totalCount: Int
    private let item: MediaViewerItem
    private let placeholderImage: UIImage?
    private let imageLoader: MediaImageLoader
    private let spinnerColor: UIColor

    let scrollView = UIScrollView()
    let imageView = UIImageView()
    let spinner = UIActivityIndicatorView(style: .medium)

    private var loadTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?
    private var lastLaidOutBoundsSize: CGSize = .zero

    var onSingleTap: (() -> Void)?
    var onZoomChanged: ((CGFloat) -> Void)?
    var onLiveTextAvailabilityChanged: ((Bool, Bool) -> Void)?

    private(set) var loadedImage: UIImage?
    private(set) var hasLiveTextContent = false
    private(set) var isLiveTextHighlighted = false

    #if canImport(VisionKit)
      private static let sharedImageAnalyzer: ImageAnalyzer? = ImageAnalyzer.isSupported ? ImageAnalyzer() : nil
      private let liveTextInteraction: ImageAnalysisInteraction? =
        ImageAnalyzer.isSupported ? ImageAnalysisInteraction() : nil
    #endif

    var zoomScale: CGFloat { scrollView.zoomScale }
    var scrollViewForTesting: UIScrollView { scrollView }
    var imageViewForTesting: UIImageView { imageView }

    init(
      index: Int,
      totalCount: Int = 1,
      item: MediaViewerItem,
      placeholderImage: UIImage? = nil,
      imageLoader: MediaImageLoader,
      spinnerColor: UIColor
    ) {
      self.pageIndex = index
      self.totalCount = totalCount
      self.item = item
      self.placeholderImage = placeholderImage
      self.imageLoader = imageLoader
      self.spinnerColor = spinnerColor
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
      loadTask?.cancel()
      analysisTask?.cancel()
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .clear
      setupScrollView()
      setupImageView()
      setupSpinner()
      setupTapGestures()
      seedSynchronousCacheAndLoadFullImage()
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      if scrollView.frame != view.bounds {
        scrollView.frame = view.bounds
      }
      if view.bounds.size != lastLaidOutBoundsSize {
        lastLaidOutBoundsSize = view.bounds.size
        if scrollView.zoomScale <= 1.001 {
          configureBaseFittedLayout()
        } else {
          scrollView.contentInset = centeringInsets(for: scrollView.contentSize, in: view.bounds.size)
        }
      }
    }

    func preloadImageIfNeeded() {
      guard loadTask == nil, loadedImage == nil else { return }
      seedSynchronousCacheAndLoadFullImage()
    }

    func resetZoom(animated: Bool) {
      guard isViewLoaded else { return }
      if scrollView.zoomScale > 1.001 {
        scrollView.setZoomScale(1.0, animated: animated)
      }
      if !animated {
        configureBaseFittedLayout()
      }
    }

    /// Returns the exact fitted image frame in `targetView` coordinates for `alignmentRectProvider`.
    func currentImageAlignmentRect(in targetView: UIView) -> CGRect? {
      view.layoutIfNeeded()
      if imageView.bounds.width > 1, imageView.bounds.height > 1 {
        return imageView.convert(imageView.bounds, to: targetView)
      }
      guard let aspect = resolvedAspectRatio else { return nil }
      let localFitted = AVMakeRect(aspectRatio: aspect, insideRect: view.bounds)
      return view.convert(localFitted, to: targetView)
    }

    func toggleLiveTextHighlight() {
      #if canImport(VisionKit)
        guard let interaction = liveTextInteraction, hasLiveTextContent else { return }
        isLiveTextHighlighted.toggle()
        interaction.isSupplementaryInterfaceHidden = true
        interaction.preferredInteractionTypes = isLiveTextHighlighted ? .automatic : []
        interaction.selectableItemsHighlighted = isLiveTextHighlighted
        onLiveTextAvailabilityChanged?(hasLiveTextContent, isLiveTextHighlighted)
      #endif
    }

    // MARK: Setup & Image Loading

    private func setupScrollView() {
      // `.never` is critical so safe-area insets never shift contentInset off AVMakeRect.
      scrollView.contentInsetAdjustmentBehavior = .never
      scrollView.delegate = self
      scrollView.minimumZoomScale = 1.0
      scrollView.maximumZoomScale = 5.0
      scrollView.showsHorizontalScrollIndicator = false
      scrollView.showsVerticalScrollIndicator = false
      scrollView.bouncesZoom = true
      scrollView.bounces = true
      scrollView.decelerationRate = .fast
      scrollView.backgroundColor = .clear
      scrollView.frame = view.bounds
      scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      // KEY FIX: Disable inner scroll pan at 1x zoom so it never steals pull-to-dismiss or paging.
      scrollView.panGestureRecognizer.isEnabled = false
      view.addSubview(scrollView)
    }

    private func setupImageView() {
      imageView.contentMode = .scaleAspectFit
      imageView.clipsToBounds = true
      imageView.isUserInteractionEnabled = true
      imageView.isAccessibilityElement = true
      imageView.accessibilityTraits = .image
      imageView.accessibilityLabel =
        item.altText
        ?? String(
          localized: "Image \(pageIndex + 1) of \(totalCount)",
          comment:
            "Fallback accessibility label for an image without alt text — first variable is current image number, second is total images"
        )
      if totalCount > 1 {
        imageView.accessibilityValue = String(
          localized: "\(pageIndex + 1) of \(totalCount)",
          comment: "Image viewer header counter — first variable is current image number, second is total images"
        )
      }
      scrollView.addSubview(imageView)

      #if canImport(VisionKit)
        if let interaction = liveTextInteraction {
          interaction.preferredInteractionTypes = []
          interaction.isSupplementaryInterfaceHidden = true
          imageView.addInteraction(interaction)
        }
      #endif
    }

    private func setupSpinner() {
      spinner.color = spinnerColor
      spinner.hidesWhenStopped = true
      spinner.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(spinner)
      NSLayoutConstraint.activate([
        spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
      ])
    }

    var resolvedAspectRatio: CGSize? {
      if let img = imageView.image, img.size.width > 0, img.size.height > 0 { return img.size }
      if let aspect = item.aspectRatio, aspect.width > 0, aspect.height > 0 { return aspect }
      return nil
    }

    private func seedSynchronousCacheAndLoadFullImage() {
      if let fullCached = imageLoader.cachedImage(item.fullURL) {
        applyImage(fullCached, isFinal: true)
        return
      }
      if let placeholderImage {
        applyImage(placeholderImage, isFinal: false)
      } else if let thumbURL = item.thumbnailURL, let thumbCached = imageLoader.cachedImage(thumbURL) {
        applyImage(thumbCached, isFinal: false)
      } else if isViewLoaded {
        spinner.startAnimating()
      }

      let url = item.fullURL
      let loader = imageLoader
      loadTask = Task { [weak self] in
        do {
          let decoded = try await loader.loadImage(url)
          guard !Task.isCancelled else { return }
          self?.applyImage(decoded, isFinal: true)
        } catch {
          guard !Task.isCancelled else { return }
          zoomPageLogger.error("Failed to load full-res image: \(error.localizedDescription, privacy: .public)")
          self?.spinner.stopAnimating()
        }
      }
    }

    private func applyImage(_ image: UIImage, isFinal: Bool) {
      imageView.image = image
      if isFinal {
        loadedImage = image
        spinner.stopAnimating()
        analyzeLiveTextIfSupported(image)
      }
      if isViewLoaded {
        configureBaseFittedLayout()
      }
    }

    private func analyzeLiveTextIfSupported(_ image: UIImage) {
      #if canImport(VisionKit)
        guard let analyzer = Self.sharedImageAnalyzer, let interaction = liveTextInteraction else { return }
        analysisTask?.cancel()
        analysisTask = Task { [weak self] in
          let config = ImageAnalyzer.Configuration([.text, .machineReadableCode])
          guard let analysis = try? await analyzer.analyze(image, configuration: config),
            !Task.isCancelled,
            let self
          else { return }
          interaction.analysis = analysis
          interaction.isSupplementaryInterfaceHidden = true
          interaction.preferredInteractionTypes = self.isLiveTextHighlighted ? .automatic : []
          interaction.selectableItemsHighlighted = self.isLiveTextHighlighted
          let hasContent = analysis.hasResults(for: .text) || analysis.hasResults(for: .machineReadableCode)
          self.hasLiveTextContent = hasContent
          self.onLiveTextAvailabilityChanged?(hasContent, self.isLiveTextHighlighted)
        }
      #endif
    }

    #if canImport(VisionKit)
      var hasActiveLiveTextSelection: Bool {
        liveTextInteraction?.hasActiveTextSelection == true
      }
    #endif
  }

  // MARK: - Gestures, Layout & UIScrollViewDelegate

  extension ZoomableMediaPageViewController: UIScrollViewDelegate, UIGestureRecognizerDelegate {
    /// Sizes `imageView` strictly to `AVMakeRect` at 1x zoom and centers via `contentInset`.
    func configureBaseFittedLayout() {
      guard !scrollView.isZooming,
        !scrollView.isZoomBouncing,
        scrollView.zoomScale <= 1.001,
        view.bounds.width > 0,
        view.bounds.height > 0,
        let aspect = resolvedAspectRatio
      else { return }

      let containerRect = CGRect(origin: .zero, size: view.bounds.size)
      let fitted = AVMakeRect(aspectRatio: aspect, insideRect: containerRect)
      scrollView.zoomScale = 1.0
      imageView.transform = .identity
      imageView.frame = CGRect(origin: .zero, size: fitted.size)
      scrollView.contentSize = fitted.size

      let insets = centeringInsets(for: fitted.size, in: containerRect.size)
      scrollView.contentInset = insets
      scrollView.contentOffset = CGPoint(x: -insets.left, y: -insets.top)
      scrollView.panGestureRecognizer.isEnabled = false
    }

    func centeringInsets(for contentSize: CGSize, in boundsSize: CGSize) -> UIEdgeInsets {
      let horizontalInset = max(0, (boundsSize.width - contentSize.width) * 0.5)
      let verticalInset = max(0, (boundsSize.height - contentSize.height) * 0.5)
      return UIEdgeInsets(top: verticalInset, left: horizontalInset, bottom: verticalInset, right: horizontalInset)
    }

    func setupTapGestures() {
      let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
      doubleTap.numberOfTapsRequired = 2

      let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
      singleTap.numberOfTapsRequired = 1
      singleTap.require(toFail: doubleTap)
      singleTap.delegate = self

      scrollView.addGestureRecognizer(doubleTap)
      scrollView.addGestureRecognizer(singleTap)
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
      guard imageView.bounds.width > 0, imageView.bounds.height > 0 else { return }
      if scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 {
        scrollView.setZoomScale(scrollView.minimumZoomScale, animated: !CatbirdUIMotion.isReduceMotionEnabled)
        return
      }
      let tapInImage = recognizer.location(in: imageView)
      let clamped = CGPoint(
        x: min(max(0, tapInImage.x), imageView.bounds.width),
        y: min(max(0, tapInImage.y), imageView.bounds.height)
      )
      let targetScale: CGFloat = min(scrollView.maximumZoomScale, 2.75)
      let zoomWidth = scrollView.bounds.width / targetScale
      let zoomHeight = scrollView.bounds.height / targetScale
      let zoomRect = CGRect(
        x: clamped.x - (zoomWidth * 0.5),
        y: clamped.y - (zoomHeight * 0.5),
        width: zoomWidth,
        height: zoomHeight
      )
      scrollView.panGestureRecognizer.isEnabled = true
      scrollView.zoom(to: zoomRect, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    @objc private func handleSingleTap() {
      #if canImport(VisionKit)
        if hasActiveLiveTextSelection { return }
      #endif
      onSingleTap?()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      !(touch.view is UIControl)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
      // Re-enable pan immediately so two-finger pinch + simultaneous drag works mid-pinch.
      scrollView.panGestureRecognizer.isEnabled = true
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
      scrollView.contentInset = centeringInsets(for: scrollView.contentSize, in: scrollView.bounds.size)
      if !scrollView.isZooming {
        scrollView.panGestureRecognizer.isEnabled = scrollView.zoomScale > 1.01
      }
      onZoomChanged?(scrollView.zoomScale)
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
      let isZoomed = scale > 1.01
      scrollView.panGestureRecognizer.isEnabled = isZoomed
      if !isZoomed { configureBaseFittedLayout() }
      onZoomChanged?(scale)
    }
  }
#endif
