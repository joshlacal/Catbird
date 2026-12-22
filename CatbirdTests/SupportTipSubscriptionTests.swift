import Foundation
import StoreKit
import Testing

@testable import Catbird

@MainActor
struct SupportTipSubscriptionTests {
  @Test func subscriptionPurchaseAndRenewalUpdateActiveEntitlementAndCelebrate() async throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let initialExpiry = now.addingTimeInterval(30 * 86_400)
    let renewedExpiry = now.addingTimeInterval(60 * 86_400)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.catalog = [TipClientFixture.monthlySubscription, TipClientFixture.yearlySubscription]
    let store = SupportTipStore(client: client, now: { now })
    await store.loadProducts()

    let initialSub = makeSubscriptionTransaction(
      100, productID: SupportTipStore.monthlySubscriptionProductID,
      purchaseDate: now, expirationDate: initialExpiry, recorder: recorder
    )
    client.purchaseResult = .success(.verified(initialSub))
    await store.purchase(TipClientFixture.monthlySubscription)

    #expect(store.isActiveSubscriber)
    #expect(store.isSupporter)
    #expect(store.activeSubscription?.productID == SupportTipStore.monthlySubscriptionProductID)
    #expect(store.activeSubscription?.billingPeriod == .monthly)
    #expect(store.activeSubscription?.expirationDate == initialExpiry)
    #expect(store.purchaseMessage == SupportTipStore.subscriptionThanksMessage)
    #expect(store.purchaseOutcome == .success)
    #expect(store.celebrationCount == 1)
    #expect(store.tipCount == 0)
    #expect(store.supporterSince == now)

    let renewalSub = makeSubscriptionTransaction(
      101, productID: SupportTipStore.monthlySubscriptionProductID,
      purchaseDate: initialExpiry, expirationDate: renewedExpiry, recorder: recorder
    )
    client.updates.continuation.yield(.verified(renewalSub))
    try await eventually { store.activeSubscription?.transactionID == 101 }

