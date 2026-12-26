import CatbirdStoryCanvas
import Foundation
import OSLog
import Observation

private let storyLogger = Logger(subsystem: "blue.catbird", category: "Stories")

/// The state behind the story editor. Views report what fingers did in canvas
/// units, and this decides what it means for the document.
///
/// Everything lives in memory. A story for a private audience must not leave
/// a readable draft on disk, so nothing here saves one.
@MainActor
@Observable
final class StoryEditorModel {
  enum Mode: Equatable {
    case arrange, draw, text, background
  }

  enum Problem: Equatable, Identifiable {
    case photoUnreadable, storyFull, cannotShow, cannotFinish

    var id: Self { self }

    var message: LocalizedStringResource {
      switch self {
      case .photoUnreadable: "That photo couldn’t be opened. Try another one."
      case .storyFull: "This story has as many layers as it can hold. Delete one to add another."
      case .cannotShow: "Part of this story can’t be shown. Undo the last change or delete a layer."
      case .cannotFinish: "Your story couldn’t be finished. Try again."
      }
    }
  }

  /// How far a finger can miss a small layer, in points.
  static let touchSlop = 16.0

  let renderer: StoryRenderer
  private(set) var history = StoryHistory()
  private(set) var mode = Mode.arrange
  private(set) var selection: StoryLayer.ID?
  private(set) var guides: [SnapGuide] = []
  private(set) var activeStroke: BrushStroke?
  private(set) var isLoadingPhoto = false
  private(set) var isFinishing = false
  var problem: Problem?

  var pen = Brush.Preset.ink
  var inkColor = StoryColor.white
  /// Multiplies each pen's own width.
  var penScale = 1.0

  /// The text that's being written. Its layer shows on the canvas right away.
  var draftText = StoryText("") {
    didSet { if mode == .text { previewText() } }
  }

  /// The document in the middle of a gesture or while text is being written.
  private var preview: StoryDocument?
  private var editedText: StoryLayer?
  private var drag: Drag?
  private var strokeSamples: [BrushSample] = []

  private struct Drag {
    var base: StoryLayer
    var snapping = SnapEngine()
    var turning = RotationSnap()
  }

  init(renderer: StoryRenderer) {
    self.renderer = renderer
  }

  var document: StoryDocument { preview ?? history.document }
  var selectedLayer: StoryLayer? { selection.flatMap { document[$0] } }
  var hasContent: Bool { !document.layers.isEmpty }
  /// Closing the editor would lose something.
  var hasUnsavedWork: Bool { history.canUndo || !draftText.isBlank }

  // MARK: - Modes

  func startDrawing() {
    selection = nil
    mode = .draw
  }

  func startChoosingBackground() {
    selection = nil
    mode = .background
  }

  /// Opens the text tool for a new block, or for the one with this id.
  func startText(editing id: StoryLayer.ID? = nil) {
    if let id, let layer = document[id], case .text(let text) = layer.content {
      editedText = layer
      draftText = text
    } else {
      guard history.document.canAddLayer else {
        problem = .storyFull
        return
      }
      editedText = nil
      draftText = StoryText(
        "", typeface: draftText.typeface, isBold: draftText.isBold, color: draftText.color,
        highlight: draftText.highlight, alignment: draftText.alignment)
    }
    selection = editedText?.id
    mode = .text
    previewText()
  }

  /// Leaves the current tool and keeps what it made.
  func finishTool() {
    if mode == .text { keepText() }
    cancelStroke()
    mode = .arrange
  }

  /// Leaves the text tool without changing the story.
  func cancelText() {
    guard mode == .text else { return }
    mode = .arrange
    preview = nil
    editedText = nil
    clearDraftWords()
  }

  func select(_ id: StoryLayer.ID?) {
    selection = id.flatMap { document[$0]?.id }
  }

  // MARK: - Edits

  func undo() {
    guard preview == nil, history.undo() else { return }
    dropLostSelection()
  }

  func redo() {
    guard preview == nil, history.redo() else { return }
    dropLostSelection()
  }

  func setBackground(_ background: StoryBackground) {
    edit { $0.background = background }
  }

