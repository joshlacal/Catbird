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
    enum LoadState: Equatable, Sendable {
      case idle
      case loading
      case loaded
      case failed
    }

    let pageIndex: Int
    let totalCount: Int
    let item: MediaViewerItem
    private let placeholderImage: UIImage?
    private let imageLoader: MediaImageLoader
    let spinnerColor: UIColor
    let fontManager: FontManager
    let viewerTheme: CatbirdThemeColors

    let scrollView = UIScrollView()
    let imageView = UIImageView()
    let spinner = UIActivityIndicatorView(style: .medium)
    let errorContainerView = UIStackView()
    let errorIconView = UIImageView()
    let errorMessageLabel = UILabel()
    let retryButton = UIButton(type: .system)
    let compactRetryButton = UIButton(type: .system)

    private var loadTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0
    private var analysisTask: Task<Void, Never>?
    private var lastLaidOutBoundsSize: CGSize = .zero

    var onSingleTap: (() -> Void)?
    var onZoomChanged: ((CGFloat) -> Void)?
    var onLiveTextAvailabilityChanged: ((Bool, Bool) -> Void)?

    private(set) var loadedImage: UIImage?
    private(set) var loadState: LoadState = .idle
    private(set) var hasLiveTextContent = false
    private(set) var isLiveTextHighlighted = false

    #if canImport(VisionKit)
      private static let sharedImageAnalyzer: ImageAnalyzer? = ImageAnalyzer.isSupported ? ImageAnalyzer() : nil
      let liveTextInteraction: ImageAnalysisInteraction? =
        ImageAnalyzer.isSupported ? ImageAnalysisInteraction() : nil
    #endif

    var shareableImage: UIImage? { loadedImage ?? imageView.image }
    var zoomScale: CGFloat { scrollView.zoomScale }
    var scrollViewForTesting: UIScrollView { scrollView }
    var imageViewForTesting: UIImageView { imageView }
    var isLoadTaskActiveForTesting: Bool { loadTask != nil }
    var retryButtonForTesting: UIButton { retryButton }
    var compactRetryButtonForTesting: UIButton { compactRetryButton }
    var errorContainerForTesting: UIView { errorContainerView }

    init(
      index: Int,
      totalCount: Int = 1,
      item: MediaViewerItem,
      placeholderImage: UIImage? = nil,
      imageLoader: MediaImageLoader,
      spinnerColor: UIColor,
      fontManager: FontManager = .environmentDefault,
      theme: CatbirdThemeColors? = nil
    ) {
      self.pageIndex = index
      self.totalCount = totalCount
      self.item = item
      self.placeholderImage = placeholderImage
      self.imageLoader = imageLoader
      self.spinnerColor = spinnerColor
      self.fontManager = fontManager
      self.viewerTheme = theme ?? MediaZoomCoordinator.defaultDarkViewerTheme()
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
      overrideUserInterfaceStyle = .dark
      view.backgroundColor = .clear
      setupScrollView()
      setupImageView()
      setupSpinner()
      setupErrorStateViews()
      applyErrorTypography()
      setupTapGestures()
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
        self.applyErrorTypography()
      }
      if loadedImage == nil && loadTask == nil {
        seedSynchronousCacheAndLoadFullImage()
      } else {
        updateErrorStateUI()
      }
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

    @objc func retryLoad() {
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

    // MARK: Image Loading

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
      loadState = .loading
      updateErrorStateUI()
      if imageView.image == nil {
        if let placeholderImage {
          applyImage(placeholderImage, isFinal: false)
        } else if let thumbURL = item.thumbnailURL, let thumbCached = imageLoader.cachedImage(thumbURL) {
          applyImage(thumbCached, isFinal: false)
        }
      }
      if imageView.image == nil && isViewLoaded {
        spinner.startAnimating()
      }

      loadGeneration &+= 1
      let generation = loadGeneration
      let url = item.fullURL
      let loader = imageLoader
      loadTask = Task { [weak self] in
        defer {
          if self?.loadGeneration == generation {
            self?.loadTask = nil
          }
        }
        do {
          let decoded = try await loader.loadImage(url)
          guard !Task.isCancelled, let self, self.loadGeneration == generation else { return }
          self.applyImage(decoded, isFinal: true)
        } catch {
          guard !Task.isCancelled, let self, self.loadGeneration == generation else { return }
          zoomPageLogger.error("Failed to load full-res image: \(error.localizedDescription, privacy: .public)")
          self.handleLoadFailure()
        }
      }
    }

    private func applyImage(_ image: UIImage, isFinal: Bool) {
      imageView.image = image
      if isFinal {
        loadedImage = image
        loadState = .loaded
        spinner.stopAnimating()
        updateErrorStateUI()
        analyzeLiveTextIfSupported(image)
      }
      if isViewLoaded {
        configureBaseFittedLayout()
      }
    }

    private func handleLoadFailure() {
      spinner.stopAnimating()
      loadState = .failed
      updateErrorStateUI()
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
#endif
