import Foundation
@preconcurrency import Metal
import simd

public enum StoryCanvasError: Error, Equatable {
  /// The device has no usable graphics processor.
  case metalUnavailable
  /// A photo couldn't be decoded, or there wasn't enough memory for a layer.
  case layerUnavailable
  case renderingFailed
  /// The picture couldn't be encoded within the size that was asked for.
  case encodingFailed
}

/// Draws story documents. Make one per editor and let it go with the editor,
/// because its memory holds the pictures of a private story.
public final class StoryRenderer: Sendable {
  /// A document with every texture it needs, ready to draw at once.
  struct Frame: Sendable {
    struct Draw: Sendable {
      let texture: any MTLTexture
      let instance: LayerInstance
    }

    let background: StoryBackground
    var draws: [Draw] = []
  }

  let pipelines: MetalPipelines
  let textures: LayerTextures

  public init() throws {
    pipelines = try MetalPipelines()
    textures = LayerTextures(device: pipelines.device, queue: pipelines.queue)
  }

  /// Frees the pictures it keeps. They're drawn again when they're needed.
  public func clearCache() {
    textures.clear()
  }

  /// Pixels per canvas unit when the whole canvas fits in a size.
  static func scale(fitting pixels: SIMD2<Double>) -> Double {
    (pixels / StoryDocument.canvasSize).min()
  }

  /// Draws missing textures. This can take a while, so call it off the main thread.
  func frame(_ document: StoryDocument, activeStroke: BrushStroke? = nil, pixelsPerUnit: Double) throws -> Frame {
    var frame = Frame(background: document.background)
    for layer in document.layers where layer.opacity > 0 {
      guard let texture = textures.texture(layer, pixelsPerUnit: pixelsPerUnit) else {
        throw StoryCanvasError.layerUnavailable
      }
      frame.draws.append(Frame.Draw(texture: texture, instance: LayerInstance(layer)))
    }
    if let activeStroke {
      let layer = StoryLayer(drawing: StoryDrawing(activeStroke))
      guard let texture = textures.texture(layer, pixelsPerUnit: pixelsPerUnit, keeping: false) else {
        throw StoryCanvasError.layerUnavailable
      }
      frame.draws.append(Frame.Draw(texture: texture, instance: LayerInstance(layer)))
    }
    return frame
  }

  /// Uses only textures it already has. Returns nil when a layer has none.
  /// `isExact` is false when one was made for another zoom level.
  func cachedFrame(_ document: StoryDocument, pixelsPerUnit: Double) -> (frame: Frame, isExact: Bool)? {
    var frame = Frame(background: document.background)
    var isExact = true
    for layer in document.layers where layer.opacity > 0 {
      guard let found = textures.cached(layer, pixelsPerUnit: pixelsPerUnit) else { return nil }
      isExact = isExact && found.isExact
      frame.draws.append(Frame.Draw(texture: found.texture, instance: LayerInstance(layer)))
    }
    return (frame, isExact)
  }

  /// Returns false when the graphics processor has no room for the work.
  func encode(_ frame: Frame, into target: any MTLTexture, commands: any MTLCommandBuffer) -> Bool {
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    pass.colorAttachments[0].storeAction = .store
    guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
    defer { encoder.endEncoding() }

    let viewport = SIMD2(Double(target.width), Double(target.height))
    var uniforms = CanvasUniforms(
      viewportPixels: SIMD2<Float>(viewport), canvasSize: SIMD2<Float>(StoryDocument.canvasSize),
      pixelsPerUnit: Float(Self.scale(fitting: viewport)))
    encoder.setVertexBytes(&uniforms, length: MemoryLayout<CanvasUniforms>.stride, index: 1)
    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CanvasUniforms>.stride, index: 1)

    var (background, stops) = BackgroundUniforms.make(frame.background)
    encoder.setRenderPipelineState(pipelines.background)
    encoder.setFragmentBytes(&background, length: MemoryLayout<BackgroundUniforms>.stride, index: 2)
    encoder.setFragmentBytes(&stops, length: stops.count * MemoryLayout<GradientStopUniforms>.stride, index: 3)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

    guard !frame.draws.isEmpty else { return true }
    encoder.setRenderPipelineState(pipelines.layer)
    encoder.setFragmentSamplerState(pipelines.sampler, index: 0)
    for draw in frame.draws {
      var instance = draw.instance
      encoder.setVertexBytes(&instance, length: MemoryLayout<LayerInstance>.stride, index: 0)
      encoder.setFragmentTexture(draw.texture, index: 0)
      encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
    return true
  }
}