    #expect(store.isActiveSubscriber)
    #expect(store.activeSubscription?.expirationDate == renewedExpiry)
    #expect(store.celebrationCount == 2)
    #expect(store.latestContributionDate == initialExpiry)
    #expect(await recorder.ids == [100, 101])
  }

  @Test func refundedTipLowersRecognitionAndAlwaysFinishes() async throws {
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    let store = SupportTipStore(client: client)
    await store.loadProducts()

    client.purchaseResult = .success(.verified(makeTipTransaction(700, recorder: recorder)))
    await store.purchase(TipClientFixture.product)
    #expect(store.tipCount == 1)
    #expect(store.isSupporter)

    // StoreKit redelivers the same consumable transaction ID with revocationDate != nil.
    let revokedTip = makeTipTransaction(700, isRevoked: true, recorder: recorder)
    client.updates.continuation.yield(.verified(revokedTip))
    try await eventually { store.tipCount == 0 }

    #expect(!store.isSupporter)
    #expect(store.tipCount == 0)
    #expect(store.purchaseOutcome == .info)
    #expect(await recorder.ids == [700, 700])

    // A duplicate revoked delivery still finishes and never drops tipCount below 0.
    client.updates.continuation.yield(.verified(revokedTip))
    try await requireEventually { await recorder.ids.count == 3 }
    #expect(store.tipCount == 0)
    #expect(!store.isSupporter)
  }

  @Test func revokingSubscriptionClearsActiveStatusAndRetainsPastTipRecognition() async throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let futureExpiry = now.addingTimeInterval(30 * 86_400)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.catalog = [TipClientFixture.product, TipClientFixture.monthlySubscription]
    let store = SupportTipStore(client: client, now: { now })
    await store.loadProducts()

    client.purchaseResult = .success(.verified(makeTipTransaction(200, purchaseDate: now, recorder: recorder)))
    await store.purchase(TipClientFixture.product)
    let subTx = makeSubscriptionTransaction(
      201, productID: SupportTipStore.monthlySubscriptionProductID,
      purchaseDate: now, expirationDate: futureExpiry, recorder: recorder
    )
    client.purchaseResult = .success(.verified(subTx))
    await store.purchase(TipClientFixture.monthlySubscription)

    #expect(store.isActiveSubscriber)
    #expect(store.tipCount == 1)

    client.entitlements = []
    let revokedTx = makeSubscriptionTransaction(
      201, productID: SupportTipStore.monthlySubscriptionProductID,
      isRevoked: true, purchaseDate: now, expirationDate: futureExpiry, recorder: recorder
    )
    client.updates.continuation.yield(.verified(revokedTx))
    try await eventually { !store.isActiveSubscriber }

    #expect(!store.isActiveSubscriber)
    #expect(store.activeSubscription == nil)
    #expect(store.isSupporter)
    #expect(store.tipCount == 1)
    #expect(store.purchaseMessage == "The App Store updated your subscription.")
    #expect(store.purchaseOutcome == .info)
  }

  @Test func monthlyToYearlyUpgradeSwitchesActivePlanAndSkipsUpgradedTransaction() async throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let monthlyExpiry = now.addingTimeInterval(30 * 86_400)
    let yearlyExpiry = now.addingTimeInterval(365 * 86_400)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.catalog = [TipClientFixture.monthlySubscription, TipClientFixture.yearlySubscription]
    let store = SupportTipStore(client: client, now: { now })
    await store.loadProducts()

    let monthlyTx = makeSubscriptionTransaction(
      800, productID: SupportTipStore.monthlySubscriptionProductID,
      purchaseDate: now, expirationDate: monthlyExpiry, recorder: recorder
    )
    client.purchaseResult = .success(.verified(monthlyTx))
    await store.purchase(TipClientFixture.monthlySubscription)
    #expect(store.activeSubscription?.billingPeriod == .monthly)

    let upgradedMonthly = makeSubscriptionTransaction(
      800, productID: SupportTipStore.monthlySubscriptionProductID,
      isUpgraded: true, purchaseDate: now, expirationDate: monthlyExpiry, recorder: recorder
    )
    let yearlyTx = makeSubscriptionTransaction(
      801, productID: SupportTipStore.yearlySubscriptionProductID,
      purchaseDate: now.addingTimeInterval(60), expirationDate: yearlyExpiry, recorder: recorder
    )
    client.entitlements = [.verified(upgradedMonthly), .verified(yearlyTx)]
    client.updates.continuation.yield(.verified(upgradedMonthly))
    client.updates.continuation.yield(.verified(yearlyTx))
    try await eventually { store.activeSubscription?.productID == SupportTipStore.yearlySubscriptionProductID }

    #expect(store.activeSubscription?.billingPeriod == .yearly)
    #expect(store.activeSubscription?.transactionID == 801)
    #expect(store.celebrationCount == 2)

    await store.reconcileEntitlements()
    #expect(store.activeSubscription?.productID == SupportTipStore.yearlySubscriptionProductID)
  }

  @Test func billingGracePeriodEntitlementRemainsActiveDuringReconcile() async {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let pastExpiry = now.addingTimeInterval(-3600)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.entitlements = [
      .verified(
        makeSubscriptionTransaction(
          300, productID: SupportTipStore.yearlySubscriptionProductID,
          purchaseDate: now.addingTimeInterval(-86_400), expirationDate: pastExpiry, recorder: recorder
        ))
    ]

    let store = SupportTipStore(client: client, now: { now })
    await store.reconcileEntitlements()

    #expect(store.isActiveSubscriber)
    #expect(store.isSupporter)
    #expect(store.activeSubscription?.productID == SupportTipStore.yearlySubscriptionProductID)
  }

  @Test func unverifiedEntitlementIsIgnoredDuringReconcile() async {
    let client = TipClientFixture()
    client.entitlements = [.unverified(productID: SupportTipStore.monthlySubscriptionProductID)]
    let store = SupportTipStore(client: client)
    await store.reconcileEntitlements()

    #expect(!store.isActiveSubscriber)
    #expect(!store.isSupporter)
    #expect(store.activeSubscription == nil)
    #expect(store.purchaseMessage == nil)
  }

  @Test func subscriptionExpiryMidSessionClearsBadgeAutomatically() async throws {
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    let shortExpiry = Date().addingTimeInterval(0.05)
    client.entitlements = [
      .verified(
        makeSubscriptionTransaction(
          350, productID: SupportTipStore.monthlySubscriptionProductID,
          purchaseDate: Date(), expirationDate: shortExpiry, recorder: recorder
        ))
    ]
    let store = SupportTipStore(client: client)
    await store.reconcileEntitlements()
    #expect(store.isActiveSubscriber)
    #expect(store.isSupporter)

    // StoreKit removes expired subscriptions from currentEntitlements without emitting Transaction.updates.
    client.entitlements = []
    try await eventually { !store.isActiveSubscriber }
    #expect(!store.isSupporter)
    #expect(store.activeSubscription == nil)
  }

  @Test func staleReconcileDoesNotOverwriteNewerPurchase() async throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let expiry = now.addingTimeInterval(30 * 86_400)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.catalog = [TipClientFixture.monthlySubscription]
    client.suspendEntitlementsRequest = true
    let store = SupportTipStore(client: client, now: { now })
    await store.loadProducts()

    let slowReconcile = Task { await store.reconcileEntitlements() }
    try await eventually { client.suspendedEntitlements != nil }

    let subTx = makeSubscriptionTransaction(
      900, productID: SupportTipStore.monthlySubscriptionProductID,
      purchaseDate: now, expirationDate: expiry, recorder: recorder
    )
    client.purchaseResult = .success(.verified(subTx))
    await store.purchase(TipClientFixture.monthlySubscription)
    #expect(store.isActiveSubscriber)

    // Resume the stale pre-purchase reconcile with empty entitlements; it must not clear activeSubscription.
    client.suspendedEntitlements?.resume(returning: [])
    client.suspendedEntitlements = nil
    await slowReconcile.value

    #expect(store.isActiveSubscriber)
    #expect(store.activeSubscription?.transactionID == 900)
  }

  @Test func launchReconcilesCurrentEntitlementsWithoutCelebrating() async throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let expiry = now.addingTimeInterval(365 * 86_400)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.entitlements = [
      .verified(
        makeSubscriptionTransaction(
          400, productID: SupportTipStore.yearlySubscriptionProductID,
          purchaseDate: now, expirationDate: expiry, recorder: recorder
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
}

extension SupportTipSubscriptionTests {
  @Test func restorePurchasesSyncsAppStoreAndReconcilesEntitlements() async {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let expiry = now.addingTimeInterval(30 * 86_400)
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    let store = SupportTipStore(client: client, now: { now })

    client.entitlements = [
      .verified(
        makeSubscriptionTransaction(
          500, productID: SupportTipStore.monthlySubscriptionProductID,
          purchaseDate: now, expirationDate: expiry, recorder: recorder
        ))
    ]

    await store.restorePurchases()
    #expect(client.syncCount == 1)
    #expect(store.isActiveSubscriber)
    #expect(store.purchaseMessage == "Purchases restored. Your supporter subscription is active.")
    #expect(store.purchaseOutcome == .success)
    #expect(!store.isRestoringPurchases)

    client.syncError = TipFixtureError.unavailable
    await store.restorePurchases()
    #expect(client.syncCount == 2)
    #expect(store.purchaseMessage == "Purchases couldn’t be restored. Please try again.")
    #expect(store.purchaseOutcome == .error)
    #expect(!store.isRestoringPurchases)
  }

  @Test func tipRecognitionPersistsAcrossRestarts() async throws {
    let suiteName = "support.recognition.test.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let firstDate = Date(timeIntervalSince1970: 1_740_000_000)
    let firstClient = TipClientFixture()
    let recorder = TipFinishRecorder()
    let firstStorage = DefaultSupportRecognitionStorage(userDefaults: defaults)
    let firstStore = SupportTipStore(client: firstClient, storage: firstStorage)
    await firstStore.loadProducts()

    firstClient.purchaseResult = .success(
      .verified(makeTipTransaction(600, purchaseDate: firstDate, recorder: recorder))
    )
    await firstStore.purchase(TipClientFixture.product)
    #expect(firstStore.tipCount == 1)
    #expect(firstStore.isSupporter)
    #expect(firstStore.supporterSince == firstDate)

    let secondStorage = DefaultSupportRecognitionStorage(userDefaults: defaults)
    let secondStore = SupportTipStore(client: TipClientFixture(), storage: secondStorage)
    #expect(secondStore.tipCount == 1)
    #expect(secondStore.isSupporter)
    #expect(secondStore.supporterSince == firstDate)
    #expect(secondStore.latestContributionDate == firstDate)
  }
}
