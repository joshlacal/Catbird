import Foundation
import StoreKit
import Testing
@testable import Catbird

@MainActor
struct SupportTipStoreTests {
  @Test func storeNameNeverShowsRawProductID() {
    let tipID = "blue.catbird.support.onetime.extralarge"
    #expect(StoreKitTipClient.displayName(storeName: tipID, productID: tipID) == "Extra Large Support")
    #expect(StoreKitTipClient.displayName(storeName: "  ", productID: tipID) == "Extra Large Support")
    #expect(StoreKitTipClient.displayName(storeName: "Big Thanks", productID: tipID) == "Big Thanks")

    let monthlyID = SupportTipStore.monthlySubscriptionID
    let yearlyID = SupportTipStore.yearlySubscriptionID
    #expect(StoreKitTipClient.displayName(storeName: monthlyID, productID: monthlyID) == "Support Catbird Monthly")
    #expect(StoreKitTipClient.displayName(storeName: "", productID: yearlyID) == "Support Catbird Yearly")
  }

  @Test func unavailableAndFailedCatalogCanBeRetried() async {
    let client = TipClientFixture()
    let store = SupportTipStore(client: client)
    client.catalog = []
    await store.loadProducts()
    #expect(store.loadState == .unavailable)
    client.catalogError = .unavailable
    await store.loadProducts(forceReload: true)
    #expect(store.loadState == .failed)
    client.catalogError = nil
    client.catalog = [TipClientFixture.product]
    await store.loadProducts(forceReload: true)
    #expect(store.loadState == .loaded)
    #expect(store.products == [TipClientFixture.product])
    #expect(client.requestedIdentifiers.allSatisfy { $0 == SupportTipStore.productIDs })
  }

