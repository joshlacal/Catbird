/// Undo and redo for a story. Commit once per finished gesture, not per event.
public struct StoryHistory: Sendable {
  public static let limit = 60

  public private(set) var document: StoryDocument
  private var past: [StoryDocument] = []
  private var future: [StoryDocument] = []

  public init(_ document: StoryDocument = StoryDocument()) {
    self.document = document
  }

  public var canUndo: Bool { !past.isEmpty }
  public var canRedo: Bool { !future.isEmpty }

  /// Records an edit. An edit that changes nothing doesn't add an undo step.
  public mutating func commit(_ next: StoryDocument) {
    guard next != document else { return }
    past.append(document)
    if past.count > Self.limit { past.removeFirst() }
    future.removeAll()
    document = next
  }

  @discardableResult
  public mutating func undo() -> Bool {
    guard let previous = past.popLast() else { return false }
    future.append(document)
    document = previous
    return true
  }

  @discardableResult
  public mutating func redo() -> Bool {
    guard let next = future.popLast() else { return false }
    past.append(document)
    document = next
    return true
  }
}
