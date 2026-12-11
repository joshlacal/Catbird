import Foundation
import Observation
import OSLog
import StoreKit

enum SupportProductKind: String, Equatable, Sendable {
  case consumableTip
  case recurringSubscription
}

enum SupportSubscriptionPeriod: String, Equatable, Sendable {
  case monthly
  case yearly
}

struct SupportTipProduct: Identifiable, Equatable, Sendable {
  let id: String
  let displayName: String
  let displayPrice: String
  let price: Decimal
  let kind: SupportProductKind
  let subscriptionPeriod: SupportSubscriptionPeriod?

  var isSubscription: Bool { kind == .recurringSubscription }

  init(
    id: String,
    displayName: String,
    displayPrice: String,
    price: Decimal,
    kind: SupportProductKind = .consumableTip,
    subscriptionPeriod: SupportSubscriptionPeriod? = nil
  ) {
    self.id = id
    self.displayName = displayName
    self.displayPrice = displayPrice
    self.price = price
    self.kind = kind
    self.subscriptionPeriod = subscriptionPeriod
  }
}

struct SupportTipTransaction: Sendable {
  let id: UInt64
  let productID: String
  let isConsumable: Bool
  let isAutoRenewable: Bool
  let isRevoked: Bool
  let purchaseDate: Date
  let expirationDate: Date?
  let finish: @Sendable () async -> Void

  init(
    id: UInt64,
    productID: String,
    isConsumable: Bool,
    isAutoRenewable: Bool = false,
    isRevoked: Bool,
    purchaseDate: Date = Date(),
    expirationDate: Date? = nil,
    finish: @escaping @Sendable () async -> Void
  ) {
    self.id = id
    self.productID = productID
    self.isConsumable = isConsumable
    self.isAutoRenewable = isAutoRenewable
    self.isRevoked = isRevoked
    self.purchaseDate = purchaseDate
    self.expirationDate = expirationDate
    self.finish = finish
  }
}

struct ActiveSupporterSubscription: Equatable, Sendable {
  let productID: String
  let purchaseDate: Date?
  let expirationDate: Date?

  var period: SupportSubscriptionPeriod? {
    if productID == SupportTipStore.yearlySubscriptionID { return .yearly }
    if productID == SupportTipStore.monthlySubscriptionID { return .monthly }
    return nil
  }
}