  @Test func approvedTipsAndSubscriptionsPartitionInAscendingPriceOrder() async {
    let client = TipClientFixture()
    client.catalog = [
      SupportTipProduct(id: "blue.catbird.support.onetime.medium", displayName: "Medium", displayPrice: "$9.99", price: 9.99),
      TipClientFixture.yearlySubscription,
      TipClientFixture.monthlySubscription,
      SupportTipProduct(id: "blue.catbird.support.unknown", displayName: "Unknown", displayPrice: "$1.99", price: 1.99),
      TipClientFixture.product
    ]
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    #expect(store.subscriptionProducts.map(\.id) == [
      SupportTipStore.monthlySubscriptionID,
      SupportTipStore.yearlySubscriptionID
    ])
    #expect(store.tipProducts.map(\.id) == [
      TipClientFixture.product.id,
      "blue.catbird.support.onetime.medium"
    ])
  }

  @Test func successfulConsecutiveTipsIncrementCelebrationAndTipCount() async {
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    client.purchaseResult = .success(.verified(transaction(1, recorder: recorder)))
    await store.purchase(TipClientFixture.product)
    #expect(store.celebrationCount == 1)
    #expect(store.totalTipCount == 1)
    #expect(store.isSupporter)
    #expect(store.supporterStatus == .pastSupporter)

    // Repeat tip keeps the same purchaseMessage text, yet celebrationCount increments again.
    client.purchaseResult = .success(.verified(transaction(2, recorder: recorder)))
    await store.purchase(TipClientFixture.product)
    #expect(await recorder.ids == [1, 2])
    #expect(client.purchaseCount == 2)
    #expect(store.purchaseMessage == "Thanks for your support!")
    #expect(store.celebrationCount == 2)
    #expect(store.totalTipCount == 2)
    #expect(!store.isPurchasing)
  }

  @Test func cancellationAndFailureLeavePurchaseAvailableForRetry() async {
    let client = TipClientFixture()
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    client.purchaseResult = .cancelled
    await store.purchase(TipClientFixture.product)
    #expect(store.purchaseMessage == nil)
    client.purchaseError = StoreKitError.userCancelled
    await store.purchase(TipClientFixture.product)
    #expect(store.purchaseMessage == nil)
    client.purchaseError = TipFixtureError.unavailable
    await store.purchase(TipClientFixture.product)
    #expect(store.purchaseMessage == "Your tip couldn’t be completed. Please try again.")
    #expect(!store.isPurchasing)
    #expect(store.celebrationCount == 0)
    client.purchaseError = nil
    client.purchaseResult = .cancelled
    await store.purchase(TipClientFixture.product)
    #expect(store.purchaseMessage == nil)
    #expect(client.purchaseCount == 4)
  }

  @Test func pendingTipCompletesFromUpdatesWithoutAboutScreen() async throws {
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    client.purchaseResult = .pending
    await store.purchase(TipClientFixture.product)
    #expect(store.purchaseMessage == "Your tip is pending approval. Thanks for your support!")
    #expect(await recorder.ids.isEmpty)
    #expect(store.celebrationCount == 0)
    client.updates.continuation.yield(.verified(transaction(3, recorder: recorder)))
    try await eventually { store.purchaseMessage == "Thanks for your support!" }
    #expect(await recorder.ids == [3])
    #expect(store.celebrationCount == 1)
    #expect(store.totalTipCount == 1)
  }

  @Test func appLaunchReconcilesUnfinishedTipsAndStartsOnlyOnce() async throws {
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.unfinished = [.verified(transaction(4, recorder: recorder))]
    let store = SupportTipStore(client: client)
    store.start()
    store.start()
    try await eventually { store.purchaseMessage == "Thanks for your support!" }
    #expect(await recorder.ids == [4])
    #expect(client.updateSubscriptions == 1)
    #expect(client.requestedIdentifiers.isEmpty)
  }

  @Test func duplicatePurchaseAndUpdateAreFinishedOnce() async throws {
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    let verified = SupportTipVerification.verified(transaction(5, recorder: recorder))
    client.purchaseResult = .success(verified)
    client.updates.continuation.yield(verified)
    await store.purchase(TipClientFixture.product)
    try await eventually { store.purchaseMessage == "Thanks for your support!" }
    #expect(await recorder.ids == [5])
    #expect(store.totalTipCount == 1)
    #expect(store.celebrationCount == 1)
  }

  @Test(arguments: [false, true])
  func duplicatePurchaseWaitsForTheObserversInFlightFinish(cancelPurchaser: Bool) async throws {
    let client = TipClientFixture()
    let finishGate = TipFinishGate()
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    let verified = SupportTipVerification.verified(SupportTipTransaction(
      id: 50, productID: TipClientFixture.product.id, isConsumable: true, isRevoked: false
    ) {
      await finishGate.finish(50)
    })
    client.purchaseResult = .success(verified)

    // Let the application observer claim this transaction and suspend inside finish().
    // The purchase call then receives exactly that same transaction while it is unfinished.
    client.updates.continuation.yield(verified)
    defer { Task { await finishGate.release() } }
    try await requireEventually { await finishGate.startedIDs == [50] }
    var purchaseReturned = false
    let purchaseTask = Task {
      await store.purchase(TipClientFixture.product)
      purchaseReturned = true
    }
    try await requireEventually { client.purchaseCount == 1 }
    if cancelPurchaser { purchaseTask.cancel() }

    // The fixture purchase() has no suspension: seeing its call means the MainActor purchase
    // path has either joined finish() or returned. No timer releases the completion latch.
    #expect(!purchaseReturned)
    #expect(store.isPurchasing)
    #expect(store.purchaseMessage == nil)
    #expect(await finishGate.completedIDs.isEmpty)
    await finishGate.release()
    await purchaseTask.value
    #expect(purchaseReturned)
    #expect(!store.isPurchasing)
    #expect(store.purchaseMessage == "Thanks for your support!")
    #expect(await finishGate.startedIDs == [50])
    #expect(await finishGate.completedIDs == [50])
  }

  @Test func unverifiedAndUnrelatedTransactionsAreNotFinished() async {
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    client.purchaseResult = .success(.unverified(productID: TipClientFixture.product.id))
    await store.purchase(TipClientFixture.product)
    #expect(store.purchaseMessage == "Your tip couldn’t be verified. Please try again later.")
    client.purchaseResult = .success(.verified(transaction(6, productID: "another.product", recorder: recorder)))
    await store.purchase(TipClientFixture.product)
    #expect(await recorder.ids.isEmpty)
    #expect(store.purchaseMessage == nil)
  }

  @Test func storefrontChangeRefreshesLocalizedCatalog() async throws {
    let client = TipClientFixture()
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    let localized = SupportTipProduct(id: TipClientFixture.product.id, displayName: "Small Support", displayPrice: "€5.99", price: 5.99)
    client.catalog = [localized]
    client.storefronts.continuation.yield(())
    try await eventually { store.products == [localized] }
    #expect(client.requestedIdentifiers.count == 2)
  }

  @Test func unknownOrStaleProductCannotStartPurchase() async {
    let client = TipClientFixture()
    let store = SupportTipStore(client: client)
    await store.purchase(TipClientFixture.product)
    #expect(client.purchaseCount == 0)
    #expect(store.purchaseMessage == "This tip is unavailable right now. Please refresh the support options.")
  }

  @Test func cancelledViewLoadDoesNotAbandonReopenedView() async throws {
    let client = TipClientFixture()
    client.suspendCatalogRequest = true
    let store = SupportTipStore(client: client)
    let firstView = Task { await store.loadProducts() }
    try await eventually { client.suspendedCatalog != nil }
    firstView.cancel()
    var reopenedViewEntered = false
    let reopenedView = Task {
      reopenedViewEntered = true
      await store.loadProducts()
    }
    try await eventually { reopenedViewEntered }
    client.suspendedCatalog?.resume(returning: [TipClientFixture.product])
    client.suspendedCatalog = nil
    await firstView.value
    await reopenedView.value
    #expect(client.requestedIdentifiers.count == 1)
    #expect(store.products == [TipClientFixture.product])
    #expect(store.loadState == .loaded)
  }

  // MARK: - Recurring Subscriptions, Persistence, Renewal, Revocation & Restore

  @Test func subscriptionPurchaseActivatesSupporterAndCelebrates() async {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let expiry = now.addingTimeInterval(30 * 24 * 60 * 60)
    let client = TipClientFixture()
    client.catalog = [TipClientFixture.monthlySubscription, TipClientFixture.yearlySubscription, TipClientFixture.product]
    let recorder = TipFinishRecorder()
    let persistence = InMemorySupportPersistence()
    let store = SupportTipStore(client: client, persistence: persistence, now: { now })

    await store.loadProducts()
    client.purchaseResult = .success(.verified(subscriptionTransaction(
      100,
      productID: SupportTipStore.monthlySubscriptionID,
      purchaseDate: now,
      expirationDate: expiry,
      recorder: recorder
    )))
    await store.purchase(TipClientFixture.monthlySubscription)

    #expect(await recorder.ids == [100])
    #expect(store.isSupporter)
    #expect(store.isActiveSubscriber)
    #expect(store.activeSubscription?.productID == SupportTipStore.monthlySubscriptionID)
    #expect(store.activeSubscription?.expirationDate == expiry)
    #expect(store.supporterSince == now)
    #expect(store.latestContributionDate == now)
    #expect(store.celebrationCount == 1)
    #expect(store.purchaseMessage == SupportTipStore.thanksMessage)
    #expect(persistence.record.cachedSubscriptionProductID == SupportTipStore.monthlySubscriptionID)
  }

  @Test func subscriptionRenewalUpdatesExpirationAndLatestContributionDate() async throws {
    let t0 = Date(timeIntervalSince1970: 1_750_000_000)
    let exp0 = t0.addingTimeInterval(30 * 24 * 60 * 60)
    let t1 = t0.addingTimeInterval(30 * 24 * 60 * 60)
    let exp1 = t1.addingTimeInterval(30 * 24 * 60 * 60)
    let client = TipClientFixture()
    client.catalog = [TipClientFixture.monthlySubscription]
    let recorder = TipFinishRecorder()
    let store = SupportTipStore(client: client, now: { t1.addingTimeInterval(-60) })

    await store.loadProducts()
    client.purchaseResult = .success(.verified(subscriptionTransaction(
      200,
      productID: SupportTipStore.monthlySubscriptionID,
      purchaseDate: t0,
      expirationDate: exp0,
      recorder: recorder
    )))
    await store.purchase(TipClientFixture.monthlySubscription)
    #expect(store.activeSubscription?.expirationDate == exp0)

    client.updates.continuation.yield(.verified(subscriptionTransaction(
      201,
      productID: SupportTipStore.monthlySubscriptionID,
      purchaseDate: t1,
      expirationDate: exp1,
      recorder: recorder
    )))
    try await eventually { store.activeSubscription?.expirationDate == exp1 }
    #expect(await recorder.ids == [200, 201])
    #expect(store.supporterSince == t0)
    #expect(store.latestContributionDate == t1)
  }

  @Test func revokedSubscriptionRetainsPastSupporterWhenUserHasPriorTips() async throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let expiry = now.addingTimeInterval(30 * 24 * 60 * 60)
    let client = TipClientFixture()
    client.catalog = [TipClientFixture.product, TipClientFixture.monthlySubscription]
    let recorder = TipFinishRecorder()
    let persistence = InMemorySupportPersistence()
    let store = SupportTipStore(client: client, persistence: persistence, now: { now })
    await store.loadProducts()

    // 1. User leaves a one-time tip first.
    client.purchaseResult = .success(.verified(transaction(300, purchaseDate: now, recorder: recorder)))
    await store.purchase(TipClientFixture.product)
    #expect(store.totalTipCount == 1)
    #expect(store.supporterStatus == .pastSupporter)

    // 2. User starts a monthly subscription.
    let subTx = subscriptionTransaction(
      301,
      productID: SupportTipStore.monthlySubscriptionID,
      purchaseDate: now,
      expirationDate: expiry,
      recorder: recorder
    )
    client.entitlements = [.verified(subTx)]
    client.purchaseResult = .success(.verified(subTx))
    await store.purchase(TipClientFixture.monthlySubscription)
    #expect(store.isActiveSubscriber)

    // 3. Subscription is revoked by the App Store (same transaction ID delivered with isRevoked == true).
    client.entitlements = []
    client.updates.continuation.yield(.verified(subscriptionTransaction(
      301,
      productID: SupportTipStore.monthlySubscriptionID,
      isRevoked: true,
      purchaseDate: now,
      expirationDate: expiry,
      recorder: recorder
    )))
    try await eventually { !store.isActiveSubscriber }
    #expect(store.activeSubscription == nil)
    #expect(store.isSupporter)
    #expect(store.supporterStatus == .pastSupporter)
    #expect(store.totalTipCount == 1)
    #expect(store.celebrationCount == 2)
  }

  @Test func expiredSubscriptionWithoutPriorTipsClearsSupporterStatus() async throws {
    let t0 = Date(timeIntervalSince1970: 1_750_000_000)
    let exp0 = t0.addingTimeInterval(30 * 24 * 60 * 60)
    let afterExpiry = exp0.addingTimeInterval(60)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    let persistence = InMemorySupportPersistence(initialRecord: SupporterRecognitionRecord(
      totalTipCount: 0,
      supporterSince: t0,
      latestContributionDate: t0,
      recordedTipTransactionIDs: [],
      cachedSubscriptionProductID: SupportTipStore.monthlySubscriptionID,
      cachedSubscriptionExpirationDate: exp0
    ))
    client.entitlements = [.verified(subscriptionTransaction(
      400,
      productID: SupportTipStore.monthlySubscriptionID,
      purchaseDate: t0,
      expirationDate: exp0,
      recorder: recorder
    ))]

    let store = SupportTipStore(client: client, persistence: persistence, now: { afterExpiry })
    store.start()
    try await eventually { store.activeSubscription == nil }
    #expect(!store.isActiveSubscriber)
    #expect(!store.isSupporter)
    #expect(store.supporterStatus == .none)
  }

  @Test func tipRecognitionPersistsAcrossColdRestartWithoutDoubleCounting() async {
    let tipDate = Date(timeIntervalSince1970: 1_750_000_000)
    let suiteName = "SupportTipStoreTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let firstPersistence = LocalAndCloudSupportPersistence(defaults: defaults, ubiquitousStore: nil)
    let firstClient = TipClientFixture()
    let recorder = TipFinishRecorder()
    let firstStore = SupportTipStore(client: firstClient, persistence: firstPersistence)
    await firstStore.loadProducts()
    firstClient.purchaseResult = .success(.verified(transaction(500, purchaseDate: tipDate, recorder: recorder)))
    await firstStore.purchase(TipClientFixture.product)
    #expect(firstStore.totalTipCount == 1)
    #expect(firstStore.supporterSince == tipDate)
    #expect(firstStore.latestContributionDate == tipDate)

    // Cold start with a fresh store reading from the same UserDefaults suite.
    let secondPersistence = LocalAndCloudSupportPersistence(defaults: defaults, ubiquitousStore: nil)
    let secondClient = TipClientFixture()
    let secondStore = SupportTipStore(client: secondClient, persistence: secondPersistence)
    #expect(secondStore.isSupporter)
    #expect(secondStore.supporterStatus == .pastSupporter)
    #expect(secondStore.totalTipCount == 1)
    #expect(secondStore.supporterSince == tipDate)
    #expect(secondStore.latestContributionDate == tipDate)
    #expect(secondStore.celebrationCount == 0)

    // Re-delivering the same tip transaction ID on relaunch does not double-count totalTipCount.
    await secondStore.loadProducts()
    secondClient.purchaseResult = .success(.verified(transaction(500, purchaseDate: tipDate, recorder: recorder)))
    await secondStore.purchase(TipClientFixture.product)
    #expect(secondStore.totalTipCount == 1)
  }

  @Test func restorePurchasesSyncsAppStoreAndReconcilesSubscriptionEntitlement() async {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let expiry = now.addingTimeInterval(365 * 24 * 60 * 60)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    let persistence = InMemorySupportPersistence()
    let store = SupportTipStore(client: client, persistence: persistence, now: { now })

    client.entitlements = [.verified(subscriptionTransaction(
      600,
      productID: SupportTipStore.yearlySubscriptionID,
      purchaseDate: now,
      expirationDate: expiry,
      recorder: recorder
    ))]

    await store.restorePurchases()
    #expect(client.syncCount == 1)
    #expect(persistence.synchronizeCount == 1)
    #expect(store.isActiveSubscriber)
    #expect(store.activeSubscription?.productID == SupportTipStore.yearlySubscriptionID)
    #expect(store.purchaseMessage == "Your supporter subscription has been restored.")
    #expect(store.celebrationCount == 0)
  }

  @Test func externalCloudSyncMergesDisjointTipsAndPreservesDateBounds() async throws {
    let earlier = Date(timeIntervalSince1970: 1_740_000_000)
    let later = Date(timeIntervalSince1970: 1_750_000_000)
    let client = TipClientFixture()
    let persistence = InMemorySupportPersistence(initialRecord: SupporterRecognitionRecord(
      totalTipCount: 1,
      supporterSince: later,
      latestContributionDate: later,
      recordedTipTransactionIDs: [701]
    ))
    let store = SupportTipStore(client: client, persistence: persistence)
    store.start()

    persistence.simulateExternalChange(SupporterRecognitionRecord(
      totalTipCount: 1,
      supporterSince: earlier,
      latestContributionDate: earlier,
      recordedTipTransactionIDs: [702]
    ))

    try await eventually { store.totalTipCount == 2 }
    #expect(store.supporterSince == earlier)
    #expect(store.latestContributionDate == later)
  }

  private func transaction(
    _ id: UInt64,
    productID: String = TipClientFixture.product.id,
    purchaseDate: Date = Date(),
    recorder: TipFinishRecorder
  ) -> SupportTipTransaction {
    SupportTipTransaction(
      id: id,
      productID: productID,
      isConsumable: true,
      isAutoRenewable: false,
      isRevoked: false,
      purchaseDate: purchaseDate
    ) {
      await recorder.finish(id)
    }
  }

  private func subscriptionTransaction(
    _ id: UInt64,
    productID: String,
    isRevoked: Bool = false,
    purchaseDate: Date = Date(),
    expirationDate: Date? = nil,
    recorder: TipFinishRecorder
  ) -> SupportTipTransaction {
    SupportTipTransaction(
      id: id,
      productID: productID,
      isConsumable: false,
      isAutoRenewable: true,
      isRevoked: isRevoked,
      purchaseDate: purchaseDate,
      expirationDate: expirationDate
    ) {
      await recorder.finish(id)
    }
  }

  private func requireEventually(_ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !(await condition()), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    let matched = await condition()
    try #require(matched)
  }

  private func eventually(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(condition())
  }
}

