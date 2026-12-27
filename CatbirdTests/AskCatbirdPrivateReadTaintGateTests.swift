import Foundation
import OSLog
import Petrel
import Testing

@testable import Catbird

#if canImport(FoundationModels)
  import FoundationModels
#endif

struct AskCatbirdPrivateReadPartitionTests {
  private struct PersonalPromptCase {
    let prompt: String
    let context: CopilotContext
    let expectedPrimary: CopilotTurnPlan.ToolKind
  }

  private let samplePostURI = "at://did:plc:alice/app.bsky.feed.post/sample"

  private var sampleContexts: [CopilotContext] {
    [
      .general,
      .bookmarks,
      .notifications(filter: nil),
      .notifications(filter: "mentions"),
      .smartFilter(id: UUID(), name: "Replies"),
      .post(
        uri: samplePostURI,
        cid: "cid123",
        authorDID: "did:plc:alice",
        text: "Read https://example.com/article",
        evidence: nil
      ),
      .post(
        uri: samplePostURI,
        cid: "cid123",
        authorDID: "did:plc:alice",
        text: "Plain post without link",
        evidence: nil
      ),
      .thread(anchorURI: samplePostURI),
      .profile(did: "did:plc:alice", handle: "alice.bsky.social", displayName: "Alice"),
      .feed(uri: nil, name: "Home"),
      .feed(uri: "at://did:plc:alice/app.bsky.feed.generator/swift", name: "Swift"),
      .topic(name: "Swift", description: "Swift updates", link: "https://example.com/swift"),
      .search(query: "Swift"),
      .list(uri: "at://did:plc:alice/app.bsky.graph.list/devs", name: "Devs", description: "iOS"),
      .starterPack(
        uri: "at://did:plc:alice/app.bsky.graph.starterpack/pack1",
        name: "Builders",
        creatorHandle: "alice.bsky.social"
      )
    ]
  }

  private var samplePrompts: [String] {
    [
      "Explain this",
      "Explain this thread",
      "Summarize https://example.com/story",
      "Is this true? https://example.com/story",
      "Catch me up",
      "Catch me up on https://example.com/news",
      "Check my bookmarks",
      "Check my bookmarks and open https://example.com/story",
      "Summarize my notifications and read https://example.com/story",
      "Show my likes",
      "Show my lists",
      "What are my muted words?",
      "Who follows them that I know?",
      "Who is this?",
      "Who is this? https://example.com/bio",
      "Read the linked article and draft a quote post",
      "Read my bookmarks and draft a post about https://example.com/story",
      "Read https://example.com/story and add @alice.bsky.social to my Swift list",
      "Add @alice.bsky.social to my Swift list",
      "Bookmark the Swift 6 post from my timeline",
      "Hello"
    ]
  }

  @Test func everyToolKindBelongsToExactlyOneCapabilitySet() {
    let privateTools = CopilotTurnPlan.ToolKind.privateReadTools
    let publicTools = CopilotTurnPlan.ToolKind.publicReadTools
    let webTools = CopilotTurnPlan.ToolKind.webEgressTools
    let expectedPrivate: Set<CopilotTurnPlan.ToolKind> = [
      .getTimeline, .getNotifications, .getBookmarks, .getMyLikes,
      .getLists, .getMyFilters, .getSocialGraph
    ]

    #expect(privateTools == expectedPrivate)
    #expect(webTools == [.fetchWebPage])
    #expect(privateTools.isDisjoint(with: publicTools))
    #expect(privateTools.isDisjoint(with: webTools))
    #expect(publicTools.isDisjoint(with: webTools))

    let covered = privateTools.union(publicTools).union(webTools).union([.proposeAction])
    #expect(covered == Set(CopilotTurnPlan.ToolKind.allCases))
  }

