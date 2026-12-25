//
//  PhotoCropTests.swift
//  CatbirdTests
//

import CoreGraphics
import Testing

@testable import Catbird

#if os(iOS)
  import UIKit
#endif

@Suite("Photo crop shapes")
struct PhotoCropShapeTests {
  @Test("Shapes matching the photo's orientation come first, with no duplicates")
  func ordering() {
    let landscape = PhotoCropShape.choices(forImageAspect: 16.0 / 9)
    let portrait = PhotoCropShape.choices(forImageAspect: 9.0 / 16)
    #expect(Array(landscape.prefix(3)) == [.free, .original, .square])
    #expect(landscape[3] == .ratio(width: 5, height: 4))
    #expect(portrait[3] == .ratio(width: 4, height: 5))
    #expect(Set(landscape) == Set(portrait))
    #expect(Set(landscape).count == landscape.count)
  }

  @Test("Aspect follows the shape, and the photo for Original")
  func aspect() {
    #expect(PhotoCropShape.free.aspect(forImageAspect: 2) == nil)
    #expect(PhotoCropShape.original.aspect(forImageAspect: 2) == 2)
    #expect(PhotoCropShape.square.aspect(forImageAspect: 2) == 1)
    #expect(PhotoCropShape.ratio(width: 3, height: 2).aspect(forImageAspect: 2) == 1.5)
  }

  @Test("Previews have the shape they stand for and stay inside their tile")
  func previewSize() {
    for shape in PhotoCropShape.choices(forImageAspect: 1.5) {
      let size = shape.previewSize(side: 48, imageAspect: 1.5)
      let expected = shape.aspect(forImageAspect: 1.5) ?? 1.5
      #expect(abs(size.width / size.height - expected) < 0.001)
      #expect(max(size.width, size.height) == 48)
    }
    let panorama = PhotoCropShape.original.previewSize(side: 48, imageAspect: 10)
    #expect(panorama.height > 16)
  }
}

#if os(iOS)
  @Suite("Photo crop canvas")
  @MainActor
  struct PhotoCropCanvasTests {
    private func photo() -> UIImage {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let size = CGSize(width: 400, height: 200)
      return UIGraphicsImageRenderer(size: size, format: format).image {
        UIColor.systemTeal.setFill()
        $0.fill(CGRect(origin: .zero, size: size))
      }
    }

    private func photoScrollView(in view: UIView) -> UIScrollView? {
      if let scrollView = view as? UIScrollView, scrollView.maximumZoomScale > 1 { return scrollView }
      return view.subviews.lazy.compactMap { photoScrollView(in: $0) }.first
    }

    private func present(_ canvas: PhotoCropCanvasController, height: CGFloat) throws -> UIWindow {
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
      let root = UIViewController()
      window.rootViewController = root
      window.isHidden = false
      root.addChild(canvas)
      canvas.view.frame = CGRect(x: 0, y: 0, width: 400, height: height)
      root.view.addSubview(canvas.view)
      canvas.didMove(toParent: root)
      canvas.view.layoutIfNeeded()
      return window
    }

    /// The photo used to stay at the first layout's center while the crop frame moved to the
    /// new one, which left an empty strip inside the frame.
    @Test("The photo is centered again when the canvas changes size after its first layout")
    func recentersAfterResize() throws {
      let canvas = PhotoCropCanvasController(image: photo())
      let window = try present(canvas, height: 560)
      defer { window.isHidden = true }

      let scrollView = try #require(photoScrollView(in: canvas.view))
      let before = scrollView.center.y
      canvas.view.frame.size.height = 600
      canvas.view.layoutIfNeeded()

      #expect(abs(scrollView.center.y - before - 20) < 1)
    }

    /// Each shape used to be cut out of the one before it, zooming in a little more every time.
    @Test("Trying several shapes ends on the largest crop of the last one")
    func shapesDoNotAccumulateZoom() async throws {
      let canvas = PhotoCropCanvasController(image: photo())
      let window = try present(canvas, height: 600)
      defer { window.isHidden = true }
      let scrollView = try #require(photoScrollView(in: canvas.view))

      for aspect in [1, 1.25, 0.8, 1.25] as [CGFloat] {
        canvas.apply(aspect: aspect)
        try await Task.sleep(for: .milliseconds(700))
      }

      let photoHeight = scrollView.contentSize.height
      #expect(abs(photoHeight - scrollView.bounds.height) < 1)
      #expect(abs(scrollView.bounds.width / scrollView.bounds.height - 1.25) < 0.01)
    }

    @Test("Reset goes back to the free shape")
    func resetClearsShape() {
      let model = PhotoCropModel(imageSize: CGSize(width: 400, height: 200))
      #expect(model.imageAspect == 2)
      model.select(.ratio(width: 4, height: 3))
      #expect(model.shape == .ratio(width: 4, height: 3))
      model.reset()
      #expect(model.shape == .free)
      #expect(model.quarterTurns == 0)
    }
  }
#endif
