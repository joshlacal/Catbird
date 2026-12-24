import Foundation
@preconcurrency import Metal
import simd

/// Turns layers into textures and keeps the recent ones.
///
/// `@unchecked Sendable`: the lock guards every stored property that changes.
final class LayerTextures: @unchecked Sendable {
  private enum Subject: Hashable {
    case photo(UUID)
    case text(StoryText)
    case drawing([UUID])
  }

  private struct Entry {
    let texture: any MTLTexture
    let bucket: Double
    var lastUse: UInt64
  }

  /// Textures are made at these scales, so a pinch doesn't draw text again on
  /// every event.
  private static let buckets = [0.25, 0.5, 1, 2, 4, 8]
  private static let maximumPixels = 8.0 * 1024 * 1024
  private static let maximumSide = 8192.0

  private let device: any MTLDevice
  private let queue: any MTLCommandQueue
  private let byteLimit: Int
  private let lock = NSLock()
  private var entries: [Subject: Entry] = [:]
  private var clock: UInt64 = 0

  init(device: any MTLDevice, queue: any MTLCommandQueue, byteLimit: Int = 160 * 1024 * 1024) {
    self.device = device
    self.queue = queue
    self.byteLimit = byteLimit
  }

  var count: Int { lock.withLock { entries.count } }

  func clear() {
    lock.withLock { entries.removeAll() }
  }

  /// Looks without drawing anything. The texture can be from another zoom
  /// level, and then `isExact` is false.
  func cached(_ layer: StoryLayer, pixelsPerUnit: Double) -> (texture: any MTLTexture, isExact: Bool)? {
    let bucket = Self.bucket(layer, pixelsPerUnit: pixelsPerUnit)
    return lock.withLock {
      let subject = Self.subject(layer)
      guard let entry = entries[subject] else { return nil }
      touch(subject)
      return (entry.texture, entry.bucket == bucket)
    }
  }

  /// Draws the layer when there's no texture for this zoom level yet. Pass
  /// false for `keeping` when the content changes with every event.
  func texture(_ layer: StoryLayer, pixelsPerUnit: Double, keeping: Bool = true) -> (any MTLTexture)? {
    if let found = cached(layer, pixelsPerUnit: pixelsPerUnit), found.isExact { return found.texture }
    let bucket = Self.bucket(layer, pixelsPerUnit: pixelsPerUnit)
    let bitmap: Bitmap?
    var isPhoto = false
    switch layer.content {
    case .photo(let photo):
      bitmap = ImageDecoder.decode(photo.data)
      isPhoto = true
    case .text(let text): bitmap = TextRasterizer.bitmap(text, scale: bucket)
    case .drawing(let drawing): bitmap = DrawingRasterizer.bitmap(drawing, scale: bucket)
    }
    guard let bitmap, let texture = upload(bitmap, mipmapped: isPhoto) else { return nil }
    if keeping {
      lock.withLock {
        let subject = Self.subject(layer)
        entries[subject] = Entry(texture: texture, bucket: bucket, lastUse: clock)
        touch(subject)
        evict()
      }
    }
    return texture
  }

  private static func subject(_ layer: StoryLayer) -> Subject {
    switch layer.content {
    case .photo(let photo): .photo(photo.id)
    case .text(let text): .text(text)
    case .drawing(let drawing): .drawing(drawing.strokes.map(\.id))
    }
  }

  private static func bucket(_ layer: StoryLayer, pixelsPerUnit: Double) -> Double {
    // A photo is always decoded at one size.
    if case .photo = layer.content { return 1 }
    let wanted = layer.scale * pixelsPerUnit
    let bucket = buckets.first { $0 >= wanted } ?? buckets[buckets.count - 1]
    let size = simd_max(layer.baseSize, .one)
    return min(bucket, maximumSide / size.max(), (maximumPixels / (size.x * size.y)).squareRoot())
  }

  private func touch(_ subject: Subject) {
    clock += 1
    entries[subject]?.lastUse = clock
  }

  /// Dropping an entry is safe while a frame uses it, because the frame and
  /// its command buffer hold the texture.
  private func evict() {
    var bytes = entries.values.reduce(0) { $0 + $1.texture.allocatedSize }
    while bytes > byteLimit, entries.count > 1,
      let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse })
    {
      bytes -= oldest.value.texture.allocatedSize
      entries[oldest.key] = nil
    }
  }

  private func upload(_ bitmap: Bitmap, mipmapped: Bool) -> (any MTLTexture)? {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: MetalPipelines.pixelFormat, width: bitmap.width, height: bitmap.height, mipmapped: mipmapped)
    descriptor.usage = .shaderRead
    guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
    let copied: Void? = bitmap.withPixels { pixels in
      texture.replace(
        region: MTLRegionMake2D(0, 0, bitmap.width, bitmap.height), mipmapLevel: 0,
        withBytes: pixels, bytesPerRow: bitmap.bytesPerRow)
    }
    guard copied != nil else { return nil }
    if texture.mipmapLevelCount > 1 {
      // Frames use the same queue, so these levels are ready before a draw reads them.
      guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeBlitCommandEncoder()
      else { return nil }
      encoder.generateMipmaps(for: texture)
      encoder.endEncoding()
      commands.commit()
    }
    return texture
  }
}
