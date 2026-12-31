import Foundation
import Petrel
import PetrelCatbird

// MARK: - Scene Members on Cards and in the Scene Sheet

extension SceneOnboardingViewModel {
  /// How many of a scene's accounts its card shows. A live server puts the accounts a pick follows
  /// first, so these faces are the start of what picking the scene adds to the lineup.
  public static let cardFaceCount = 6

  /// The scene sheet's member list split where the lineup stops: the accounts a pick follows, then
  /// the rest of the scene.
  public struct PeekMemberSections: Sendable {
    /// Accounts picking this scene follows. Empty when the server does not report a lineup size.
    public let lineup: [BlueCatbirdIntelDefs.CommunityMemberRef]
    /// The rest of the scene, or every member when the server does not report a lineup size.
    public let more: [BlueCatbirdIntelDefs.CommunityMemberRef]
    /// The lineup size the server reported, before any accounts the viewer follows or has blocked
    /// were left out; nil when the server does not report one.
    public let lineupCount: Int?
  }

  /// The faces on a scene card: the accounts picking the scene follows, as far as their profiles
  /// are in, and how many more are still loading.
  public struct SceneCardFaces: Sendable, Equatable {
    public let profiles: [HydratedRecommendedProfile]
    public let loadingCount: Int

    public static let none = SceneCardFaces(profiles: [], loadingCount: 0)

    public var isEmpty: Bool { profiles.isEmpty && loadingCount == 0 }
  }

  /// Asks for the profiles behind a card's faces. Cards that appear together are looked up together.
  public func requestSampleProfiles(for community: BlueCatbirdIntelDefs.CommunitySummary) {
    guard isLiveEngine else { return }
    sceneProfiles.request(Array(community.sampleAccountDids.prefix(Self.cardFaceCount)))
  }

  /// The faces a card shows, in the server's order. Accounts the viewer already follows, blocks or
  /// mutes—and mismatched commentators/journalists in practitioner communities—are left out,
  /// matching what the lineup offers. Only a live server orders a scene's accounts by what a pick
  /// follows, so other servers get no faces.
  public func sampleFaces(for community: BlueCatbirdIntelDefs.CommunitySummary) -> SceneCardFaces {
    guard isLiveEngine else { return .none }
    let dids = Array(community.sampleAccountDids.prefix(Self.cardFaceCount))
    let rawProfiles = sceneProfiles.profilesToFollow(for: dids)
    let rankedProfiles = CommunityMemberRelevanceClassifier.filterAndRankProfiles(
      rawProfiles,
      for: community
    )
    return SceneCardFaces(
      profiles: rankedProfiles,
      loadingCount: dids.filter { !sceneProfiles.isSettled($0) }.count
    )
  }

  /// Asks for the profiles of the open sheet's members in the batch that holds `did`, so rows
  /// further down the list load as they scroll into view.
  public func requestPeekProfiles(aroundMember did: String) {
    guard let members = activePeek?.members,
          let index = members.firstIndex(where: { $0.did.didString() == did }) else { return }
    let batchStart = (index / SceneProfileStore.batchSize) * SceneProfileStore.batchSize
    let batchEnd = min(batchStart + SceneProfileStore.batchSize, members.count)
    sceneProfiles.request(members[batchStart..<batchEnd].map(\.did))
  }

  /// The open sheet's members, split where picking the scene stops adding accounts. Hearting or
  /// un-hearting the scene while the sheet is open moves the split.
  public var peekMemberSections: PeekMemberSections? {
    guard let peek = activePeek else { return nil }
    let weight = selectionWeight(for: peek.community.communityId)
    let lineupCount = weight >= 2 ? peek.boostedLineupCount ?? peek.defaultLineupCount : peek.defaultLineupCount
    let postsByAuthor = Dictionary(grouping: peek.posts, by: \.authorDID).mapValues { $0.map(\.text) }
    return Self.splitPeekMembers(
      // Keep pending references for lazy loading, never expose a settled lookup
      // that did not establish a visible profile.
      peek.members.filter {
        !sceneProfiles.isSettled($0.did) || sceneProfiles.profilesByDID[$0.did.didString()] != nil
      },
      lineupCount: lineupCount,
      profilesByDID: sceneProfiles.profilesByDID,
      excludedDIDs: excludedDIDs,
      community: peek.community,
      postsByAuthorDID: postsByAuthor
    )
  }

