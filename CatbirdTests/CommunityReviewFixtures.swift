import Foundation

@testable import Catbird

@MainActor
final class ReviewAccount {
  typealias Target = CommunityReviewTarget
  let did = "did:plc:viewer"
  let version = "catalog-1"
  var active = true
  var catalog = "catalog-1"
  var source = 42
  var setup = false
  var inspected: [[Target]] = []
  var checks: [Target: CommunityReviewEligibility] = [:]
  var calls: [Target] = []
  var fail = Set<Target>()
  var timeouts = Set<Target>()
  var pendingSync = Set<Target>()
  var duringWrite: (() async -> Void)?
  var beforeDispatch: (() -> Void)?
  var duringInspect: (() async -> Void)?
  var afterWrite: ((Target) -> Void)?
  var afterInspect: (() -> Void)?
  var store = CommunityReviewReceiptStore(defaults: nil)

  var dependencies: CommunityReviewDependencies {
    let source = self.source
    let setup = self.setup
    return CommunityReviewDependencies(
      accountDID: did, isCurrent: { self.active },
      inspect: { targets, version in
        self.inspected.append(targets)
        guard self.catalog == version else { throw CommunityReviewContextError.catalogChanged }
        let result = targets.reduce(into: [Target: CommunityReviewEligibility]()) { result, target in
          result[target] = self.checks[target] ?? .ready
        }
        await self.duringInspect?()
        self.afterInspect?()
        return result
      },
      submit: { target, stillCurrent in
        self.beforeDispatch?()
        guard stillCurrent() else { return .pending }
        self.calls.append(target)
        await self.duringWrite?()
        self.afterWrite?(target)
        if self.timeouts.contains(target) { throw URLError(.timedOut) }
        if self.fail.contains(target) { return .failed }
        if self.pendingSync.contains(target) { return .pendingSync }
        self.checks[target] = .alreadySatisfied
        return .confirmed
      },
      receipts: store,
      sourceID: { target in
        if setup, case .pin = target { return nil }
        return source
      })
  }

  func model(_ people: [HydratedRecommendedProfile], _ feeds: [HydratedFeedOption] = []) -> CommunityReviewModel {
    CommunityReviewModel(
      accountDID: did, catalogVersion: version, people: people, feeds: feeds, dependencies: dependencies)
  }

  func resume(_ people: [HydratedRecommendedProfile], _ feeds: [HydratedFeedOption] = [])
    async -> CommunityReviewModel?
  {
    await CommunityReviewModel.resume(
      accountDID: did, catalogVersion: version, people: people, feeds: feeds, dependencies: dependencies)
  }
}

@MainActor
final class ReviewSessionFixture {
  typealias Target = CommunityReviewTarget

  let viewer: String

  init(viewer: String = "did:plc:sessionviewer") { self.viewer = viewer }

  let first = "did:plc:one"
  let second = "did:plc:two"
  let hidden = "did:plc:hidden"
  let feed = "at://did:plc:maker/app.bsky.feed.generator/selected"
  let extra = "at://did:plc:maker/app.bsky.feed.generator/extra"
  let receipts = CommunityReviewReceiptStore(defaults: nil)
  var active = true
  var catalog = "generation-1"
  var offline = false
  var states: [Target: CommunityReviewEligibility] = [:]
  var failures: Set<Target> = []
  var inspections: [[Target]] = []
  var writes: [Target] = []
  var nextRead: Pause?
  var nextWrite: Pause?

  @MainActor
  final class Pause {
    var cancelled = false
    private var paused: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func suspend() async {
      await withCheckedContinuation {
        paused = $0
        observer?.resume()
      }
      cancelled = Task.isCancelled
    }

    func wait() async {
      if paused == nil { await withCheckedContinuation { observer = $0 } }
    }

    func release() { paused?.resume() }
  }

  func session() -> CommunityReviewSession {
    let dependencies = CommunityReviewDependencies(
      accountDID: viewer, isCurrent: { self.active },
      inspect: { targets, version in
        self.inspections.append(targets)
        if let pause = self.nextRead {
          self.nextRead = nil
          await pause.suspend()
        }
        guard self.active else { throw CommunityReviewContextError.accountChanged }
        guard version == self.catalog else { throw CommunityReviewContextError.catalogChanged }
        guard !self.offline else { throw URLError(.notConnectedToInternet) }
        return targets.reduce(into: [:]) { $0[$1] = self.states[$1] ?? .ready }
      },
      submit: { target, stillCurrent in
        guard stillCurrent() else { return .pending }
        self.writes.append(target)
        if let pause = self.nextWrite {
          self.nextWrite = nil
          await pause.suspend()
        }
        if self.failures.contains(target) { throw URLError(.timedOut) }
        self.states[target] = .alreadySatisfied
        return .confirmed
      },
      receipts: receipts)
    let people = [first, hidden, second, viewer, first].map { did in
      HydratedRecommendedProfile(
        did: did, handle: "person.example", displayName: "Example", bio: "", isBlockedOrMuted: did == hidden)
    }
    let feeds = [feed, extra, feed].map { uri in
      HydratedFeedOption(
        uri: uri, displayName: "Example", creatorHandle: "creator.example", description: "", communityTitle: "")
    }
    return CommunityReviewSession(
      accountDID: viewer, catalogVersion: catalog, people: people, feeds: feeds, dependencies: dependencies)
  }
}
