#if canImport(FoundationModels)
import Foundation
import FoundationModels
import Petrel
import PetrelCatbird

// MARK: - Catbird groups

/// Finds groups of active accounts that post about an interest, from Catbird's intelligence
/// catalog (the same groups onboarding offers), with a few member handles per group.
@available(iOS 26.0, macOS 26.0, *)
struct CatbirdGroupsTool: Tool {
  typealias Output = String

  let name = "find_catbird_groups"
  let description = "Finds groups of active Bluesky accounts that post about a hobby, show or topic, with example accounts to follow."
  private let context: ToolContext

  init(context: ToolContext) { self.context = context }

  @Generable
  struct Arguments {
    @Guide(description: "The interest in a few plain words, for example \"backyard chickens\" or \"christmas movies\".")
    let topic: String
    @Guide(description: "Maximum groups to return.", .range(1...5))
    let limit: Int?
  }

  func call(arguments: Arguments) async throws -> String {
    try await context.read(name, startLabel: "Finding communities…") {
      try await self.fetchOutcome(arguments: arguments)
    }
  }

  func fetch(arguments: Arguments) async throws -> String {
    try await fetchOutcome(arguments: arguments).text
  }

  private func fetchOutcome(arguments: Arguments) async throws -> ToolContext.ToolReadOutcome {
    let topic = ToolFormatter.sanitize(arguments.topic, limit: 120)
    guard !topic.isEmpty else { throw BlueskyAgentError.emptyResult("groups") }
    let ceiling = context.maximumResultTokens >= 1024 ? 5 : 3
    let limit = min(max(arguments.limit ?? ceiling, 1), ceiling)

    let intelDID = CatbirdGatewayConfiguration.current.intelServiceDID
    await context.client.setServiceDID(intelDID, for: "blue.catbird.intel")
    let (code, output) = try await context.client.blue.catbird.intel.listCommunities(
      input: .init(q: topic, macroCategory: nil, sceneSlug: nil, limit: limit, cursor: nil)
    )
    guard (200...299).contains(code), let groups = output?.communities, !groups.isEmpty else {
      throw BlueskyAgentError.emptyResult("groups about \(topic)")
    }

    let shown = Array(groups.prefix(limit))
    let profilesByDID = await profilesByDID(shown.flatMap { $0.sampleAccountDids.prefix(5) })
    var lines = ["Catbird groups for \"\(topic)\":"]
    for group in shown {
      var line = "• \(ToolFormatter.sanitize(group.title, limit: 80)) (\(group.sceneTitle), \(group.eligibleCount) accounts)"
      line += "\n  \(ToolFormatter.sanitize(group.description, limit: 220))"
      let hydrated = group.sampleAccountDids.prefix(5).compactMap { profilesByDID[$0.didString()] }
      let ranked = CommunityMemberRelevanceClassifier.filterAndRankProfiles(hydrated, for: group)
      let examples = ranked.prefix(3).map(\.handle)
      if !examples.isEmpty {
        line += "\n  For example: " + examples.map { "@\($0)" }.joined(separator: ", ")
      }
      lines.append(line)
    }
    let count = shown.count
    return ToolContext.ToolReadOutcome(
      lines.joined(separator: "\n"),
      completedLabel: "Found \(count) \(count == 1 ? "community" : "communities")",
      itemCount: count
    )
  }

  private func profilesByDID(_ dids: [DID]) async -> [String: HydratedRecommendedProfile] {
    var seen = Set<String>()
    let unique = dids.filter { seen.insert($0.didString()).inserted }
    let actors = unique.compactMap { try? ATIdentifier(string: $0.didString()) }
    guard !actors.isEmpty,
          let (code, output) = try? await context.client.app.bsky.actor.getProfiles(input: .init(actors: Array(actors.prefix(25)))),
          (200...299).contains(code), let profiles = output?.profiles else { return [:] }
    var out: [String: HydratedRecommendedProfile] = [:]
    for profile in profiles {
      let did = profile.did.didString()
      let display = (profile.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      out[did] = HydratedRecommendedProfile(
        did: did,
        handle: profile.handle.description,
        displayName: display.isEmpty ? profile.handle.description : display,
        bio: (profile.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
        followersCount: profile.followersCount
      )
    }
    return out
  }
}
#endif
