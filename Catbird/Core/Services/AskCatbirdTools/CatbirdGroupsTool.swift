#if canImport(FoundationModels)
  import Foundation
  import FoundationModels
  import Petrel
  import PetrelCatbird

  // MARK: - Catbird groups

  /// Catalog matches can outlive the viewer's current filters in Ask history.
  /// Keep profiles, sample posts and personalized counts in the live community page.
  @available(iOS 26.0, macOS 26.0, *)
  struct CatbirdGroupsTool: Tool {
    typealias Output = String

    let name = "find_catbird_groups"
    let description =
      "Finds up to three Catbird community names and topics for an interest. Results omit individual accounts."
    private let context: ToolContext

    init(context: ToolContext) { self.context = context }

    @Generable
    struct Arguments {
      @Guide(
        description: "The interest in a few plain words, for example \"backyard chickens\" or \"christmas movies\".")
      let topic: String
      @Guide(description: "Maximum groups to return.", .range(1...3))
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
      let limit = Self.resultLimit(arguments.limit)
      guard let (service, revision) = await viewerService() else { throw BlueskyAgentError.emptyResult("groups") }
      let output = try await service.listCommunities(
        query: topic, macroCategory: nil, sceneSlug: nil, limit: limit, cursor: nil)
      try Task.checkCancellation()
      guard await viewerService()?.1 == revision else { throw BlueskyAgentError.emptyResult("groups") }
      return try Self.catalogResult(output.communities, limit: limit)
    }

    private static func resultLimit(_ requested: Int?) -> Int {
      min(max(requested ?? 3, 1), 3)
    }

    static func catalogResult(
      _ groups: [BlueCatbirdIntelDefs.CommunitySummary], limit: Int? = nil
    ) throws -> ToolContext.ToolReadOutcome {
      var matches: [String] = []
      for group in groups.prefix(resultLimit(limit)) {
        guard let title = catalogLabel(group.title) else { continue }
        var match = "• \(title)"
        if let scene = catalogLabel(group.sceneTitle), scene != title {
          match += " (\(scene))"
        }
        if !matches.contains(match) { matches.append(match) }
      }
      let count = matches.count
      guard count > 0 else { throw BlueskyAgentError.emptyResult("groups") }
      var lines = ["Catbird community catalog matches"] + matches
      #if os(iOS)
        lines.append("To check for people to follow, open Search, choose Communities and look up a group.")
      #else
        lines.append("Use Search to look up current profiles separately.")
      #endif
      return ToolContext.ToolReadOutcome(
        lines.joined(separator: "\n"),
        completedLabel: "Found \(count) \(count == 1 ? "community" : "communities")",
        itemCount: count
      )
    }

    /// Catalog labels are generated text. Skip an unsafe label in full so clipping
    /// cannot leave the start of a handle, domain, link or record identifier.
    private static func catalogLabel(_ raw: String) -> String? {
      guard raw.utf8.count <= 320 else { return nil }
      let label = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " &+,'’()–—-"))
      guard label.count <= 80, label.rangeOfCharacter(from: .letters) != nil,
        label.rangeOfCharacter(from: allowed.inverted) == nil
      else { return nil }
      return label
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
