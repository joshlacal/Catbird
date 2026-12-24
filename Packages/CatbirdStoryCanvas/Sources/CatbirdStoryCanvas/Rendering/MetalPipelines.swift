@preconcurrency import Metal

/// Compiled shaders and the queue that all of a renderer's work goes through.
struct MetalPipelines: Sendable {
  static let pixelFormat = MTLPixelFormat.bgra8Unorm

  let device: any MTLDevice
  let queue: any MTLCommandQueue
  let background: any MTLRenderPipelineState
  let layer: any MTLRenderPipelineState
  let sampler: any MTLSamplerState

  init() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
      throw StoryCanvasError.metalUnavailable
    }
    let library = try device.makeDefaultLibrary(bundle: .module)
    self.device = device
    self.queue = queue

    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.colorAttachments[0].pixelFormat = Self.pixelFormat
    descriptor.vertexFunction = library.makeFunction(name: "story_background_vertex")
    descriptor.fragmentFunction = library.makeFunction(name: "story_background_fragment")
    background = try device.makeRenderPipelineState(descriptor: descriptor)

    descriptor.vertexFunction = library.makeFunction(name: "story_layer_vertex")
    descriptor.fragmentFunction = library.makeFunction(name: "story_layer_fragment")
    if let attachment = descriptor.colorAttachments[0] {
      attachment.isBlendingEnabled = true
      attachment.sourceRGBBlendFactor = .one
      attachment.sourceAlphaBlendFactor = .one
      attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
      attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    }
    layer = try device.makeRenderPipelineState(descriptor: descriptor)

    let sampling = MTLSamplerDescriptor()
    sampling.minFilter = .linear
    sampling.magFilter = .linear
    sampling.mipFilter = .linear
    sampling.sAddressMode = .clampToEdge
    sampling.tAddressMode = .clampToEdge
    guard let sampler = device.makeSamplerState(descriptor: sampling) else {
      throw StoryCanvasError.metalUnavailable
    }
    self.sampler = sampler
  }
}
