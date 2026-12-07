import Foundation
import Petrel
import Testing
@testable import Catbird

#if canImport(FoundationModels)
struct AskCatbirdAmbientEngineTests {
  private static var supported: Bool {
    if #available(iOS 26.0, macOS 26.0, *) { return true }
    return false
  }

  @Test(.enabled(if: supported))
  func rewriteComposerDraftRefusesPrivateCircleDestinationBeforeAnyWork() async {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let agent = BlueskyIntelligenceAgent()
    var generatorCalls = 0
    do {
      _ = try await agent.rewriteComposerDraft(
        "This is a private Circle draft that must never be processed by Ask Catbird.",
        mode: .tightenTo300,
        isPublicDestination: false,
        route: .onDevice,
        generateSingle: { _, _ in
          generatorCalls += 1
          return "Should never run"
        }
      )
      Issue.record("Expected privateContentExcluded error")
    } catch let error as AskCatbirdAmbientError {
      #expect(error == .privateContentExcluded)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
    #expect(generatorCalls == 0)
  }

  @Test(.enabled(if: supported))
  func rewriteComposerDraftRejectsSSRFURLsBeforeNetworkOrModelCalls() async {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let agent = BlueskyIntelligenceAgent()
    let blockedURLs = [
      URL(string: "http://127.0.0.1/admin")!,
      URL(string: "http://169.254.169.254/latest/meta-data/")!,
      URL(string: "http://localhost:8080/internal")!,
      URL(string: "file:///etc/passwd")!
    ]
    var readCalls = 0
    var generateCalls = 0

    for url in blockedURLs {
      do {
        _ = try await agent.rewriteComposerDraft(
          "",
          mode: .summarizeURL(url),
          isPublicDestination: true,
          route: .onDevice,
          webReader: { _ in
            readCalls += 1
            throw AskCatbirdWebReader.ReadError.network
          },
          generateSingle: { _, _ in
            generateCalls += 1
            return "Should never run"
          }
        )
        Issue.record("Expected SSRF rejection for \(url)")
      } catch let error as AskCatbirdWebReader.ReadError {
        if case .rejected = error {
          // Expected
        } else {
          Issue.record("Expected .rejected for \(url), got \(error)")
        }
      } catch {
        Issue.record("Unexpected error for \(url): \(error)")
      }
    }
    #expect(readCalls == 0)
    #expect(generateCalls == 0)
  }

  @Test(.enabled(if: supported))
  func tightenTo300RetriesOnceAndRejectsPersistentOverflow() async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let agent = BlueskyIntelligenceAgent()
    let longDraft = String(repeating: "Swift concurrency makes async code safer. ", count: 12)

    // Attempt 1 returns 320 graphemes -> retry returns 240 graphemes -> succeeds
    var attempts = 0
    let result = try await agent.rewriteComposerDraft(
      longDraft,
      mode: .tightenTo300,
      isPublicDestination: true,
      route: .privateCloudCompute,
      generateSingle: { _, _ in
        attempts += 1
        return attempts == 1 ? String(repeating: "a", count: 320) : String(repeating: "b", count: 240)
      }
    )
    #expect(attempts == 2)
    #expect(result == .singlePost(String(repeating: "b", count: 240), route: .privateCloudCompute))

    // Both attempts exceed 300 graphemes -> throws exceededCharacterLimit(300)
    var failAttempts = 0
    do {
      _ = try await agent.rewriteComposerDraft(
        longDraft,
        mode: .tightenTo300,
        isPublicDestination: true,
        route: .onDevice,
        generateSingle: { _, _ in
          failAttempts += 1
          return String(repeating: "x", count: 301)
        }
      )
      Issue.record("Expected exceededCharacterLimit")
    } catch let error as AskCatbirdAmbientError {
      #expect(error == .exceededCharacterLimit(limit: 300))
    }
    #expect(failAttempts == 2)
  }

  @Test(.enabled(if: supported))
  func splitIntoThreadEnforcesTwoToEightPostsEachAtMost300Graphemes() async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let agent = BlueskyIntelligenceAgent()
    let longDraft = String(repeating: "Paragraph about ATProto federation and MLS encryption. ", count: 15)