  /// Splits a scene's ordered members into the accounts a pick follows and the rest.
  ///
  /// The lineup takes members in order and passes over anyone the viewer already follows or blocks
  /// or mutes—plus mismatched commentators/journalists in practitioner communities when `community`
  /// is supplied—so the first section matches what the lineup shows for this scene.
  nonisolated public static func splitPeekMembers(
    _ members: [BlueCatbirdIntelDefs.CommunityMemberRef],
    lineupCount: Int?,
    profilesByDID: [String: HydratedRecommendedProfile],
    excludedDIDs: Set<String> = [],
    community: BlueCatbirdIntelDefs.CommunitySummary? = nil,
    postsByAuthorDID: [String: [String]] = [:]
  ) -> PeekMemberSections {
    let descriptor = community.map { CommunityMemberRelevanceClassifier.CommunityDescriptor(summary: $0) }
    var scored: [(index: Int, member: BlueCatbirdIntelDefs.CommunityMemberRef, rankTier: Int)] = []
    scored.reserveCapacity(members.count)

    for (index, member) in members.enumerated() {
      let did = member.did.didString()
      // An account the viewer swapped out of the lineup is not offered again.
      if excludedDIDs.contains(did) { continue }
      if let profile = profilesByDID[did] {
        if profile.alreadyFollowing || profile.isBlockedOrMuted { continue }
        if let descriptor {
          let assessment = CommunityMemberRelevanceClassifier.assess(
            member: .init(
              profile: profile,
              memberRef: member,
              samplePostTexts: postsByAuthorDID[did] ?? []
            ),
            in: descriptor
          )
          if assessment.shouldExclude { continue }
          scored.append((index, member, assessment.rankTier))
        } else {
          scored.append((index, member, 0))
        }
      } else {
        scored.append((index, member, 1))
      }
    }

    let offered: [BlueCatbirdIntelDefs.CommunityMemberRef]
    if descriptor != nil {
      offered = scored.sorted { lhs, rhs in
        if lhs.rankTier != rhs.rankTier { return lhs.rankTier < rhs.rankTier }
        return lhs.index < rhs.index
      }.map(\.member)
    } else {
      offered = scored.map(\.member)
    }

    guard let lineupCount else {
      return PeekMemberSections(lineup: [], more: offered, lineupCount: nil)
    }
    let split = min(max(lineupCount, 0), offered.count)
    return PeekMemberSections(
      lineup: Array(offered[..<split]),
      more: Array(offered[split...]),
      lineupCount: lineupCount
    )
  }

  /// Heading over the sheet's first section of accounts in the group.
  public func peekLineupHeading(count: Int) -> String {
    guard let communityId = activePeek?.community.communityId,
          selectionWeight(for: communityId) > 0 else {
      return String(
        localized: "Top accounts in this group (\(count))",
        comment: "Section heading in scene peek sheet before group is picked — variable is member count."
      )
    }
    return String(
      localized: "Suggested in this group (\(count))",
      comment: "Section heading in scene peek sheet after group is picked — variable is member count."
    )
  }

  // MARK: - Copy

  /// What a member's tier means to a viewer: how big an account it is within its scene, in the
  /// lineup's own terms.
  nonisolated public static func tierLabel(_ tier: String?) -> String? {
    switch tier {
    case "headliner":
      String(localized: "Headliner", comment: "Badge label for a top-tier prominent member of a community scene.")
    case "core":
      String(localized: "Regular", comment: "Badge label for a core regular member of a community scene.")
    case "rising":
      String(localized: "Rising", comment: "Badge label for an emerging member of a community scene.")
    default:
      nil
    }
  }

  /// "You already follow N here", or nil when the server reports none or does not report a count.
  nonisolated public static func alreadyFollowingLine(count: Int?) -> String? {
    guard let count, count > 0 else { return nil }
    return String(
      localized: "You already follow \(count) here",
      comment: "Note on a community scene card showing how many members the viewer already follows — variable is account count."
    )
  }
}
