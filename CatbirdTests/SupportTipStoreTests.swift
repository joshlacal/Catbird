import Foundation
import StoreKit
import Testing
@testable import Catbird

@MainActor
struct SupportTipStoreTests {
  @Test func storeNameNeverShowsRawProductID() {
    let id = "blue.catbird.support.onetime.extralarge"
    #expect(StoreKitTipClient.displayName(storeName: id, productID: id) == "Extra Large Support")
    #expect(StoreKitTipClient.displayName(storeName: "  ", productID: id) == "Extra Large Support")
    #expect(StoreKitTipClient.displayName(storeName: "Big Thanks", productID: id) == "Big Thanks")
    #expect(
      StoreKitTipClient.displayName(storeName: SupportTipStore.monthlySubscriptionProductID, productID: SupportTipStore.monthlySubscriptionProductID)
        == "Support Catbird Monthly"
    )
    #expect(
      StoreKitTipClient.displayName(storeName: "", productID: SupportTipStore.yearlySubscriptionProductID)
        == "Support Catbird Yearly"
    )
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

  @Test func approvedSubscriptionsAndTipsAppearInAscendingPriceOrder() async {
    let client = TipClientFixture()
    client.catalog = [
      SupportTipProduct(id: "blue.catbird.support.onetime.medium", displayName: "Medium", displayPrice: "$9.99", price: 9.99),
      TipClientFixture.monthlySubscription,
      TipClientFixture.yearlySubscription,
      SupportTipProduct(id: "blue.catbird.support.unapproved", displayName: "Unknown", displayPrice: "$1.99", price: 1.99),
      TipClientFixture.product
    ]
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    #expect(store.products.map(\.id) == [
      SupportTipStore.monthlySubscriptionProductID,
      TipClientFixture.product.id,
      "blue.catbird.support.onetime.medium",
      SupportTipStore.yearlySubscriptionProductID
    ])
    #expect(store.subscriptionProducts.map(\.id) == [
      SupportTipStore.monthlySubscriptionProductID,
      SupportTipStore.yearlySubscriptionProductID
    ])
    #expect(store.oneTimeTipProducts.map(\.id) == [
      TipClientFixture.product.id,
      "blue.catbird.support.onetime.medium"
    ])
  }

  @Test func successfulTipFinishesAndAllowsAnotherIntentionalTipWithRepeatCelebration() async {
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    client.purchaseResult = .success(.verified(transaction(1, recorder: recorder)))
    await store.purchase(TipClientFixture.product)
    #expect(store.celebrationCount == 1)
    #expect(store.tipCount == 1)
    #expect(store.isSupporter)
    #expect(!store.isActiveSubscriber)

    client.purchaseResult = .success(.verified(transaction(2, recorder: recorder)))
    await store.purchase(TipClientFixture.product)
    #expect(await recorder.ids == [1, 2])
    #expect(client.purchaseCount == 2)
    #expect(store.purchaseMessage == SupportTipStore.thanksMessage)
    #expect(store.celebrationCount == 2)
    #expect(store.tipCount == 2)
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
    client.purchaseError = nil
    client.purchaseResult = .cancelled
    await store.purchase(TipClientFixture.product)
    #expect(store.purchaseMessage == nil)
    #expect(client.purchaseCount == 4)
    #expect(store.celebrationCount == 0)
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
    try await eventually { store.purchaseMessage == SupportTipStore.thanksMessage }
    #expect(await recorder.ids == [3])
    #expect(store.celebrationCount == 1)
    #expect(store.tipCount == 1)
  }

  @Test func appLaunchReconcilesUnfinishedTipsAndStartsOnlyOnce() async throws {
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.unfinished = [.verified(transaction(4, recorder: recorder))]
    let store = SupportTipStore(client: client)
    store.start()
    store.start()
    try await eventually { store.purchaseMessage == SupportTipStore.thanksMessage }
    #expect(await recorder.ids == [4])
    #expect(client.updateSubscriptions == 1)
    #expect(client.requestedIdentifiers.isEmpty)
    #expect(store.celebrationCount == 1)
    #expect(store.tipCount == 1)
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
    try await eventually { store.purchaseMessage == SupportTipStore.thanksMessage }
    #expect(await recorder.ids == [5])
    #expect(store.celebrationCount == 1)
    #expect(store.tipCount == 1)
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
    #expect(store.purchaseMessage == SupportTipStore.thanksMessage)
    #expect(store.celebrationCount == 1)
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
    #expect(store.celebrationCount == 0)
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

  @Test func subscriptionPurchaseAndRenewalUpdateActiveEntitlementAndCelebrate() async throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let initialExpiry = now.addingTimeInterval(30 * 86_400)
    let renewedExpiry = now.addingTimeInterval(60 * 86_400)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.catalog = [TipClientFixture.monthlySubscription, TipClientFixture.yearlySubscription]
    let store = SupportTipStore(client: client, now: { now })
    await store.loadProducts()

    let initialSub = subscriptionTransaction(
      100,
      productID: SupportTipStore.monthlySubscriptionProductID,
      purchaseDate: now,
      expirationDate: initialExpiry,
      recorder: recorder
    )
    client.purchaseResult = .success(.verified(initialSub))
    await store.purchase(TipClientFixture.monthlySubscription)

    #expect(store.isActiveSubscriber)
    #expect(store.isSupporter)
    #expect(store.activeSubscription?.productID == SupportTipStore.monthlySubscriptionProductID)
    #expect(store.activeSubscription?.billingPeriod == .monthly)
    #expect(store.activeSubscription?.expirationDate == initialExpiry)
    #expect(store.purchaseMessage == SupportTipStore.subscriptionThanksMessage)
    #expect(store.celebrationCount == 1)
    #expect(store.tipCount == 0)
    #expect(store.supporterSince == now)

    // Renewal arrives on Transaction.updates with a new transaction ID and extended expiration date.
    let renewalSub = subscriptionTransaction(
      101,
      productID: SupportTipStore.monthlySubscriptionProductID,
      purchaseDate: initialExpiry,
      expirationDate: renewedExpiry,
      recorder: recorder
    )
    client.updates.continuation.yield(.verified(renewalSub))
    try await eventually { store.activeSubscription?.transactionID == 101 }

    #expect(store.isActiveSubscriber)
    #expect(store.activeSubscription?.expirationDate == renewedExpiry)
    #expect(store.celebrationCount == 2)
    #expect(store.latestContributionDate == initialExpiry)
    #expect(await recorder.ids == [100, 101])
  }

  @Test func revokingSubscriptionClearsActiveStatusAndRetainsPastTipRecognition() async throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let futureExpiry = now.addingTimeInterval(30 * 86_400)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.catalog = [TipClientFixture.product, TipClientFixture.monthlySubscription]
    let store = SupportTipStore(client: client, now: { now })
    await store.loadProducts()

    // First leave a one-time tip, then start a monthly subscription.
    client.purchaseResult = .success(.verified(transaction(200, purchaseDate: now, recorder: recorder)))
    await store.purchase(TipClientFixture.product)
    let subTx = subscriptionTransaction(
      201,
      productID: SupportTipStore.monthlySubscriptionProductID,
      purchaseDate: now,
      expirationDate: futureExpiry,
      recorder: recorder
    )
    client.purchaseResult = .success(.verified(subTx))
    await store.purchase(TipClientFixture.monthlySubscription)

    #expect(store.isActiveSubscriber)
    #expect(store.isSupporter)
    #expect(store.tipCount == 1)

    // StoreKit revokes transaction 201 and removes it from currentEntitlements.
    client.entitlements = []
    let revokedTx = subscriptionTransaction(
      201,
      productID: SupportTipStore.monthlySubscriptionProductID,
      isRevoked: true,
      purchaseDate: now,
      expirationDate: futureExpiry,
      recorder: recorder
    )
    client.updates.continuation.yield(.verified(revokedTx))
    try await eventually { !store.isActiveSubscriber }

    #expect(!store.isActiveSubscriber)
    #expect(store.activeSubscription == nil)
    // Past tip recognition is preserved even after subscription revocation.
    #expect(store.isSupporter)
    #expect(store.tipCount == 1)
    #expect(store.purchaseMessage == "The App Store updated your subscription.")
  }

  @Test func expiringSubscriptionWithoutPriorTipsClearsSupporterStatus() async throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let pastExpiry = now.addingTimeInterval(-3600)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.entitlements = [
      .verified(subscriptionTransaction(
        300,
        productID: SupportTipStore.yearlySubscriptionProductID,
        purchaseDate: now.addingTimeInterval(-86_400),
        expirationDate: pastExpiry,
        recorder: recorder
      ))
    ]

    let store = SupportTipStore(client: client, now: { now })
    await store.reconcileEntitlements()

    #expect(!store.isActiveSubscriber)
    #expect(!store.isSupporter)
    #expect(store.activeSubscription == nil)
  }

  @Test func launchReconcilesCurrentEntitlementsWithoutCelebrating() async throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let expiry = now.addingTimeInterval(365 * 86_400)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.entitlements = [
      .verified(subscriptionTransaction(
        400,
        productID: SupportTipStore.yearlySubscriptionProductID,
        purchaseDate: now,
        expirationDate: expiry,
        recorder: recorder
      ))
    ]

    let store = SupportTipStore(client: client, now: { now })
    store.start()
    try await eventually { store.isActiveSubscriber }

    #expect(store.activeSubscription?.productID == SupportTipStore.yearlySubscriptionProductID)
    #expect(store.activeSubscription?.billingPeriod == .yearly)
    #expect(store.isSupporter)
    #expect(store.celebrationCount == 0)
    #expect(store.purchaseMessage == nil)
  }

  @Test func restorePurchasesSyncsAppStoreAndReconcilesEntitlements() async {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let expiry = now.addingTimeInterval(30 * 86_400)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    let store = SupportTipStore(client: client, now: { now })

    client.entitlements = [
      .verified(subscriptionTransaction(
        500,
        productID: SupportTipStore.monthlySubscriptionProductID,
        purchaseDate: now,
        expirationDate: expiry,
        recorder: recorder
      ))
    ]

    await store.restorePurchases()
    #expect(client.syncCount == 1)
    #expect(store.isActiveSubscriber)
    #expect(store.purchaseMessage == "Purchases restored. Your supporter subscription is active.")
    #expect(!store.isRestoringPurchases)

    client.syncError = TipFixtureError.unavailable
    await store.restorePurchases()
    #expect(client.syncCount == 2)
    #expect(store.purchaseMessage == "Purchases couldn’t be restored. Please try again.")
    #expect(!store.isRestoringPurchases)
  }

  @Test func tipRecognitionPersistsAcrossRestartsAndMergesCloudUpdates() async throws {
    let suiteName = "support.recognition.test.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let firstDate = Date(timeIntervalSince1970: 1_740_000_000)
    let secondDate = Date(timeIntervalSince1970: 1_745_000_000)

    let firstClient = TipClientFixture()
    let recorder = TipFinishRecorder()
    let firstStorage = DefaultSupportRecognitionStorage(userDefaults: defaults, cloudStore: nil)
    let firstStore = SupportTipStore(client: firstClient, storage: firstStorage)
    await firstStore.loadProducts()

    firstClient.purchaseResult = .success(.verified(transaction(600, purchaseDate: firstDate, recorder: recorder)))
    await firstStore.purchase(TipClientFixture.product)
    #expect(firstStore.tipCount == 1)
    #expect(firstStore.isSupporter)
    #expect(firstStore.supporterSince == firstDate)

    // Cold restart with a fresh SupportTipStore backed by the same UserDefaults suite.
    let secondClient = TipClientFixture()
    let secondStorage = DefaultSupportRecognitionStorage(userDefaults: defaults, cloudStore: nil)
    let secondStore = SupportTipStore(client: secondClient, storage: secondStorage)
    #expect(secondStore.tipCount == 1)
    #expect(secondStore.isSupporter)
    #expect(secondStore.supporterSince == firstDate)
    #expect(secondStore.latestContributionDate == firstDate)

    // External iCloud key-value update from another device merges tip counts and dates cleanly.
    let sharedMemoryStorage = InMemorySupportRecognitionStorage(record: secondStorage.load())
    let syncedStore = SupportTipStore(client: TipClientFixture(), storage: sharedMemoryStorage)
    syncedStore.start()
    sharedMemoryStorage.externalStream.continuation.yield(
      SupporterRecognitionRecord(
        tipCount: 1,
        supporterSince: secondDate,
        latestContributionDate: secondDate,
        recordedTipTransactionIDs: [601]
      )
    )
    try await eventually { syncedStore.tipCount == 2 }
    #expect(syncedStore.supporterSince == firstDate)
    #expect(syncedStore.latestContributionDate == secondDate)
  }

  private func transaction(
    _ id: UInt64,
    productID: String = TipClientFixture.product.id,
    purchaseDate: Date = .now,
    recorder: TipFinishRecorder
  ) -> SupportTipTransaction {
    SupportTipTransaction(
      id: id,
      productID: productID,
      isConsumable: true,
      isSubscription: false,
      isRevoked: false,
      purchaseDate: purchaseDate,
      expirationDate: nil
    ) {
      await recorder.finish(id)
    }
  }

  private func subscriptionTransaction(
    _ id: UInt64,
    productID: String,
    isRevoked: Bool = false,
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
    let snapshot = entitlements
    return AsyncStream { continuation in
      snapshot.forEach { continuation.yield($0) }
      continuation.finish()
    }
  }

  func storefrontUpdates() -> AsyncStream<Void> { storefronts.stream }

  func syncAppStore() async throws {
    syncCount += 1
    if let syncError { throw syncError }
  }
}
