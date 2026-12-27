#if os(macOS)
  import AppKit
  import CatbirdStoryCanvas
  import SwiftUI
  import simd

  /// Shows the story on macOS and turns pointer and trackpad input into canvas units.
  struct StoryCanvasRepresentable: NSViewRepresentable {
    let model: StoryEditorModel

    func makeNSView(context: Context) -> StoryPointerSurface {
      StoryPointerSurface(model: model)
    }

    func updateNSView(_ surface: StoryPointerSurface, context: Context) {
      surface.canvas.show(model.document, activeStroke: model.activeStroke)
    }
  }

  /// Captures pointer drags, clicks, drawing strokes, and trackpad pinch/rotate
  /// gestures over `StoryCanvasSurface` on macOS.
  final class StoryPointerSurface: NSView {
    private static let tapDistance = 10.0
    private static let snapDistance = 6.0

    let canvas: StoryCanvasSurface
    private let model: StoryEditorModel

    private var dragStart: SIMD2<Double>?
    private var isTap = false
    private var isInk = false
    private var gestureAnchor: SIMD2<Double>?
    private var gestureMagnification = 1.0
    private var gestureRotation = 0.0

    init(model: StoryEditorModel) {
      self.model = model
      canvas = StoryCanvasSurface(renderer: model.renderer)
      super.init(frame: .zero)
      canvas.onFailure = { [weak model] in model?.canvasFailed($0) }
      canvas.autoresizingMask = [.width, .height]
      canvas.frame = bounds
      addSubview(canvas)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("StoryPointerSurface is created in code")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
      super.layout()
      canvas.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard !isHidden, frame.contains(point) else { return nil }
      return self
    }

    private var unitsPerPoint: Double {
      guard bounds.width > 0 else { return 1 }
      return StoryDocument.canvasSize.x / bounds.width
    }

    private var pixelsPerUnit: Double {
      (window?.backingScaleFactor ?? 1) / unitsPerPoint
    }

    private func position(_ event: NSEvent) -> SIMD2<Double> {
      let point = convert(event.locationInWindow, from: nil)
      return SIMD2(point.x, point.y) * unitsPerPoint
    }

    private func sample(_ event: NSEvent) -> BrushSample {
      let hasPressure = event.subtype == .tabletPoint && event.pressure > 0
      return BrushSample(
        position(event), time: event.timestamp,
        pressure: hasPressure ? Double(event.pressure) : nil)
    }

    override func mouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      isInk = model.mode == .draw
      guard isInk || model.mode == .arrange else { return }
      let point = position(event)
      if isInk {
        model.beginStroke([sample(event)], pixelsPerUnit: pixelsPerUnit)
      } else {
        dragStart = point
        isTap = true
        model.beginMove(at: point, tolerance: StoryEditorModel.touchSlop * unitsPerPoint)
      }
    }

    override func mouseDragged(with event: NSEvent) {
      if isInk {
        model.continueStroke([sample(event)], pixelsPerUnit: pixelsPerUnit)
      } else if let dragStart, let movement = StoryMovement(from: [dragStart], to: [position(event)]) {
        if isTap {
          guard simd_length(movement.translation) > Self.tapDistance * unitsPerPoint else { return }
          isTap = false
        }
        model.move(movement, threshold: Self.snapDistance * unitsPerPoint)
      }
    }

    override func mouseUp(with event: NSEvent) {
      let point = position(event)
      if isInk {
        model.continueStroke([sample(event)], pixelsPerUnit: pixelsPerUnit)
        model.endStroke()
      } else if isTap {
        model.cancelMove()
        model.tap(at: point, tolerance: StoryEditorModel.touchSlop * unitsPerPoint)
      } else {
        model.endMove()
      }
      dragStart = nil
      isTap = false
      isInk = false
    }

    override func magnify(with event: NSEvent) {
      guard model.mode == .arrange else { return }
      switch event.phase {
      case .began:
        let anchor = position(event)
        gestureAnchor = anchor
        gestureMagnification = 1.0
        gestureRotation = 0.0
        model.beginMove(at: anchor, tolerance: StoryEditorModel.touchSlop * unitsPerPoint)
      case .changed:
        guard let anchor = gestureAnchor else { return }
        gestureMagnification *= max(0.01, 1.0 + Double(event.magnification))
        let movement = StoryMovement(
          anchor: anchor, translation: .zero, magnification: gestureMagnification,
          rotation: gestureRotation, isPinch: true)
        model.move(movement, threshold: Self.snapDistance * unitsPerPoint)
      case .ended:
        model.endMove()
        resetGesture()
      case .cancelled:
        model.cancelMove()
        resetGesture()
      default:
        break
      }
    }

    override func rotate(with event: NSEvent) {
      guard model.mode == .arrange else { return }
      switch event.phase {
      case .began:
        let anchor = position(event)
        gestureAnchor = anchor
        gestureMagnification = 1.0
        gestureRotation = 0.0
        model.beginMove(at: anchor, tolerance: StoryEditorModel.touchSlop * unitsPerPoint)
      case .changed:
        guard let anchor = gestureAnchor else { return }
        // AppKit reports counter-clockwise degrees; flipped coordinates rotate clockwise for positive radians.
        gestureRotation -= Double(event.rotation) * .pi / 180
        let movement = StoryMovement(
          anchor: anchor, translation: .zero, magnification: gestureMagnification,
          rotation: gestureRotation, isPinch: true)
        model.move(movement, threshold: Self.snapDistance * unitsPerPoint)
      case .ended:
        model.endMove()
        resetGesture()
      case .cancelled:
        model.cancelMove()
        resetGesture()
      default:
        break
      }
    }

    private func resetGesture() {
      gestureAnchor = nil
      gestureMagnification = 1.0
      gestureRotation = 0.0
    }
  }
#endif
