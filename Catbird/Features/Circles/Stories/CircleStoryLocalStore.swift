import Foundation

/// What one account keeps on this device about stories: which were seen, and
/// which still need something done on the server. Only addresses and times,
/// never anything that opens a story.
struct CircleStoryLocalStore: @unchecked Sendable {
  enum Step: String {
    /// Posting was interrupted: end it unless the record turns out to exist.
    case resolve
    /// End it; there is no record.
    case end
    /// The owner deleted it: end it, then delete the record.
    case endAndDelete
    /// Already unreadable; only the record is left.
    case delete
  }

  struct Pending: Equatable {
    let story: String
    let space: String
    var step: Step
  }

  private let defaults: UserDefaults
  private let seenKey: String
  private let pendingKey: String

  init(accountDID: String, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    seenKey = "blue.catbird.circleStories.seen.\(accountDID)"
    pendingKey = "blue.catbird.circleStories.pending.\(accountDID)"
  }

  var seen: [String: Date] {
    (defaults.dictionary(forKey: seenKey) as? [String: Double] ?? [:])
      .mapValues { Date(timeIntervalSince1970: $0) }
  }

  func markSeen(_ story: String, endsAt: Date) {
    var values = defaults.dictionary(forKey: seenKey) as? [String: Double] ?? [:]
    values[story] = endsAt.timeIntervalSince1970
    defaults.set(values, forKey: seenKey)
  }

  /// Forgets stories that have ended by the server's time.
  func prune(now: Date) {
    let values = defaults.dictionary(forKey: seenKey) as? [String: Double] ?? [:]
    defaults.set(values.filter { $0.value > now.timeIntervalSince1970 }, forKey: seenKey)
  }

  var pending: [Pending] {
    (defaults.dictionary(forKey: pendingKey) as? [String: [String: String]] ?? [:])
      .compactMap { story, value in
        guard let space = value["space"], let step = value["step"].flatMap(Step.init) else { return nil }
        return Pending(story: story, space: space, step: step)
      }
      .sorted { $0.story < $1.story }
  }

  func setPending(_ step: Step?, story: String, space: String) {
    var values = defaults.dictionary(forKey: pendingKey) as? [String: [String: String]] ?? [:]
    values[story] = step.map { ["space": space, "step": $0.rawValue] }
    defaults.set(values, forKey: pendingKey)
  }

  func erase() {
    defaults.removeObject(forKey: seenKey)
    defaults.removeObject(forKey: pendingKey)
  }
}
