import Foundation
import OSLog
import Observation
import StoreKit

/// App-owned purchase state. Start at app launch; opening or closing Settings does not own its lifetime.
@MainActor
@Observable
final class SupportTipStore {
  static let shared = SupportTipStore(
    client: StoreKitTipClient(),
    storage: DefaultSupportRecognitionStorage()
  )
  /// Shown once a tip has been delivered and finished.
  static let thanksMessage = "Thanks for your support!"
  /// Shown once a recurring supporter subscription has been activated or renewed.
  static let subscriptionThanksMessage = "Thanks for becoming a Catbird Supporter!"

  static let monthlySubscriptionProductID = "blue.catbird.support.monthly"
  static let yearlySubscriptionProductID = "blue.catbird.support.yearly"

  static let consumableProductIDs: Set<String> = [
    "blue.catbird.support.onetime.small",
    "blue.catbird.support.onetime.medium",
    "blue.catbird.support.onetime.large",
    "blue.catbird.support.onetime.extralarge"
  ]

  static let subscriptionProductIDs: Set<String> = [
    monthlySubscriptionProductID,
    yearlySubscriptionProductID
  ]

  static let productIDs: Set<String> = consumableProductIDs.union(subscriptionProductIDs)

  enum LoadState: Equatable {
    case idle, loading, loaded, unavailable, failed
  }

  private(set) var products: [SupportTipProduct] = []
  private(set) var loadState: LoadState = .idle
  private(set) var purchasingProductID: String?
  private(set) var purchaseMessage: String?
  private(set) var purchaseOutcome: SupportPurchaseOutcome?
  private(set) var isRestoringPurchases = false

  /// Active recurring supporter subscription reconciled from StoreKit entitlements.
  private(set) var activeSubscription: ActiveSupporterSubscription?
  /// Persisted total number of completed one-time tips recorded on this device.
  private(set) var tipCount: Int = 0
  /// Earliest recorded contribution date (tip or subscription) on this device.
  private(set) var supporterSince: Date?
  /// Most recent recorded contribution date (tip or subscription) on this device.
  private(set) var latestContributionDate: Date?
  /// Monotonic counter incremented on every completed purchase so repeat tips always celebrate.
  private(set) var celebrationCount: Int = 0

  var isPurchasing: Bool { purchasingProductID != nil }
  var isLoadingProducts: Bool { loadState == .loading }
  var isActiveSubscriber: Bool { activeSubscription != nil }
  var isSupporter: Bool { isActiveSubscriber || tipCount > 0 }
  var subscriptionProducts: [SupportTipProduct] { products.filter { $0.kind == .recurringSubscription } }
  var oneTimeTipProducts: [SupportTipProduct] { products.filter { $0.kind == .oneTimeTip } }

  @ObservationIgnored let client: any SupportTipClient
  @ObservationIgnored let now: @Sendable () -> Date
  @ObservationIgnored private let storage: any SupportRecognitionStorage
  @ObservationIgnored private var recognitionRecord: SupporterRecognitionRecord
  @ObservationIgnored private var transactionTask: Task<Void, Never>?
  @ObservationIgnored private var unfinishedTask: Task<Void, Never>?
  @ObservationIgnored private var entitlementsTask: Task<Void, Never>?
  @ObservationIgnored private var storefrontTask: Task<Void, Never>?
  @ObservationIgnored private var productLoadTask: Task<Void, Never>?
  @ObservationIgnored var expirationReconcileTask: Task<Void, Never>?
  @ObservationIgnored var entitlementGeneration: UInt64 = 0
  /// Transactions this store has finished and acknowledged; a later delivery of a consumable is not a new tip.
  @ObservationIgnored private(set) var handledTransactionIDs: Set<UInt64> = []
  @ObservationIgnored private var transactionCompletionTasks: [UInt64: Task<Void, Never>] = [:]
  @ObservationIgnored private var reloadRequested = false
  static let logger = Logger(subsystem: "blue.catbird", category: "SupportTipStore")

