import Foundation
import StoreKit

struct ActiveSupporterSubscription: Equatable, Sendable {
  let productID: String
  let transactionID: UInt64
  let billingPeriod: SupportTipProduct.BillingPeriod
  let purchaseDate: Date
  let expirationDate: Date?
}

extension SupportTipStore {
  func restorePurchases() async {
    start()
    guard !isPurchasing, !isRestoringPurchases else { return }
    setRestoringPurchases(true)
    setPurchaseStatus(nil, outcome: nil)
    defer { setRestoringPurchases(false) }

    do {
      try await client.syncAppStore()
      await reconcileEntitlements()
      if isActiveSubscriber {
        setPurchaseStatus("Purchases restored. Your supporter subscription is active.", outcome: .success)
      } else if tipCount > 0 {
        setPurchaseStatus("Your supporter recognition is up to date.", outcome: .info)
      } else {
        setPurchaseStatus("No active subscriptions were found for this Apple Account.", outcome: .info)
      }
    } catch StoreKitError.userCancelled {
      // Dismissing the Apple Account sign-in prompt is not an error.
    } catch {
      Self.logger.error("Restore purchases failed: \(String(describing: error), privacy: .public)")
      setPurchaseStatus("Purchases couldn’t be restored. Please try again.", outcome: .error)
    }
  }

  func reconcileEntitlements() async {
    entitlementGeneration &+= 1
    let generation = entitlementGeneration
    var activeCandidates: [SupportTipTransaction] = []

    for await verification in client.currentEntitlements() {
      guard !Task.isCancelled else { return }
      guard case .verified(let transaction) = verification else { continue }
      guard Self.subscriptionProductIDs.contains(transaction.productID),
            transaction.isSubscription,
            !transaction.isRevoked,
            !transaction.isUpgraded
      else {
        continue
      }
      activeCandidates.append(transaction)
    }

    guard !Task.isCancelled, generation == entitlementGeneration else { return }

    let winner = activeCandidates.max { lhs, rhs in
      let lhsExpiry = lhs.expirationDate ?? .distantFuture
      let rhsExpiry = rhs.expirationDate ?? .distantFuture
      if lhsExpiry != rhsExpiry { return lhsExpiry < rhsExpiry }
      if lhs.purchaseDate != rhs.purchaseDate { return lhs.purchaseDate < rhs.purchaseDate }
      return lhs.id < rhs.id
    }

    if let winner {
      updateActiveSubscription(
        ActiveSupporterSubscription(
          productID: winner.productID,
          transactionID: winner.id,
          billingPeriod: Self.billingPeriod(for: winner.productID),
          purchaseDate: winner.purchaseDate,
          expirationDate: winner.expirationDate
        )
      )
      recordContributionDate(winner.purchaseDate)
    } else {
      updateActiveSubscription(nil)
    }
  }

  func scheduleExpirationReconcileIfNeeded() {
    expirationReconcileTask?.cancel()
    expirationReconcileTask = nil
    guard let expirationDate = activeSubscription?.expirationDate else { return }
    let delay = expirationDate.timeIntervalSince(now())
    guard delay > 0 else { return }
    expirationReconcileTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }
      await self?.reconcileEntitlements()
    }
  }

  func handleRedeliveredSubscription(_ transaction: SupportTipTransaction, origin: String) async {
    // StoreKit can redeliver the same subscription transaction ID on revocation or expiration.
    if transaction.isRevoked || !transaction.isActiveSubscription(asOf: now()) {
      await transaction.finish()
      await handleSubscriptionRevocationOrExpiration(transaction, origin: origin)
    }
  }

  func applyCompletedSubscriptionTransaction(_ transaction: SupportTipTransaction, origin: String) async {
    let referenceDate = now()
    if transaction.isRevoked || !transaction.isActiveSubscription(asOf: referenceDate) {
      await handleSubscriptionRevocationOrExpiration(transaction, origin: origin)
      return
    }

    let candidate = ActiveSupporterSubscription(
      productID: transaction.productID,
      transactionID: transaction.id,
      billingPeriod: Self.billingPeriod(for: transaction.productID),
      purchaseDate: transaction.purchaseDate,
      expirationDate: transaction.expirationDate
    )
    entitlementGeneration &+= 1
    if let existing = activeSubscription {
      let existingExpiry = existing.expirationDate ?? .distantFuture
      let candidateExpiry = candidate.expirationDate ?? .distantFuture
      if candidateExpiry >= existingExpiry {
        updateActiveSubscription(candidate)
      }
    } else {
      updateActiveSubscription(candidate)
    }
    recordContributionDate(transaction.purchaseDate)
    if origin != "entitlements" {
      incrementCelebrationCount()
      setPurchaseStatus(Self.subscriptionThanksMessage, outcome: .success)
    }
  }

  func handleSubscriptionRevocationOrExpiration(_ transaction: SupportTipTransaction, origin: String) async {
    if activeSubscription?.transactionID == transaction.id || activeSubscription?.productID == transaction.productID {
      entitlementGeneration &+= 1
      updateActiveSubscription(nil)
    }
    await reconcileEntitlements()
    if transaction.isRevoked && origin != "entitlements" {
      setPurchaseStatus("The App Store updated your subscription.", outcome: .info)
    }
  }

  nonisolated static func billingPeriod(for productID: String) -> SupportTipProduct.BillingPeriod {
    productID == yearlySubscriptionProductID ? .yearly : .monthly
  }
}
