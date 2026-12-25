import MetalKit
import simd

/// Shows a story while it's being made. It only draws: the editor puts its own
/// handles and gestures on top. Give it a 9:16 frame.
@MainActor
public final class StoryCanvasSurface: MTKView {
  private struct Request {
    var document: StoryDocument
    var activeStroke: BrushStroke?
    /// Counts up, so a slow preparation can't replace a newer picture.
    let number: Int
  }

  private let renderer: StoryRenderer
  private var request: Request?
  private var frameToDraw: StoryRenderer.Frame?
  private var preparation: Task<Void, Never>?
  private var isStale = false
  private var shownNumber = 0
  private var pixelsPerUnit = 0.0

  /// Runs when a picture can't be shown, for example when memory is short.
  /// The last good picture stays on screen.
  public var onFailure: ((any Error) -> Void)?

  public init(renderer: StoryRenderer) {
    self.renderer = renderer
    super.init(frame: .zero, device: renderer.pipelines.device)
    colorPixelFormat = MetalPipelines.pixelFormat
    isPaused = true
    enableSetNeedsDisplay = true
    delegate = self
    (layer as? CAMetalLayer)?.colorspace = Bitmap.colorSpace
    #if os(iOS)
      isUserInteractionEnabled = false
      isAccessibilityElement = false
    #endif
  }

  @available(*, unavailable)
  required init(coder: NSCoder) {
    fatalError("StoryCanvasSurface is created in code")
  }

  /// Shows a document, with the line that's being drawn right now on top.
  public func show(_ document: StoryDocument, activeStroke: BrushStroke? = nil) {
    if let request, request.document == document, request.activeStroke == activeStroke { return }
    request = Request(
      document: document, activeStroke: activeStroke, number: (request?.number ?? 0) + 1)
    refresh(pixelsPerUnit: pixelsPerUnit)
  }

  /// Moving a layer uses textures that already exist and draws in the same
  /// event. New content is prepared on another thread first.
  private func refresh(pixelsPerUnit scale: Double) {
    pixelsPerUnit = scale
    guard let request, scale > 0 else { return }
    if request.activeStroke == nil,
      let (frame, isExact) = renderer.cachedFrame(request.document, pixelsPerUnit: scale)
    {
      present(frame, number: request.number)
      if isExact { return }
    }
    prepare(request)
  }

  /// Keeps one preparation running. Events that arrive meanwhile replace each
  /// other, so a fast pen can't build up a queue.
  private func prepare(_ request: Request) {
    guard preparation == nil else {
      isStale = true
      return
    }
    isStale = false
    let scale = pixelsPerUnit
    preparation = Task { [weak self, renderer] in
      let result = await Task.detached(priority: .userInitiated) {
        Result { try renderer.frame(request.document, activeStroke: request.activeStroke, pixelsPerUnit: scale) }
      }.value
      self?.finish(result, number: request.number)
    }
  }

  private func finish(_ result: Result<StoryRenderer.Frame, any Error>, number: Int) {
    preparation = nil
    switch result {
    case .success(let frame):
      if number >= shownNumber { present(frame, number: number) }
    case .failure(let error): onFailure?(error)
    }
    if isStale { refresh(pixelsPerUnit: pixelsPerUnit) }
  }

  private func present(_ frame: StoryRenderer.Frame, number: Int) {
    frameToDraw = frame
    shownNumber = number
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
  }
}

extension StoryCanvasSurface: MTKViewDelegate {
  public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
    refresh(pixelsPerUnit: StoryRenderer.scale(fitting: [size.width, size.height]))
  }

  public func draw(in view: MTKView) {
    guard let frame = frameToDraw, let drawable = currentDrawable,
      let commands = renderer.pipelines.queue.makeCommandBuffer()
    else { return }
    guard renderer.encode(frame, into: drawable.texture, commands: commands) else {
      onFailure?(StoryCanvasError.renderingFailed)
      return
    }
    commands.present(drawable)
    commands.commit()
  }
}