  init(
    client: any SupportTipClient,
    storage: (any SupportRecognitionStorage)? = nil,
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    let resolvedStorage = storage ?? InMemorySupportRecognitionStorage()
    self.client = client
    self.storage = resolvedStorage
    self.now = now
    let loaded = resolvedStorage.load()
    self.recognitionRecord = loaded
    self.tipCount = loaded.tipCount
    self.supporterSince = loaded.supporterSince
    self.latestContributionDate = loaded.latestContributionDate
  }

  deinit {
    transactionTask?.cancel()
    unfinishedTask?.cancel()
    entitlementsTask?.cancel()
    storefrontTask?.cancel()
    productLoadTask?.cancel()
    expirationReconcileTask?.cancel()
  }

  func start() {
    guard transactionTask == nil else { return }
    let updates = client.transactionUpdates()
    let unfinished = client.unfinishedTransactions()
    let storefronts = client.storefrontUpdates()
    transactionTask = Task { [weak self] in
      for await update in updates {
        guard !Task.isCancelled else { break }
        await self?.handle(update, origin: "updates")
      }
    }
    unfinishedTask = Task { [weak self] in
      for await transaction in unfinished {
        guard !Task.isCancelled else { break }
        await self?.handle(transaction, origin: "unfinished")
      }
    }
    entitlementsTask = Task { [weak self] in
      await self?.reconcileEntitlements()
    }
    storefrontTask = Task { [weak self] in
      for await _ in storefronts {
        guard !Task.isCancelled else { break }
        await self?.loadProducts(forceReload: true)
      }
    }
  }

  func loadProducts(forceReload: Bool = false) async {
    start()
    if let productLoadTask {
      reloadRequested = reloadRequested || forceReload
      await productLoadTask.value
      return
    }
    guard forceReload || products.isEmpty else { return }
    let task = Task { [weak self] in
      await self?.reloadCatalog()
      self?.productLoadTask = nil
    }
    productLoadTask = task
    await task.value
  }

  private func reloadCatalog() async {
    repeat {
      reloadRequested = false
      loadState = .loading
      products = []
      do {
        let loaded = try await client.products(for: Self.productIDs)
        products = loaded.filter { Self.productIDs.contains($0.id) }
          .sorted { $0.price == $1.price ? $0.id < $1.id : $0.price < $1.price }
        loadState = products.isEmpty ? .unavailable : .loaded
      } catch is CancellationError {
        loadState = .failed
      } catch {
        Self.logger.error("Unable to load support products: \(String(describing: error), privacy: .public)")
        loadState = .failed
      }
    } while reloadRequested && !Task.isCancelled
  }

  func purchase(_ product: SupportTipProduct) async {
    start()
    guard !isPurchasing, !isLoadingProducts, !isRestoringPurchases else { return }
    guard Self.productIDs.contains(product.id), products.contains(product) else {
      let message =
        product.kind == .recurringSubscription
        ? "This supporter plan is unavailable right now. Please refresh the support options."
        : "This tip is unavailable right now. Please refresh the support options."
      setPurchaseStatus(message, outcome: .error)
      return
    }
    purchasingProductID = product.id
    setPurchaseStatus(nil, outcome: nil)
    defer {
      purchasingProductID = nil
      #if DEBUG && os(iOS) && targetEnvironment(simulator)
        receipt("purchase.return", origin: "purchase", productID: product.id)
      #endif
    }

    do {
      switch try await client.purchase(productID: product.id) {
      case .success(let verification):
        await handle(verification, origin: "purchase")
      case .pending:
        let message =
          product.kind == .recurringSubscription
          ? "Your supporter subscription is pending approval. Thanks for your support!"
          : "Your tip is pending approval. Thanks for your support!"
        setPurchaseStatus(message, outcome: .pending)
      case .cancelled:
        break
      }
    } catch StoreKitError.userCancelled {
      // Dismissing the App Store sheet is an ordinary exit, not a purchase failure.
    } catch {
      Self.logger.error("Support purchase failed: \(String(describing: error), privacy: .public)")
      let message =
        product.kind == .recurringSubscription
        ? "Your subscription couldn’t be completed. Please try again."
        : "Your tip couldn’t be completed. Please try again."
      setPurchaseStatus(message, outcome: .error)
    }
  }

