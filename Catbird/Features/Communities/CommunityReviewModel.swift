import Foundation
import Observation

enum CommunityReviewContextError: Error {
  case accountChanged
  case catalogChanged
}

enum CommunityReviewEligibility {
  case ready
  case alreadySatisfied
  case pendingSync
  case unavailable
  case unknown
}

/// All effects are invoked from the UI's account-bound transaction. The offline
/// fixture and unit tests inject isolated stores and never acquire a live client.
@MainActor
struct CommunityReviewDependencies {
  typealias Target = CommunityReviewTarget
  let accountDID: String
  let isCurrent: @MainActor () -> Bool
  let inspect: @MainActor ([Target], String) async throws -> [Target: CommunityReviewEligibility]
  let submit: @MainActor (Target, @escaping @MainActor () -> Bool) async throws -> CommunityReviewStatus
  let receipts: CommunityReviewReceiptStore
  var identity: CommunityReviewIdentity?
  var sourceID: (Target) -> Int? = { _ in nil }
  var recoverySources: Set<Int> = []
  var confirmOmittedFollows: (@MainActor ([String: Int], String) async throws -> Set<String>)?
}

/// A review freezes explicitly chosen people and feeds. No hydration, navigation,
/// restoration or reconciliation path can submit a mutation.
@MainActor @Observable
final class CommunityReviewModel {
  private typealias Target = CommunityReviewTarget
  private static var writingAccounts: Set<String> = []
  private struct OpenReview {
    weak var draft: CommunityReviewModel?
  }
  private static var openReviews: [OpenReview] = []

  let accountDID: String
  let catalogVersion: String
  private(set) var people: [HydratedRecommendedProfile]
  private(set) var feeds: [HydratedFeedOption]
  private(set) var isApplying = false
  private(set) var hasApplied = false
  private(set) var accountChanged = false
  private(set) var catalogChanged = false
  private(set) var reviewSuperseded = false
  private(set) var rateLimited = false

  private let dependencies: CommunityReviewDependencies
  private let isPreviewOnly: Bool
  private var hasPrepared = false
  private var statuses: [Target: CommunityReviewStatus] = [:]
  // A failed read hides the prior result. Keep the terminal outcome in the
  // receipt so subsequent checks can never turn that action into a retry.
  private var unverifiedCompletions = Set<Target>()
  private var authorized: [Target] = []
  private var submitted = Set<Target>()
  private var operationID = UUID()
  private var createdAt = Date()
  private var receipt: CommunityReviewReceipt?

  init(
    accountDID: String,
    catalogVersion: String,
    people: [HydratedRecommendedProfile],
    feeds: [HydratedFeedOption],
    dependencies: CommunityReviewDependencies,
    isPreviewOnly: Bool = false
  ) {
    self.accountDID = accountDID
    self.catalogVersion = catalogVersion
    self.dependencies = dependencies
    self.isPreviewOnly = isPreviewOnly
    var seen = Set<Target>()
    self.people = people.filter {
      !$0.did.isEmpty && $0.did != accountDID && !$0.isBlockedOrMuted && seen.insert(.follow($0.did)).inserted
    }
    self.feeds = feeds.filter { !$0.uri.isEmpty && seen.insert(.pin($0.uri)).inserted }
    for person in self.people where person.alreadyFollowing {
      statuses[.follow(person.did)] = .alreadySatisfied
    }
    Self.openReviews.removeAll { $0.draft == nil }
    Self.openReviews.append(OpenReview(draft: self))
  }

  private var ordered: [Target] {
    people.map { .follow($0.did) } + feeds.map { .pin($0.uri) }
  }

  private var canStart: Bool {
    !isApplying && !accountChanged && !catalogChanged && !reviewSuperseded
  }

  var canApply: Bool {
    !isPreviewOnly && canStart && hasPrepared && !hasApplied && !hasUnresolved
      && ordered.contains { statuses[$0] == .pending }
  }

  var canRetry: Bool {
    !isPreviewOnly && canStart && hasApplied && !rateLimited && authorized.contains { statuses[$0] == .failed }
  }

  var hasUnresolved: Bool {
    ordered.contains {
      let status = displayedStatus($0)
      return status == .checking || status == .pendingSync || status == .failed || (hasApplied && status == .pending)
    }
  }

  private func displayedStatus(_ target: Target) -> CommunityReviewStatus {
    let status = statuses[target] ?? .pending
    if rateLimited && (status == .pending || status == .failed) { return .checking }
    return unverifiedCompletions.contains(target) ? .checking : status
  }
  func canDisplay(_ target: CommunityReviewTarget) -> Bool {
    dependencies.isCurrent() && dependencies.identity?.canDisplay(target) != false
  }
  func followStatus(_ did: String) -> CommunityReviewStatus { displayedStatus(.follow(did)) }

  func pinStatus(_ uri: String) -> CommunityReviewStatus { displayedStatus(.pin(uri)) }

  private func canInspect() -> Bool {
    canStart && !Self.writingAccounts.contains(accountDID) && validContext()
  }

