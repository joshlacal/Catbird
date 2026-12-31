import Foundation
import Observation

/// A successful relationship check can settle a receipt even when the original
/// suggestion has disappeared. It does not authorize showing the old row.
@MainActor @Observable
final class CommunityReviewIdentity {
  typealias Target = CommunityReviewTarget

  private let people: [String: HydratedRecommendedProfile]
  private let feeds: [String: HydratedFeedOption]
  private var withheld = Set<Target>()

  init(people: [HydratedRecommendedProfile], feeds: [HydratedFeedOption]) {
    self.people = CommunityVisibility.indexed(people, by: \.did)
    self.feeds = CommunityVisibility.indexed(feeds, by: \.uri)
  }

  func canDisplay(_ target: Target) -> Bool { !withheld.contains(target) }

  func validate(
    _ eligibility: CommunityReviewEligibility, target: Target, permitted: Bool,
    resolved: CommunityVisibility.Resolved, purpose: CommunityReviewSources.Purpose
  ) -> CommunityReviewEligibility {
    // A failed lookup already hides its row as checking. Allow Check Again to recover.
    guard eligibility != .unknown else { return .unknown }
    guard permitted, matches(target, resolved: resolved), !withheld.contains(target) else {
      withheld.insert(target)
      // Preserve an independent result without exposing the stale name, avatar
      // or navigation. Never transfer an earlier selection to a changed identity.
      if purpose == .review, eligibility == .alreadySatisfied || eligibility == .pendingSync {
        return eligibility
      }
      return .unavailable
    }
    return eligibility
  }

  /// Compare only the presentation the reader chose. Counts, follow state and
  /// the local title attached to a feed can change without changing that row.
  private func matches(_ target: Target, resolved: CommunityVisibility.Resolved) -> Bool {
    switch target {
    case .follow(let did):
      guard let original = people[did], let live = resolved.people.first(where: { $0.did == did }) else {
        return false
      }
      return original.handle == live.handle && original.displayName == live.displayName
        && original.bio == live.bio && original.avatarURL == live.avatarURL
    case .pin(let uri):
      guard let original = feeds[uri], let live = resolved.feeds.first(where: { $0.uri == uri }) else {
        return false
      }
      return original.creatorHandle == live.creatorHandle && original.displayName == live.displayName
        && original.description == live.description && original.avatarURL == live.avatarURL
    }
  }
}
