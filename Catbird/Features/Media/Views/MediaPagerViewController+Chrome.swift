#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Layout, Chrome & Actions

  extension MediaPagerViewController {
    var currentHasAltText: Bool {
      guard items.indices.contains(currentIndex),
        let alt = items[currentIndex].altText?.trimmingCharacters(in: .whitespacesAndNewlines)
      else { return false }
      return !alt.isEmpty
    }

    func setupPageViewController() {
      addChild(pageViewController)
      pageViewController.view.translatesAutoresizingMaskIntoConstraints = false
      pageViewController.view.backgroundColor = .clear
      view.addSubview(pageViewController.view)
      NSLayoutConstraint.activate([
        pageViewController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        pageViewController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        pageViewController.view.topAnchor.constraint(equalTo: view.topAnchor),
        pageViewController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
      ])
      pageViewController.didMove(toParent: self)

      if items.count > 1 { pageViewController.dataSource = self }
      pageViewController.delegate = self

      // Reference UIPageViewController's internal scroll view without overwriting its delegate.
      if let scroll = pageViewController.view.subviews.first(where: { $0 is UIScrollView }) as? UIScrollView {
        pagingScrollView = scroll
        scroll.isScrollEnabled = items.count > 1
        scroll.alwaysBounceVertical = false
      }

      let initialPage = pageController(for: currentIndex)
      pageViewController.setViewControllers([initialPage], direction: .forward, animated: false)
    }

    func setupTopChrome() {
      chromeContainer.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(chromeContainer)

      topGradientLayer.colors = [
        canvasColor.withAlphaComponent(0.55).cgColor,
        canvasColor.withAlphaComponent(0.0).cgColor
      ]
      chromeContainer.layer.addSublayer(topGradientLayer)

      counterLabel.textColor = foregroundColor
      counterLabel.adjustsFontForContentSizeCategory = true
      counterLabel.translatesAutoresizingMaskIntoConstraints = false

      let symbolConfig = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
      configureToolbarButton(
        liveTextButton,
        symbol: "text.viewfinder",
        accessibilityLabel: String(localized: "Live Text", comment: "Button to highlight selectable text in the image"),
        config: symbolConfig,
        action: #selector(didTapLiveText)
      )
      configureToolbarButton(
        shareButton,
        symbol: "square.and.arrow.up",
        accessibilityLabel: String(localized: "Share image", comment: "Button to share the current image"),
        config: symbolConfig,
        action: #selector(didTapShare)
      )
      configureToolbarButton(
        closeButton,
        symbol: "xmark",
        accessibilityLabel: String(
          localized: "Close image viewer", comment: "Button to close the fullscreen image viewer"),
        config: symbolConfig,
        action: #selector(didTapClose)
      )

      trailingStack.axis = .horizontal
      trailingStack.spacing = Space.xs
      trailingStack.alignment = .center
      trailingStack.translatesAutoresizingMaskIntoConstraints = false
      for button in [liveTextButton, shareButton, closeButton] {
        trailingStack.addArrangedSubview(button)
      }

      chromeContainer.addSubview(counterLabel)
      chromeContainer.addSubview(trailingStack)
    }

    func setupAltTextPill() {
      let theme = resolvedViewerTheme()
      var pillConfig = UIButton.Configuration.filled()
      pillConfig.baseBackgroundColor = UIColor(theme.surface(.elevated)).withAlphaComponent(0.92)
      pillConfig.baseForegroundColor = foregroundColor
      pillConfig.background.strokeColor = UIColor(theme.border(.prominent))
      pillConfig.background.strokeWidth = 1
      pillConfig.cornerStyle = .capsule
      pillConfig.contentInsets = NSDirectionalEdgeInsets(
        top: Space.xs, leading: Space.md, bottom: Space.xs, trailing: Space.md
      )
      pillConfig.title = String(
        localized: "ALT",
        comment: "Short badge on an image indicating an alt-text description is available"
      )
      altTextPill.configuration = pillConfig
      altTextPill.translatesAutoresizingMaskIntoConstraints = false
      altTextPill.accessibilityLabel = String(
        localized: "Alt text available", comment: "VoiceOver label for ALT badge button on an image"
      )
      altTextPill.accessibilityHint = String(
        localized: "Double tap to view description", comment: "VoiceOver hint for ALT badge button on an image"
      )
      altTextPill.addTarget(self, action: #selector(didTapAltText), for: .touchUpInside)
      view.addSubview(altTextPill)
    }

    func activateChromeConstraints() {
      NSLayoutConstraint.activate([
        chromeContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        chromeContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        chromeContainer.topAnchor.constraint(equalTo: view.topAnchor),
        chromeContainer.bottomAnchor.constraint(
          equalTo: view.safeAreaLayoutGuide.topAnchor,
          constant: ControlHeight.minHitTarget + Space.sm
        ),
        counterLabel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Space.lg),
        counterLabel.centerYAnchor.constraint(equalTo: trailingStack.centerYAnchor),
        trailingStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -Space.sm),
        trailingStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Space.xs),
        altTextPill.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Space.lg),
        altTextPill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Space.md)
      ])
    }

    func applyDynamicTypography() {
      let manager = resolvedFontManager()
      counterLabel.font = AppUIFont.font(
        manager, size: 15, weight: .semibold, textStyle: .subheadline, monospacedDigits: true
      )
      let pillFont = AppUIFont.font(manager, size: 13, weight: .semibold, textStyle: .caption1)
      if var config = altTextPill.configuration {
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
          var outgoing = incoming
          outgoing.font = pillFont
          return outgoing
        }
        altTextPill.configuration = config
      }
    }

    private func configureToolbarButton(
      _ button: UIButton,
      symbol: String,
      accessibilityLabel: String,
      config: UIImage.SymbolConfiguration,
      action: Selector
    ) {
      button.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
      button.tintColor = foregroundColor
      button.accessibilityLabel = accessibilityLabel
      button.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        button.widthAnchor.constraint(equalToConstant: ControlHeight.minHitTarget),
        button.heightAnchor.constraint(equalToConstant: ControlHeight.minHitTarget)
      ])
      button.addTarget(self, action: action, for: .touchUpInside)
    }

    func pageController(for index: Int) -> ZoomableMediaPageViewController {
      if let cached = pageCache[index] { return cached }
      let page = makePageController(for: index)
      pageCache[index] = page
      return page
    }

    func preloadNeighbors(around index: Int) {
      for neighbor in [index - 1, index + 1] where items.indices.contains(neighbor) {
        pageController(for: neighbor).preloadImageIfNeeded()
      }
      for key in pageCache.keys where abs(key - index) > 2 {
        pageCache.removeValue(forKey: key)
      }
    }

    func updateChromeForCurrentPage() {
      let showsCounter = items.count > 1
      counterLabel.isHidden = !showsCounter
      counterLabel.text =
        showsCounter
        ? String(
          localized: "\(currentIndex + 1) of \(items.count)",
          comment: "Image viewer header counter — first variable is current image number, second is total images"
        )
        : nil
      altTextPill.isHidden = !currentHasAltText
      altTextPill.alpha = (!isChromeHidden && currentHasAltText) ? 1 : 0
      if let page = pageCache[currentIndex] {
        updateLiveTextButton(available: page.hasLiveTextContent, active: page.isLiveTextHighlighted)
      } else {
        updateLiveTextButton(available: false, active: false)
      }
    }

    func updateLiveTextButton(available: Bool, active: Bool) {
      liveTextButton.isHidden = !available
      liveTextButton.tintColor = active ? activeHighlightColor : foregroundColor
      liveTextButton.accessibilityValue =
        active
        ? String(localized: "On", comment: "Accessibility value when Live Text highlight is active")
        : String(localized: "Off", comment: "Accessibility value when Live Text highlight is inactive")
    }

    func toggleChrome() {
      isChromeHidden.toggle()
      animateChromeVisibility(hidden: isChromeHidden)
    }

    func animateChromeVisibility(hidden: Bool) {
      let targetChromeAlpha: CGFloat = hidden ? 0 : 1
      let targetAltAlpha: CGFloat = (!hidden && currentHasAltText) ? 1 : 0
      CatbirdUIMotion.animate(.instant) { [weak self] in
        self?.chromeContainer.alpha = targetChromeAlpha
        self?.altTextPill.alpha = targetAltAlpha
      }
    }

    func announceCurrentPageForVoiceOver() {
      guard UIAccessibility.isVoiceOverRunning, items.indices.contains(currentIndex) else { return }
      let summary = String(
        localized: "Image \(currentIndex + 1) of \(items.count)",
        comment:
          "Fallback accessibility label for an image without alt text — first variable is current image number, second is total images"
      )
      if let alt = items[currentIndex].altText, !alt.isEmpty {
        UIAccessibility.post(notification: .pageScrolled, argument: "\(summary). \(alt)")
      } else {
        UIAccessibility.post(notification: .pageScrolled, argument: summary)
      }
    }

    @objc func didTapClose() {
      dismiss(animated: true)
    }

    @objc func navigatePreviousPage() {
      stepToPage(currentIndex - 1, direction: .reverse)
    }

    @objc func navigateNextPage() {
      stepToPage(currentIndex + 1, direction: .forward)
    }

    private func stepToPage(_ target: Int, direction: UIPageViewController.NavigationDirection) {
      guard items.indices.contains(target) else { return }
      pageCache[currentIndex]?.resetZoom(animated: false)
      updateCurrentIndex(target)
      let page = pageController(for: target)
      pageViewController.setViewControllers(
        [page], direction: direction, animated: !CatbirdUIMotion.isReduceMotionEnabled
      )
      updateChromeForCurrentPage()
      preloadNeighbors(around: currentIndex)
      announceCurrentPageForVoiceOver()
    }

    @objc func didTapShare() {
      guard items.indices.contains(currentIndex) else { return }
      let item = items[currentIndex]
      let payload: [Any] = if let image = pageCache[currentIndex]?.loadedImage { [image] } else { [item.fullURL] }
      let activity = UIActivityViewController(activityItems: payload, applicationActivities: nil)
      activity.popoverPresentationController?.sourceView = shareButton
      activity.popoverPresentationController?.sourceRect = shareButton.bounds
      present(activity, animated: true)
    }

    @objc func didTapLiveText() {
      pageCache[currentIndex]?.toggleLiveTextHighlight()
    }

    @objc func didTapAltText() {
      guard items.indices.contains(currentIndex), let alt = items[currentIndex].altText, !alt.isEmpty else { return }
      present(makeAltTextSheetController(for: alt), animated: true)
    }

    func makeAltTextSheetController(for altText: String) -> UIViewController {
      let theme = resolvedViewerTheme()
      let sheetBackground = UIColor(theme.surface(.elevated))
      let isPad = traitCollection.userInterfaceIdiom == .pad
      let sheetRoot = DarkAltTextSheetView(altText: altText, isPad: isPad)
        .environment(\.fontManager, resolvedFontManager())
        .environment(\.catbirdTheme, theme)
        .preferredColorScheme(.dark)
      let host = DarkAltTextHostingController(rootView: sheetRoot)
      host.overrideUserInterfaceStyle = .dark
      host.view.backgroundColor = sheetBackground
      if isPad {
        host.modalPresentationStyle = .popover
        host.popoverPresentationController?.sourceView = altTextPill
        host.popoverPresentationController?.sourceRect = altTextPill.bounds
        host.popoverPresentationController?.backgroundColor = sheetBackground
      } else {
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
          sheet.detents = [.medium(), .large()]
          sheet.prefersGrabberVisible = true
        }
      }
      host.presentationController?.traitOverrides.userInterfaceStyle = .dark
      return host
    }
  }

  private final class DarkAltTextHostingController<Content: View>: UIHostingController<Content> {
    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      // Ensure UIKit's sheet/popover chrome (including the drag grabber) uses dark mode
      // even when the underlying app window is in Light Mode.
      overrideUserInterfaceStyle = .dark
      presentationController?.traitOverrides.userInterfaceStyle = .dark
      presentationController?.containerView?.overrideUserInterfaceStyle = .dark
    }
  }

  private struct DarkAltTextSheetView: View {
    let altText: String
    let isPad: Bool
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      if isPad {
        AltTextPreviewView(altText: altText)
          .foregroundStyle(theme.text(.primary))
          .background(theme.surface(.elevated))
      } else {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(
            String(
              localized: "Image Description",
              comment: "Section heading in the fullscreen viewer's alt-text sheet"
            )
          )
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.secondary))
          .padding(.horizontal, Space.lg)
          .padding(.top, Space.xxl)

          AltTextPreviewView(altText: altText)
            .foregroundStyle(theme.text(.primary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.surface(.elevated))
      }
    }
  }

  // MARK: - Accessible ALT Pill Button

  /// Capsule button that preserves a compact visual badge while maintaining at least a
  /// `ControlHeight.minHitTarget` (44×44pt) hit region for touch accessibility.
  @MainActor
  final class AltTextPillButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      let minTarget = ControlHeight.minHitTarget
      let horizontalInset = min(0, (bounds.width - minTarget) * 0.5)
      let verticalInset = min(0, (bounds.height - minTarget) * 0.5)
      return bounds.insetBy(dx: horizontalInset, dy: verticalInset).contains(point)
    }
  }
#endif
