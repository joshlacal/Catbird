import Foundation
import Observation
import Petrel

/// What the viewer needs of `CircleStoryService`.
protocol CircleStoryViewing: Sendable {
  var accountDID: String { get }
  func serverNow() -> Date?
  func open(_ story: CircleStory, maxPixelSize: Int) async throws -> CircleStoryImage
  func markSeen(_ story: CircleStory) async
  func delete(_ story: CircleStory) async throws
}

extension CircleStoryService: CircleStoryViewing {}

/// The story viewer's state. The view draws it, forwards gestures and calls
/// `tick` while on screen.
///
/// At most two pictures are held: the one shown and the next. All are dropped
/// on close, expiry, account change, and when the Circle goes away.
@MainActor
@Observable
final class CircleStoryViewerModel {
  enum Phase {
    case loading
    case showing(CircleStoryImage)
    case failed(CircleStoryError)
    case closed
  }

  static let duration: TimeInterval = 6

  private(set) var stories: [CircleStory]
  private(set) var index: Int
  private(set) var phase: Phase = .loading
  /// Of the current story's `duration`, 0 to 1.
  private(set) var progress: Double = 0
  /// The app is not active: the view hides the picture.
  private(set) var isCovered = false
  /// A finger is down, a dialog is up, playback is paused, or the story is being deleted.
  var isPaused: Bool { isHolding || isAsking || isDeleting || isManuallyPaused }
  /// Toggled by the user with Spacebar.
  private(set) var isManuallyPaused = false
  private(set) var isDeleting = false
  /// Shown after Delete Story could not end it yet.
  private(set) var deleteFailure: String?
  /// Off with VoiceOver.
  var advancesAutomatically = true

  private var isHolding = false
  private var isAsking = false

  @ObservationIgnored private let service: any CircleStoryViewing
  @ObservationIgnored private let maxPixelSize: Int
  @ObservationIgnored private let notifications: NotificationCenter
  @ObservationIgnored private var observers: [any NSObjectProtocol] = []
  @ObservationIgnored private var loads: [String: Task<CircleStoryImage, any Error>] = [:]
  @ObservationIgnored private var display: Task<Void, Never>?

  /// `stories` is every ring's stories in row order, so that moving past the
  /// last of one Circle goes on to the next.
  init(
    stories: [CircleStory], startAt: Int, service: any CircleStoryViewing, maxPixelSize: Int,
    notifications: NotificationCenter = .default
  ) {
    self.stories = stories
    self.index = min(max(startAt, 0), max(stories.count - 1, 0))
    self.service = service
    self.maxPixelSize = maxPixelSize
    self.notifications = notifications
    let account = service.accountDID
    observe(.circleAccountInvalidated) { model, info in
      if info.account == nil || info.account == account { model.close() }
    }
    observe(.circleDeleted) { model, info in
      if let space = info.space { model.drop(space: space) }
    }
    if stories.isEmpty { phase = .closed } else { show(index) }
  }

  deinit {
    for load in loads.values { load.cancel() }
    for observer in observers { notifications.removeObserver(observer) }
  }

  var current: CircleStory? {
    guard !isClosed, stories.indices.contains(index) else { return nil }
    return stories[index]
  }

  var isClosed: Bool {
    if case .closed = phase { true } else { false }
  }

  var isOwn: Bool { current?.circle.owner.didString() == service.accountDID }

  /// Progress segments cover the current Circle only.
  var segmentCount: Int { segmentRange.count }
  var segmentIndex: Int { index - segmentRange.lowerBound }

  private var segmentRange: Range<Int> {
    guard stories.indices.contains(index) else { return 0..<0 }
    let space = stories[index].circle.uri
    var lower = index
    var upper = index + 1
    while lower > 0, stories[lower - 1].circle.uri == space { lower -= 1 }
    while upper < stories.count, stories[upper].circle.uri == space { upper += 1 }
    return lower..<upper
  }

  /// By the server's clock.
  var serverNow: Date? { service.serverNow() }

  /// By the server's clock.
  var timeLeft: TimeInterval? {
    guard let current, let now = service.serverNow() else { return nil }
    return max(0, current.endsAt.timeIntervalSince(now))
  }

  // MARK: - Gestures

  func next() {
    guard !isClosed, !isDeleting else { return }
    if index + 1 < stories.count { show(index + 1) } else { close() }
  }

  func previous() {
    guard !isClosed, !isDeleting else { return }
    if index > 0 { show(index - 1) } else { progress = 0 }
  }

  func setHolding(_ holding: Bool) { isHolding = holding }

  func setAsking(_ asking: Bool) { isAsking = asking }

  /// Toggles manual pause (Spacebar) without closing the viewer.
  func togglePause() {
    guard !isClosed, !isDeleting else { return }
    isManuallyPaused.toggle()
  }

  func setActive(_ active: Bool) {
    isCovered = !active
    // The system takes touches away without ending them.
    if !active { isHolding = false }
  }

  /// App Lock withholds content while the scene itself stays active.
  func setActive(sceneActive: Bool, contentWithheld: Bool) {
    setActive(sceneActive && !contentWithheld)
  }

