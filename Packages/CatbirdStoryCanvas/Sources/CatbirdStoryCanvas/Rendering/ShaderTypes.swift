import Foundation
import simd

// The layouts here match the structs with similar names in StoryShaders.metal.

struct CanvasUniforms {
  let viewportPixels: SIMD2<Float>
  let canvasSize: SIMD2<Float>
  let pixelsPerUnit: Float
}

struct LayerInstance {
  let center: SIMD2<Float>
  let halfSize: SIMD2<Float>
  /// Cosine and sine.
  let rotation: SIMD2<Float>
  let opacity: Float
  let cornerRadius: Float

  init(_ layer: StoryLayer) {
    center = SIMD2<Float>(layer.center)
    halfSize = SIMD2<Float>(layer.baseSize * layer.scale * 0.5)
    rotation = [Float(cos(layer.rotation)), Float(sin(layer.rotation))]
    opacity = Float(layer.opacity)
    if case .photo = layer.content {
      cornerRadius = Float(layer.cornerRadius * layer.scale)
    } else {
      cornerRadius = 0
    }
  }
}

struct GradientStopUniforms {
  let color: SIMD4<Float>
  let position: Float
}

struct BackgroundUniforms {
  let start: SIMD2<Float>
  let end: SIMD2<Float>
  let radius: Float
  let shape: UInt32
  let stopCount: UInt32

  /// There is always at least one stop. A gradient without any is black.
  static func make(_ background: StoryBackground) -> (BackgroundUniforms, [GradientStopUniforms]) {
    let shape: StoryGradient.Shape
    var stops: [GradientStopUniforms]
    switch background {
    case .solid(let color):
      shape = .linear(start: .zero, end: .zero)
      stops = [GradientStopUniforms(color: color.components, position: 0)]
    case .gradient(let gradient):
      shape = gradient.shape
      stops = gradient.stops.map { GradientStopUniforms(color: $0.color.components, position: Float($0.position)) }
      if stops.isEmpty { stops = [GradientStopUniforms(color: StoryColor.black.components, position: 0)] }
    }
    let count = UInt32(stops.count)
    let uniforms =
      switch shape {
      case .linear(let start, let end):
        BackgroundUniforms(
          start: SIMD2<Float>(start), end: SIMD2<Float>(end), radius: 0, shape: 0, stopCount: count)
      case .radial(let center, let radius):
        BackgroundUniforms(
          start: SIMD2<Float>(center), end: .zero, radius: Float(radius), shape: 1, stopCount: count)
      case .angular(let center):
        BackgroundUniforms(start: SIMD2<Float>(center), end: .zero, radius: 0, shape: 2, stopCount: count)
      }
    return (uniforms, stops)
  }
}
