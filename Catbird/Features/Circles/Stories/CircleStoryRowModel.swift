import Foundation
import Observation
import Petrel
import PetrelCatbird

/// One ring: a Circle with running stories, oldest first.
struct CircleStoryRing: Identifiable, Sendable {
  let circle: CircleSummary
  let stories: [CircleStory]
  /// Never true for a muted Circle.
  let hasUnseen: Bool
  /// Where the viewer starts.
  var firstUnseen: String?

  var id: String { circle.uri.uriString() }
  var author: AppBskyActorDefs.ProfileViewBasic? { stories.first?.author }
  var isMuted: Bool { circle.muted == true }

  var accessibilityLabel: String {
    hasUnseen
      ? String(localized: "Story from \(circle.name), unseen", comment: "Story ring label — %1$@ is the Circle name.")
      : String(localized: "Story from \(circle.name), seen", comment: "Story ring label — %1$@ is the Circle name.")
  }

  /// Keeps the service's order; muted Circles go last.
  static func rings(from snapshot: CircleStorySnapshot) -> [CircleStoryRing] {
    var order: [String] = []
    var groups: [String: [CircleStory]] = [:]
    for story in snapshot.stories {
      let key = story.circle.uri.uriString()
      if groups[key] == nil { order.append(key) }
      groups[key, default: []].append(story)
    }
    let rings = order.compactMap { key -> CircleStoryRing? in
      guard let stories = groups[key], let circle = stories.first?.circle else { return nil }
      let unseen = circle.muted != true && stories.contains { !snapshot.seen.contains($0.id) }
      return CircleStoryRing(
        circle: circle, stories: stories, hasUnseen: unseen,
        firstUnseen: stories.first { !snapshot.seen.contains($0.id) }?.id)
    }
    return rings.filter { !$0.isMuted } + rings.filter(\.isMuted)
  }
}

/// State of the story row and of a Circle's header ring.
@MainActor
@Observable
final class CircleStoryRowModel {
  private(set) var rings: [CircleStoryRing] = []
  /// Stories are switched on: gates the "New Story" entry points.
  private(set) var isSupported = false

  @ObservationIgnored private let service: CircleStoryService
  @ObservationIgnored private let notifications: NotificationCenter
  @ObservationIgnored private var observers: [any NSObjectProtocol] = []
  /// Wakes at the next story's end, which nothing else announces.
  @ObservationIgnored private var expiry: Task<Void, Never>?

  init(service: CircleStoryService, notifications: NotificationCenter = .default) {
    self.service = service
    self.notifications = notifications
    let account = service.accountDID
    observe(.circleStoriesChanged) { model, info in
      guard info.account == account else { return }
      Task { await model.reload() }
    }
    observe(.circleDeleted) { model, info in
      guard let space = info.space, let ref = try? SpaceRef(uriString: space) else { return }
      Task { await model.service.drop(space: ref) }
    }
    observe(.circleMuteStateChanged) { model, info in
      guard info.account == nil || info.account == account else { return }
      Task { await model.load() }
    }
    observe(.circleAccountInvalidated) { model, info in
      guard info.account == nil || info.account == account else { return }
      model.expiry?.cancel()
      model.rings = []
      model.isSupported = false
    }
  }

  deinit {
    expiry?.cancel()
    for observer in observers { notifications.removeObserver(observer) }
  }

  func ring(for space: SpaceRef) -> CircleStoryRing? {
    rings.first { $0.circle.uri == space }
  }

  /// Fetches from the service. A failure keeps what is shown.
  func load() async {
    // SwiftUI cancels a pull-to-refresh whose view is redrawn while it runs,
    // which would throw away a listing the service had already answered.
    await Task { [service] in _ = try? await service.refresh() }.value
    await reload()
  }

  /// Re-reads what the service already has; ended stories drop out.
  func reload() async {
    let snapshot = await service.snapshot()
    rings = CircleStoryRing.rings(from: snapshot)
    isSupported = snapshot.isSupported
    scheduleExpiry()
  }

  private func scheduleExpiry() {
    expiry?.cancel()
    guard let end = rings.flatMap(\.stories).map(\.endsAt).min(), let now = service.serverNow() else { return }
    let wait = Duration.seconds(max(1, end.timeIntervalSince(now)))
    expiry = Task { [weak self] in
      // Counts the time the device sleeps, as the story's clock does.
      do { try await Task.sleep(for: wait, clock: .continuous) } catch { return }
      await self?.reload()
    }
  }

  private struct Info: Sendable {
    let account: String?
    let space: String?
  }

  private func observe(_ name: Notification.Name, _ body: @escaping @MainActor (CircleStoryRowModel, Info) -> Void) {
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
