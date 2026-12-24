import CoreGraphics
import Foundation
import Testing
import simd

@testable import CatbirdStoryCanvas

@Suite("Brush")
struct BrushTests {
  @Test("A long smooth line keeps few points and stays close to the input")
  func smoothCurve() throws {
    let samples = (1...600).map { step in
      BrushSample([Double(step), 150 + sin(Double(step) / 55) * 100], time: Double(step) / 50)
    }
    let stroke = try BrushStroke(samples, brush: Brush(.fineliner, color: .white))
    #expect(stroke.path.knots.count < 80)
    #expect(stroke.path.knots.contains { $0.handleOut != nil })
    let line = stroke.path.flattened()
    for sample in samples {
      let nearest = line.map { simd_distance($0, sample.point) }.min() ?? .infinity
      #expect(nearest < 6)
    }
  }

  @Test("Pressure follows distance, not the number of events")
  func pressure() throws {
    // Three quarters of the events happen in the first tenth of the line.
    var samples = (0..<75).map { BrushSample([Double($0) * 0.8, 100], time: Double($0) / 100, pressure: 1) }
    samples += (0...25).map { BrushSample([60 + Double($0) * 21.6, 100], time: 1 + Double($0) / 100, pressure: 0.2) }
    let widths = try BrushStroke(samples, brush: Brush(.ink, color: .white)).widths
    #expect(widths[widths.count / 20] > 0.8)
    #expect(widths[widths.count / 2] < 0.45)
    #expect(widths.first == 0)
    #expect(widths.last == 0)
  }

  @Test("Without pressure a slow line is thicker than a fast one, at every zoom")
  func speed() throws {
    func middle(duration: Double, length: Double, pixelsPerUnit: Double) throws -> Double {
      let samples = (0...20).map { step in
        BrushSample([length * Double(step) / 20, 0], time: duration * Double(step) / 20)
      }
      let stroke = try BrushStroke(samples, brush: Brush(.ink, color: .white), pixelsPerUnit: pixelsPerUnit)
      return stroke.widths[stroke.widths.count / 2]
    }
    let slow = try middle(duration: 4, length: 400, pixelsPerUnit: 1)
    let fast = try middle(duration: 0.2, length: 400, pixelsPerUnit: 1)
    #expect(slow > fast)
    let zoomed = try middle(duration: 0.2, length: 800, pixelsPerUnit: 0.5)
    #expect(abs(zoomed - fast) < 0.01)
  }

  @Test("A nib is wide across its angle and narrow along it")
  func nib() throws {
    let brush = Brush(.lettering, color: .white)
    let along = SIMD2(cos(Brush.nibAngle), sin(Brush.nibAngle)) * 300
    let narrow = try Fixture.stroke(from: .zero, to: along, brush: brush)
    let wide = try Fixture.stroke(from: .zero, to: [-along.y, along.x], brush: brush)
    #expect(narrow.widths[narrow.widths.count / 2] < 0.15)
    #expect(wide.widths[wide.widths.count / 2] > 0.95)
  }

  @Test("A tap leaves a dot", arguments: Brush.Preset.allCases)
  func dot(preset: Brush.Preset) throws {
    let brush = Brush(preset, color: .white)
    let stroke = try BrushStroke([BrushSample([60, 42], time: 1)], brush: brush)
    #expect(stroke.outline.contains(CGPoint(x: 60, y: 42)))
    #expect(abs(stroke.inkBounds.size.y - brush.width) < 1)
  }

  @Test("A line that crosses itself has no hole")
  func crossing() throws {
    let points: [SIMD2<Double>] = [[0, 0], [200, 200], [200, 0], [0, 200]]
    let samples = points.enumerated().map { BrushSample($1, time: Double($0) / 4, pressure: 1) }
    let stroke = try BrushStroke(samples, brush: Brush(.ink, color: .white))
    #expect(stroke.contains([100, 100], tolerance: 0))
    #expect(!stroke.contains([100, 20], tolerance: 0))
  }

  @Test("Unusable input throws instead of drawing something odd")
  func invalidInput() {
    let brush = Brush(.ink, color: .white)
    #expect(throws: BrushError.invalidSample) { try BrushStroke([], brush: brush) }
    #expect(throws: BrushError.invalidSample) {
      try BrushStroke([BrushSample([0, .nan], time: 0)], brush: brush)
    }
    #expect(throws: BrushError.invalidSample) {
      try BrushStroke([BrushSample([0, 0], time: 1), BrushSample([9, 9], time: 0)], brush: brush)
    }
    #expect(throws: BrushError.invalidSample) {
      try BrushStroke([BrushSample([0, 0], time: 0)], brush: brush, pixelsPerUnit: 0)
    }
    let many = (0...BrushStroke.maximumSamples).map { BrushSample([Double($0), 0], time: Double($0)) }
    #expect(throws: BrushError.tooLong) { try BrushStroke(many, brush: brush) }
  }
}