  func retry() {
    guard let current else { return }
    loads.removeValue(forKey: current.id)?.cancel()
    show(index)
  }

  private func dropLoads() {
    for load in loads.values { load.cancel() }
    loads = [:]
  }

  /// A deleted Circle takes its stories and loaded pictures with it, shown or not.
  private func drop(space: String) {
    guard let current else { return }
    if current.circle.uri.uriString() == space { return close() }
    for story in stories where story.circle.uri.uriString() == space {
      loads.removeValue(forKey: story.id)?.cancel()
    }
    stories.removeAll { $0.circle.uri.uriString() == space }
    index = stories.firstIndex { $0.id == current.id } ?? 0
    if stories.indices.contains(index + 1) { _ = load(stories[index + 1]) }
  }

  /// Any story of a Circle can bring the news, the one loading ahead included.
  private func loseAccess(to space: String) {
    guard current?.circle.uri.uriString() == space else { return drop(space: space) }
    for story in stories where story.circle.uri.uriString() == space {
      loads.removeValue(forKey: story.id)?.cancel()
    }
    display?.cancel()
    phase = .failed(.accessRemoved)
  }

  func close() {
    display?.cancel()
    dropLoads()
    phase = .closed
  }

  /// One step of the viewer's clock. A gap this long means the app was suspended, which is not
  /// viewing time, and the first step can come after the viewer is active again.
  func tick(after gap: Duration) {
    tick(elapsed: gap > .seconds(1) ? 0 : gap / .seconds(1))
  }

  /// Advances the progress bar and drops what has ended.
  func tick(elapsed: TimeInterval) {
    guard let current else { return }
    if let now = service.serverNow() {
      for story in stories where story.endsAt <= now {
        loads.removeValue(forKey: story.id)?.cancel()
      }
      if current.endsAt <= now {
        display?.cancel()
        phase = .failed(.ended)
        return
      }
    }
    guard case .showing = phase, !isPaused, !isCovered, advancesAutomatically else { return }
    progress = min(1, progress + elapsed / Self.duration)
    if progress >= 1 { next() }
  }

  /// The owner's Delete Story, after confirmation.
  func deleteCurrent() async {
    guard let story = current, isOwn, !isDeleting else { return }
    deleteFailure = nil
    isDeleting = true
    defer { isDeleting = false }
    do {
      try await service.delete(story)
    } catch {
      deleteFailure = CircleStoryError.message(for: error, action: String(localized: "delete your story"))
      progress = 0
      return
    }
    guard !isClosed, let position = stories.firstIndex(where: { $0.id == story.id }) else { return }
    loads.removeValue(forKey: story.id)?.cancel()
    stories.remove(at: position)
    // On to what came after it, never back to something already passed.
    if position < stories.count {
      show(position)
    } else {
      close()
    }
  }

  // periphery:ignore - for tests: returns once the current story has loaded or failed.
  func settle() async {
    await display?.value
  }

  // MARK: - Loading

  private func show(_ position: Int) {
    index = position
    progress = 0
    isManuallyPaused = false
    deleteFailure = nil
    phase = .loading
    display?.cancel()

    let story = stories[position]
    let ahead = stories.indices.contains(position + 1) ? stories[position + 1] : nil
    let keep = Set([story.id, ahead?.id].compactMap { $0 })
    for (id, load) in loads where !keep.contains(id) {
      load.cancel()
      loads[id] = nil
    }
    let load = load(story)
    if let ahead { _ = self.load(ahead) }

    display = Task { [weak self] in
      let result = await load.result
      guard let self, !Task.isCancelled, self.current?.id == story.id else { return }
      switch result {
      case .success(let picture):
        self.phase = .showing(picture)
        await self.service.markSeen(story)
      case .failure(let error):
        // Not kept, so that coming back tries again.
        self.loads[story.id] = nil
        let failure = error as? CircleStoryError ?? .couldNotLoad
        self.phase = .failed(failure)
        // One that can never be opened must not keep its ring unseen.
        if failure == .postedBeforeYouCouldRead || failure == .unverifiable {
          await self.service.markSeen(story)
        }
      }
    }
  }

  private func load(_ story: CircleStory) -> Task<CircleStoryImage, any Error> {
    if let existing = loads[story.id] { return existing }
    let service = service
    let size = maxPixelSize
    let task = Task { [weak self] in
      do {
        return try await service.open(story, maxPixelSize: size)
      } catch {
        // A failed load ahead is not kept: showing that story tries again.
        if !Task.isCancelled {
          self?.loads[story.id] = nil
          if error as? CircleStoryError == .accessRemoved { self?.loseAccess(to: story.circle.uri.uriString()) }
        }
        throw error
      }
    }
    loads[story.id] = task
    return task
  }

  private struct Info: Sendable {
    let account: String?
    let space: String?
  }

  private func observe(_ name: Notification.Name, _ body: @escaping @MainActor (CircleStoryViewerModel, Info) -> Void) {
    observers.append(
      notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        let info = Info(
          account: note.userInfo?["accountDID"] as? String ?? note.userInfo?["did"] as? String,
          space: note.userInfo?["spaceURI"] as? String)
        MainActor.assumeIsolated {
          if let self { body(self, info) }
        }
      })
  }
}
