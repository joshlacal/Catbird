import Foundation
import StoreKit

struct SupportTipProduct: Identifiable, Equatable, Sendable {
  enum Kind: String, Equatable, Hashable, Sendable {
    case oneTimeTip
    case recurringSubscription
  }

  enum BillingPeriod: String, Equatable, Hashable, Sendable {
    case monthly
    case yearly
  }

  let id: String
  let displayName: String
  let displayPrice: String
  let price: Decimal
  let kind: Kind
  let billingPeriod: BillingPeriod?
  let description: String

  init(
    id: String,
    displayName: String,
    displayPrice: String,
    price: Decimal,
    kind: Kind = .oneTimeTip,
    billingPeriod: BillingPeriod? = nil,
    description: String = ""
  ) {
    self.id = id
    self.displayName = displayName
    self.displayPrice = displayPrice
    self.price = price
    self.kind = kind
    self.billingPeriod = billingPeriod
    self.description = description
  }
}

struct SupportTipTransaction: Sendable {
  let id: UInt64
  let productID: String
  let isConsumable: Bool
  let isSubscription: Bool
  let isRevoked: Bool
  let isUpgraded: Bool
  let purchaseDate: Date
  let expirationDate: Date?
  let finish: @Sendable () async -> Void

  init(
    id: UInt64,
    productID: String,
    isConsumable: Bool,
    isSubscription: Bool = false,
    isRevoked: Bool,
    isUpgraded: Bool = false,
    purchaseDate: Date = .now,
    expirationDate: Date? = nil,
    finish: @escaping @Sendable () async -> Void
  ) {
    self.id = id
    self.productID = productID
    self.isConsumable = isConsumable
    self.isSubscription = isSubscription
    self.isRevoked = isRevoked
    self.isUpgraded = isUpgraded
    self.purchaseDate = purchaseDate
    self.expirationDate = expirationDate
    self.finish = finish
  }

  func isActiveSubscription(asOf now: Date) -> Bool {
    guard isSubscription, !isRevoked, !isUpgraded else { return false }
    if let expirationDate {
      return expirationDate > now
    }
    return true
  }
}

enum SupportTipVerification: Sendable {
  case verified(SupportTipTransaction)
  case unverified(productID: String)
}

enum SupportTipPurchaseResult: Sendable {
  case success(SupportTipVerification)
  case pending
  case cancelled
}

enum SupportPurchaseOutcome: Equatable, Sendable {
  case success
  case pending
  case info
  case error
}

/// Keeps StoreKit's signed values inside the adapter, while allowing deterministic lifecycle tests.
@MainActor
protocol SupportTipClient {
  func products(for identifiers: Set<String>) async throws -> [SupportTipProduct]
  func purchase(productID: String) async throws -> SupportTipPurchaseResult
  func transactionUpdates() -> AsyncStream<SupportTipVerification>
  func unfinishedTransactions() -> AsyncStream<SupportTipVerification>
  func currentEntitlements() -> AsyncStream<SupportTipVerification>
  func storefrontUpdates() -> AsyncStream<Void>
  func syncAppStore() async throws
}

@MainActor
final class StoreKitTipClient: SupportTipClient {
  private var availableProducts: [String: Product] = [:]

  func products(for identifiers: Set<String>) async throws -> [SupportTipProduct] {
    let loaded = try await Product.products(for: identifiers).filter {
      $0.type == .consumable || $0.type == .autoRenewable
    }
    availableProducts = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
    return loaded.map { product in
      let kind: SupportTipProduct.Kind = product.type == .autoRenewable ? .recurringSubscription : .oneTimeTip
      return SupportTipProduct(
        id: product.id,
        displayName: Self.displayName(storeName: product.displayName, productID: product.id),
        displayPrice: product.displayPrice,
        price: product.price,
        kind: kind,
        billingPeriod: kind == .recurringSubscription ? Self.billingPeriod(for: product) : nil,
        description: product.description
      )
    }
  }

  /// The store's name for a support product, or a local one when the store sends a blank name or the
  /// product ID itself (missing App Store Connect metadata), so a raw ID is never shown.
  nonisolated static func displayName(storeName: String, productID: String) -> String {
    let trimmed = storeName.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty, trimmed != productID { return trimmed }
    switch productID {
    case "blue.catbird.support.onetime.small":
      return String(localized: "Small Support", comment: "Tip jar product name")
    case "blue.catbird.support.onetime.medium":
      return String(localized: "Medium Support", comment: "Tip jar product name")
    case "blue.catbird.support.onetime.large":
      return String(localized: "Large Support", comment: "Tip jar product name")
    case "blue.catbird.support.onetime.extralarge":
      return String(localized: "Extra Large Support", comment: "Tip jar product name")
    case SupportTipStore.monthlySubscriptionProductID:
      return String(localized: "Support Catbird Monthly", comment: "Recurring monthly supporter plan name")
    case SupportTipStore.yearlySubscriptionProductID:
      return String(localized: "Support Catbird Yearly", comment: "Recurring yearly supporter plan name")
    default:
      return String(localized: "Tip", comment: "Tip jar product name fallback")
    }
  }