  func recordContributionDate(_ date: Date) {
    var updated = recognitionRecord
    updated.supporterSince = updated.supporterSince.map { min($0, date) } ?? date
    updated.latestContributionDate = updated.latestContributionDate.map { max($0, date) } ?? date
    guard updated != recognitionRecord else { return }
    applyRecognitionRecord(updated, persist: true)
  }

  func updateActiveSubscription(_ subscription: ActiveSupporterSubscription?) {
    activeSubscription = subscription
    scheduleExpirationReconcileIfNeeded()
  }

  func setRestoringPurchases(_ value: Bool) { isRestoringPurchases = value }
  func incrementCelebrationCount() { celebrationCount += 1 }

  func setPurchaseStatus(_ message: String?, outcome: SupportPurchaseOutcome?) {
    purchaseMessage = message
    purchaseOutcome = outcome
  }

  private func applyRecognitionRecord(_ record: SupporterRecognitionRecord, persist: Bool) {
    recognitionRecord = record
    tipCount = record.tipCount
    supporterSince = record.supporterSince
    latestContributionDate = record.latestContributionDate
    if persist { storage.save(record) }
  }
}

extension SupportTipStore {
  static let fixtureCatalog: [SupportTipProduct] = [
    SupportTipProduct(
      id: monthlySubscriptionProductID, displayName: "Support Catbird Monthly",
      displayPrice: "$3.99", price: 3.99, kind: .recurringSubscription, billingPeriod: .monthly
    ),
    SupportTipProduct(
      id: yearlySubscriptionProductID, displayName: "Support Catbird Yearly",
      displayPrice: "$39.99", price: 39.99, kind: .recurringSubscription, billingPeriod: .yearly
    ),
    SupportTipProduct(
      id: "blue.catbird.support.onetime.small", displayName: "Small Support", displayPrice: "$4.99", price: 4.99
    ),
    SupportTipProduct(
      id: "blue.catbird.support.onetime.medium", displayName: "Medium Support", displayPrice: "$9.99", price: 9.99
    ),
    SupportTipProduct(
      id: "blue.catbird.support.onetime.large", displayName: "Large Support", displayPrice: "$19.99", price: 19.99
    ),
    SupportTipProduct(
      id: "blue.catbird.support.onetime.extralarge",
      displayName: "Extra Large Support",
      displayPrice: "$49.99",
      price: 49.99
    )
  ]

  private func handle(_ verification: SupportTipVerification, origin: String) async {
    switch verification {
    case .verified(let transaction):
      await handleVerified(transaction, origin: origin)
    case .unverified(let productID):
      #if DEBUG && os(iOS) && targetEnvironment(simulator)
        receipt("delivery.unverified", origin: origin, productID: productID)
      #endif
      guard Self.productIDs.contains(productID) else { return }
      Self.logger.error("Support transaction could not be verified for \(productID, privacy: .public)")
      let message =
        Self.subscriptionProductIDs.contains(productID)
        ? "Your subscription couldn’t be verified. Please try again later."
        : "Your tip couldn’t be verified. Please try again later."
      setPurchaseStatus(message, outcome: .error)
    }
  }

