import Foundation
import Testing

@testable import Catbird

extension CommunityReviewModelTests {
  @Test func interruptedSetupRecoversOnlyTheOfferedPinAfterFreshFollowProof() async throws {
    let name = "OmittedFollow.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let account = ReviewAccount()
    account.store = .init(defaults: defaults)
    account.setup = true
    account.source = 0
    let original = account.model([person(first)], [option(feed)])
    await original.prepare()
    account.afterWrite = { _ in withUnsafeCurrentTask { $0?.cancel() } }
    await Task { @MainActor in await original.apply() }.value
    account.afterWrite = nil
    account.store = .init(defaults: defaults)
    account.inspected = []
    var dependencies = account.dependencies
    dependencies.sourceID = { _ in nil }
    dependencies.recoverySources = [0]
    dependencies.confirmOmittedFollows = { sources, version in
      #expect(sources == [self.first: 0])
      #expect(version == account.version)
      return [self.first]
    }
    let session = CommunityReviewSession(
      accountDID: account.did, catalogVersion: account.version, people: [],
      feeds: [option("extra"), option(feed)], dependencies: dependencies)
    await session.load()
    #expect(session.review == nil && session.selection.isEmpty)
    await session.resume()
    let restored = try #require(session.review)
    #expect(restored.people.isEmpty && restored.feeds.map(\.uri) == [feed])
    #expect(restored.pinStatus(feed) == .failed)
    #expect(!account.inspected.joined().contains(.follow(first)))
    await session.retry(.follow(first), in: restored)
    await session.retry(.pin("extra"), in: restored)
    #expect(account.calls == [.follow(first)])
    await session.retry(.pin(feed), in: restored)
    await session.retry(.pin(feed), in: restored)
    #expect(account.calls == [.follow(first), .pin(feed)])
    #expect(account.store.uncertainFollows(accountDID: account.did, excluding: UUID()).isEmpty)
  }

  private func storeInterrupted(
    _ account: ReviewAccount, entries: [CommunityReviewReceipt.Entry]
  ) -> CommunityReviewReceipt {
    account.setup = true
    let receipt = CommunityReviewReceipt(
      id: UUID(), createdAt: account.store.timestamp, catalogVersion: account.version,
      entries: entries + [.init(target: .pin(feed), sourceID: nil, submitted: false, status: .failed)],
      revision: UUID())
    #expect(account.store.update(receipt, accountDID: account.did))
    return receipt
  }

  private func resumePin(_ account: ReviewAccount, _ dependencies: CommunityReviewDependencies) async
    -> CommunityReviewModel?
  {
    await CommunityReviewModel.resume(
      accountDID: account.did, catalogVersion: account.version, people: [], feeds: [option(feed)],
      dependencies: dependencies)
  }

  enum OmittedMismatch: CaseIterable, Sendable {
    case noSource, invalidSource, inactiveSource, changedSource, unsubmitted, rejected
    case missingPin, changedPinSource, viewer, missingReader
  }

  @Test(arguments: OmittedMismatch.allCases)
  func mismatchedReceiptCannotUseOmittedFollowProof(_ mismatch: OmittedMismatch) async {
    let account = ReviewAccount()
    if mismatch == .invalidSource { account.source = -1 }
    var entries = [
      CommunityReviewReceipt.Entry(
        target: .follow(mismatch == .viewer ? account.did : first),
        sourceID: mismatch == .noSource ? nil : account.source,
        submitted: mismatch != .unsubmitted && mismatch != .rejected,
        status: mismatch == .rejected ? .failed : .checking)
    ]
    if mismatch == .missingPin {
      entries.append(.init(target: .pin("missing"), sourceID: nil, submitted: false, status: .failed))
    }
    let receipt = storeInterrupted(account, entries: entries)
    var dependencies = account.dependencies
    dependencies.recoverySources = mismatch == .inactiveSource ? [1] : [account.source, 1]
    dependencies.sourceID = { target in
      switch target {
      case .follow: mismatch == .changedSource ? 1 : nil
      case .pin: mismatch == .changedPinSource ? 1 : nil
      }
    }
    dependencies.confirmOmittedFollows = { _, _ in
      Issue.record("A mismatched receipt requested follow evidence")
      return [self.first]
    }
    if mismatch == .missingReader { dependencies.confirmOmittedFollows = nil }
    #expect(await resumePin(account, dependencies) == nil)
    #expect(account.store.isCurrent(receipt, accountDID: account.did))
    #expect(account.calls.isEmpty)
  }

