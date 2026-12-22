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
      StoreKitTipClient.displayName(
        storeName: SupportTipStore.monthlySubscriptionProductID,
        productID: SupportTipStore.monthlySubscriptionProductID
      ) == "Support Catbird Monthly"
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
      SupportTipProduct(
        id: "blue.catbird.support.onetime.medium", displayName: "Medium", displayPrice: "$9.99", price: 9.99
      ),
      TipClientFixture.monthlySubscription,
      TipClientFixture.yearlySubscription,
      SupportTipProduct(
        id: "blue.catbird.support.unapproved", displayName: "Unknown", displayPrice: "$1.99", price: 1.99
      ),
      TipClientFixture.product
    ]
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    #expect(
      store.products.map(\.id) == [
        SupportTipStore.monthlySubscriptionProductID,
        TipClientFixture.product.id,
        "blue.catbird.support.onetime.medium",
        SupportTipStore.yearlySubscriptionProductID
      ])
    #expect(
      store.subscriptionProducts.map(\.id) == [
        SupportTipStore.monthlySubscriptionProductID,
        SupportTipStore.yearlySubscriptionProductID
      ])
    #expect(
      store.oneTimeTipProducts.map(\.id) == [
        TipClientFixture.product.id,
        "blue.catbird.support.onetime.medium"
      ])
  }

  @Test func successfulTipFinishesAndAllowsAnotherIntentionalTipWithRepeatCelebration() async {
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    client.purchaseResult = .success(.verified(makeTipTransaction(1, recorder: recorder)))
    await store.purchase(TipClientFixture.product)
    #expect(store.celebrationCount == 1)
    #expect(store.tipCount == 1)
    #expect(store.isSupporter)
    #expect(!store.isActiveSubscriber)
    #expect(store.purchaseOutcome == .success)

    client.purchaseResult = .success(.verified(makeTipTransaction(2, recorder: recorder)))
    await store.purchase(TipClientFixture.product)
    #expect(await recorder.ids == [1, 2])
    #expect(client.purchaseCount == 2)
    #expect(store.purchaseMessage == SupportTipStore.thanksMessage)
    #expect(store.purchaseOutcome == .success)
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
    #expect(store.purchaseOutcome == nil)
    client.purchaseError = StoreKitError.userCancelled
    await store.purchase(TipClientFixture.product)
    #expect(store.purchaseMessage == nil)
    client.purchaseError = TipFixtureError.unavailable
    await store.purchase(TipClientFixture.product)
    #expect(store.purchaseMessage == "Your tip couldn’t be completed. Please try again.")
    #expect(store.purchaseOutcome == .error)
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
    #expect(store.purchaseOutcome == .pending)
    #expect(await recorder.ids.isEmpty)
    #expect(store.celebrationCount == 0)
    client.updates.continuation.yield(.verified(makeTipTransaction(3, recorder: recorder)))
    try await eventually { store.purchaseMessage == SupportTipStore.thanksMessage }
    #expect(await recorder.ids == [3])
    #expect(store.celebrationCount == 1)
    #expect(store.tipCount == 1)
    #expect(store.purchaseOutcome == .success)
  }

  @Test func appLaunchReconcilesUnfinishedTipsAndStartsOnlyOnce() async throws {
    let client = TipClientFixture()
    let recorder = TipFinishRecorder()
    client.unfinished = [.verified(makeTipTransaction(4, recorder: recorder))]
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
    let verified = SupportTipVerification.verified(makeTipTransaction(5, recorder: recorder))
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
    let verified = SupportTipVerification.verified(
      SupportTipTransaction(
        id: 50, productID: TipClientFixture.product.id, isConsumable: true, isRevoked: false
      ) {
        await finishGate.finish(50)
      })
    client.purchaseResult = .success(verified)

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
    #expect(store.purchaseOutcome == .error)
    client.purchaseResult = .success(.verified(makeTipTransaction(6, productID: "another.product", recorder: recorder)))
    await store.purchase(TipClientFixture.product)
    #expect(await recorder.ids.isEmpty)
    #expect(store.purchaseMessage == nil)
    #expect(store.celebrationCount == 0)
  }

  @Test func storefrontChangeRefreshesLocalizedCatalog() async throws {
    let client = TipClientFixture()
    let store = SupportTipStore(client: client)
    await store.loadProducts()
    let localized = SupportTipProduct(
      id: TipClientFixture.product.id, displayName: "Small Support", displayPrice: "€5.99", price: 5.99
    )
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
    #expect(store.purchaseOutcome == .error)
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
}