  private func handleVerified(_ transaction: SupportTipTransaction, origin: String) async {
    #if DEBUG && os(iOS) && targetEnvironment(simulator)
      receipt("delivery", origin: origin, transaction: transaction)
    #endif
    let isConsumable = Self.consumableProductIDs.contains(transaction.productID) && transaction.isConsumable
    let isSubscription = Self.subscriptionProductIDs.contains(transaction.productID) && transaction.isSubscription
    guard isConsumable || isSubscription else { return }

    if transaction.isUpgraded {
      await transaction.finish()
      return
    }
    if let completion = transactionCompletionTasks[transaction.id] {
      await completion.value
      return
    }
    if isConsumable && transaction.isRevoked {
      await handleRevokedConsumable(transaction)
      return
    }
    if isSubscription && handledTransactionIDs.contains(transaction.id) {
      await handleRedeliveredSubscription(transaction, origin: origin)
      return
    }
    guard !handledTransactionIDs.contains(transaction.id) else { return }
    await finishAndApply(transaction, isSubscription: isSubscription, origin: origin)
  }

  private func finishAndApply(_ transaction: SupportTipTransaction, isSubscription: Bool, origin: String) async {
    let completion = Task { [weak self] in
      #if DEBUG && os(iOS) && targetEnvironment(simulator)
        self?.receipt("finish.begin", origin: origin, transaction: transaction)
      #endif
      await transaction.finish()
      #if DEBUG && os(iOS) && targetEnvironment(simulator)
        self?.receipt("finish.end", origin: origin, transaction: transaction)
      #endif
      guard let self else { return }
      self.handledTransactionIDs.insert(transaction.id)
      self.transactionCompletionTasks[transaction.id] = nil
      if isSubscription {
        await self.applyCompletedSubscriptionTransaction(transaction, origin: origin)
      } else {
        self.applyCompletedTipTransaction(transaction)
      }
      #if DEBUG && os(iOS) && targetEnvironment(simulator)
        self.receipt("completion", origin: origin, transaction: transaction)
      #endif
    }
    transactionCompletionTasks[transaction.id] = completion
    await completion.value
  }

  private func handleRevokedConsumable(_ transaction: SupportTipTransaction) async {
    await transaction.finish()
    handledTransactionIDs.insert(transaction.id)
    var updated = recognitionRecord
    if updated.recordedTipTransactionIDs.remove(transaction.id) != nil {
      updated.tipCount = max(0, updated.tipCount - 1)
      applyRecognitionRecord(updated, persist: true)
    }
    setPurchaseStatus("The App Store updated your tip.", outcome: .info)
  }

  private func applyCompletedTipTransaction(_ transaction: SupportTipTransaction) {
    var updated = recognitionRecord
    if updated.recordedTipTransactionIDs.insert(transaction.id).inserted {
      updated.tipCount = max(updated.tipCount + 1, updated.recordedTipTransactionIDs.count)
    }
    let date = transaction.purchaseDate
    updated.supporterSince = updated.supporterSince.map { min($0, date) } ?? date
    updated.latestContributionDate = updated.latestContributionDate.map { max($0, date) } ?? date
    applyRecognitionRecord(updated, persist: true)
    incrementCelebrationCount()
    setPurchaseStatus(Self.thanksMessage, outcome: .success)
  }

  #if DEBUG && os(iOS) && targetEnvironment(simulator)
    private func receipt(
      _ event: String,
      origin: String,
      transaction: SupportTipTransaction? = nil,
      productID: String? = nil
    ) {
      guard ProcessInfo.processInfo.arguments.contains("--support-tip-storekit-test") else { return }
      var fields = [
        "origin": origin, "productID": transaction?.productID ?? productID ?? "",
        "purchaseMessage": purchaseMessage ?? "<nil>", "isPurchasing": String(isPurchasing),
        "celebrationCount": String(celebrationCount)
      ]
      if let transaction {
        fields["id"] = String(transaction.id)
        fields["isConsumable"] = String(transaction.isConsumable)
        fields["isSubscription"] = String(transaction.isSubscription)
        fields["isRevoked"] = String(transaction.isRevoked)
        fields["isUpgraded"] = String(transaction.isUpgraded)
      }
      supportTipDiagnosticReceipt(event, fields: fields)
    }
  #endif
}
