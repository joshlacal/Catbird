//
//  PhotoCropCanvas.swift
//  Catbird
//
//  Hosts the Mantis crop view without any of its built-in chrome.
//

#if os(iOS)
  import Mantis
  import SwiftUI
  import UIKit

  /// State shared between the crop canvas and the SwiftUI controls around it.
  @MainActor
  @Observable
  final class PhotoCropModel {
    private(set) var shape: PhotoCropShape = .free
    /// True once the user has changed the crop, zoom or rotation.
    fileprivate(set) var canReset = false
    /// Counterclockwise quarter turns applied so far, from 0 to 3.
    private(set) var quarterTurns = 0

    @ObservationIgnored fileprivate weak var canvas: PhotoCropCanvasController?
    @ObservationIgnored private let uprightAspect: CGFloat

    init(imageSize: CGSize) {
      uprightAspect = imageSize.height > 0 ? imageSize.width / imageSize.height : 1
    }

    /// Width divided by height of the photo as currently turned.
    var imageAspect: CGFloat {
      quarterTurns.isMultiple(of: 2) ? uprightAspect : 1 / uprightAspect
    }

    func select(_ newShape: PhotoCropShape) {
      shape = newShape
      canvas?.apply(aspect: newShape.aspect(forImageAspect: imageAspect))
    }

    func rotate() {
      guard let canvas, canvas.rotateCounterclockwise() else { return }
      quarterTurns = (quarterTurns + 1) % 4
      // Mantis turns the frame with the photo, so a locked 4:3 becomes 3:4.
      shape = shape.rotated
    }

    func reset() {
      canvas?.reset()
      canvasDidReset()
    }

    fileprivate func canvasDidReset() {
      guard shape != .free || quarterTurns != 0 else { return }
      shape = .free
      quarterTurns = 0
    }

    func crop() {
      canvas?.crop()
    }
  }

  struct PhotoCropCanvas: UIViewControllerRepresentable {
    let image: UIImage
    let model: PhotoCropModel
    let onCrop: (UIImage) -> Void
    let onFailure: () -> Void

    func makeUIViewController(context: Context) -> PhotoCropCanvasController {
      let background = UIColor(context.environment.catbirdTheme.surface(.canvas))
      let canvas = PhotoCropCanvasController(image: image, background: background)
      canvas.onCrop = onCrop
      canvas.onFailure = onFailure
      canvas.onResettableChange = { [weak model] canReset in
        guard let model, model.canReset != canReset else { return }
        model.canReset = canReset
      }
      canvas.onResize = { [weak model] in model?.canvasDidReset() }
      model.canvas = canvas
      return canvas
    }

    func updateUIViewController(_ canvas: PhotoCropCanvasController, context: Context) {}
  }

  /// Owns the Mantis crop controller and keeps its geometry in step with this view's size.
  ///
  /// Mantis centers the photo once, on its first layout pass. If its view changes size after
  /// that, the crop frame moves to the new center on the next edit but the photo stays at the
  /// old one, which leaves an empty strip inside the frame. This controller lays the crop out
  /// again whenever its size changes outside a system transition (Mantis handles those itself).
  final class PhotoCropCanvasController: UIViewController {
    /// How far from a frame edge, on each side, a touch still grabs the edge
    /// instead of dragging the photo.
    private static let edgeGrabDistance: CGFloat = 26

    var onCrop: ((UIImage) -> Void)?
    var onFailure: (() -> Void)?
    var onResettableChange: ((Bool) -> Void)?
    /// Called after a size change discarded the current crop.
    var onResize: (() -> Void)?

    private let cropController: CropViewController
    private weak var photoScrollView: UIScrollView?
    private var laidOutSize: CGSize = .zero
    private var isInTransition = false
    private var isRotating = false

    init(image: UIImage, background: UIColor? = nil) {
      var config = Mantis.Config()
      config.showAttachedCropToolbar = false
      config.cropToolbarConfig.mode = .embedded
      config.presetFixedRatioType = .canUseMultiplePresetFixedRatio(defaultRatio: 0)
      config.cropViewConfig.padding = 24
      if let background {
        config.cropViewConfig.backgroundColor = background
        // Setting the background also sets an opaque mask; keep the cut-off part faintly visible.
        config.cropViewConfig.cropMaskVisualEffectType = .custom(
          color: background.withAlphaComponent(0.85))
      }
      config.cropViewConfig.cropAuxiliaryIndicatorConfig.cropBoxHotAreaUnit = Self.edgeGrabDistance * 2
      // The ruler sits at the bottom of the canvas. The round dial hangs off the frame's
      // bottom edge and takes the touches meant for that edge.
      config.cropViewConfig.builtInRotationControlViewType = .slideDial()
      cropController = Mantis.cropViewController(image: image, config: config)
      super.init(nibName: nil, bundle: nil)
      cropController.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.clipsToBounds = true
      addChild(cropController)
      cropController.view.frame = view.bounds
      cropController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.addSubview(cropController.view)
      cropController.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let size = view.bounds.size
      guard size.width > 0, size.height > 0, size != laidOutSize else { return }
      let isFirstLayout = laidOutSize == .zero
      laidOutSize = size
      cropController.view.layoutIfNeeded()
      if isFirstLayout {
        configurePhotoScrollView()
      } else if !isInTransition {
        cropController.didSelectReset()
        onResize?()
      }
    }

    override func viewWillTransition(
      to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator
    ) {
      isInTransition = true
      super.viewWillTransition(to: size, with: coordinator)
      coordinator.animate(alongsideTransition: nil) { [weak self] _ in
        self?.isInTransition = false
      }
    }

    func apply(aspect: CGFloat?) {
      // Unlocking first makes Mantis apply a ratio it already holds, which it otherwise skips
      // even when a rotation has since turned the frame.
      cropController.didSelectFreeRatio()
      if let aspect {
        cropController.didSelectRatio(ratio: Double(aspect))
        // Mantis cuts the new shape out of the current crop, so trying a few shapes would zoom
        // in further each time. Zooming out gives the largest crop, as the previews show.
        if let photoScrollView {
          photoScrollView.setZoomScale(photoScrollView.minimumZoomScale, animated: true)
        }
      }
    }

    /// Returns false while an earlier turn is still animating.
    func rotateCounterclockwise() -> Bool {
      guard !isRotating else { return false }
      isRotating = true
      cropController.didSelectCounterClockwiseRotate()
      Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(300))
        self?.isRotating = false
      }
      return true
    }

    func reset() {
      cropController.didSelectReset()
    }

    func crop() {
      cropController.crop()
    }

    /// A photo that already fits the frame has nowhere to go, so a drag on it should do
    /// nothing. By default it slides and springs back, which reads as the frame being stuck.
    private func configurePhotoScrollView() {
      var pending = [cropController.view as UIView]
      while let candidate = pending.popLast() {
        if let scrollView = candidate as? UIScrollView, scrollView.maximumZoomScale > 1 {
          photoScrollView = scrollView
          scrollView.alwaysBounceHorizontal = false
          scrollView.alwaysBounceVertical = false
          return
        }
        pending.append(contentsOf: candidate.subviews)
      }
    }
  }

  extension PhotoCropCanvasController: CropViewControllerDelegate {
    func cropViewControllerDidCrop(
      _ cropViewController: CropViewController,
      cropped: UIImage,
      transformation: Transformation,
      cropInfo: CropInfo
    ) {
      onCrop?(cropped)
    }

    func cropViewControllerDidCancel(_ cropViewController: CropViewController, original: UIImage) {}

    func cropViewControllerDidFailToCrop(_ cropViewController: CropViewController, original: UIImage) {
      onFailure?()
    }

    func cropViewController(
      _ cropViewController: CropViewController, didBecomeResettable resettable: Bool
    ) {
      onResettableChange?(resettable)
    }
  }
#endif