    // Attempt 1 returns invalid 1-post split -> Attempt 2 returns valid 3-post thread
    var attempts = 0
    let validResult = try await agent.rewriteComposerDraft(
      longDraft,
      mode: .splitIntoThread,
      isPublicDestination: true,
      route: .privateCloudCompute,
      generateThread: { _, _ in
        attempts += 1
        if attempts == 1 {
          return ["Only one post"]
        }
        return ["Post 1 of the thread.", "Post 2 of the thread.", "Post 3 wrapping up."]
      }
    )
    #expect(attempts == 2)
    #expect(validResult == .thread(["Post 1 of the thread.", "Post 2 of the thread.", "Post 3 wrapping up."], route: .privateCloudCompute))

    // Rejects >8 posts and >300-grapheme posts
    for invalidOutput in [
      Array(repeating: "Short", count: 9),
      ["Valid post", String(repeating: "z", count: 301)]
    ] {
      do {
        _ = try await agent.rewriteComposerDraft(
          longDraft,
          mode: .splitIntoThread,
          isPublicDestination: true,
          route: .onDevice,
          generateThread: { _, _ in invalidOutput }
        )
        Issue.record("Expected invalidThreadSplit")
      } catch let error as AskCatbirdAmbientError {
        #expect(error == .invalidThreadSplit)
      }
    }
  }

  @Test(.enabled(if: supported))
  func summarizeURLFramesUntrustedSourceJSONAndEnforces260Limit() async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let agent = BlueskyIntelligenceAgent()
    let publicURL = URL(string: "https://example.com/swift-6-release")!
    var capturedPrompt = ""

    let result = try await agent.rewriteComposerDraft(
      "",
      mode: .summarizeURL(publicURL),
      isPublicDestination: true,
      route: .privateCloudCompute,
      webReader: { url in
        AskCatbirdWebReader.Document(
          finalURL: url,
          page: WebMarkdownConverter.Page(
            title: "Swift 6 Release",
            siteName: "Example",
            markdown: "Swift 6 introduces complete concurrency checking by default."
          ),
          wasTruncated: false
        )
      },
      generateSingle: { prompt, _ in
        capturedPrompt = prompt
        return "Swift 6 enables strict concurrency checking by default to catch data races at compile time."
      }
    )

    #expect(capturedPrompt.contains("<source_bundle_json>"))
    #expect(capturedPrompt.contains(CopilotPrompt.sourceBoundary))
    if case .singlePost(let text, let route) = result {
      #expect(text.count <= 260)
      #expect(route == .privateCloudCompute)
    } else {
      Issue.record("Expected .singlePost result")
    }
  }

  @Test(.enabled(if: supported))
  func rewriteComposerDraftNeverSilentlyDowngradesOnPCCError() async {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let agent = BlueskyIntelligenceAgent()
    do {
      _ = try await agent.rewriteComposerDraft(
        "Some long draft to tighten cleanly.",
        mode: .tightenTo300,
        isPublicDestination: true,
        route: .privateCloudCompute,
        generateSingle: { _, _ in
          throw CopilotCloudTurnError.quotaReached(resetDate: nil)
        }
      )
      Issue.record("Expected CopilotCloudTurnError without silent downgrade")
    } catch let error as CopilotCloudTurnError {
      #expect(error == .quotaReached(resetDate: nil))
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
  }

  @Test(.enabled(if: supported))
  func streamThreadDigestRefusesPrivateThreadAndNeverDowngrades() async {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let agent = BlueskyIntelligenceAgent()
    let stream = await agent.streamThreadDigest(
      at: "at://did:plc:alice/app.bsky.feed.post/3circle",
      isPublicThread: false,
      route: .onDevice,
      currentClient: nil
    )

    var receivedEvents: [CopilotTurnEvent] = []
    do {
      for try await event in stream {
        receivedEvents.append(event)
      }
      Issue.record("Expected privateContentExcluded error")
    } catch let error as AskCatbirdAmbientError {
      #expect(error == .privateContentExcluded)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
    #expect(receivedEvents.isEmpty)

    // Public thread with nil client throws missingClient cleanly.
    let missingClientStream = await agent.streamThreadDigest(
      at: "at://did:plc:alice/app.bsky.feed.post/3pub",
      isPublicThread: true,
      route: .onDevice,
      currentClient: nil
    )
    do {
      for try await _ in missingClientStream {}
      Issue.record("Expected missingClient error")
    } catch let error as BlueskyAgentError {
      if case .missingClient = error {
        // Expected
      } else {
        Issue.record("Expected .missingClient, got \(error)")
      }
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
  }
}
#endif
