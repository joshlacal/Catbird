import Foundation
import Observation
import OSLog
import Petrel

@MainActor
@Observable
final class ActivitySubscriptionService {
  struct SubscriptionEntry: Identifiable {
    struct ProfileSummary {
      let did: String
      let handle: String
      let displayName: String?
      let avatar: URI?

      var displayNameOrHandle: String {
        if let trimmed = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
          return trimmed
        }
        return "@" + handle
      }
    }

    var profile: ProfileSummary
    var subscription: AppBskyNotificationDefs.ActivitySubscription?

    var id: String { profile.did }
  }

  enum ServiceError: Error, LocalizedError {
    case clientUnavailable
    case invalidResponse(Int)
    case profileLookupFailed

    var errorDescription: String? {
      switch self {
      case .clientUnavailable:
        return String(
          localized: "You’re signed out. Sign in again to manage activity alerts.",
          comment: "Error message when managing activity alerts while signed out"
        )
      case .invalidResponse:
        return String(
          localized: "Couldn’t reach Bluesky. Try again.",
          comment: "Error message when the activity subscriptions API returns an unexpected status"
        )
      case .profileLookupFailed:
        return String(
          localized: "Couldn’t load this profile. Try again.",
          comment: "Error message when fetching a subscribed user's profile fails"
        )
      }
    }
  }

  private let logger = Logger(subsystem: "blue.catbird", category: "ActivitySubscriptionService")
  private var client: ATProtoClient?
  @ObservationIgnored private var notificationManager: NotificationManager?

  private(set) var subscriptions: [SubscriptionEntry] = []
  private(set) var isLoading = false
  /// Whether the list has arrived once: only then does an empty one mean that there is nobody.
  private(set) var hasLoaded = false
  private(set) var lastError: Error?
  private(set) var pendingUpdates: Set<String> = []

  private var subscriptionLookup: [String: AppBskyNotificationDefs.ActivitySubscription] = [:]

  // A partial page cannot tell us whether an omitted profile has alerts enabled.
  private var hasCompleteList = false
  @ObservationIgnored private var clientGeneration: UInt64 = 0
  @ObservationIgnored private var updatedDuringRefresh: Set<String> = []

  @MainActor
  init(client: ATProtoClient?, notificationManager: NotificationManager? = nil) {
    self.client = client
    self.notificationManager = notificationManager
  }

  func updateClient(_ newClient: ATProtoClient?) {
    client = newClient
    resetState()
  }

  func updateNotificationManager(_ newManager: NotificationManager?) {
    notificationManager = newManager
  }

  func resetState() {
    clientGeneration &+= 1
    updatedDuringRefresh.removeAll()
    hasCompleteList = false
    subscriptions = []
    subscriptionLookup = [:]
    lastError = nil
    isLoading = false
    hasLoaded = false
    pendingUpdates = []
  }

  func refreshSubscriptions(limit: Int = 50) async {
    guard let client else {
      lastError = ServiceError.clientUnavailable
      return
    }

    if isLoading { return }

    let generation = clientGeneration
    isLoading = true
    lastError = nil

    defer {
      if clientGeneration == generation {
        isLoading = false
        updatedDuringRefresh.removeAll()
      }
    }

    do {
      let params = AppBskyNotificationListActivitySubscriptions.Parameters(limit: limit)
      // Opts out of Petrel's GET coalescing so an account switch can cancel a held read.
      let (code, data) = try await NetworkService.withResponseLimits(.default) {
        try await client.app.bsky.notification.listActivitySubscriptions(input: params)
      }

      guard generation == clientGeneration, !Task.isCancelled else { return }
      guard code == 200, let output = data else {
        logger.error("listActivitySubscriptions returned HTTP \(code, privacy: .public)")
        throw ServiceError.invalidResponse(code)
      }

      // Keep newer writes (including Off) without dropping other profiles from this response.
      let complete = output.cursor?.isEmpty ?? true
      var lookup = complete ? subscriptionLookup.filter { updatedDuringRefresh.contains($0.key) } : subscriptionLookup
      var entries = subscriptions.filter { updatedDuringRefresh.contains($0.id) }

      for profile in output.subscriptions {
        let summary = makeSummary(from: profile)
        guard !updatedDuringRefresh.contains(summary.did) else { continue }
        let subscription = profile.viewer?.activitySubscription
        lookup[summary.did] = subscription
        entries.append(SubscriptionEntry(profile: summary, subscription: subscription))
      }

      hasCompleteList = complete
      subscriptionLookup = lookup
      subscriptions = entries.sorted {
        $0.profile.displayNameOrHandle.localizedCaseInsensitiveCompare($1.profile.displayNameOrHandle) == .orderedAscending
      }
      hasLoaded = true
    } catch {
      guard generation == clientGeneration, !Task.isCancelled else { return }
      logger.error("Failed to refresh activity subscriptions: \(error.localizedDescription)")
      lastError = error
    }
  }

  func subscription(
    for did: String, fallback: AppBskyNotificationDefs.ActivitySubscription? = nil
  ) -> AppBskyNotificationDefs.ActivitySubscription? {
    guard let known = subscriptionLookup[did] else {
      return hasCompleteList ? nil : fallback
    }
    return isActive(known) ? known : nil
  }

  func isUpdating(did: String) -> Bool {
    pendingUpdates.contains(did)
  }

  @discardableResult
  func setSubscription(for did: String, posts: Bool, replies: Bool) async throws -> AppBskyNotificationDefs.ActivitySubscription? {
    guard let client else {
      throw ServiceError.clientUnavailable
    }

    let generation = clientGeneration
    guard pendingUpdates.insert(did).inserted else { throw CancellationError() }
    defer {
      if generation == clientGeneration { pendingUpdates.remove(did) }
    }

    let subject = try DID(didString: did)
    let input = AppBskyNotificationPutActivitySubscription.Input(
      subject: subject,
      activitySubscription: AppBskyNotificationDefs.ActivitySubscription(post: posts, reply: replies)
    )

    let (code, response) = try await client.app.bsky.notification.putActivitySubscription(input: input)

    guard generation == clientGeneration else { throw CancellationError() }
    try Task.checkCancellation()
    guard (200 ... 299).contains(code) else {
      logger.error("putActivitySubscription returned HTTP \(code, privacy: .public)")
      throw ServiceError.invalidResponse(code)
    }

    // Keep a confirmed Off distinct from a profile we have not looked up yet.
    let confirmed = response?.activitySubscription ?? input.activitySubscription
    if isLoading { updatedDuringRefresh.insert(did) }
    subscriptionLookup[did] = confirmed
    try await apply(updateFor: did, subscription: confirmed, generation: generation)
    return subscription(for: did)
  }

  func clearSubscription(for did: String) async throws {
    _ = try await setSubscription(for: did, posts: false, replies: false)
  }

  private func apply(
    updateFor did: String, subscription: AppBskyNotificationDefs.ActivitySubscription, generation: UInt64
  ) async throws {
    guard isActive(subscription) else {
      subscriptions.removeAll { $0.id == did }
      return
    }

    if let index = subscriptions.firstIndex(where: { $0.id == did }) {
      subscriptions[index].subscription = subscription
      return
    }

    let loaded = try await loadProfileSummary(for: did)
    guard generation == clientGeneration else { throw CancellationError() }
    try Task.checkCancellation()
    guard let profile = loaded else { throw ServiceError.profileLookupFailed }
    guard !subscriptions.contains(where: { $0.id == did }), let subscription = self.subscription(for: did) else {
      return
    }

    subscriptions.append(SubscriptionEntry(profile: profile, subscription: subscription))
    subscriptions.sort {
      $0.profile.displayNameOrHandle.localizedCaseInsensitiveCompare($1.profile.displayNameOrHandle) == .orderedAscending
    }
  }

  private func isActive(_ subscription: AppBskyNotificationDefs.ActivitySubscription) -> Bool {
    subscription.post || subscription.reply
  }

  private func makeSummary(from profile: AppBskyActorDefs.ProfileView) -> SubscriptionEntry.ProfileSummary {
    SubscriptionEntry.ProfileSummary(
      did: profile.did.didString(),
      handle: profile.handle.description,
      displayName: profile.displayName,
      avatar: profile.avatar
    )
  }

  private func makeSummary(from profile: AppBskyActorDefs.ProfileViewDetailed) -> SubscriptionEntry.ProfileSummary {
    SubscriptionEntry.ProfileSummary(
      did: profile.did.didString(),
      handle: profile.handle.description,
      displayName: profile.displayName,
      avatar: profile.avatar
    )
  }

  private func loadProfileSummary(for did: String) async throws -> SubscriptionEntry.ProfileSummary? {
    guard let client else { return nil }
    let params = AppBskyActorGetProfile.Parameters(actor: try ATIdentifier(string: did))
    let (code, profile) = try await client.app.bsky.actor.getProfile(input: params)
    guard code == 200, let profile else {
      return nil
    }
    return makeSummary(from: profile)
  }

  @MainActor
  func requestImmediateSync() async {
    await refreshSubscriptions()
  }

  @MainActor
  func pushAllSubscriptionsToNotificationServer() async {
    await refreshSubscriptions()
  }
}
