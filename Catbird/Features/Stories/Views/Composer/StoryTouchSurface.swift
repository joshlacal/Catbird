#if os(iOS)
  import CatbirdStoryCanvas
  import SwiftUI
  import UIKit
  import simd

  /// Shows the story and turns touches on it into canvas units.
  struct StoryCanvasRepresentable: UIViewRepresentable {
    let model: StoryEditorModel

    func makeUIView(context: Context) -> StoryTouchSurface {
      StoryTouchSurface(model: model)
    }

    func updateUIView(_ surface: StoryTouchSurface, context: Context) {
      surface.canvas.show(model.document, activeStroke: model.activeStroke)
    }
  }

  final class StoryTouchSurface: UIView {
    let canvas: StoryCanvasSurface
    private let model: StoryEditorModel

    init(model: StoryEditorModel) {
      self.model = model
      canvas = StoryCanvasSurface(renderer: model.renderer)
      super.init(frame: .zero)
      canvas.onFailure = { [weak model] in model?.canvasFailed($0) }
      canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      addSubview(canvas)
      isMultipleTouchEnabled = true
      addGestureRecognizer(StoryTouchRecognizer(model: model))
      // The layers have their own accessibility elements above this view.
      accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("StoryTouchSurface is created in code")
    }
  }

  /// One recognizer for every finger on the canvas. It starts on contact, so a
  /// vertical pen stroke can't be taken for a swipe that closes the editor.
  final class StoryTouchRecognizer: UIGestureRecognizer {
    private static let tapDistance = 10.0
    private static let snapDistance = 6.0

    private let model: StoryEditorModel
    private var fingers: [UITouch] = []
    private var starts: [SIMD2<Double>] = []
    private var isTap = false
    private var isInk = false

    init(model: StoryEditorModel) {
      self.model = model
      super.init(target: nil, action: nil)
    }

    private var unitsPerPoint: Double {
      guard let width = view?.bounds.width, width > 0 else { return 1 }
      return StoryDocument.canvasSize.x / width
    }

    private var pixelsPerUnit: Double {
      (view?.traitCollection.displayScale ?? 1) / unitsPerPoint
    }

    private func position(_ touch: UITouch) -> SIMD2<Double> {
      let point = touch.location(in: view)
      return SIMD2(point.x, point.y) * unitsPerPoint
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
      if fingers.isEmpty {
        isInk = model.mode == .draw
        guard isInk || model.mode == .arrange else {
          state = .failed
          return
        }
      }
      for touch in touches {
        guard fingers.count < (isInk ? 1 : 2) else {
          ignore(touch, for: event)
          continue
        }
        fingers.append(touch)
      }
      if state == .possible {
        state = .began
        isTap = true
        if isInk {
          model.beginStroke(samples(fingers[0], event), pixelsPerUnit: pixelsPerUnit)
          return
        }
        model.beginMove(at: position(fingers[0]), tolerance: StoryEditorModel.touchSlop * unitsPerPoint)
      } else if !isInk {
        isTap = false
        if model.isMoving {
          model.rebaseMove()
        } else {
          // The first finger missed. The layer can be between the two.
          let middle = (position(fingers[0]) + position(fingers[1])) / 2
          model.beginMove(at: middle, tolerance: StoryEditorModel.touchSlop * unitsPerPoint)
        }
      }
      starts = fingers.map(position)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
      guard !fingers.isEmpty else { return }
      if isInk {
        guard touches.contains(fingers[0]) else { return }
        model.continueStroke(samples(fingers[0], event), pixelsPerUnit: pixelsPerUnit)
      } else if let movement = StoryMovement(from: starts, to: fingers.map(position)) {
        if isTap {
          let distance = simd_length(movement.translation)
          guard distance > Self.tapDistance * unitsPerPoint else { return }
          isTap = false
        }
        model.move(movement, threshold: Self.snapDistance * unitsPerPoint)
      }
      state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
      let lifted = fingers.filter(touches.contains)
      guard let last = lifted.last else { return }
      if isInk { model.continueStroke(samples(last, event), pixelsPerUnit: pixelsPerUnit) }
      let point = position(last)
      fingers.removeAll(where: touches.contains)
      guard fingers.isEmpty else {
        model.rebaseMove()
        starts = fingers.map(position)
        return
      }
      if isInk {
        model.endStroke()
      } else if isTap {
        model.cancelMove()
        model.tap(at: point, tolerance: StoryEditorModel.touchSlop * unitsPerPoint)
      } else {
        model.endMove()
      }
      state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
      model.cancelStroke()
      model.cancelMove()
      state = .cancelled
    }

    override func reset() {
      super.reset()
      fingers = []
      starts = []
      isTap = false
    }

    /// Every sample since the last event. Only a pencil reports real pressure
    /// on current devices.
    private func samples(_ touch: UITouch, _ event: UIEvent) -> [BrushSample] {
      (event.coalescedTouches(for: touch) ?? [touch]).map { sample in
        let hasPressure = sample.type == .pencil && sample.maximumPossibleForce > 0
        return BrushSample(
          position(sample), time: sample.timestamp,
          pressure: hasPressure ? sample.force / sample.maximumPossibleForce : nil)
      }
    }
  }
#endif
