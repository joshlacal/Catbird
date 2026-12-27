#if os(iOS)
  import AVFoundation
  import UIKit
  #if canImport(VisionKit)
    import VisionKit
  #endif

  // MARK: - View Setup, Gestures, Layout & UIScrollViewDelegate

  extension ZoomableMediaPageViewController: UIScrollViewDelegate, UIGestureRecognizerDelegate {
    func setupScrollView() {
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

    func setupImageView() {
      imageView.contentMode = .scaleAspectFit
      imageView.clipsToBounds = true
      imageView.isUserInteractionEnabled = true
      imageView.isAccessibilityElement = true
      imageView.accessibilityTraits = .image
      imageView.accessibilityLabel =
        item.altText
        ?? String(
          localized: "Image \(pageIndex + 1) of \(totalCount)",
          comment: "Fallback accessibility label for an image without alt text (current and total image count)"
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

    func setupSpinner() {
      spinner.color = spinnerColor
      spinner.hidesWhenStopped = true
      spinner.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(spinner)
      NSLayoutConstraint.activate([
        spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
      ])
    }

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
      var cursor = touch.view
      while let current = cursor {
        if current is UIControl { return false }
        cursor = current.superview
      }
      return true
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