  @discardableResult
  func prepare() async -> Bool {
    if hasPrepared { return canInspect() }
    return await reconcile()
  }

  /// False means the read was interrupted or could not start. A completed
  /// attempt may still have unverified rows, presented with Check Again.
  @discardableResult
  func reconcile() async -> Bool {
    guard canInspect() else { return false }
    isApplying = true
    rateLimited = false
    defer { isApplying = false }
    // The results page also displays choices already satisfied before Apply.
    // Recheck those rows without ever adding them to the authorized writes.
    let targets = ordered
    let checks = targets.isEmpty ? [:] : await inspect(targets)
    guard validContext(), !Self.writingAccounts.contains(accountDID) else { return false }
    let uncertain = dependencies.receipts.uncertainFollows(accountDID: accountDID, excluding: operationID)
    for target in targets {
      let check = checks[target] ?? .unknown
      reconcile(target, with: uncertain.contains(target) && check == .ready ? .unknown : check)
    }
    hasPrepared = true
    return !hasApplied || saveReceipt()
  }

  /// The caller must have presented the diff and received explicit confirmation.
  func apply() async {
    guard canApply else { return }
    await submit(ordered.filter { statuses[$0] == .pending })
  }

  func retryFollow(_ did: String) async { await retry(.follow(did)) }

  func retryPin(_ uri: String) async { await retry(.pin(uri)) }

  private func retry(_ target: Target) async {
    guard canRetry, authorized.contains(target), statuses[target] == .failed else { return }
    await submit([target])
  }
}

extension CommunityReviewModel {
  private func submit(_ targets: [Target]) async {
    guard !targets.isEmpty, validContext(), Self.writingAccounts.insert(accountDID).inserted else { return }
    isApplying = true
    defer {
      Self.writingAccounts.remove(accountDID)
      isApplying = false
    }
    let unresolved = dependencies.receipts.uncertainFollows(accountDID: accountDID, excluding: operationID)
    guard unresolved.isDisjoint(with: targets) else {
      reviewSuperseded = true
      return
    }
    if !hasApplied {
      authorized = targets
      hasApplied = true
      createdAt = dependencies.receipts.timestamp
      guard saveReceipt(starting: true) else { return }
    }
    // Serial writes preserve pin order and leave an interruption boundary before each item.
    for target in targets {
      guard validContext() else { break }
      let checks = await inspect([target])
      guard validContext() else { break }
      await apply(checks[target] ?? .unknown, to: target)
      guard validContext() else { break }
      guard saveReceipt(), !rateLimited else { break }
    }
  }

  private func apply(_ check: CommunityReviewEligibility, to target: Target) async {
    switch check {
    case .ready: await submitVerified(target)
    case .alreadySatisfied: statuses[target] = .alreadySatisfied
    case .pendingSync: statuses[target] = .pendingSync
    case .unavailable: statuses[target] = .unavailable
    case .unknown: statuses[target] = .checking
    }
  }

  private func submitVerified(_ target: Target) async {
    submitted.insert(target)
    statuses[target] = .checking
    guard saveReceipt() else { return }
    do {
      let result = try await dependencies.submit(target) {
        self.isApplying && self.receipt != nil && self.validContext()
      }
      guard validContext() else { return }
      if result != .checking {
        record(result, for: target)
        return
      }
    } catch let error as CommunityReviewContextError {
      invalidate(error)
      return
    } catch let error where CommunityReviewDependencies.isRateLimit(error) {
      // A rate limit rejects the request. Stop this batch. A subsequent
      // account check can offer individual retries without resuming writes.
      submitted.remove(target)
      rateLimited = true
      return
    } catch {
      // A timeout can arrive after the record was committed.
    }
    guard validContext() else { return }
    let checks = await inspect([target])
    guard validContext() else { return }
    reconcile(target, with: checks[target] ?? .unknown)
  }

  private func record(_ result: CommunityReviewStatus, for target: Target) {
    switch result {
    case .confirmed:
      retireOpenFollow(target)
    case .failed, .unavailable, .alreadySatisfied, .pending:
      // Clear the marker only on a definite rejection or a check before dispatch.
      submitted.remove(target)
    case .pendingSync, .checking:
      break
    }
    statuses[target] = result == .pending ? .checking : result
  }

  /// Other windows may have checked this person before the create succeeded.
  /// Invalidate stale retry snapshots and retire this row in open choosers.
  private func retireOpenFollow(_ target: Target) {
    guard case .follow = target else { return }
    let superseded = dependencies.receipts.retireFollow(target, accountDID: accountDID, excluding: operationID)
    for reference in Self.openReviews {
      guard let draft = reference.draft, draft !== self, draft.accountDID == accountDID else { continue }
      if superseded.contains(draft.operationID) { draft.reviewSuperseded = true }
      guard !draft.hasApplied, draft.contains(target), draft.dependencies.isCurrent() else { continue }
      // A read in flight has not established that the profile can be shown.
      let status = draft.statuses[target]
      if status == nil || status == .checking { draft.statuses[target] = .unavailable }
      if status == .pending { draft.statuses[target] = .alreadySatisfied }
    }
  }