private actor TipFinishRecorder {
  private(set) var ids: [UInt64] = []
  func finish(_ id: UInt64) { ids.append(id) }
}

private actor TipFinishGate {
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
    continuations.forEach { $0.resume() }
    continuations = []
  }
}

private enum TipFixtureError: Error { case unavailable }

@MainActor
private final class TipClientFixture: SupportTipClient {
  static let product = SupportTipProduct(
    id: "blue.catbird.support.onetime.small",
    displayName: "Small Support",
    displayPrice: "$4.99",
    price: 4.99
  )
  static let monthlySubscription = SupportTipProduct(
    id: SupportTipStore.monthlySubscriptionID,
    displayName: "Support Catbird Monthly",
    displayPrice: "$3.99",
    price: 3.99,
    kind: .recurringSubscription,
    subscriptionPeriod: .monthly
  )
  static let yearlySubscription = SupportTipProduct(
    id: SupportTipStore.yearlySubscriptionID,
    displayName: "Support Catbird Yearly",
    displayPrice: "$39.99",
    price: 39.99,
    kind: .recurringSubscription,
    subscriptionPeriod: .yearly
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
      unfinished.forEach { continuation.yield($0) }
      continuation.finish()
    }
  }

  func currentEntitlements() -> AsyncStream<SupportTipVerification> {
    AsyncStream { continuation in
      entitlements.forEach { continuation.yield($0) }
      continuation.finish()
    }
  }

  func storefrontUpdates() -> AsyncStream<Void> { storefronts.stream }

  func syncAppStore() async throws {
    syncCount += 1
    if let syncError { throw syncError }
  }
}
