import Foundation
import OSLog
import Observation
import Petrel

/// The chats the share sheet offers: Bluesky chats and encrypted chats in one list, newest first.
///
/// Opening the sheet never opens an encrypted session. Someone who has encrypted chat on but
/// not yet open gets one tile that opens it when tapped.
@MainActor
@Observable
final class PostShareDirectory {
  enum EncryptedState: Equatable {
    /// Encrypted chat is off for this account.
    case off
    /// On, but no session is open.
    case closed
    case loading, ready, failed

    /// Whether the share sheet should offer an explicit unlock or retry action.
    var offersUnlock: Bool {
      switch self {
      case .closed, .loading, .failed: true
      case .off, .ready: false
      }
    }
  }

  private static let logger = Logger(subsystem: "blue.catbird", category: "PostShareSheet")
  /// How long the first list waits for encrypted chats, so the grid doesn't reorder under a finger.
  private static let encryptedGrace: Duration = .milliseconds(200)
  static let recentLimit = 24

  private(set) var targets: [PostShareTarget] = []
  private(set) var encrypted: EncryptedState = .off
  /// True until the first list may show.
  private(set) var isWaiting = true
  /// Bluesky chats are being fetched and none are known yet.
  var isLoadingBluesky = false
  /// The last try to fetch Bluesky chats failed, as opposed to finding none.
  var didFailBluesky = false
  /// People whose chat request hasn't been answered. Sending to them would accept it.
  var requestDIDs: Set<String> = []

  @ObservationIgnored private var bluesky: [PostShareTarget] = []
  @ObservationIgnored private var encryptedTargets: [PostShareTarget] = []
  @ObservationIgnored private let openedAt: ContinuousClock.Instant
  @ObservationIgnored private var hasReportedList = false

  init(openedAt: ContinuousClock.Instant = .now) {
    self.openedAt = openedAt
  }

  /// Fixed contents, for previews, UI fixtures and tests.
  init(targets: [PostShareTarget], encrypted: EncryptedState = .ready) {
    openedAt = .now
    self.targets = targets
    self.encrypted = encrypted
    bluesky = targets.filter { !$0.isEncrypted }
    encryptedTargets = targets.filter(\.isEncrypted)
    isWaiting = false
  }

  /// Chats for the grid: the newest ones that can receive a post now.
  var recents: [PostShareTarget] {
    Array(targets.lazy.filter(\.isAvailable).prefix(Self.recentLimit))
  }

  /// Whether encrypted chats are enabled for this account but not yet ready.
  var offersEncryptedUnlock: Bool { encrypted.offersUnlock }

  /// Nothing to list yet, but something may still arrive.
  var showsPlaceholders: Bool {
    isWaiting || (targets.isEmpty && (isLoadingBluesky || encrypted == .loading))
  }

  /// Every known chat that matches, including those that can't receive a post.
  func matches(_ query: String) -> [PostShareTarget] {
    targets.filter { $0.matches(query) }
  }

  /// People found by search who don't already have a Bluesky chat in the list.
  func newPeople(from profiles: [AppBskyActorDefs.ProfileViewBasic]) -> [PostShareTarget] {
    let known = Set(targets.compactMap(\.directRecipientDID))
    return profiles.filter { !known.contains($0.did.didString()) }.map { profile in
      var target = PostShareTarget(person: profile)
      if requestDIDs.contains(profile.did.didString()) { target.unavailableReason = PostShareTarget.requestReason }
      return target
    }
  }

  func setBluesky(_ targets: [PostShareTarget]) {
    guard bluesky != targets else { return }
    bluesky = targets
    rebuild()
  }

  func setEncrypted(_ targets: [PostShareTarget]) {
    guard encryptedTargets != targets else { return }
    encryptedTargets = targets
    rebuild()
  }

  func setEncryptedState(_ state: EncryptedState) {
    guard encrypted != state else { return }
    encrypted = state
  }

  /// Holds the first list back briefly when encrypted chats are about to arrive.
  func holdFirstList() async {
    guard isWaiting else { return }
    try? await Task.sleep(for: Self.encryptedGrace)
    stopWaiting()
  }

  func stopWaiting() {
    guard isWaiting else { return }
    isWaiting = false
    reportFirstList()
  }

  private func rebuild() {
    targets = PostShareTarget.merged(bluesky: bluesky, encrypted: encryptedTargets)
    reportFirstList()
  }

  private func reportFirstList() {
    guard !hasReportedList, !isWaiting, !targets.isEmpty else { return }
    hasReportedList = true
    let elapsed = (ContinuousClock.now - openedAt) / Duration.milliseconds(1)
    Self.logger.info(
      "Share sheet listed \(self.targets.count, privacy: .public) chats after \(Int(elapsed), privacy: .public) ms")
  }
}
