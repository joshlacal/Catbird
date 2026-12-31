import Foundation
import Observation

/// The list of eligible items is never a list of authorized changes. Move
/// only checked rows to a new, ordered review, then check them again.
@MainActor @Observable
final class CommunityReviewSession {
  let offers: CommunityReviewModel
  private let dependencies: CommunityReviewDependencies
  private var picked = Set<CommunityReviewTarget>()
  private(set) var selection: Set<CommunityReviewTarget> {
    get { picked.filter { offers.status(of: $0) == .pending } }
    set { picked = newValue }
  }
  private(set) var review: CommunityReviewModel?
  private(set) var unfinished: CommunityReviewModel?
  private var operation: Task<Void, Never>?
  private(set) var writing = false
  private(set) var ended = false
  private(set) var needsCheck = false
  private(set) var prepared = false

  init(
    accountDID: String,
    catalogVersion: String,
    people: [HydratedRecommendedProfile],
    feeds: [HydratedFeedOption],
    dependencies: CommunityReviewDependencies
  ) {
    self.dependencies = dependencies
    offers = CommunityReviewModel(
      accountDID: accountDID, catalogVersion: catalogVersion,
      people: people, feeds: feeds, dependencies: dependencies, isPreviewOnly: true)
  }

  var current: CommunityReviewModel { review ?? offers }
  var loading: Bool { operation != nil && !writing }
  var isBusy: Bool { operation != nil || current.isApplying }
  var hasResults: Bool {
    !ended && !writing && review?.hasApplied == true && !current.accountChanged
      && !current.reviewSuperseded && dependencies.isCurrent()
  }
  var canReview: Bool {
    !ended && !needsCheck && prepared && !selection.isEmpty && review == nil && !isBusy
      && dependencies.isCurrent() && !offers.accountChanged && !offers.catalogChanged && !offers.reviewSuperseded
  }

  /// A new active scene may arrive while its cancelled predecessor is still
  /// unwinding. Wait for the previous operation, including an explicit Apply,
  /// then read again. Never replay a write as part of foreground recovery.
  func load() async {
    while let previous = operation {
      guard !ended, !Task.isCancelled else { return }
      await previous.value
    }
    await run {
      let completed = await self.current.reconcile()
      guard !Task.isCancelled else { return }
      self.needsCheck = !completed
      guard completed, self.review == nil else { return }
      self.prepared = true
      self.selection = self.selection.filter { self.offers.status(of: $0) == .pending }
      if self.offers.rateLimited {
        self.unfinished = nil
        return
      }
      let unfinished = await CommunityReviewModel.resume(
        accountDID: self.offers.accountDID, catalogVersion: self.offers.catalogVersion,
        people: self.offers.people, feeds: self.offers.feeds, dependencies: self.dependencies)
      guard !Task.isCancelled else { return }
      self.unfinished = unfinished
    }
  }

  func end() {
    ended = true
    operation?.cancel()
  }

  private func run(writing: Bool = false, _ work: @escaping @MainActor () async -> Void) async {
    guard !ended, operation == nil, !Task.isCancelled else { return }
    self.writing = writing
    let task = Task {
      defer {
        self.writing = false
        self.operation = nil
      }
      guard !Task.isCancelled else { return }
      await work()
    }
    operation = task
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  func toggle(_ target: CommunityReviewTarget) {
    guard !ended, !needsCheck, prepared, review == nil, !isBusy, dependencies.isCurrent(),
      !offers.accountChanged, !offers.catalogChanged, !offers.reviewSuperseded,
      offers.contains(target), offers.status(of: target) == .pending
    else { return }
    if !selection.insert(target).inserted { selection.remove(target) }
  }

  func preview() async {
    guard canReview else { return }
    let draft = CommunityReviewModel(
      accountDID: offers.accountDID, catalogVersion: offers.catalogVersion,
      people: offers.people.filter { selection.contains(.follow($0.did)) },
      feeds: offers.feeds.filter { selection.contains(.pin($0.uri)) },
      dependencies: dependencies)
    await run {
      let completed = await draft.prepare()
      guard !Task.isCancelled else { return }
      self.needsCheck = !completed
      self.review = draft
    }
  }

  func apply(_ draft: CommunityReviewModel) async {
    guard review === draft, !isBusy, !needsCheck, draft.canApply else { return }
    await run(writing: true) { await draft.apply() }
  }

  func retry(_ target: CommunityReviewTarget, in draft: CommunityReviewModel) async {
    guard review === draft, !isBusy, !needsCheck, draft.canRetry else { return }
    await run(writing: true) {
      switch target {
      case .follow(let did): await draft.retryFollow(did)
      case .pin(let uri): await draft.retryPin(uri)
      }
    }
  }

  func edit() async {
    guard !ended, let review, !review.hasApplied, !isBusy else { return }
    selection = selection.filter { review.contains($0) && review.status(of: $0) == .pending }
    self.review = nil
    await load()
  }

  func resume() async {
    guard !ended, !needsCheck, !isBusy, let unfinished, review == nil else { return }
    selection = []
    review = unfinished
    self.unfinished = nil
    await load()
  }
}

extension CommunityReviewModel {
  func status(of target: CommunityReviewTarget) -> CommunityReviewStatus {
    switch target {
    case .follow(let did): followStatus(did)
    case .pin(let uri): pinStatus(uri)
    }
  }

  func contains(_ target: CommunityReviewTarget) -> Bool {
    switch target {
    case .follow(let did): people.contains { $0.did == did }
    case .pin(let uri): feeds.contains { $0.uri == uri }
    }
  }
}