  /// The page color that suits the frontmost photo.
  func matchBackgroundToPhoto() async {
    guard let photo = frontPhoto else { return }
    let background = await Task.detached { StoryBackground.matching(photo) }.value
    if let background { setBackground(background) }
  }

  var frontPhoto: StoryPhoto? {
    for layer in document.layers.reversed() {
      if case .photo(let photo) = layer.content { return photo }
    }
    return nil
  }

  func deleteLayer(_ id: StoryLayer.ID) {
    edit { $0.remove(id) }
    dropLostSelection()
  }

  func bringToFront(_ id: StoryLayer.ID) {
    edit { $0.bringToFront(id) }
  }

  /// Moves, resizes or turns a layer in one step, for people who don't use
  /// touch gestures.
  func nudge(_ id: StoryLayer.ID, by translation: SIMD2<Double> = .zero, scale: Double = 1, rotation: Double = 0) {
    guard let layer = history.document[id] else { return }
    let moved = layer.transformed(
      translation: translation, magnification: scale, rotation: rotation, around: layer.center)
    edit { $0.update(moved) }
  }

  /// Add an independently movable layer, without sampling a new background
  /// from the sticker or storing a public URL in the story.
  func addSticker(data: Data, alt: String) {
    guard mode == .arrange, !isFinishing, !isLoadingPhoto else { return }
    guard history.document.canAddLayer else {
      problem = .storyFull
      return
    }
    guard let photo = StoryPhoto(data: data, accessibilityLabel: alt) else {
      problem = .photoUnreadable
      return
    }
    var layer = StoryLayer(photo: photo)
    // Start at one third of the canvas width on the longer edge.
    layer.setScale(StoryDocument.canvasSize.x / (3 * max(layer.baseSize.x, layer.baseSize.y)))
    edit { $0.add(layer) }
    selection = layer.id
  }

  /// Adds a photo that someone picked. `load` returns nil when there is no data.
  func addPhoto(_ load: @escaping @Sendable () async throws -> Data?) async {
    guard !isLoadingPhoto else { return }
    guard history.document.canAddLayer else {
      problem = .storyFull
      return
    }
    isLoadingPhoto = true
    defer { isLoadingPhoto = false }
    let loaded = await Task.detached { () -> (photo: StoryPhoto, background: StoryBackground?)? in
      guard let data = try? await load(), let photo = StoryPhoto(data: data) else { return nil }
      return (photo, StoryBackground.matching(photo))
    }.value
    guard let loaded else {
      storyLogger.error("A picked photo couldn't be read")
      problem = .photoUnreadable
      return
    }
    let layer = StoryLayer(photo: loaded.photo)
    let isFirst = !hasContent
    edit { document in
      document.add(layer)
      if isFirst, let background = loaded.background { document.background = background }
    }
    selection = document[layer.id]?.id
  }

  /// Draws the finished picture. Returns nil and sets ``problem`` on failure.
  func finish(maximumBytes: Int? = nil) async -> StoryImage? {
    guard !isFinishing, hasContent else { return nil }
    isFinishing = true
    defer { isFinishing = false }
    let document = history.document
    let result = await Task.detached(priority: .userInitiated) { [renderer] in
      Result { try renderer.export(document, maximumBytes: maximumBytes) }
    }.value
    switch result {
    case .success(let image): return image
    case .failure(let error):
      storyLogger.error("Story export failed: \(String(describing: error), privacy: .public)")
      problem = .cannotFinish
      return nil
    }
  }

  func canvasFailed(_ error: any Error) {
    storyLogger.error("Story canvas failed: \(String(describing: error), privacy: .public)")
    problem = .cannotShow
  }
}

// MARK: - Touches

extension StoryEditorModel {
  /// A tap selects a layer. A second tap on text opens it for editing.
  func tap(at point: SIMD2<Double>, tolerance: Double) {
    guard mode == .arrange else { return }
    let hit = document.layer(at: point, tolerance: tolerance)
    if let hit, hit.id == selection, case .text = hit.content {
      startText(editing: hit.id)
    } else {
      selection = hit?.id
    }
  }