enum SupporterStatus: Equatable, Sendable {
  case none
  case pastSupporter
  case activeSubscriber(ActiveSupporterSubscription)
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
    persistence: LocalAndCloudSupportPersistence()
  )
  /// Shown once a tip or subscription has been delivered and finished.
  static let thanksMessage = "Thanks for your support!"
  static let monthlySubscriptionID = "blue.catbird.support.monthly"
  static let yearlySubscriptionID = "blue.catbird.support.yearly"
  static let tipProductIDs: Set<String> = [
    "blue.catbird.support.onetime.small",
    "blue.catbird.support.onetime.medium",
    "blue.catbird.support.onetime.large",
    "blue.catbird.support.onetime.extralarge"
  ]
  static let subscriptionProductIDs: Set<String> = [
    monthlySubscriptionID,
    yearlySubscriptionID
  ]
  static let productIDs: Set<String> = tipProductIDs.union(subscriptionProductIDs)

  enum LoadState: Equatable {
    case idle, loading, loaded, unavailable, failed
  }

  private(set) var products: [SupportTipProduct] = []
  private(set) var loadState: LoadState = .idle
  private(set) var purchasingProductID: String?
  private(set) var isRestoring = false
  private(set) var purchaseMessage: String?
  /// Monotonic counter incremented on every newly completed, non-revoked tip or subscription.
  private(set) var celebrationCount = 0
  private(set) var recognition: SupporterRecognitionRecord
  private(set) var activeSubscription: ActiveSupporterSubscription?

  var subscriptionProducts: [SupportTipProduct] {
    products.filter { $0.kind == .recurringSubscription }
      .sorted { $0.price == $1.price ? $0.id < $1.id : $0.price < $1.price }
  }

  var tipProducts: [SupportTipProduct] {
    products.filter { $0.kind == .consumableTip }
      .sorted { $0.price == $1.price ? $0.id < $1.id : $0.price < $1.price }
  }

  var isPurchasing: Bool { purchasingProductID != nil }
  var isLoadingProducts: Bool { loadState == .loading }
  var isActiveSubscriber: Bool { activeSubscription != nil }

  var supporterStatus: SupporterStatus {
    if let activeSubscription {
      return .activeSubscriber(activeSubscription)
    }
    if recognition.hasTips {
      return .pastSupporter
    }
    return .none
  }

  var isSupporter: Bool { supporterStatus != .none }
  var totalTipCount: Int { recognition.totalTipCount }
  var supporterSince: Date? { recognition.supporterSince }
  var latestContributionDate: Date? { recognition.latestContributionDate }

  @ObservationIgnored private let client: any SupportTipClient
  @ObservationIgnored private let persistence: any SupportRecognitionPersistence
  @ObservationIgnored private let now: @Sendable () -> Date
  @ObservationIgnored private var transactionTask: Task<Void, Never>?
  @ObservationIgnored private var unfinishedTask: Task<Void, Never>?
  @ObservationIgnored private var storefrontTask: Task<Void, Never>?
  @ObservationIgnored private var entitlementTask: Task<Void, Never>?
  @ObservationIgnored private var externalPersistenceTask: Task<Void, Never>?
  @ObservationIgnored private var productLoadTask: Task<Void, Never>?
  /// Transactions this store has finished and acknowledged; a later delivery of one is not a new tip.
  @ObservationIgnored private(set) var handledTransactionIDs: Set<UInt64> = []
  /// Revoked transaction IDs already processed so a revoked update for an earlier handled ID is processed once.
  @ObservationIgnored private var handledRevokedTransactionIDs: Set<UInt64> = []
  @ObservationIgnored private var transactionCompletionTasks: [UInt64: Task<Void, Never>] = [:]
  @ObservationIgnored private var reloadRequested = false
  private static let logger = Logger(subsystem: "blue.catbird", category: "SupportTipStore")

  init(
    client: any SupportTipClient,
    persistence: (any SupportRecognitionPersistence)? = nil,
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.client = client
    let resolvedPersistence = persistence ?? InMemorySupportPersistence()
    self.persistence = resolvedPersistence
    self.now = now

    let loadedRecord = resolvedPersistence.load()
    self.recognition = loadedRecord
    if let cachedID = loadedRecord.cachedSubscriptionProductID,
       Self.subscriptionProductIDs.contains(cachedID) {
      let currentDate = now()
      if let exp = loadedRecord.cachedSubscriptionExpirationDate, exp <= currentDate {
        self.activeSubscription = nil
      } else {
        self.activeSubscription = ActiveSupporterSubscription(
          productID: cachedID,
          purchaseDate: loadedRecord.latestContributionDate,
          expirationDate: loadedRecord.cachedSubscriptionExpirationDate
        )
      }
    } else {
      self.activeSubscription = nil
    }
  }

  deinit {
    transactionTask?.cancel()
    unfinishedTask?.cancel()
    storefrontTask?.cancel()
    entitlementTask?.cancel()
    externalPersistenceTask?.cancel()
    productLoadTask?.cancel()
  }

  func start() {
    guard transactionTask == nil else { return }
    let updates = client.transactionUpdates()
    let unfinished = client.unfinishedTransactions()
    let storefronts = client.storefrontUpdates()
    let externalChanges = persistence.externalChanges()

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
    storefrontTask = Task { [weak self] in
      for await _ in storefronts {
        guard !Task.isCancelled else { break }
        await self?.loadProducts(forceReload: true)
      }
    }
    entitlementTask = Task { [weak self] in
      guard !Task.isCancelled else { return }
      await self?.reconcileEntitlements()
    }
    externalPersistenceTask = Task { [weak self] in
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
    guard !isPurchasing, !isLoadingProducts, !isRestoring else { return }
    guard Self.productIDs.contains(product.id), products.contains(product) else {
      purchaseMessage = product.isSubscription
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
        purchaseMessage = product.isSubscription
          ? "Your supporter subscription is pending approval. Thanks for your support!"
          : "Your tip is pending approval. Thanks for your support!"
      case .cancelled:
        break
      }
    } catch StoreKitError.userCancelled {
      // Dismissing the App Store sheet is an ordinary exit, not a purchase failure.
    } catch {
      Self.logger.error("Support purchase failed: \(String(describing: error), privacy: .public)")
      purchaseMessage = product.isSubscription
        ? "Your subscription couldn’t be completed. Please try again."
        : "Your tip couldn’t be completed. Please try again."
    }
  }

  func restorePurchases() async {
    start()
    guard !isRestoring, !isPurchasing else { return }
    isRestoring = true
    purchaseMessage = nil
    defer { isRestoring = false }

    do {
      try await client.syncAppStore()
      mergeExternalRecognition(persistence.synchronize())
      await reconcileEntitlements()
      if activeSubscription != nil {
        purchaseMessage = "Your supporter subscription has been restored."
      } else if recognition.hasTips {
        purchaseMessage = "Your supporter status is up to date."
      } else {
        purchaseMessage = "No active subscriptions were found to restore."
      }
    } catch StoreKitError.userCancelled {
      // Dismissing the Apple Account sign-in prompt is not an error.
    } catch {
      Self.logger.error("Restore purchases failed: \(String(describing: error), privacy: .public)")
      purchaseMessage = "Purchases couldn’t be restored. Please try again."
    }
  }

  func refreshEntitlements() async {
    start()
    await reconcileEntitlements()
  }

  private func reconcileEntitlements() async {
    let currentDate = now()
    var bestSubscription: ActiveSupporterSubscription?

    for await verification in client.currentEntitlements() {
      guard !Task.isCancelled else { return }
      guard case .verified(let transaction) = verification else { continue }
      guard Self.subscriptionProductIDs.contains(transaction.productID),
            transaction.isAutoRenewable,
            !transaction.isRevoked else {
        continue
      }
      if let expirationDate = transaction.expirationDate, expirationDate <= currentDate {
        continue
      }
      let candidate = ActiveSupporterSubscription(
        productID: transaction.productID,
        purchaseDate: transaction.purchaseDate,
        expirationDate: transaction.expirationDate
      )
      if let existing = bestSubscription {
        if Self.isPreferredSubscription(candidate, over: existing) {
          bestSubscription = candidate
        }
      } else {
        bestSubscription = candidate
      }
    }

    activeSubscription = bestSubscription
    var updated = recognition
    if let bestSubscription {
      updated.cachedSubscriptionProductID = bestSubscription.productID
      updated.cachedSubscriptionExpirationDate = bestSubscription.expirationDate
      if let purchaseDate = bestSubscription.purchaseDate {
        updated.supporterSince = Self.earliestDate(updated.supporterSince, purchaseDate)
        updated.latestContributionDate = Self.latestDate(updated.latestContributionDate, purchaseDate)
      }
    } else {
      updated.cachedSubscriptionProductID = nil
      updated.cachedSubscriptionExpirationDate = nil
    }

    if updated != recognition {
      recognition = updated
      persistence.save(updated)
    }
  }

  private func handle(_ verification: SupportTipVerification, origin: String) async {
    switch verification {
    case .verified(let transaction):
      #if DEBUG && os(iOS) && targetEnvironment(simulator)
      receipt("delivery", origin: origin, transaction: transaction)
      #endif
      let isApprovedTip = Self.tipProductIDs.contains(transaction.productID) && transaction.isConsumable
      let isApprovedSubscription = Self.subscriptionProductIDs.contains(transaction.productID) && transaction.isAutoRenewable
      guard isApprovedTip || isApprovedSubscription else { return }

      // Purchase, updates, and launch reconciliation can deliver the same transaction.
      // Every caller must await the same finish and state update before returning.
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

      if transaction.isRevoked {
        guard !handledRevokedTransactionIDs.contains(transaction.id) else {
          #if DEBUG && os(iOS) && targetEnvironment(simulator)
          receipt("dedupe.handled.skip", origin: origin, transaction: transaction)
          #endif
          return
        }
      } else if handledTransactionIDs.contains(transaction.id) {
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
        if transaction.isRevoked {
          self.handledRevokedTransactionIDs.insert(transaction.id)
        }
        self.transactionCompletionTasks[transaction.id] = nil
        await self.applyVerifiedTransaction(
          transaction,
          isApprovedTip: isApprovedTip,
          isApprovedSubscription: isApprovedSubscription
        )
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

  private func applyVerifiedTransaction(
    _ transaction: SupportTipTransaction,
    isApprovedTip: Bool,
    isApprovedSubscription: Bool
  ) async {
    if isApprovedTip {
      if transaction.isRevoked {
        var updated = recognition
        if updated.recordedTipTransactionIDs.remove(transaction.id) != nil {
          updated.totalTipCount = max(0, updated.totalTipCount - 1)
          recognition = updated
          persistence.save(updated)
        }
        purchaseMessage = "The App Store updated your tip."
      } else {
        var updated = recognition
        if updated.recordedTipTransactionIDs.insert(transaction.id).inserted {
          updated.totalTipCount += 1
        }
        updated.supporterSince = Self.earliestDate(updated.supporterSince, transaction.purchaseDate)
        updated.latestContributionDate = Self.latestDate(updated.latestContributionDate, transaction.purchaseDate)
        recognition = updated
        persistence.save(updated)
        purchaseMessage = SupportTipStore.thanksMessage
        celebrationCount += 1
      }
      return
    }

    if isApprovedSubscription {
      if transaction.isRevoked {
        await reconcileEntitlements()
        if activeSubscription?.productID == transaction.productID {
          activeSubscription = nil
          var updated = recognition
          updated.cachedSubscriptionProductID = nil
          updated.cachedSubscriptionExpirationDate = nil
          recognition = updated
          persistence.save(updated)
        }
        purchaseMessage = "Your supporter subscription was updated by the App Store."
        return
      }

      let currentDate = now()
      if let expirationDate = transaction.expirationDate, expirationDate <= currentDate {
        await reconcileEntitlements()
        return
      }

      let candidate = ActiveSupporterSubscription(
        productID: transaction.productID,
        purchaseDate: transaction.purchaseDate,
        expirationDate: transaction.expirationDate
      )
      if let existing = activeSubscription {
        if Self.isPreferredSubscription(candidate, over: existing)
          || existing.productID == candidate.productID {
          activeSubscription = candidate
        }
      } else {
        activeSubscription = candidate
      }

      var updated = recognition
      updated.supporterSince = Self.earliestDate(updated.supporterSince, transaction.purchaseDate)
      updated.latestContributionDate = Self.latestDate(updated.latestContributionDate, transaction.purchaseDate)
      updated.cachedSubscriptionProductID = activeSubscription?.productID
      updated.cachedSubscriptionExpirationDate = activeSubscription?.expirationDate
      recognition = updated
      persistence.save(updated)
      purchaseMessage = SupportTipStore.thanksMessage
      celebrationCount += 1
    }
  }

  private func mergeExternalRecognition(_ incoming: SupporterRecognitionRecord) {
    let merged = recognition.merged(with: incoming)
    var adjusted = merged
    // StoreKit entitlements remain authoritative for active subscription status in this session.
    adjusted.cachedSubscriptionProductID = activeSubscription?.productID
    adjusted.cachedSubscriptionExpirationDate = activeSubscription?.expirationDate
    if adjusted != recognition {
      recognition = adjusted
      persistence.save(adjusted)
    }
  }

  private static func isPreferredSubscription(
    _ candidate: ActiveSupporterSubscription,
    over existing: ActiveSupporterSubscription
  ) -> Bool {
    switch (candidate.expirationDate, existing.expirationDate) {
    case let (lhs?, rhs?) where lhs != rhs:
      return lhs > rhs
    case (nil, .some):
      return true
    case (.some, nil):
      return false
    default:
      if candidate.period == .yearly && existing.period == .monthly {
        return true
      }
      if let lhsDate = candidate.purchaseDate, let rhsDate = existing.purchaseDate {
        return lhsDate > rhsDate
      }
      return false
    }
  }

  private static func earliestDate(_ lhs: Date?, _ rhs: Date) -> Date {
    guard let lhs else { return rhs }
    return min(lhs, rhs)
  }

  private static func latestDate(_ lhs: Date?, _ rhs: Date) -> Date {
    guard let lhs else { return rhs }
    return max(lhs, rhs)
  }

  #if DEBUG
  func resetRecognitionForTesting() {
    recognition = SupporterRecognitionRecord()
    activeSubscription = nil
    handledTransactionIDs = []
    handledRevokedTransactionIDs = []
    celebrationCount = 0
    purchaseMessage = nil
    persistence.save(recognition)
  }
  #endif

  #if DEBUG && os(iOS) && targetEnvironment(simulator)
  private func receipt(_ event: String, origin: String, transaction: SupportTipTransaction? = nil, productID: String? = nil) {
    guard ProcessInfo.processInfo.arguments.contains("--support-tip-storekit-test") else { return }
    var fields = [
      "origin": origin,
      "productID": transaction?.productID ?? productID ?? "",
      "purchaseMessage": purchaseMessage ?? "<nil>",
      "isPurchasing": String(isPurchasing)
    ]
    if let transaction {
      fields["id"] = String(transaction.id)
      fields["isConsumable"] = String(transaction.isConsumable)
      fields["isAutoRenewable"] = String(transaction.isAutoRenewable)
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
      let kind: SupportProductKind = product.type == .autoRenewable
        ? .recurringSubscription
        : .consumableTip
      let period = Self.subscriptionPeriod(for: product)
      return SupportTipProduct(
        id: product.id,
        displayName: Self.displayName(storeName: product.displayName, productID: product.id),
        displayPrice: product.displayPrice,
        price: product.price,
        kind: kind,
        subscriptionPeriod: period
      )
    }
  }

  private static func subscriptionPeriod(for product: Product) -> SupportSubscriptionPeriod? {
    guard product.type == .autoRenewable else { return nil }
    if let unit = product.subscription?.subscriptionPeriod.unit {
      switch unit {
      case .year: return .yearly
      case .month: return .monthly
      default: break
      }
    }
    if product.id == SupportTipStore.yearlySubscriptionID { return .yearly }
    if product.id == SupportTipStore.monthlySubscriptionID { return .monthly }
    return nil
  }

  /// The store's name for a support option, or a local one when the store sends a blank name or the
  /// product ID itself (missing App Store Connect metadata), so a raw ID is never shown.
  nonisolated static func displayName(storeName: String, productID: String) -> String {
    let trimmed = storeName.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty, trimmed != productID { return trimmed }
    switch productID {
    case SupportTipStore.monthlySubscriptionID:
      return String(localized: "Support Catbird Monthly", comment: "Monthly supporter subscription name")
    case SupportTipStore.yearlySubscriptionID:
      return String(localized: "Support Catbird Yearly", comment: "Yearly supporter subscription name")
    case "blue.catbird.support.onetime.small":
      return String(localized: "Small Support", comment: "Tip jar product name")
    case "blue.catbird.support.onetime.medium":
      return String(localized: "Medium Support", comment: "Tip jar product name")
    case "blue.catbird.support.onetime.large":
      return String(localized: "Large Support", comment: "Tip jar product name")
    case "blue.catbird.support.onetime.extralarge":
      return String(localized: "Extra Large Support", comment: "Tip jar product name")
    default:
      return String(localized: "Tip", comment: "Tip jar product name fallback")
    }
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
        "isAutoRenewable": String(transaction.productType == .autoRenewable),
        "isRevoked": String(transaction.revocationDate != nil)
      ]
      supportTipDiagnosticReceipt("native.map.verified", fields: nativeFields)
      #endif
      return .verified(SupportTipTransaction(
        id: transaction.id,
        productID: transaction.productID,
        isConsumable: transaction.productType == .consumable,
        isAutoRenewable: transaction.productType == .autoRenewable,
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
        "productID": transaction.productID, "isConsumable": String(transaction.productType == .consumable),
        "isAutoRenewable": String(transaction.productType == .autoRenewable),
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