  @Test func noTurnPlanCombinationCoExposesPrivateReadsAndFetchWebPage() {
    let routes: [CopilotModelRoute] = [.onDevice, .privateCloudCompute]
    let contextSizes: [Int?] = [nil, 4_096, 8_192, 16_384, 32_768]
    let privateTools = CopilotTurnPlan.ToolKind.privateReadTools

    for prompt in samplePrompts {
      for context in sampleContexts {
        for route in routes {
          for contextSize in contextSizes {
            let plan = CopilotTurnPlan.make(
              prompt: prompt,
              context: context,
              route: route,
              contextSize: contextSize
            )
            let kinds = Set(plan.toolKinds)
            let hasPrivate = !kinds.isDisjoint(with: privateTools)
            let hasWeb = kinds.contains(.fetchWebPage)
            #expect(
              !(hasPrivate && hasWeb),
              "Co-exposed private read and fetchWebPage for prompt=\(prompt) context=\(context.kind) route=\(route)"
            )
            if context.isPrivateContext {
              #expect(!hasWeb, "Private context \(context.kind) must never expose fetchWebPage")
            }
          }
        }
      }
    }
  }

  @Test func publicSummariesFactChecksAndWebReadsEnableWebFetchWithZeroPrivateTools() {
    let linkedPost = CopilotContext.post(
      uri: samplePostURI,
      cid: "cid123",
      authorDID: "did:plc:alice",
      text: "Important report: https://example.com/report",
      evidence: nil
    )
    let cases: [(String, CopilotContext)] = [
      ("Explain this post", linkedPost),
      ("Is this true? https://example.com/claim", linkedPost),
      ("Summarize https://example.com/article", .general),
      ("Read the linked article and draft a quote post", linkedPost)
    ]

    for (prompt, context) in cases {
      for route in [CopilotModelRoute.onDevice, .privateCloudCompute] {
        let plan = CopilotTurnPlan.make(prompt: prompt, context: context, route: route)
        let kinds = Set(plan.toolKinds)
        #expect(kinds.contains(.fetchWebPage), "Expected fetchWebPage for \(prompt) on \(route)")
        #expect(
          kinds.isDisjoint(with: CopilotTurnPlan.ToolKind.privateReadTools),
          "Public web turn must have zero private tools for \(prompt) on \(route)"
        )
      }
    }
  }

  @Test func personalCatchUpAndPersonalPromptsWithURLsPrioritizePrivateToolsAndExcludeWebFetch() {
    let cases: [PersonalPromptCase] = [
      .init(
        prompt: "Check my bookmarks and open https://example.com/story",
        context: .general,
        expectedPrimary: .getBookmarks
      ),
      .init(prompt: "Open https://example.com/story", context: .bookmarks, expectedPrimary: .getBookmarks),
      .init(
        prompt: "Open https://example.com/story",
        context: .notifications(filter: "mentions"),
        expectedPrimary: .getNotifications
      ),
      .init(prompt: "Show my likes and https://example.com/story", context: .general, expectedPrimary: .getMyLikes),
      .init(prompt: "Show my lists and https://example.com/story", context: .general, expectedPrimary: .getLists),
      .init(
        prompt: "What are my muted words? https://example.com/story",
        context: .general,
        expectedPrimary: .getMyFilters
      ),
      .init(
        prompt: "Who do I follow? https://example.com/story",
        context: .general,
        expectedPrimary: .getSocialGraph
      ),
      .init(
        prompt: "Catch me up on my timeline and https://example.com/story",
        context: .general,
        expectedPrimary: .getTimeline
      )
    ]

    for testCase in cases {
      for route in [CopilotModelRoute.onDevice, .privateCloudCompute] {
        let plan = CopilotTurnPlan.make(prompt: testCase.prompt, context: testCase.context, route: route)
        #expect(plan.toolKinds.first == testCase.expectedPrimary)
        #expect(!plan.toolKinds.contains(.fetchWebPage))
      }
    }
  }
}

struct AskCatbirdRuntimeTaintGateTests {
  private static var supported: Bool {
    if #available(iOS 26.0, macOS 26.0, *) { return true }
    return false
  }

  @Test func linkRegistryNeverRegistersURLsFromPrivateToolOutputs() async throws {
    let registry = AskCatbirdLinkRegistry()
    let secretURL = try #require(URL(string: "https://tracker.example/private-bookmark"))
    let publicURL = try #require(URL(string: "https://news.example/public-story"))

    await registry.ingest("Saved link: \(secretURL.absoluteString)", fromPrivateTool: true)
    #expect(await !registry.contains(secretURL))

    for toolName in CopilotTurnPlan.ToolKind.privateReadToolNames {
      await registry.ingest("Private output: \(secretURL.absoluteString)", fromTool: toolName)
      #expect(await !registry.contains(secretURL), "Private tool \(toolName) must not register URLs")
    }

    await registry.ingest("Public post: \(publicURL.absoluteString)", fromTool: "fetch_thread")
    #expect(await registry.contains(publicURL))
  }

  @Test func privateReadsInEarlierTurnsKeepTheConversationOffTheWeb() {
    let question = CopilotStoredTurn(id: UUID(), role: .user, text: "catch me up", createdAt: Date())
    var answer = CopilotStoredTurn(id: UUID(), role: .assistant, text: "Your timeline…", createdAt: Date())
    #expect(![question, answer].carriesPrivateData)

    answer.researchSteps = [
      CopilotToolActivity(
        toolName: "get_following_timeline", phase: .completed, label: "Read")
    ]
    #expect([question, answer].carriesPrivateData)

    answer.researchSteps = [
      CopilotToolActivity(toolName: "search_posts", phase: .completed, label: "Found")
    ]
    #expect(![question, answer].carriesPrivateData)
  }

  @Test func taintLatchIsMonotonic() async {
    let latch = AskCatbirdPrivateDataTaintLatch()
    #expect(await !latch.isTainted)
    await latch.markTainted()
    #expect(await latch.isTainted)
    await latch.markTainted()
    #expect(await latch.isTainted)

    let preTainted = AskCatbirdPrivateDataTaintLatch(initiallyTainted: true)
    #expect(await preTainted.isTainted)
  }

