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
    let description =
      "Finds groups of active Bluesky accounts that post about a hobby, show or topic, with example accounts to follow."
    private let context: ToolContext

    init(context: ToolContext) { self.context = context }

    @Generable
    struct Arguments {
      @Guide(
        description: "The interest in a few plain words, for example \"backyard chickens\" or \"christmas movies\".")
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

      guard let (service, revision) = await viewerService() else { throw BlueskyAgentError.emptyResult("groups") }
      let output = try await service.listCommunities(
        query: topic, macroCategory: nil, sceneSlug: nil, limit: limit, cursor: nil)
      let groups = output.communities
      guard !groups.isEmpty else {
        throw BlueskyAgentError.emptyResult("groups about \(topic)")
      }

      try Task.checkCancellation()
      guard await viewerService()?.1 == revision else { throw BlueskyAgentError.emptyResult("groups") }
      let shown = Array(groups.prefix(limit))
      let profilesByDID = await service.hydrateProfiles(dids: shown.flatMap { $0.sampleAccountDids.prefix(5) })
      try Task.checkCancellation()
      guard await viewerService()?.1 == revision else { throw BlueskyAgentError.emptyResult("groups") }
      var lines = ["Catbird groups for \"\(topic)\":"]
      for group in shown {
        var line =
          "• \(ToolFormatter.sanitize(group.title, limit: 80)) (\(ToolFormatter.sanitize(group.sceneTitle, limit: 80)))"
        line += "\n  \(ToolFormatter.sanitize(group.description, limit: 220))"
        let hydrated = CommunityVisibility.unique(Array(group.sampleAccountDids.prefix(5))).compactMap { did in
          CommunityVisibility.visibleProfile(profilesByDID[did.didString()], for: did.didString())
        }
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

    @MainActor
    private func viewerService() -> (LiveCatbirdIntelligenceService, CommunityVisibility.Revision)? {
      guard !context.accountDID.isEmpty, let state = AppStateManager.shared.lifecycle.appState,
        state.userDID == context.accountDID, state.atProtoClient === context.client,
        !state.isAccountSwitchSuspended, !state.isTransitioningAccounts, state.ageAccess.allows(.generalContent)
      else { return nil }
      return (
        LiveCatbirdIntelligenceService(appState: state, client: context.client),
        CommunityVisibility.revision(for: state)
      )
    }
  }
#endif
