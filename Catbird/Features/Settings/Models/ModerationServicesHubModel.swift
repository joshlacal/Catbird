import CatbirdShared
import Foundation
import Petrel

/// Pure domain helpers for the unified Moderation Services hub (`LabelerSettingsView`).
enum ModerationServicesHub {
  /// ATProto `atproto-accept-labelers` maximum total service count.
  static let maxActiveServices = PreferencesManager.maxAcceptedLabelers

  /// Vetted client-side starter list of active ATProto community labeler DIDs,
  /// hydrated live via `app.bsky.labeler.getServices`.
  static let starterLabelerDIDs: [String] = [
    "did:plc:bpkpvmwpd3nr2ry4btt55ack",
    "did:plc:e4elbtctnfqocyfcml6h2lf7",
    "did:plc:d2mkddsbmnrgr3domzg5qexf",
    "did:plc:gqaoe3na6isc3zyvp7iuqpu7",
    "did:plc:fmug4zegnl7lf6ljp7aokpeh"
  ]

  /// Classification for a direct handle or DID lookup when typeahead does not return an account.
  enum DirectLookupKind: Equatable, Sendable {
    case did(String)
    case handle(String)
  }

  /// Counts unique active services included in `atproto-accept-labelers` (Bluesky Moderation,
  /// Catbird Anti-Spam when active, and subscribed third-party services), capped at 20.
  static func activeServiceCount(
    subscribedDIDs: [String],
    catbirdAntiSpamEnabled: Bool
  ) -> Int {
    PreferencesManager.effectiveActiveLabelerCount(
      subscribedDIDs: subscribedDIDs,
      includeCatbirdSpamLabeler: catbirdAntiSpamEnabled
    )
  }

  /// Returns `true` when Catbird Anti-Spam can be enabled without exceeding the 20-service cap
  /// or silently dropping any user-subscribed labeler.
  static func canEnableCatbirdAntiSpam(
    subscribedDIDs: [String],
    currentlyEnabled: Bool
  ) -> Bool {
    if currentlyEnabled { return true }
    let catbirdDID = AutomatedFunnelLabelPolicy.primaryLabelerDID
    if subscribedDIDs.contains(catbirdDID) { return true }
    return activeServiceCount(subscribedDIDs: subscribedDIDs, catbirdAntiSpamEnabled: false)
      < maxActiveServices
  }

  /// Returns `true` when subscribing to `did` fits within the 20-service cap.
  static func canSubscribe(
    to did: String,
    subscribedDIDs: [String],
    catbirdAntiSpamEnabled: Bool
  ) -> Bool {
    if did == ModerationPrefs.blueskyModerationDID || subscribedDIDs.contains(did) {
      return true
    }
    if did == AutomatedFunnelLabelPolicy.primaryLabelerDID, catbirdAntiSpamEnabled {
      return true
    }
    return activeServiceCount(
      subscribedDIDs: subscribedDIDs,
      catbirdAntiSpamEnabled: catbirdAntiSpamEnabled
    ) < maxActiveServices
  }

  /// Keeps only actor profiles whose `associated.labeler` flag is `true`.
  static func filterLabelerActors(
    _ actors: [AppBskyActorDefs.ProfileViewBasic]
  ) -> [AppBskyActorDefs.ProfileViewBasic] {
    actors.filter { $0.associated?.labeler == true }
  }

  /// Classifies whether `rawQuery` looks like a direct `did:` identifier or domain handle
  /// eligible for exact fallback lookup via `resolveHandle` / `getServices`.
  static func directLookupKind(for rawQuery: String) -> DirectLookupKind? {
    let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
    else { return nil }

    let lowered = trimmed.lowercased()
    if lowered.hasPrefix("did:") {
      return (try? DID(didString: trimmed)) != nil ? .did(trimmed) : nil
    }

    let handleCandidate = lowered.hasPrefix("@") ? String(lowered.dropFirst()) : lowered
    guard handleCandidate.contains("."),
      !handleCandidate.hasPrefix("."),
      !handleCandidate.hasSuffix("."),
      (try? Handle(handleString: handleCandidate)) != nil
    else { return nil }

    return .handle(handleCandidate)
  }

  /// Filters hydrated starter labelers to exclude Bluesky Moderation, Catbird Anti-Spam,
  /// and already-subscribed services while preserving `starterLabelerDIDs` order.
  static func visibleSuggestions(
    from views: [AppBskyLabelerDefs.LabelerViewDetailed],
    excluding subscribedDIDs: Set<String>
  ) -> [AppBskyLabelerDefs.LabelerViewDetailed] {
    var excluded = subscribedDIDs
    excluded.insert(ModerationPrefs.blueskyModerationDID)
    excluded.insert(AutomatedFunnelLabelPolicy.primaryLabelerDID)

    let byDID = Dictionary(
      views.map { ($0.creator.did.didString(), $0) },
      uniquingKeysWith: { first, _ in first }
    )
    return starterLabelerDIDs.compactMap { did in
      guard !excluded.contains(did) else { return nil }
      return byDID[did]
    }
  }
}
