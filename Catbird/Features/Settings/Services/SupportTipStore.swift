import Foundation
import Observation
import OSLog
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
  let purchaseDate: Date
  let expirationDate: Date?
  let finish: @Sendable () async -> Void

  init(
    id: UInt64,
    productID: String,
    isConsumable: Bool,
    isSubscription: Bool = false,
    isRevoked: Bool,
    purchaseDate: Date = .now,
    expirationDate: Date? = nil,
    finish: @escaping @Sendable () async -> Void
  ) {
    self.id = id
    self.productID = productID
    self.isConsumable = isConsumable
    self.isSubscription = isSubscription
    self.isRevoked = isRevoked
    self.purchaseDate = purchaseDate
    self.expirationDate = expirationDate
    self.finish = finish
  }

  func isActiveSubscription(asOf now: Date) -> Bool {
    guard isSubscription, !isRevoked else { return false }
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

struct ActiveSupporterSubscription: Equatable, Sendable {
  let productID: String
  let transactionID: UInt64
  let billingPeriod: SupportTipProduct.BillingPeriod
  let purchaseDate: Date
  let expirationDate: Date?
}

/// Persisted supporter recognition history belonging to the user's Apple Account (not a Bluesky DID).
struct SupporterRecognitionRecord: Codable, Equatable, Sendable {
  var tipCount: Int
  var supporterSince: Date?
  var latestContributionDate: Date?
  var recordedTipTransactionIDs: Set<UInt64>

  init(
    tipCount: Int = 0,
    supporterSince: Date? = nil,
    latestContributionDate: Date? = nil,
    recordedTipTransactionIDs: Set<UInt64> = []
  ) {
    self.tipCount = max(0, tipCount)
    self.supporterSince = supporterSince
    self.latestContributionDate = latestContributionDate
    self.recordedTipTransactionIDs = recordedTipTransactionIDs
  }

  func merged(with other: SupporterRecognitionRecord) -> SupporterRecognitionRecord {
    let mergedIDs = recordedTipTransactionIDs.union(other.recordedTipTransactionIDs)
    let mergedTipCount = max(tipCount, other.tipCount, mergedIDs.count)
    let mergedSince: Date?
    switch (supporterSince, other.supporterSince) {
    case let (lhs?, rhs?): mergedSince = min(lhs, rhs)
    case let (lhs?, nil): mergedSince = lhs
    case let (nil, rhs?): mergedSince = rhs
    case (nil, nil): mergedSince = nil
    }
    let mergedLatest: Date?
    switch (latestContributionDate, other.latestContributionDate) {
    case let (lhs?, rhs?): mergedLatest = max(lhs, rhs)
    case let (lhs?, nil): mergedLatest = lhs
    case let (nil, rhs?): mergedLatest = rhs
    case (nil, nil): mergedLatest = nil
    }
    return SupporterRecognitionRecord(
      tipCount: mergedTipCount,
      supporterSince: mergedSince,
      latestContributionDate: mergedLatest,
      recordedTipTransactionIDs: mergedIDs
    )
  }
}

/// Persists Apple Account supporter recognition locally and syncs across devices via iCloud KV store.
@MainActor
protocol SupportRecognitionStorage {
  func load() -> SupporterRecognitionRecord
  func save(_ record: SupporterRecognitionRecord)
  func externalChanges() -> AsyncStream<SupporterRecognitionRecord>
}

@MainActor
final class DefaultSupportRecognitionStorage: SupportRecognitionStorage {
  static let storageKey = "blue.catbird.support.recognition.v1"

  private let userDefaults: UserDefaults
  private let cloudStore: NSUbiquitousKeyValueStore?
  private let key: String
  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()

  init(
    userDefaults: UserDefaults = .standard,
    cloudStore: NSUbiquitousKeyValueStore? = .default,
    key: String = DefaultSupportRecognitionStorage.storageKey
  ) {
    self.userDefaults = userDefaults
    self.cloudStore = cloudStore
    self.key = key
  }

  func load() -> SupporterRecognitionRecord {
    _ = cloudStore?.synchronize()
    let local = decode(userDefaults.data(forKey: key))
    let cloud = decode(cloudStore?.data(forKey: key))
    let merged: SupporterRecognitionRecord
    switch (local, cloud) {
    case let (lhs?, rhs?):
      merged = lhs.merged(with: rhs)
    case let (lhs?, nil):
      merged = lhs
    case let (nil, rhs?):
      merged = rhs
    case (nil, nil):
      return SupporterRecognitionRecord()
    }
    if merged != local || (cloudStore != nil && merged != cloud) {
      save(merged)
    }
    return merged
  }

  func save(_ record: SupporterRecognitionRecord) {
    guard let data = try? encoder.encode(record) else { return }
    userDefaults.set(data, forKey: key)
    if let cloudStore {
      cloudStore.set(data, forKey: key)
      cloudStore.synchronize()
    }
  }

  func externalChanges() -> AsyncStream<SupporterRecognitionRecord> {
    guard cloudStore != nil else {
      return AsyncStream { $0.finish() }
    }
    return AsyncStream { continuation in
      let task = Task { @MainActor [weak self] in
        guard let self else {
          continuation.finish()
          return
        }
        for await _ in NotificationCenter.default.notifications(
          named: NSUbiquitousKeyValueStore.didChangeExternallyNotification
        ) {
          guard !Task.isCancelled else { break }
          continuation.yield(self.load())
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private func decode(_ data: Data?) -> SupporterRecognitionRecord? {
    guard let data else { return nil }
    return try? decoder.decode(SupporterRecognitionRecord.self, from: data)
  }
}

@MainActor
final class InMemorySupportRecognitionStorage: SupportRecognitionStorage {
  private(set) var record: SupporterRecognitionRecord
  let externalStream = AsyncStream<SupporterRecognitionRecord>.makeStream()

  init(record: SupporterRecognitionRecord = SupporterRecognitionRecord()) {
    self.record = record
  }

  func load() -> SupporterRecognitionRecord { record }

  func save(_ record: SupporterRecognitionRecord) {
    self.record = record
  }

  func externalChanges() -> AsyncStream<SupporterRecognitionRecord> {
    externalStream.stream
  }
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
  static let subscriptionGroupID = "supporter-subscriptions"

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
  private(set) var isRestoringPurchases = false

  /// Active recurring supporter subscription reconciled from StoreKit entitlements.
  private(set) var activeSubscription: ActiveSupporterSubscription?
  /// Persisted total number of completed one-time tips for this Apple Account.
  private(set) var tipCount: Int = 0
  /// Earliest recorded contribution date (tip or subscription) for this Apple Account.
  private(set) var supporterSince: Date?
  /// Most recent recorded contribution date (tip or subscription) for this Apple Account.
  private(set) var latestContributionDate: Date?
  /// Monotonic counter incremented on every completed purchase so repeat tips always celebrate.
  private(set) var celebrationCount: Int = 0

  var isPurchasing: Bool { purchasingProductID != nil }
  var isLoadingProducts: Bool { loadState == .loading }
  var isActiveSubscriber: Bool { activeSubscription != nil }
  var isSupporter: Bool { isActiveSubscriber || tipCount > 0 }
  var isPositivePurchaseMessage: Bool {
    guard let purchaseMessage else { return false }
    return purchaseMessage == Self.thanksMessage || purchaseMessage == Self.subscriptionThanksMessage
  }

  var subscriptionProducts: [SupportTipProduct] {
    products.filter { $0.kind == .recurringSubscription }
  }

  var oneTimeTipProducts: [SupportTipProduct] {
    products.filter { $0.kind == .oneTimeTip }
  }

  @ObservationIgnored private let client: any SupportTipClient
  @ObservationIgnored private let storage: any SupportRecognitionStorage
  @ObservationIgnored private let now: @Sendable () -> Date
  @ObservationIgnored private var recognitionRecord: SupporterRecognitionRecord
  @ObservationIgnored private var transactionTask: Task<Void, Never>?
  @ObservationIgnored private var unfinishedTask: Task<Void, Never>?
  @ObservationIgnored private var entitlementsTask: Task<Void, Never>?
  @ObservationIgnored private var storefrontTask: Task<Void, Never>?
  @ObservationIgnored private var cloudSyncTask: Task<Void, Never>?
  @ObservationIgnored private var productLoadTask: Task<Void, Never>?
  /// Transactions this store has finished and acknowledged; a later delivery of a consumable is not a new tip.
  @ObservationIgnored private(set) var handledTransactionIDs: Set<UInt64> = []
  @ObservationIgnored private var transactionCompletionTasks: [UInt64: Task<Void, Never>] = [:]
  @ObservationIgnored private var reloadRequested = false
  private static let logger = Logger(subsystem: "blue.catbird", category: "SupportTipStore")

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
    cloudSyncTask?.cancel()
    productLoadTask?.cancel()
  }

  func start() {
    guard transactionTask == nil else { return }
    let updates = client.transactionUpdates()
    let unfinished = client.unfinishedTransactions()
    let storefronts = client.storefrontUpdates()
    let externalChanges = storage.externalChanges()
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
    cloudSyncTask = Task { [weak self] in
      for await incoming in externalChanges {
        guard !Task.isCancelled else { break }
        self?.mergeExternalRecognition(incoming)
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

    // A view task can be cancelled on dismissal. Catalog loading belongs to this store, so
    // a newly opened About view joins the same request instead of observing an abandoned load.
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
      purchaseMessage = product.kind == .recurringSubscription
        ? "This supporter plan is unavailable right now. Please refresh the support options."
        : "This tip is unavailable right now. Please refresh the support options."
      return
    }
    purchasingProductID = product.id
    purchaseMessage = nil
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
        purchaseMessage = product.kind == .recurringSubscription
          ? "Your supporter subscription is pending approval. Thanks for your support!"
          : "Your tip is pending approval. Thanks for your support!"
      case .cancelled:
        break
      }
    } catch StoreKitError.userCancelled {
      // Dismissing the App Store sheet is an ordinary exit, not a purchase failure.
    } catch {
      Self.logger.error("Support purchase failed: \(String(describing: error), privacy: .public)")
      purchaseMessage = product.kind == .recurringSubscription
        ? "Your subscription couldn’t be completed. Please try again."
        : "Your tip couldn’t be completed. Please try again."
    }
  }

  func restorePurchases() async {
    start()
    guard !isPurchasing, !isRestoringPurchases else { return }
    isRestoringPurchases = true
    purchaseMessage = nil
    defer { isRestoringPurchases = false }

    do {
      try await client.syncAppStore()
      await reconcileEntitlements()
      if isActiveSubscriber {
        purchaseMessage = "Purchases restored. Your supporter subscription is active."
      } else if tipCount > 0 {
        purchaseMessage = "Your supporter recognition is up to date."
      } else {
        purchaseMessage = "No active subscriptions were found for this Apple Account."
      }
    } catch StoreKitError.userCancelled {
      // Dismissing the Apple Account sign-in prompt is not an error.
    } catch {
      Self.logger.error("Restore purchases failed: \(String(describing: error), privacy: .public)")
      purchaseMessage = "Purchases couldn’t be restored. Please try again."
    }
  }

  func reconcileEntitlements() async {
    let referenceDate = now()
    var activeCandidates: [SupportTipTransaction] = []

    for await verification in client.currentEntitlements() {
      guard !Task.isCancelled else { return }
      guard case .verified(let transaction) = verification else { continue }
      guard Self.subscriptionProductIDs.contains(transaction.productID),
            transaction.isActiveSubscription(asOf: referenceDate) else {
        continue
      }
      activeCandidates.append(transaction)
    }

    let winner = activeCandidates.max { lhs, rhs in
      let lhsExpiry = lhs.expirationDate ?? .distantFuture
      let rhsExpiry = rhs.expirationDate ?? .distantFuture
      if lhsExpiry != rhsExpiry { return lhsExpiry < rhsExpiry }
      if lhs.purchaseDate != rhs.purchaseDate { return lhs.purchaseDate < rhs.purchaseDate }
      return lhs.id < rhs.id
    }

    if let winner {
      activeSubscription = ActiveSupporterSubscription(
        productID: winner.productID,
        transactionID: winner.id,
        billingPeriod: Self.billingPeriod(for: winner.productID),
        purchaseDate: winner.purchaseDate,
        expirationDate: winner.expirationDate
      )
      recordContributionDate(winner.purchaseDate)
    } else {
      activeSubscription = nil
    }
  }

  private func handle(_ verification: SupportTipVerification, origin: String) async {
    switch verification {
    case .verified(let transaction):
      #if DEBUG && os(iOS) && targetEnvironment(simulator)
      receipt("delivery", origin: origin, transaction: transaction)
      #endif
      guard Self.productIDs.contains(transaction.productID) else { return }
      let isApprovedConsumable = Self.consumableProductIDs.contains(transaction.productID) && transaction.isConsumable
      let isApprovedSubscription = Self.subscriptionProductIDs.contains(transaction.productID) && transaction.isSubscription
      guard isApprovedConsumable || isApprovedSubscription else { return }

      // Purchase, updates, and launch reconciliation can deliver the same transaction.
      // Every caller must await the same finish and message update before returning.
      if let completion = transactionCompletionTasks[transaction.id] {
        #if DEBUG && os(iOS) && targetEnvironment(simulator)
        receipt("dedupe.join.enter", origin: origin, transaction: transaction)
        #endif
        await completion.value
        #if DEBUG && os(iOS) && targetEnvironment(simulator)
        receipt("dedupe.join.return", origin: origin, transaction: transaction)
        #endif
        return
      }

      if isApprovedSubscription && handledTransactionIDs.contains(transaction.id) {
        // StoreKit can redeliver the same subscription transaction ID on revocation or expiration.
        if transaction.isRevoked || !transaction.isActiveSubscription(asOf: now()) {
          await transaction.finish()
          await handleSubscriptionRevocationOrExpiration(transaction, origin: origin)
        }
        return
      }

      guard !handledTransactionIDs.contains(transaction.id) else {
        #if DEBUG && os(iOS) && targetEnvironment(simulator)
        receipt("dedupe.handled.skip", origin: origin, transaction: transaction)
        #endif
        return
      }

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
        if isApprovedSubscription {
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
      #if DEBUG && os(iOS) && targetEnvironment(simulator)
      receipt("handle.return", origin: origin, transaction: transaction)
      #endif

    case .unverified(let productID):
      #if DEBUG && os(iOS) && targetEnvironment(simulator)
      receipt("delivery.unverified", origin: origin, productID: productID)
      #endif
      guard Self.productIDs.contains(productID) else { return }
      Self.logger.error("Support transaction could not be verified for \(productID, privacy: .public)")
      purchaseMessage = Self.subscriptionProductIDs.contains(productID)
        ? "Your subscription couldn’t be verified. Please try again later."
        : "Your tip couldn’t be verified. Please try again later."
    }
  }

  private func applyCompletedTipTransaction(_ transaction: SupportTipTransaction) {
    if transaction.isRevoked {
      purchaseMessage = "The App Store updated your tip."
      return
    }
    recordCompletedTip(transactionID: transaction.id, date: transaction.purchaseDate)
    celebrationCount += 1
    purchaseMessage = Self.thanksMessage
  }

  private func applyCompletedSubscriptionTransaction(_ transaction: SupportTipTransaction, origin: String) async {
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
    if let existing = activeSubscription {
      let existingExpiry = existing.expirationDate ?? .distantFuture
      let candidateExpiry = candidate.expirationDate ?? .distantFuture
      if candidateExpiry >= existingExpiry {
        activeSubscription = candidate
      }
    } else {
      activeSubscription = candidate
    }
    recordContributionDate(transaction.purchaseDate)
    if origin != "entitlements" {
      celebrationCount += 1
      purchaseMessage = Self.subscriptionThanksMessage
    }
  }

  private func handleSubscriptionRevocationOrExpiration(_ transaction: SupportTipTransaction, origin: String) async {
    if activeSubscription?.transactionID == transaction.id || activeSubscription?.productID == transaction.productID {
      activeSubscription = nil
    }
    await reconcileEntitlements()
    if transaction.isRevoked && origin != "entitlements" {
      purchaseMessage = "The App Store updated your subscription."
    }
  }

  private func recordCompletedTip(transactionID: UInt64, date: Date) {
    var updated = recognitionRecord
    if updated.recordedTipTransactionIDs.insert(transactionID).inserted {
      updated.tipCount = max(updated.tipCount + 1, updated.recordedTipTransactionIDs.count)
    }
    updated.supporterSince = updated.supporterSince.map { min($0, date) } ?? date
    updated.latestContributionDate = updated.latestContributionDate.map { max($0, date) } ?? date
    applyRecognitionRecord(updated, persist: true)
  }

  private func recordContributionDate(_ date: Date) {
    var updated = recognitionRecord
    updated.supporterSince = updated.supporterSince.map { min($0, date) } ?? date
    updated.latestContributionDate = updated.latestContributionDate.map { max($0, date) } ?? date
    guard updated != recognitionRecord else { return }
    applyRecognitionRecord(updated, persist: true)
  }

  private func mergeExternalRecognition(_ incoming: SupporterRecognitionRecord) {
    let merged = recognitionRecord.merged(with: incoming)
    guard merged != recognitionRecord else { return }
    applyRecognitionRecord(merged, persist: merged != incoming)
  }

  private func applyRecognitionRecord(_ record: SupporterRecognitionRecord, persist: Bool) {
    recognitionRecord = record
    tipCount = record.tipCount
    supporterSince = record.supporterSince
    latestContributionDate = record.latestContributionDate
    if persist {
      storage.save(record)
    }
  }

  nonisolated static func billingPeriod(for productID: String) -> SupportTipProduct.BillingPeriod {
    productID == yearlySubscriptionProductID ? .yearly : .monthly
  }

  #if DEBUG && os(iOS) && targetEnvironment(simulator)
  private func receipt(_ event: String, origin: String, transaction: SupportTipTransaction? = nil, productID: String? = nil) {
    guard ProcessInfo.processInfo.arguments.contains("--support-tip-storekit-test") else { return }
    var fields = [
      "origin": origin,
      "productID": transaction?.productID ?? productID ?? "",
      "purchaseMessage": purchaseMessage ?? "<nil>",
      "isPurchasing": String(isPurchasing),
      "celebrationCount": String(celebrationCount)
    ]
    if let transaction {
      fields["id"] = String(transaction.id)
      fields["isConsumable"] = String(transaction.isConsumable)
      fields["isSubscription"] = String(transaction.isSubscription)
      fields["isRevoked"] = String(transaction.isRevoked)
    }
    supportTipDiagnosticReceipt(event, fields: fields)
  }
  #endif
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

  private func transactionStream(_ sequence: StoreKit.Transaction.Transactions, origin: String) -> AsyncStream<SupportTipVerification> {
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

  private static func map(_ verification: VerificationResult<StoreKit.Transaction>, origin: String) -> SupportTipVerification {
    switch verification {
    case .verified(let transaction):
      #if DEBUG && os(iOS) && targetEnvironment(simulator)
      let nativeToken = ProcessInfo.processInfo.arguments.contains("--support-tip-storekit-test") ? UUID().uuidString : ""
      let nativeFields = [
        "origin": origin, "nativeToken": nativeToken, "id": String(transaction.id),
        "originalID": String(transaction.originalID), "productID": transaction.productID,
        "isConsumable": String(transaction.productType == .consumable),
        "isSubscription": String(transaction.productType == .autoRenewable),
        "isRevoked": String(transaction.revocationDate != nil)
      ]
      supportTipDiagnosticReceipt("native.map.verified", fields: nativeFields)
      #endif
      return .verified(SupportTipTransaction(
        id: transaction.id,
        productID: transaction.productID,
        isConsumable: transaction.productType == .consumable,
        isSubscription: transaction.productType == .autoRenewable,
        isRevoked: transaction.revocationDate != nil,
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
      supportTipDiagnosticReceipt("native.map.unverified", fields: [
        "origin": origin, "id": String(transaction.id), "originalID": String(transaction.originalID),
        "productID": transaction.productID,
        "isConsumable": String(transaction.productType == .consumable),
        "isSubscription": String(transaction.productType == .autoRenewable),
        "isRevoked": String(transaction.revocationDate != nil)
      ])
      #endif
      return .unverified(productID: transaction.productID)
    }
  }
}

#if DEBUG && os(iOS) && targetEnvironment(simulator)
nonisolated private func supportTipDiagnosticReceipt(_ event: String, fields: [String: String]) {
  guard ProcessInfo.processInfo.arguments.contains("--support-tip-storekit-test") else { return }
  var receipt = fields
  receipt["event"] = event
  guard let data = try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]),
        let json = String(data: data, encoding: .utf8) else { return }
  print("SupportTipStoreDiagnosticReceipt \(json)")
}
#endif