  /// Picks up the layer under the fingers. With nothing under them, the
  /// selected layer moves, so a small layer can be pinched from outside.
  func beginMove(at point: SIMD2<Double>, tolerance: Double) {
    guard mode == .arrange, let layer = document.layer(at: point, tolerance: tolerance) ?? selectedLayer
    else { return }
    drag = Drag(base: layer)
  }

  var isMoving: Bool { drag != nil }

  /// A finger was added or lifted. Goes on from where the layer is now.
  func rebaseMove() {
    guard let id = drag?.base.id, let layer = document[id] else { return }
    drag?.base = layer
    drag?.snapping = SnapEngine()
  }

  /// - Parameter threshold: How near a line has to be to pull, in canvas units.
  func move(_ movement: StoryMovement, threshold: Double) {
    guard var drag else { return }
    let base = drag.base
    selection = base.id
    var turn = movement.rotation
    var didSnap = false
    if movement.isPinch {
      let snapped = drag.turning.snap(base.rotation + movement.rotation)
      turn = snapped.angle - base.rotation
      didSnap = snapped.didSnap
    }
    var layer = base.transformed(
      magnification: movement.magnification, rotation: turn, around: movement.anchor)
    if movement.isPinch {
      layer.center += movement.translation
      guides = []
    } else {
      let others = document.layers.filter { $0.id != layer.id }.map(\.bounds)
      let snapped = drag.snapping.snap(
        layer.bounds, translation: movement.translation, targets: others, threshold: threshold)
      layer.center += snapped.translation
      guides = snapped.guides
      didSnap = didSnap || snapped.didSnap
    }
    self.drag = drag
    var moved = history.document
    moved.update(layer)
    preview = moved
    if didSnap { PlatformHaptics.selection() }
  }

  func endMove() {
    if drag != nil, let preview { history.commit(preview) }
    cancelMove()
  }

  func cancelMove() {
    guard drag != nil else { return }
    drag = nil
    guides = []
    preview = nil
  }
}

// MARK: - Drawing

extension StoryEditorModel {
  var brush: Brush {
    let standard = Brush(pen, color: inkColor)
    return Brush(pen, color: inkColor, width: standard.width * penScale)
  }

  func beginStroke(_ samples: [BrushSample], pixelsPerUnit: Double) {
    guard mode == .draw else { return }
    strokeSamples = []
    continueStroke(samples, pixelsPerUnit: pixelsPerUnit)
  }

  func continueStroke(_ samples: [BrushSample], pixelsPerUnit: Double) {
    guard mode == .draw else { return }
    strokeSamples += samples
    // A stroke that has grown too long keeps the part that fits.
    if let stroke = try? BrushStroke(strokeSamples, brush: brush, pixelsPerUnit: pixelsPerUnit) {
      activeStroke = stroke
    }
  }

  func endStroke() {
    guard let stroke = activeStroke else { return }
    cancelStroke()
    var wasAdded = true
    edit { wasAdded = $0.add(stroke) }
    if !wasAdded { problem = .storyFull }
  }

  func cancelStroke() {
    strokeSamples = []
    activeStroke = nil
  }
}

// MARK: - Helpers

extension StoryEditorModel {
  private func edit(_ change: (inout StoryDocument) -> Void) {
    var next = history.document
    change(&next)
    history.commit(next)
  }

  private func dropLostSelection() {
    if let selection, history.document[selection] == nil { self.selection = nil }
  }

  private func previewText() {
    var next = history.document
    if var layer = editedText {
      layer.setText(draftText)
      if draftText.isBlank { next.remove(layer.id) } else { next.update(layer) }
    } else if !draftText.isBlank {
      next.add(StoryLayer(text: draftText))
    }
    preview = next
  }

  private func keepText() {
    let finished = preview
    preview = nil
    editedText = nil
    if let finished {
      let before = history.document.layers.count
      history.commit(finished)
      if finished.layers.count > before { selection = finished.layers.last?.id }
      dropLostSelection()
    }
    clearDraftWords()
  }

  /// Keeps the style for the next block of text.
  private func clearDraftWords() {
    mode = .arrange
    draftText = StoryText(
      "", typeface: draftText.typeface, isBold: draftText.isBold, color: draftText.color,
      highlight: draftText.highlight, alignment: draftText.alignment)
  }
}
