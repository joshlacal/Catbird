import Foundation
import Observation
import Petrel

// MARK: - Moderation & Profile Visibility Gate

struct AtmochiVisibilityOptions: Equatable, Sendable {
  var isAvatarConcealed: Bool
  var isLabeler: Bool
  var allowsGeneralContent: Bool
  var restrictsMatureContent: Bool
}

enum AtmochiProfileVisibility {
  static func shouldDisplay(
    profile: AppBskyActorDefs.ProfileViewDetailed,
    options: AtmochiVisibilityOptions,
    moderationPolicy: ModerationPolicy
  ) -> Bool {
    guard !options.isLabeler, !options.isAvatarConcealed, options.allowsGeneralContent else {
      return false
    }
    guard BlockRelationship(viewer: profile.viewer).direction == .unknown else {
      return false
    }
    if profile.viewer?.muted == true || profile.viewer?.mutedByList != nil {
      return false
    }
    let effective = moderationPolicy.restrictingMatureContent(options.restrictsMatureContent)
    if effective.concealsAvatar(did: profile.did.didString(), labels: profile.labels) {
      return false
    }
    let decision = effective.decide(profile: profile)
    let contexts: [ModerationContext] = [
      .profileView, .profileList, .contentList, .contentMedia, .avatar
    ]
    for context in contexts {
      let moderationUI = decision.ui(context)
      if moderationUI.filter || moderationUI.blur {
        return false
      }
    }
    return true
  }
}

// MARK: - Structured Cross-Profile Cancellable Controller

@MainActor
@Observable
final class AtmochiProfilePetController {
  private let service: AtmochiPetService
  private(set) var activeOwnerDID: String?
  private(set) var displayedPet: VerifiedAtmochiPet?
  private var requestGeneration: UInt64 = 0

  init(service: AtmochiPetService = .shared) {
    self.service = service
  }

  func visiblePet(for ownerDID: String, isAllowed: Bool) -> VerifiedAtmochiPet? {
    guard isAllowed, activeOwnerDID == ownerDID else { return nil }
    return displayedPet
  }

  /// Awaited directly inside SwiftUI `.task(id:)` so profile switches, pull-to-refresh epochs,
  /// and view disappearance propagate structured task cancellation automatically while discarding
  /// any stale cross-profile response via `requestGeneration` and `activeOwnerDID`.
  func load(ownerDID: String, isAllowed: Bool, client: ATProtoClient?) async {
    requestGeneration &+= 1
    let generation = requestGeneration

    guard isAllowed else {
      activeOwnerDID = ownerDID
      displayedPet = nil
      return
    }

    if activeOwnerDID != ownerDID {
      displayedPet = nil
      activeOwnerDID = ownerDID
    }

    if let cached = await service.cachedPet(for: ownerDID) {
      guard !Task.isCancelled,
        requestGeneration == generation,
        activeOwnerDID == ownerDID
      else {
        return
      }
      displayedPet = cached
    }

    do {
      let outcome = try await service.refreshPet(for: ownerDID, client: client)
      guard !Task.isCancelled,
        requestGeneration == generation,
        activeOwnerDID == ownerDID
      else {
        return
      }
      switch outcome {
      case .present(let freshPet):
        displayedPet = freshPet
      case .notFound, .invalid:
        displayedPet = nil
      }
    } catch {
      // Cancelled or transient failure: keep verified cache hit only for the same owner, never guess.
    }
  }

  func invalidateInFlight() {
    requestGeneration &+= 1
  }
}