  private static func billingPeriod(for product: Product) -> SupportTipProduct.BillingPeriod {
    if let period = product.subscription?.subscriptionPeriod {
      switch period.unit {
      case .month: return .monthly
      case .year: return .yearly
      default: break
      }
    }
    return SupportTipStore.billingPeriod(for: product.id)
  }

  func purchase(productID: String) async throws -> SupportTipPurchaseResult {
    guard let product = availableProducts[productID] else { throw StoreKitError.notAvailableInStorefront }
    switch try await product.purchase() {
    case .success(let verification): return .success(Self.map(verification, origin: "purchase"))
    case .pending: return .pending
    case .userCancelled: return .cancelled
    @unknown default: throw StoreKitError.unknown
    }
  }

  func transactionUpdates() -> AsyncStream<SupportTipVerification> {
    transactionStream(StoreKit.Transaction.updates, origin: "updates")
  }

  func unfinishedTransactions() -> AsyncStream<SupportTipVerification> {
    transactionStream(StoreKit.Transaction.unfinished, origin: "unfinished")
  }

  func currentEntitlements() -> AsyncStream<SupportTipVerification> {
    transactionStream(StoreKit.Transaction.currentEntitlements, origin: "entitlements")
  }

  func storefrontUpdates() -> AsyncStream<Void> {
    AsyncStream { continuation in
      let task = Task {
        for await _ in Storefront.updates {
          guard !Task.isCancelled else { break }
          continuation.yield(())
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  func syncAppStore() async throws {
    try await AppStore.sync()
  }

  private func transactionStream(
    _ sequence: StoreKit.Transaction.Transactions,
    origin: String
  ) -> AsyncStream<SupportTipVerification> {
    AsyncStream { continuation in
      let task = Task {
        for await verification in sequence {
          guard !Task.isCancelled else { break }
          continuation.yield(Self.map(verification, origin: origin))
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  #if DEBUG && os(iOS) && targetEnvironment(simulator)
    private static func diagnosticFields(
      for transaction: StoreKit.Transaction,
      origin: String,
      nativeToken: String? = nil
    ) -> [String: String] {
      var fields = [
        "origin": origin, "id": String(transaction.id), "originalID": String(transaction.originalID),
        "productID": transaction.productID,
        "isConsumable": String(transaction.productType == .consumable),
        "isSubscription": String(transaction.productType == .autoRenewable),
        "isRevoked": String(transaction.revocationDate != nil),
        "isUpgraded": String(transaction.isUpgraded)
      ]
      if let nativeToken { fields["nativeToken"] = nativeToken }
      return fields
    }
  #endif

  private static func map(
    _ verification: VerificationResult<StoreKit.Transaction>,
    origin: String
  ) -> SupportTipVerification {
    switch verification {
    case .verified(let transaction):
      #if DEBUG && os(iOS) && targetEnvironment(simulator)
        let nativeToken =
          ProcessInfo.processInfo.arguments.contains("--support-tip-storekit-test")
          ? UUID().uuidString : ""
        let nativeFields = diagnosticFields(for: transaction, origin: origin, nativeToken: nativeToken)
        supportTipDiagnosticReceipt("native.map.verified", fields: nativeFields)
      #endif
      return .verified(
        SupportTipTransaction(
          id: transaction.id,
          productID: transaction.productID,
          isConsumable: transaction.productType == .consumable,
          isSubscription: transaction.productType == .autoRenewable,
          isRevoked: transaction.revocationDate != nil,
          isUpgraded: transaction.isUpgraded,
          purchaseDate: transaction.purchaseDate,
          expirationDate: transaction.expirationDate,
          finish: {
            #if DEBUG && os(iOS) && targetEnvironment(simulator)
              supportTipDiagnosticReceipt("native.finish.begin", fields: nativeFields)
            #endif
            await transaction.finish()
            #if DEBUG && os(iOS) && targetEnvironment(simulator)
              supportTipDiagnosticReceipt("native.finish.end", fields: nativeFields)
            #endif
          }
        ))
    case .unverified(let transaction, _):
      #if DEBUG && os(iOS) && targetEnvironment(simulator)
        supportTipDiagnosticReceipt(
          "native.map.unverified",
          fields: diagnosticFields(for: transaction, origin: origin)
        )
      #endif
      return .unverified(productID: transaction.productID)
    }
  }
}

#if DEBUG && os(iOS) && targetEnvironment(simulator)
  nonisolated func supportTipDiagnosticReceipt(_ event: String, fields: [String: String]) {
    guard ProcessInfo.processInfo.arguments.contains("--support-tip-storekit-test") else { return }
    var receipt = fields
    receipt["event"] = event
    guard let data = try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]),
      let json = String(data: data, encoding: .utf8)
    else {
      return
    }
    print("SupportTipStoreDiagnosticReceipt \(json)")
  }
#endif
