#if canImport(FoundationModels)
  import Foundation
  import FoundationModels
  import OSLog
  import Petrel
  import PetrelCatbird
  import Testing

  @testable import Catbird

  struct CatbirdGroupsToolTests {
    private static var supported: Bool {
      if #available(iOS 26.0, macOS 26.0, *) { return true }
      return false
    }

    private func group(_ title: String, scene: String = "Field notes") throws -> BlueCatbirdIntelDefs.CommunitySummary {
      BlueCatbirdIntelDefs.CommunitySummary(
        communityId: 742, title: title, description: "Posts by @example.invalid and https://example.invalid",
        sceneId: 619, sceneSlug: "private-slug", sceneTitle: scene, macroCategory: "category",
        symbolName: "leaf", eligibleCount: 125, postCoherenceBps: 7000, socialCoherenceBps: 7000,
        curatedListTags: ["@sample.invalid"], neighborCommunityIds: [91],
        samplePostUris: [try ATProtocolURI(uriString: "at://did:plc:sample/app.bsky.feed.post/example")],
        sampleAccountDids: [try DID(didString: "did:plc:sample")],
        feedGeneratorUris: [], starterPackUris: [], alreadyFollowingCount: 27)
    }

    @Test(.enabled(if: supported))
    func safeCatalogOnly() throws {
      guard #available(iOS 26.0, macOS 26.0, *) else { return }
      let rows = try [
        group("  Oiseaux\n  & forêt "), group("星空", scene: "星空"), group("Birds", scene: ""), group("Extra")
      ]
      let result = try CatbirdGroupsTool.catalogResult(rows, limit: 5)
      let lines = result.text.components(separatedBy: "\n")
      #expect(
        Array(lines.dropLast()) == [
          "Catbird community catalog matches", "• Oiseaux & forêt (Field notes)", "• 星空", "• Birds"
        ])
      #if os(iOS)
        #expect(lines.last == "To check for people to follow, open Search, choose Communities and look up a group.")
      #else
        #expect(lines.last == "Use Search to look up current profiles separately.")
      #endif
      #expect(result.itemCount == 3)
      #expect(result.completedLabel == "Found 3 communities")
      #expect(try CatbirdGroupsTool.catalogResult(rows, limit: 1).itemCount == 1)
    }

    @Test(
      .enabled(if: supported),
      arguments: [
        "Birds by @member.invalid", "More member.invalid", "Artists ＠member", "Read https://example.invalid",
        "Music at://did:plc:member", "Nature DID:plc:member", "742", "https：／／example．invalid",
        String(repeating: "a", count: 80) + "@member.invalid"
      ])
    func unsafeLabels(_ unsafe: String) throws {
      guard #available(iOS 26.0, macOS 26.0, *) else { return }
      let hidden = try group(unsafe)
      let safeTitle = try group("Birds", scene: unsafe)
      let result = try CatbirdGroupsTool.catalogResult([hidden, safeTitle, safeTitle])
      #expect(result.itemCount == 1)
      #expect(result.completedLabel == "Found 1 community")
      #expect(result.text.components(separatedBy: "\n").dropFirst().first == "• Birds")
      #expect(!result.text.contains(unsafe))
      #expect(throws: BlueskyAgentError.self) { _ = try CatbirdGroupsTool.catalogResult([hidden]) }
    }

    @Test(.enabled(if: supported))
    func missingViewer() async throws {
      guard #available(iOS 26.0, macOS 26.0, *) else { return }
      let url = try #require(URL(string: "https://groups.invalid"))
      let client = await ATProtoClient(baseURL: url)
      let context = ToolContext(client: client, logger: Logger(subsystem: "blue.catbird.tests", category: "Groups"))
      let tool = CatbirdGroupsTool(context: context)
      #expect(tool.name == CopilotTurnPlan.ToolKind.findGroups.toolName)
      #expect(!tool.description.contains("example accounts"))
      await #expect(throws: BlueskyAgentError.self) {
        _ = try await tool.fetch(arguments: .init(topic: "Birds", limit: 5))
      }
    }
  }
#endif