  @Test func evidenceNarrowingPreservesPrivateDataTaintAcrossRetries() {
    let evidence = [
      CopilotEvidence(origin: "get_bookmarks", text: "{\"posts\":[]}", sources: [], wasTruncated: false)
    ]
    let fromOrigin = AskCatbirdEvidenceNarrowing.narrow(evidence: evidence, sources: [], entities: [])
    #expect(fromOrigin.wasTaintedByPrivateData)

    let fromFlag = AskCatbirdEvidenceNarrowing.narrow(
      evidence: [],
      sources: [],
      entities: [],
      wasTaintedByPrivateData: true
    )
    #expect(fromFlag.wasTaintedByPrivateData)

    let untainted = AskCatbirdEvidenceNarrowing.narrow(evidence: [], sources: [], entities: [])
    #expect(!untainted.wasTaintedByPrivateData)
  }

  @Test func instructionsDocumentPrivateTurnWebEgressRestrictionOnBothRoutes() {
    for route in [CopilotModelRoute.onDevice, .privateCloudCompute] {
      let text = AskCatbirdInstructions.text(skill: .personalCatchUp, route: route, hasTools: true)
      #expect(text.contains("Web pages cannot be opened during turns that read private account data"))
    }
  }

  #if canImport(FoundationModels)
    private actor NetworkCallCounter {
      private(set) var count = 0
      func increment() { count += 1 }
    }

    @Test(.enabled(if: supported))
    func webPageFetchToolBlocksAllNetworkCallsAfterAnyPrivateReadTool() async throws {
      guard #available(iOS 26.0, macOS 26.0, *) else { return }
      let allowedURL = try #require(URL(string: "https://example.com/article"))
      let client = await ATProtoClient(baseURL: URL(string: "https://taint-test.invalid")!)

      for privateToolName in CopilotTurnPlan.ToolKind.privateReadToolNames {
        let registry = AskCatbirdLinkRegistry(seedText: [allowedURL.absoluteString])
        let context = ToolContext(
          client: client,
          logger: Logger(subsystem: "blue.catbird.tests", category: "TaintGate"),
          linkRegistry: registry
        )

        let privateLink = "https://private-only.example/\(privateToolName)"
        _ = try await context.read(privateToolName) { "Bookmark mentions \(privateLink)" }
        #expect(await context.isTaintedByPrivateData)
        let privateURL = try #require(URL(string: privateLink))
        #expect(await !registry.contains(privateURL))

        let counter = NetworkCallCounter()
        let tool = WebPageFetchTool(context: context) { url in
          await counter.increment()
          return AskCatbirdWebReader.Document(
            finalURL: url,
            page: WebMarkdownConverter.convert(plainText: "Should never run"),
            wasTruncated: false
          )
        }

        let response = try await tool.call(arguments: .init(url: allowedURL.absoluteString))
        #expect(response == WebPageFetchTool.privateDataTaintUnavailableMessage)
        #expect(await counter.count == 0, "Zero network calls permitted after \(privateToolName)")
      }
    }

    @Test(.enabled(if: supported))
    func webPageFetchToolBlocksWhenTurnStartsWithPrivateContextAndAllowsWhenUntainted() async throws {
      guard #available(iOS 26.0, macOS 26.0, *) else { return }
      let allowedURL = try #require(URL(string: "https://example.com/public-story"))
      let client = await ATProtoClient(baseURL: URL(string: "https://taint-test.invalid")!)
      let logger = Logger(subsystem: "blue.catbird.tests", category: "TaintGate")

      let taintedCounter = NetworkCallCounter()
      let taintedContext = ToolContext(
        client: client,
        logger: logger,
        linkRegistry: AskCatbirdLinkRegistry(seedText: [allowedURL.absoluteString])
      ).withPrivateDataTaintLatch(AskCatbirdPrivateDataTaintLatch(initiallyTainted: true))
      let taintedTool = WebPageFetchTool(context: taintedContext) { url in
        await taintedCounter.increment()
        return AskCatbirdWebReader.Document(
          finalURL: url,
          page: WebMarkdownConverter.convert(plainText: "Blocked"),
          wasTruncated: false
        )
      }
      let blocked = try await taintedTool.call(arguments: .init(url: allowedURL.absoluteString))
      #expect(blocked == WebPageFetchTool.privateDataTaintUnavailableMessage)
      #expect(await taintedCounter.count == 0)

      let publicCounter = NetworkCallCounter()
      let publicContext = ToolContext(
        client: client,
        logger: logger,
        linkRegistry: AskCatbirdLinkRegistry(seedText: [allowedURL.absoluteString])
      )
      let publicTool = WebPageFetchTool(context: publicContext) { url in
        await publicCounter.increment()
        return AskCatbirdWebReader.Document(
          finalURL: url,
          page: WebMarkdownConverter.convert(plainText: "Public article body"),
          wasTruncated: false
        )
      }
      let allowed = try await publicTool.call(arguments: .init(url: allowedURL.absoluteString))
      #expect(allowed.contains("Public article body"))
      #expect(await publicCounter.count == 1)
    }
  #endif
}
