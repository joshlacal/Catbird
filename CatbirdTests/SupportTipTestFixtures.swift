import Foundation
import StoreKit
import Testing

@testable import Catbird

func makeTipTransaction(
  _ id: UInt64,
  productID: String = TipClientFixture.product.id,
  isRevoked: Bool = false,
  purchaseDate: Date = .now,
  recorder: TipFinishRecorder
) -> SupportTipTransaction {
  SupportTipTransaction(
    id: id,
    productID: productID,
    isConsumable: true,
    isSubscription: false,
    isRevoked: isRevoked,
    purchaseDate: purchaseDate,
    expirationDate: nil
  ) {
    await recorder.finish(id)
  }
}

func makeSubscriptionTransaction(
  _ id: UInt64,
  productID: String,
  isRevoked: Bool = false,
  isUpgraded: Bool = false,
  purchaseDate: Date = .now,
  expirationDate: Date? = nil,
  recorder: TipFinishRecorder
) -> SupportTipTransaction {
  SupportTipTransaction(
    id: id,
    productID: productID,
    isConsumable: false,
    isSubscription: true,
    isRevoked: isRevoked,
    isUpgraded: isUpgraded,
    purchaseDate: purchaseDate,
    expirationDate: expirationDate
  ) {
    await recorder.finish(id)
  }
}

func requireEventually(_ condition: () async -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(2)
  while !(await condition()), ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(5))
  }
  let matched = await condition()
  try #require(matched)
}

@MainActor
func eventually(_ condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(2)
  while !condition(), ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(condition())
}

actor TipFinishRecorder {
  private(set) var ids: [UInt64] = []
  func finish(_ id: UInt64) { ids.append(id) }
}

actor TipFinishGate {
  private(set) var startedIDs: [UInt64] = []
  private(set) var completedIDs: [UInt64] = []
  private var continuations: [CheckedContinuation<Void, Never>] = []
  private var isReleased = false

  func finish(_ id: UInt64) async {
    startedIDs.append(id)
    if !isReleased {
      await withCheckedContinuation { continuations.append($0) }
    }
    completedIDs.append(id)
  }

  func release() {
    isReleased = true
    for continuation in continuations {
      continuation.resume()
    }
    continuations = []
  }
}

enum TipFixtureError: Error { case unavailable }

@MainActor
final class TipClientFixture: SupportTipClient {
  static let product = SupportTipProduct(
    id: "blue.catbird.support.onetime.small",
    displayName: "Small Support",
    displayPrice: "$4.99",
    price: 4.99
  )
  static let monthlySubscription = SupportTipProduct(
    id: SupportTipStore.monthlySubscriptionProductID,
    displayName: "Support Catbird Monthly",
    displayPrice: "$3.99",
    price: 3.99,
    kind: .recurringSubscription,
    billingPeriod: .monthly
  )
  static let yearlySubscription = SupportTipProduct(
    id: SupportTipStore.yearlySubscriptionProductID,
    displayName: "Support Catbird Yearly",
    displayPrice: "$39.99",
    price: 39.99,
    kind: .recurringSubscription,
    billingPeriod: .yearly
  )

  var catalog = [product]
  var catalogError: TipFixtureError?
  var purchaseResult: SupportTipPurchaseResult = .cancelled
  var purchaseError: Error?
  var syncError: Error?
  var purchaseCount = 0
  var syncCount = 0
  var updateSubscriptions = 0
  var requestedIdentifiers: [Set<String>] = []
  var unfinished: [SupportTipVerification] = []
  var entitlements: [SupportTipVerification] = []
  var suspendCatalogRequest = false
  var suspendedCatalog: CheckedContinuation<[SupportTipProduct], Error>?
  var suspendEntitlementsRequest = false
  var suspendedEntitlements: CheckedContinuation<[SupportTipVerification], Never>?
  let updates = AsyncStream<SupportTipVerification>.makeStream()
  let storefronts = AsyncStream<Void>.makeStream()

  func products(for identifiers: Set<String>) async throws -> [SupportTipProduct] {
    requestedIdentifiers.append(identifiers)
    if suspendCatalogRequest {
      let result = try await withCheckedThrowingContinuation { suspendedCatalog = $0 }
      try Task.checkCancellation()
      return result
    }
    if let catalogError { throw catalogError }
    return catalog
  }

  func purchase(productID: String) async throws -> SupportTipPurchaseResult {
    purchaseCount += 1
    if let purchaseError { throw purchaseError }
    return purchaseResult
  }

  func transactionUpdates() -> AsyncStream<SupportTipVerification> {
    updateSubscriptions += 1
    return updates.stream
  }

  func unfinishedTransactions() -> AsyncStream<SupportTipVerification> {
    AsyncStream { continuation in
      for item in unfinished {
        continuation.yield(item)
      }
      continuation.finish()
    }
  }

  func currentEntitlements() -> AsyncStream<SupportTipVerification> {
    if suspendEntitlementsRequest {
      return AsyncStream { continuation in
        Task { @MainActor [weak self] in
          guard let self else {
            continuation.finish()
            return
          }
          let items = await withCheckedContinuation { self.suspendedEntitlements = $0 }
          for item in items {
            continuation.yield(item)
          }
          continuation.finish()
        }
      }
    }
    let snapshot = entitlements
    return AsyncStream { continuation in
      for item in snapshot {
        continuation.yield(item)
      }
      continuation.finish()
    }
  }

  func storefrontUpdates() -> AsyncStream<Void> { storefronts.stream }

  func syncAppStore() async throws {
    syncCount += 1
    if let syncError { throw syncError }
  }
}
