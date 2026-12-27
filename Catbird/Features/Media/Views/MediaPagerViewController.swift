#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Full-Screen Pager View Controller

  @MainActor
  public final class MediaPagerViewController: UIViewController {
    let items: [MediaViewerItem]
    let imageLoader: MediaImageLoader
    let placeholderImages: [String: UIImage]
    private let fontManager: FontManager
    private let viewerTheme: CatbirdThemeColors
    private var onDidDismiss: (@MainActor () -> Void)?
    private var didNotifyDismissal = false

    public private(set) var currentIndex: Int

    let pageViewController: UIPageViewController
    var pageCache: [Int: ZoomableMediaPageViewController] = [:]
    weak var pagingScrollView: UIScrollView?
    var isTransitioningPages = false

    // Chrome UI ("1 of N" leading; Live Text, Share, Close trailing -> max 3 buttons)
    let chromeContainer = UIView()
    let topGradientLayer = CAGradientLayer()
    let counterLabel = UILabel()
    let liveTextButton = UIButton(type: .system)
    let shareButton = UIButton(type: .system)
    let closeButton = UIButton(type: .system)
    let trailingStack = UIStackView()
    let altTextPill = AltTextPillButton(type: .system)

    var isChromeHidden = false {
      didSet { setNeedsStatusBarAppearanceUpdate() }
    }

    public override var prefersStatusBarHidden: Bool { isChromeHidden }
    public override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    public override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

    public var currentMediaID: String? {
      guard items.indices.contains(currentIndex) else { return nil }
      return items[currentIndex].id
    }

    public var currentZoomScale: CGFloat {
      pageCache[currentIndex]?.zoomScale ?? 1.0
    }

    public var isActivelyPaging: Bool {
      if isTransitioningPages { return true }
      guard let scroll = pagingScrollView else { return false }
      if scroll.isDragging || scroll.isDecelerating { return true }
      let panState = scroll.panGestureRecognizer.state
      return panState == .began || panState == .changed
    }

    var currentPageForTesting: ZoomableMediaPageViewController? { pageCache[currentIndex] }
    var chromeAlphaForTesting: CGFloat { chromeContainer.alpha }
    var altTextPillHiddenForTesting: Bool { altTextPill.isHidden }
    var counterTextForTesting: String? { counterLabel.text }
    var counterHiddenForTesting: Bool { counterLabel.isHidden }

    var canvasColor: UIColor { UIColor(viewerTheme.surface(.canvas)) }
    var foregroundColor: UIColor { UIColor(viewerTheme.text(.primary)) }
    var activeHighlightColor: UIColor { UIColor(viewerTheme.semantic(.warning)) }

    public convenience init(
      items: [MediaViewerItem],
      initialIndex: Int,
      imageLoader: MediaImageLoader
    ) {
      self.init(
        items: items,
        initialIndex: initialIndex,
        imageLoader: imageLoader,
        placeholderImages: [:],
        fontManager: .environmentDefault,
        theme: MediaZoomCoordinator.defaultDarkViewerTheme(),
        onDidDismiss: nil
      )
    }

    init(
      items: [MediaViewerItem],
      initialIndex: Int,
      imageLoader: MediaImageLoader,
      placeholderImages: [String: UIImage],
      fontManager: FontManager,
      theme: CatbirdThemeColors,
      onDidDismiss: (@MainActor () -> Void)?
    ) {
      self.items = items
      self.currentIndex = items.isEmpty ? 0 : min(max(0, initialIndex), items.count - 1)
      self.imageLoader = imageLoader
      self.placeholderImages = placeholderImages
      self.fontManager = fontManager
      self.viewerTheme = theme
      self.onDidDismiss = onDidDismiss
      self.pageViewController = UIPageViewController(
        transitionStyle: .scroll,
        navigationOrientation: .horizontal,
        options: [.interPageSpacing: Space.xl]
      )
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
      notifyDismissedIfNeeded()
    }

    public override func viewDidLoad() {
      super.viewDidLoad()
      overrideUserInterfaceStyle = .dark
      view.backgroundColor = canvasColor

      setupPageViewController()
      setupTopChrome()
      setupAltTextPill()
      activateChromeConstraints()
      applyDynamicTypography()
      updateChromeForCurrentPage()
      preloadNeighbors(around: currentIndex)

      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
        self.applyDynamicTypography()
      }
    }

    public override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      topGradientLayer.frame = chromeContainer.bounds
    }

    public override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      guard let coordinator = transitionCoordinator else { return }
      chromeContainer.alpha = 0
      altTextPill.alpha = 0
      coordinator.animate(alongsideTransition: { [weak self] _ in
        guard let self else { return }
        self.chromeContainer.alpha = self.isChromeHidden ? 0 : 1
        self.altTextPill.alpha = (!self.isChromeHidden && self.currentHasAltText) ? 1 : 0
      })
    }

    public override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      // Fade toolbar out alongside interactive pull-to-dismiss so "1 of N" never
      // shrinks onto the feed thumbnail; restore cleanly if the user cancels the pull.
      guard isBeingDismissed, let coordinator = transitionCoordinator else { return }
      coordinator.animate(alongsideTransition: { [weak self] _ in
        self?.chromeContainer.alpha = 0
        self?.altTextPill.alpha = 0
      })
      coordinator.notifyWhenInteractionChanges { [weak self] context in
        guard let self, context.isCancelled else { return }
        self.animateChromeVisibility(hidden: self.isChromeHidden)
      }
    }

    public override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      if isBeingDismissed || presentingViewController == nil {
        notifyDismissedIfNeeded()
      }
    }

    public override var keyCommands: [UIKeyCommand]? {
      var commands = [
        UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(didTapClose))
      ]
      if items.count > 1 {
        commands.append(
          UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(navigatePreviousPage))
        )
        commands.append(
          UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(navigateNextPage))
        )
      }
      return commands
    }

    public override func accessibilityPerformEscape() -> Bool {
      dismiss(animated: true)
      return true
    }

    func containsMediaID(_ mediaID: String) -> Bool {
      items.contains { $0.id == mediaID }
    }

    func currentAlignmentRect(in targetView: UIView) -> CGRect? {
      pageCache[currentIndex]?.currentImageAlignmentRect(in: targetView)
    }

    func setCurrentIndexForTesting(_ index: Int) {
      guard items.indices.contains(index) else { return }
      currentIndex = index
      let page = pageController(for: index)
      if isViewLoaded {
        pageViewController.setViewControllers([page], direction: .forward, animated: false)
        updateChromeForCurrentPage()
      }
    }

    func updateCurrentIndex(_ newIndex: Int) {
      currentIndex = newIndex
    }

    func makePageController(for index: Int) -> ZoomableMediaPageViewController {
      let item = items[index]
      let page = ZoomableMediaPageViewController(
        index: index,
        totalCount: items.count,
        item: item,
        placeholderImage: placeholderImages[item.id],
        imageLoader: imageLoader,
        spinnerColor: foregroundColor,
        fontManager: fontManager,
        theme: viewerTheme
      )
      page.onSingleTap = { [weak self] in self?.toggleChrome() }
      page.onZoomChanged = { [weak self] scale in
        guard let self else { return }
        self.pagingScrollView?.isScrollEnabled = (self.items.count > 1) && (scale <= 1.01)
      }
      page.onLiveTextAvailabilityChanged = { [weak self, weak page] available, active in
        guard let self, page?.pageIndex == self.currentIndex else { return }
        self.updateLiveTextButton(available: available, active: active)
      }
      return page
    }

    func resolvedFontManager() -> FontManager { fontManager }
    func resolvedViewerTheme() -> CatbirdThemeColors { viewerTheme }

    private func notifyDismissedIfNeeded() {
      guard !didNotifyDismissal else { return }
      didNotifyDismissal = true
      let callback = onDidDismiss
      onDidDismiss = nil
      callback?()
    }
  }

  // MARK: - Zoom Options & Policy

  extension MediaPagerViewController {
    static func makeZoomOptions(
      for viewer: MediaPagerViewController,
      dimmingColor: UIColor
    ) -> UIViewController.Transition.ZoomOptions {
      let options = UIViewController.Transition.ZoomOptions()
      options.dimmingColor = dimmingColor
      options.alignmentRectProvider = { [weak viewer] context in
        guard let viewer else { return nil }
        return viewer.currentAlignmentRect(in: context.zoomedViewController.view)
      }
      options.interactiveDismissShouldBegin = { [weak viewer] context in
        guard let viewer else { return false }
        let startedOnControl = Self.touchStartedOnControl(
          at: context.location,
          in: viewer.view
        )
        return shouldBeginInteractiveDismiss(
          willBegin: context.willBegin,
          zoomScale: viewer.currentZoomScale,
          isActivelyPaging: viewer.isActivelyPaging,
          velocity: context.velocity,
          startedOnControl: startedOnControl
        )
      }
      return options
    }

    /// Pure velocity-cone & gesture-gate policy for `interactiveDismissShouldBegin`.
    static func shouldBeginInteractiveDismiss(
      willBegin: Bool,
      zoomScale: CGFloat,
      isActivelyPaging: Bool,
      velocity: CGVector,
      startedOnControl: Bool = false
    ) -> Bool {
      guard willBegin, !startedOnControl else { return false }
      guard zoomScale <= 1.01, !isActivelyPaging else { return false }
      let speed = hypot(velocity.dx, velocity.dy)
      return speed < 12 || (velocity.dy > 0 && abs(velocity.dy) > abs(velocity.dx) * 1.15)
    }

    private static func touchStartedOnControl(at location: CGPoint, in rootView: UIView?) -> Bool {
      guard let rootView, let hit = rootView.hitTest(location, with: nil) else { return false }
      var cursor: UIView? = hit
      while let current = cursor, current !== rootView {
        if current is UIControl { return true }
        cursor = current.superview
      }
      return false
    }
  }

  // MARK: - UIPageViewControllerDataSource & Delegate

  extension MediaPagerViewController: UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    public func pageViewController(
      _ pageViewController: UIPageViewController,
      viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
      guard let page = viewController as? ZoomableMediaPageViewController, page.pageIndex > 0 else { return nil }
      return pageController(for: page.pageIndex - 1)
    }

    public func pageViewController(
      _ pageViewController: UIPageViewController,
      viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
      guard let page = viewController as? ZoomableMediaPageViewController,
        page.pageIndex + 1 < items.count
      else { return nil }
      return pageController(for: page.pageIndex + 1)
    }

    public func pageViewController(
      _ pageViewController: UIPageViewController,
      willTransitionTo pendingViewControllers: [UIViewController]
    ) {
      isTransitioningPages = true
    }

    public func pageViewController(
      _ pageViewController: UIPageViewController,
      didFinishAnimating finished: Bool,
      previousViewControllers: [UIViewController],
      transitionCompleted completed: Bool
    ) {
      isTransitioningPages = false
      guard completed,
        let visible = pageViewController.viewControllers?.first as? ZoomableMediaPageViewController
      else { return }
      for prev in previousViewControllers {
        (prev as? ZoomableMediaPageViewController)?.resetZoom(animated: false)
      }
      updateCurrentIndex(visible.pageIndex)
      if visible.loadState == .failed {
        visible.preloadImageIfNeeded()
      }
      pagingScrollView?.isScrollEnabled = (items.count > 1) && (visible.zoomScale <= 1.01)
      updateChromeForCurrentPage()
      preloadNeighbors(around: currentIndex)
      announceCurrentPageForVoiceOver()
    }
  }
#endif