  enum OmittedProofFailure: CaseIterable, Sendable {
    case unknown, partial, unexpected, offline, limited, staleCatalog
  }

  @Test(arguments: OmittedProofFailure.allCases)
  func omittedFollowsRequireExactPositiveEvidence(_ failure: OmittedProofFailure) async {
    let account = ReviewAccount()
    let receipt = storeInterrupted(
      account,
      entries: [
        .init(target: .follow(first), sourceID: account.source, submitted: true, status: .checking),
        .init(target: .follow(second), sourceID: 0, submitted: true, status: .failed)
      ])
    var dependencies = account.dependencies
    dependencies.recoverySources = [account.source, 0]
    dependencies.sourceID = { _ in nil }
    dependencies.confirmOmittedFollows = { _, _ in
      switch failure {
      case .unknown: return []
      case .partial: return [self.first]
      case .unexpected: return [self.first, self.second, "other"]
      case .offline: throw URLError(.notConnectedToInternet)
      case .limited: throw CatbirdIntelligenceError.invalidResponse(429)
      case .staleCatalog: throw CommunityReviewContextError.catalogChanged
      }
    }
    #expect(await resumePin(account, dependencies) == nil)
    #expect(account.store.isCurrent(receipt, accountDID: account.did))
    #expect(
      account.store.uncertainFollows(accountDID: account.did, excluding: UUID()) == [.follow(first), .follow(second)])
    dependencies.confirmOmittedFollows = { sources, _ in
      #expect(sources == [self.first: account.source, self.second: 0])
      return Set(sources.keys)
    }
    let restored = await resumePin(account, dependencies)
    #expect(restored?.canRetry == true)
    #expect(account.calls.isEmpty)
  }

  enum OmittedInterruption: CaseIterable, Sendable {
    case cancelled, switched, cleared, replaced, expired
  }

  @Test(arguments: OmittedInterruption.allCases)
  func interruptedProofCannotReviveAnObsoleteReview(_ reason: OmittedInterruption) async throws {
    let name = "OmittedFollow.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let account = ReviewAccount()
    var now = Date()
    account.store = .init(defaults: defaults, now: { now })
    let receipt = storeInterrupted(
      account,
      entries: [
        .init(target: .follow(first), sourceID: account.source, submitted: true, status: .checking)
      ])
    var replacement = receipt
    replacement.revision = UUID()
    var dependencies = account.dependencies
    dependencies.recoverySources = [account.source]
    var checked = false
    dependencies.confirmOmittedFollows = { _, _ in
      checked = true
      switch reason {
      case .cancelled: withUnsafeCurrentTask { $0?.cancel() }
      case .switched: account.active = false
      case .cleared: CommunityReviewReceiptStore.clear(accountDID: account.did, in: defaults)
      case .replaced: #expect(account.store.update(replacement, accountDID: account.did, replacing: receipt))
      case .expired: now.addTimeInterval(24 * 60 * 60)
      }
      return [self.first]
    }
    let result = await Task { @MainActor in await resumePin(account, dependencies) }.value
    #expect(checked && result == nil)
    #expect(account.store.isCurrent(replacement, accountDID: account.did) == (reason == .replaced))
    #expect(account.store.isCurrent(receipt, accountDID: account.did) == (reason == .cancelled || reason == .switched))
    #expect(account.calls.isEmpty)
  }
}