  private func inspect(_ targets: [Target]) async -> [Target: CommunityReviewEligibility] {
    do {
      return try await dependencies.inspect(targets, catalogVersion)
    } catch let error as CommunityReviewContextError {
      invalidate(error)
    } catch {
      // A transport failure is neither evidence of an absent follow nor permission to write.
      rateLimited = CommunityReviewDependencies.isRateLimit(error)
    }
    return [:]
  }

  private func reconcile(_ target: Target, with check: CommunityReviewEligibility) {
    let previous = statuses[target]
    unverifiedCompletions.remove(target)
    if case .follow = target, submitted.contains(target), previous == .checking || previous == .failed {
      // AppView may still show the old relationship after createRecord
      // succeeds. A negative read cannot safely grant another create.
      statuses[target] = check == .alreadySatisfied ? .confirmed : .checking
      if check == .alreadySatisfied { retireOpenFollow(target) }
      return
    }
    switch check {
    case .alreadySatisfied:
      statuses[target] =
        previous == .confirmed || (submitted.contains(target) && (previous == .checking || previous == .pendingSync))
        ? .confirmed : .alreadySatisfied
    case .pendingSync:
      statuses[target] = .pendingSync
    case .unavailable:
      statuses[target] = .unavailable
    case .unknown:
      if previous == .confirmed || previous == .alreadySatisfied || previous == .pendingSync {
        unverifiedCompletions.insert(target)
      } else if previous != .unavailable {
        statuses[target] = .checking
      }
    case .ready:
      // A later unfollow, unpin or safety decision must not reopen a finished item.
      let finished = previous == .confirmed || previous == .alreadySatisfied
      if finished || previous == .unavailable || previous == .pendingSync {
        statuses[target] = .unavailable
      } else {
        statuses[target] = hasApplied ? .failed : .pending
      }
    }
  }

  private func validContext() -> Bool {
    if accountDID.isEmpty || accountDID != dependencies.accountDID || !dependencies.isCurrent() {
      accountChanged = true
    }
    if catalogVersion.isEmpty { catalogChanged = true }
    if let receipt, !dependencies.receipts.isCurrent(receipt, accountDID: accountDID) { reviewSuperseded = true }
    return !Task.isCancelled && !accountChanged && !catalogChanged && !reviewSuperseded
  }

  private func invalidate(_ error: CommunityReviewContextError) {
    switch error {
    case .accountChanged: accountChanged = true
    case .catalogChanged: catalogChanged = true
    }
  }

  private func saveReceipt(starting: Bool = false) -> Bool {
    guard starting || receipt != nil else { return true }
    let next = CommunityReviewReceipt(
      id: operationID,
      createdAt: createdAt,
      catalogVersion: catalogVersion,
      entries: authorized.map {
        .init(
          target: $0, sourceID: dependencies.sourceID($0), submitted: submitted.contains($0),
          status: statuses[$0] ?? .pending)
      }, revision: UUID()
    )
    if receipt?.entries == next.entries { return true }
    guard dependencies.receipts.update(next, accountDID: accountDID, replacing: receipt) else {
      reviewSuperseded = true
      return false
    }
    receipt = next.entries.contains(where: { $0.status.isUnfinished }) ? next : nil
    return true
  }
}

extension CommunityReviewModel {
  /// Offer recovery separately from the normal unchecked chooser. Never restore a
  /// different catalog, add an unseen item, or write on launch.
  static func resume(
    accountDID: String,
    catalogVersion: String,
    people: [HydratedRecommendedProfile],
    feeds: [HydratedFeedOption],
    dependencies: CommunityReviewDependencies
  ) async -> CommunityReviewModel? {
    let model = CommunityReviewModel(
      accountDID: accountDID, catalogVersion: catalogVersion, people: people, feeds: feeds, dependencies: dependencies
    )
    let offered = Set(model.ordered)
    guard model.validContext(), !writingAccounts.contains(accountDID),
      let receipt = dependencies.receipts.latest(
        accountDID: accountDID, catalogVersion: catalogVersion, offered: offered,
        recoverySources: dependencies.recoverySources, sourceID: dependencies.sourceID),
      let retained = await dependencies.recoverableEntries(from: receipt, offered: offered)
    else { return nil }
    model.authorized = retained.map(\.target)
    model.people = model.authorized.compactMap { target in model.people.first { .follow($0.did) == target } }
    model.feeds = model.authorized.compactMap { target in model.feeds.first { .pin($0.uri) == target } }
    model.operationID = receipt.id
    model.createdAt = receipt.createdAt
    model.receipt = receipt
    model.hasApplied = true
    for entry in retained {
      model.statuses[entry.target] = entry.status
      if entry.submitted { model.submitted.insert(entry.target) }
    }
    guard await model.reconcile(), model.validContext() else { return nil }
    for entry in receipt.entries where !offered.contains(entry.target) { model.retireOpenFollow(entry.target) }
    guard model.hasUnresolved, model.unverifiedCompletions.isEmpty,
      !model.statuses.values.contains(.unavailable)
    else { return nil }
    return model
  }
}
