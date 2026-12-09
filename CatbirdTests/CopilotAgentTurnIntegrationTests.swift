import CoreGraphics
import Foundation
import Petrel
import Testing
#if canImport(FoundationModels)
import FoundationModels
@testable import Catbird

struct CopilotAgentTurnIntegrationTests {
  private static var supported: Bool {
    if #available(iOS 26.0, macOS 26.0, *) { return true }
    return false
  }
  private static var imageSupported: Bool {
    if #available(iOS 27.0, macOS 27.0, *) { return true }
    return false
  }

  @Test(.enabled(if: supported))
  func currentClientInjectionReplacesCachedClientBeforeReadAndNilDoesNotReuseIt() async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let original = await ATProtoClient(baseURL: URL(string: "https://old-client.invalid")!)
    let replacement = await ATProtoClient(baseURL: URL(string: "https://new-client.invalid")!)
    let fixture = Fixture()
    let agent = BlueskyIntelligenceAgent(client: original, turnHooks: fixture.hooks())
    let events = try await collect(await agent.streamTurn(conversationID: UUID(), accountDID: "did:plc:a",
      prompt: "Answer", context: .search(query: "text"), history: [], route: .onDevice, currentClient: replacement, imageAuthorization: .init { _, _ in true }))
    #expect(await fixture.readClients == [ObjectIdentifier(replacement)])
    #expect(events.contains { if case .completed = $0 { return true }; return false })
    do {
      _ = try await collect(await agent.streamTurn(conversationID: UUID(), accountDID: "did:plc:a",
        prompt: "Answer", context: .search(query: "text"), history: [], route: .onDevice, currentClient: nil, imageAuthorization: .init { _, _ in true }))
      Issue.record("A nil current client reused the cached client")
    } catch let error as BlueskyAgentError {
      #expect(error.localizedDescription == BlueskyAgentError.missingClient.localizedDescription)
    }
    #expect(await fixture.readClients.count == 1)
  }

  @Test(.enabled(if: supported), arguments: Stage.allCases, Invalidation.allCases)
  func actualActorInvalidationSuppressesAllStaleEvents(_ stage: Stage, _ invalidation: Invalidation) async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://turn-client.invalid")!)
    let fixture = Fixture(pausedStage: stage)
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks())
    let context = imageContext()
    let stream = await agent.streamTurn(conversationID: UUID(), accountDID: "did:plc:a", prompt: "Inspect",
      context: context, history: [], route: .onDevice, selectedImageID: context.imageCandidates.first?.id, currentClient: client, imageAuthorization: .init { _, _ in true })
    let consumer = Task { try await self.collect(stream) }
    await fixture.gate.waitForEntry()
    var replacementStream: AsyncThrowingStream<CopilotTurnEvent, Error>?
    switch invalidation {
    case .client:
      let replacement = await ATProtoClient(baseURL: URL(string: "https://replacement.invalid")!)
      await agent.updateClient(replacement)
    case .context:
      await agent.resetContext()
    case .conversation:
      // This is the production new conversation/history boundary: a new stream
      // atomically supersedes the earlier context and history on the same actor.
      replacementStream = await agent.streamTurn(conversationID: UUID(), accountDID: "did:plc:a", prompt: "New history",
        context: .search(query: "replacement context"), history: [.init(role: .user, text: "Replacement")], route: .onDevice, currentClient: client, imageAuthorization: .init { _, _ in true })
    }
    await fixture.gate.release()
    let events = try await consumer.value
    #expect(events.allSatisfy { if case .route = $0 { return true }; return false })
    if let replacementStream {
      let replacementEvents = try await collect(replacementStream)
      #expect(replacementEvents.contains { if case .completed = $0 { return true }; return false })
    }
  }

  @Test(.enabled(if: supported), arguments: Stage.allCases)
  func cancellingActualConsumerStopsTurnAtEachSuspension(_ stage: Stage) async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://cancel-client.invalid")!)
    let fixture = Fixture(pausedStage: stage)
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks())
    let context = imageContext()
    let stream = await agent.streamTurn(conversationID: UUID(), accountDID: "did:plc:a", prompt: "Inspect",
      context: context, history: [], route: .onDevice, selectedImageID: context.imageCandidates.first?.id, currentClient: client, imageAuthorization: .init { _, _ in true })
    let consumer = Task { try await self.collect(stream) }
    await fixture.gate.waitForEntry()
    consumer.cancel()
    await fixture.gate.release()
    let events = try await consumer.value
    #expect(events.allSatisfy { if case .route = $0 { return true }; return false })
    await fixture.gate.waitForExit()
  }

  @Test(.enabled(if: supported))
  func staleDependencyFailureDoesNotEscapeAfterClientReplacement() async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://failure-client.invalid")!)
    let fixture = Fixture(pausedStage: .count, failAfterPause: true)
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks())
    let stream = await agent.streamTurn(conversationID: UUID(), accountDID: "did:plc:a", prompt: "Read",
      context: .search(query: "source"), history: [], route: .onDevice, currentClient: client, imageAuthorization: .init { _, _ in true })
    let consumer = Task { try await self.collect(stream) }
    await fixture.gate.waitForEntry()
    await agent.updateClient(nil)
    await fixture.gate.release()
    let events = try await consumer.value
    #expect(events.allSatisfy { if case .route = $0 { return true }; return false })
  }

  @Test(.enabled(if: imageSupported))
  func actorCountsAndSubmitsSameCurrentAttachmentAndNeverHistoricalAttachment() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://prompt-client.invalid")!)
    let fixture = Fixture()
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks())
    let context = imageContext()
    let selected = try #require(context.imageCandidates.last)
    let historicalImageID = "old-post:historical-image"
    let history: [CopilotStoredTurn] = [
      .init(role: .user, text: "Prior", createdAt: Date(timeIntervalSince1970: 1), selectedImageID: historicalImageID),
      .init(role: .assistant, text: "Prior answer", createdAt: Date(timeIntervalSince1970: 2))
    ]
    let events = try await collect(await agent.streamTurn(conversationID: UUID(), accountDID: "did:plc:a", prompt: "Inspect this",
      context: context, history: history, route: .onDevice, selectedImageID: selected.id, currentClient: client, imageAuthorization: .init { _, _ in true }))
    let submitted = try #require(await fixture.submitted.first)
    #expect(submitted.attachmentCount == 1)
    #expect(submitted.selectedImageID == selected.id)
    #expect(submitted.image?.width == 3)
    #expect(submitted.text.contains(historicalImageID))
    #expect(await fixture.counted.contains { $0 === submitted })
    #expect(await fixture.loadedURLs == [selected.thumbnailURL!])
    #expect(events.contains { if case .source = $0 { return true }; return false })
    #expect(events.contains { if case .evidence(let evidence) = $0 { return evidence.origin == "selected_image" }; return false })
    #expect(events.contains { if case .proposal = $0 { return true }; return false })
    #expect(events.contains { if case .completed = $0 { return true }; return false })

    _ = try await collect(await agent.streamTurn(conversationID: UUID(), accountDID: "did:plc:a", prompt: "Follow up",
      context: context, history: history, route: .onDevice, selectedImageID: nil, currentClient: client, imageAuthorization: .init { _, _ in true }))
    let followup = try #require(await fixture.submitted.last)
    #expect(followup.attachmentCount == 0 && followup.selectedImageID == nil)
    #expect(await fixture.loadedURLs.count == 1)
    #expect(await fixture.counted.contains { $0 === followup })
  }

  @Test(.enabled(if: imageSupported))
  func actorRecountsAndSubmitsSameMetadataFallbackWhenAttachmentCannotFit() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://budget-client.invalid")!)
    let fixture = Fixture(imageCannotFit: true)
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks())
    let context = imageContext()
    let events = try await collect(await agent.streamTurn(conversationID: UUID(), accountDID: "did:plc:a", prompt: "Inspect",
      context: context, history: [], route: .onDevice, selectedImageID: context.imageCandidates.first?.id, currentClient: client, imageAuthorization: .init { _, _ in true }))
    #expect(await fixture.counted.contains { $0.attachmentCount == 1 })
    let submitted = try #require(await fixture.submitted.first)
    #expect(submitted.attachmentCount == 0 && submitted.selectedImageID == nil)
    #expect(submitted.text.contains("Image not inspected"))
    #expect(submitted.text.contains("context budget"))
    #expect(await fixture.counted.contains { $0 === submitted })
    let statuses = events.compactMap { event -> CopilotEvidence? in
      if case .evidence(let evidence) = event, evidence.origin == "selected_image" { return evidence }
      return nil
    }
    #expect(statuses.count == 1)
    #expect(statuses.first?.text.contains("Image not inspected") == true)
  }

  @Test(.enabled(if: supported))
  func toolActivitySanitizesWebURLToHostOnlyAndDropsStaleTurnEvents() async throws {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://activity-client.invalid")!)
    let secretURL = "https://theverge.com/secret?token=abc"
    let fixture = Fixture(toolActivityAction: { toolContext in
      _ = try await toolContext.read(
        "fetch_web_page",
        startLabel: CopilotToolActivity.webPageStartLabel(for: secretURL),
        completedLabel: CopilotToolActivity.webPageCompletedLabel(for: secretURL),
        operation: { .init("Safe article text") }
      )
    })
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks())
    let events = try await collect(await agent.streamTurn(
      conversationID: UUID(), accountDID: "did:plc:a", prompt: "Summarize article",
      context: .search(query: "verge"), history: [], route: .onDevice,
      currentClient: client, imageAuthorization: .init { _, _ in true }
    ))
    let activities = events.compactMap { event -> CopilotToolActivity? in
      if case .toolActivity(let activity) = event { return activity }
      return nil
    }
    #expect(activities.count == 2)
    #expect(activities.first?.phase == .started)
    #expect(activities.first?.label == "Reading theverge.com…")
    #expect(activities.last?.phase == .completed)
    #expect(activities.last?.label == "Read theverge.com")
    #expect(activities.allSatisfy { !$0.label.contains("secret") && !$0.label.contains("token") })

    // Verify stale-turn suppression: once turnGeneration advances via updateClient,
    // any activity emitted by the superseded turn's ToolContext is dropped.
    let staleGate = Gate()
    let staleFixture = Fixture(toolActivityAction: { toolContext in
      await staleGate.pause()
      _ = try await toolContext.read(
        "fetch_web_page",
        startLabel: CopilotToolActivity.webPageStartLabel(for: secretURL),
        completedLabel: CopilotToolActivity.webPageCompletedLabel(for: secretURL),
        operation: { .init("Should never emit") }
      )
    })
    let staleAgent = BlueskyIntelligenceAgent(client: client, turnHooks: staleFixture.hooks())
    let stream = await staleAgent.streamTurn(
      conversationID: UUID(), accountDID: "did:plc:a", prompt: "Summarize article",
      context: .search(query: "verge"), history: [], route: .onDevice,
      currentClient: client, imageAuthorization: .init { _, _ in true }
    )
    let consumer = Task { try await self.collect(stream) }
    await staleGate.waitForEntry()
    await staleAgent.updateClient(nil)
    await staleGate.release()
    let staleEvents = try await consumer.value
    #expect(staleEvents.allSatisfy { if case .route = $0 { return true }; return false })
  }

  @Test(.enabled(if: imageSupported))
  func pccVisionAttachesMultipleImagesWithoutDowngradingToOnDevice() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-vision.invalid")!)
    let fixture = Fixture(cloudImageUnavailableReason: nil)
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks(withCloud: true))
    let context = quadImageContext()
    let allIDs = context.imageCandidates.map(\.id)

    let events = try await collect(await agent.streamTurn(
      conversationID: UUID(),
      accountDID: "did:plc:a",
      prompt: "Compare all four images",
      context: context,
      history: [],
      route: .privateCloudCompute,
      selectedImageIDs: allIDs,
      currentClient: client,
      imageAuthorization: .init { _, _ in true }
    ))

    #expect(await fixture.cloudSubmitted.count == 1)
    #expect(await fixture.submitted.isEmpty, "PCC vision must not downgrade to on-device")
    let submitted = try #require(await fixture.cloudSubmitted.first)
    #expect(submitted.attachmentCount == 4)
    #expect(submitted.selectedImageIDs == allIDs)
    #expect(await fixture.cloudCounted.contains { $0 === submitted })
    #expect(events.contains { if case .route(.privateCloudCompute) = $0 { return true }; return false })
    #expect(!events.contains { if case .route(.onDevice) = $0 { return true }; return false })
    #expect(events.contains { if case .completed = $0 { return true }; return false })
  }

  @Test(.enabled(if: imageSupported))
  func pccWithoutVisionStaysOnPCCWithMetadataOnlyInsteadOfHijackingToOnDevice() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-novision.invalid")!)
    let fixture = Fixture(cloudImageUnavailableReason: "Private Cloud Compute does not support image inspection.")
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks(withCloud: true))
    let context = quadImageContext()

    let events = try await collect(await agent.streamTurn(
      conversationID: UUID(),
      accountDID: "did:plc:a",
      prompt: "Explain this post",
      context: context,
      history: [],
      route: .privateCloudCompute,
      selectedImageIDs: context.imageCandidates.map(\.id),
      currentClient: client,
      imageAuthorization: .init { _, _ in true }
    ))

    #expect(await fixture.cloudSubmitted.count == 1)
    #expect(await fixture.submitted.isEmpty, "Must stay on PCC 32K, never hijacking to on-device")
    #expect(await fixture.loadedURLs.isEmpty, "Must not download pixels when PCC lacks vision")
    let submitted = try #require(await fixture.cloudSubmitted.first)
    #expect(submitted.attachmentCount == 0)
    #expect(submitted.text.contains("Image not inspected"))
    #expect(events.contains { if case .route(.privateCloudCompute) = $0 { return true }; return false })
    #expect(!events.contains { if case .route(.onDevice) = $0 { return true }; return false })
  }

  @Test(.enabled(if: imageSupported))
  func pccGuardrailTriggersSingleAutoRetryOnDeviceWithoutMutatingPreference() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let suiteName = "CopilotGuardrailFallbackTest.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let pref = CopilotRoutePreference(defaults: defaults)
    pref.setRoute(.privateCloudCompute, for: "did:plc:a")

    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-guardrail.invalid")!)
    let fixture = Fixture(
      cloudStreamError: LanguageModelSession.GenerationError.guardrailViolation(.init(debugDescription: "PCC filter")),
      cloudPartialDeltaBeforeError: "Partial cloud text"
    )
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks(withCloud: true))
    let context = quadImageContext()
    let allIDs = context.imageCandidates.map(\.id)

    let events = try await collect(await agent.streamTurn(
      conversationID: UUID(),
      accountDID: "did:plc:a",
      prompt: "Analyze this post",
      context: context,
      history: [],
      route: .privateCloudCompute,
      selectedImageIDs: allIDs,
      currentClient: client,
      imageAuthorization: .init { _, _ in true }
    ))

    #expect(await fixture.cloudSubmitted.count == 1)
    #expect(await fixture.submitted.count == 1)
    // On-device fallback enforces on-device 1-image cap!
    let onDeviceSubmitted = try #require(await fixture.submitted.first)
    #expect(onDeviceSubmitted.attachmentCount == 1)
    #expect(onDeviceSubmitted.selectedImageIDs == [allIDs[0]])

    let sawReset = events.contains { if case .responseReset = $0 { return true }; return false }
    let sawOnDeviceRoute = events.contains { if case .route(.onDevice) = $0 { return true }; return false }
    let sawFallbackStart = events.contains {
      if case .toolActivity(let act) = $0 {
        return act.toolName == CopilotToolActivity.pccSafetyFallbackToolName
          && act.phase == .started
          && act.label.contains("retrying on device")
      }
      return false
    }
    let sawFallbackDone = events.contains {
      if case .toolActivity(let act) = $0 {
        return act.toolName == CopilotToolActivity.pccSafetyFallbackToolName && act.phase == .completed
      }
      return false
    }
    let sawCompleted = events.contains { if case .completed = $0 { return true }; return false }

    #expect(sawReset)
    #expect(sawOnDeviceRoute)
    #expect(sawFallbackStart)
    #expect(sawFallbackDone)
    #expect(sawCompleted)
    // Persisted route preference must remain PCC!
    #expect(pref.storedRoute(for: "did:plc:a") == .privateCloudCompute)
  }

  @Test(.enabled(if: imageSupported))
  func pccSafetyFallbackPreservesCollectedSearchEvidenceAndSynthesizesBareTopicalQuery() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    actor TurnCounter {
      var count = 0
      func next() -> Int {
        count += 1
        return count
      }
    }
    let counter = TurnCounter()
    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-safety-carryover.invalid")!)
    let fixture = Fixture(
      toolActivityAction: { toolContext in
        guard await counter.next() == 1 else { return }
        await toolContext.recordSource(label: "@reporter.bsky.social", uri: "at://did:plc:rep/app.bsky.feed.post/rubio1")
        _ = try await toolContext.read("search_posts") {
          """
          {"posts":[{"id":"p1","author":"@reporter.bsky.social","text":"Rubio Senate foreign policy briefing sparked fucking intense debate over trade tariffs."}]}
          """
        }
      },
      cloudStreamError: CopilotCloudTurnError.safetyBlocked,
      cloudPartialDeltaBeforeError: "Marco Rubio is currently..."
    )
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks(withCloud: true))

    let events = try await collect(await agent.streamTurn(
      conversationID: UUID(),
      accountDID: "did:plc:a",
      prompt: "Rubio",
      context: .search(query: "Rubio"),
      history: [],
      route: .privateCloudCompute,
      currentClient: client
    ))

    #expect(await fixture.cloudSubmitted.count == 1)
    #expect(await fixture.submitted.count == 1)
    let onDeviceSubmitted = try #require(await fixture.submitted.first)
    #expect(onDeviceSubmitted.text.contains("Summarize what people on Bluesky are currently saying about \"Rubio\""))
    #expect(onDeviceSubmitted.text.contains("Never dump raw quotes"))
    #expect(onDeviceSubmitted.text.contains("standalone answer"))
    #expect(onDeviceSubmitted.text.contains("Rubio Senate foreign policy briefing"))
    #expect(!onDeviceSubmitted.text.lowercased().contains("fucking"))
    #expect(onDeviceSubmitted.text.contains("[expletive]"))
    #expect(events.contains { if case .responseReset = $0 { return true }; return false })
    #expect(events.contains { if case .completed = $0 { return true }; return false })
  }

  @Test(.enabled(if: supported))
  func safetyFallbackPromptStructuresBareTopicalQueriesAndPreservesQuestions() {
    guard #available(iOS 26.0, macOS 26.0, *) else { return }
    let bare = BlueskyIntelligenceAgent.makeSafetyFallbackPrompt(
      originalPrompt: "Rubio",
      context: .search(query: "Rubio"),
      hasCarryoverEvidence: true,
      hadMidStreamBlock: true
    )
    #expect(bare.contains("Summarize what people on Bluesky are currently saying about \"Rubio\""))
    #expect(bare.contains("source bundle first"))
    #expect(bare.contains("standalone answer"))
    #expect(bare.contains("Never dump raw quotes"))

    let question = BlueskyIntelligenceAgent.makeSafetyFallbackPrompt(
      originalPrompt: "Why is Rubio trending today?",
      context: .general,
      hasCarryoverEvidence: false,
      hadMidStreamBlock: false
    )
    #expect(question.hasPrefix("Why is Rubio trending today?"))
    #expect(!question.contains("source bundle first"))
    #expect(!question.contains("standalone answer"))
    #expect(question.contains("Never dump raw quotes"))
  }

  @Test(.enabled(if: imageSupported))
  func pccGuardrailWhenOnDeviceRetryAlsoFailsTerminatesAfterSingleRetryWithAccurateError() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-double-fail.invalid")!)

    // Case A: Both PCC and on-device safety filters block content.
    let safetyFixture = Fixture(
      cloudStreamError: CopilotCloudTurnError.safetyBlocked,
      onDeviceStreamError: LanguageModelSession.GenerationError.guardrailViolation(.init(debugDescription: "Local filter"))
    )
    let safetyAgent = BlueskyIntelligenceAgent(client: client, turnHooks: safetyFixture.hooks(withCloud: true))
    do {
      _ = try await collect(await safetyAgent.streamTurn(
        conversationID: UUID(), accountDID: "did:plc:a", prompt: "Analyze",
        context: .search(query: "topic"), history: [], route: .privateCloudCompute,
        currentClient: client, imageAuthorization: .denied
      ))
      Issue.record("Expected safetyBlockedRetryFailed(.onDeviceSafetyBlocked)")
    } catch let error as CopilotCloudTurnError {
      #expect(error == .safetyBlockedRetryFailed(.onDeviceSafetyBlocked))
      #expect(!error.canOfferOnDeviceRetry)
    }
    #expect(await safetyFixture.cloudSubmitted.count == 1)
    #expect(await safetyFixture.submitted.count == 1)

    // Case B: PCC safety filter + on-device context limit exceeded.
    let contextFixture = Fixture(
      cloudStreamError: CopilotCloudTurnError.safetyBlocked,
      onDeviceStreamError: BlueskyAgentError.contextLimitExceeded(limit: 4_096, required: 9_000)
    )
    let contextAgent = BlueskyIntelligenceAgent(client: client, turnHooks: contextFixture.hooks(withCloud: true))
    do {
      _ = try await collect(await contextAgent.streamTurn(
        conversationID: UUID(), accountDID: "did:plc:a", prompt: "Analyze long thread",
        context: .search(query: "topic"), history: [], route: .privateCloudCompute,
        currentClient: client, imageAuthorization: .denied
      ))
      Issue.record("Expected safetyBlockedRetryFailed(.onDeviceContextLimitExceeded)")
    } catch let error as CopilotCloudTurnError {
      #expect(error == .safetyBlockedRetryFailed(.onDeviceContextLimitExceeded))
      #expect(!error.canOfferOnDeviceRetry)
    }
    #expect(await contextFixture.cloudSubmitted.count == 1)
    #expect(await contextFixture.submitted.count == 1)
  }

  @Test(.enabled(if: imageSupported))
  func pccGuardrailWhenOnDeviceUnavailableGoesStraightToClearError() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-no-local.invalid")!)
    let fixture = Fixture(
      cloudStreamError: CopilotCloudTurnError.safetyBlocked,
      onDeviceAvailable: false
    )
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks(withCloud: true))
    do {
      _ = try await collect(await agent.streamTurn(
        conversationID: UUID(), accountDID: "did:plc:a", prompt: "Analyze",
        context: .search(query: "topic"), history: [], route: .privateCloudCompute,
        currentClient: client, imageAuthorization: .denied
      ))
      Issue.record("Expected safetyBlockedRetryFailed(.onDeviceUnavailable)")
    } catch let error as CopilotCloudTurnError {
      #expect(error == .safetyBlockedRetryFailed(.onDeviceUnavailable))
      #expect(!error.canOfferOnDeviceRetry)
    }
    #expect(await fixture.cloudSubmitted.count == 1)
    #expect(await fixture.submitted.isEmpty)
  }

  @Test(.enabled(if: imageSupported))
  func nonGuardrailPCCErrorDoesNotTriggerAutoRetryOnDevice() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-network.invalid")!)
    let fixture = Fixture(cloudStreamError: CopilotCloudTurnError.networkFailure)
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks(withCloud: true))
    do {
      _ = try await collect(await agent.streamTurn(
        conversationID: UUID(), accountDID: "did:plc:a", prompt: "Analyze",
        context: .search(query: "topic"), history: [], route: .privateCloudCompute,
        currentClient: client, imageAuthorization: .denied
      ))
      Issue.record("Expected networkFailure without on-device auto-retry")
    } catch let error as CopilotCloudTurnError {
      #expect(error == .networkFailure)
      #expect(error.canOfferOnDeviceRetry)
    }
    #expect(await fixture.cloudSubmitted.count == 1)
    #expect(await fixture.submitted.isEmpty)
  }

  enum Stage: String, CaseIterable, Sendable { case read, load, count, stream }
  enum Invalidation: String, CaseIterable, Sendable { case client, context, conversation }

  private func collect(_ stream: AsyncThrowingStream<CopilotTurnEvent, Error>) async throws -> [CopilotTurnEvent] {
    var events: [CopilotTurnEvent] = []
    for try await event in stream { events.append(event) }
    return events
  }

  private func imageContext() -> CopilotContext {
    let uri = "at://did:plc:a/app.bsky.feed.post/image"
    let snapshot = CopilotPostEvidence(selectedPost: .init(uri: uri, cid: "cid", authorDID: "did:plc:a", text: "Selected", media: [
      .init(kind: .image, altText: "First", thumbnailURL: URL(string: "https://example.invalid/first")),
      .init(kind: .image, altText: "Second", thumbnailURL: URL(string: "https://example.invalid/second"))
    ]), quotedPosts: [], coverage: ["Metadata snapshot"])
    return .post(uri: uri, cid: "cid", authorDID: "did:plc:a", text: "Selected", evidence: snapshot)
  }

  private func quadImageContext() -> CopilotContext {
    let uri = "at://did:plc:a/app.bsky.feed.post/quad"
    let media: [CopilotPostEvidence.Media] = (1...4).map { idx in
      .init(
        kind: .image,
        altText: "Alt \(idx)",
        thumbnailURL: URL(string: "https://example.invalid/img\(idx)")
      )
    }
    let snapshot = CopilotPostEvidence(
      selectedPost: .init(uri: uri, cid: "cid", authorDID: "did:plc:a", text: "Quad", media: media),
      quotedPosts: [],
      coverage: ["Metadata snapshot"]
    )
    return .post(uri: uri, cid: "cid", authorDID: "did:plc:a", text: "Quad", evidence: snapshot)
  }

  private actor Gate {
    var entered = false
    var exited = false
    var released = false
    var entrants: [CheckedContinuation<Void, Never>] = []
    var exits: [CheckedContinuation<Void, Never>] = []
    var blocked: [CheckedContinuation<Void, Never>] = []
    func pause() async {
      entered = true
      entrants.forEach { $0.resume() }; entrants.removeAll()
      if !released { await withCheckedContinuation { blocked.append($0) } }
      exited = true
      exits.forEach { $0.resume() }; exits.removeAll()
    }
    func waitForEntry() async { if !entered { await withCheckedContinuation { entrants.append($0) } } }
    func waitForExit() async { if !exited { await withCheckedContinuation { exits.append($0) } } }
    func release() {
      released = true
      blocked.forEach { $0.resume() }; blocked.removeAll()
    }
  }

  @available(iOS 26.0, macOS 26.0, *)
  private actor Fixture {
    nonisolated let gate = Gate()
    nonisolated let pausedStage: Stage?
    nonisolated let imageCannotFit: Bool
    nonisolated let failAfterPause: Bool
    nonisolated let toolActivityAction: (@Sendable (ToolContext) async throws -> Void)?
    nonisolated let cloudImageUnavailableReason: String?
    nonisolated let cloudStreamError: Error?
    nonisolated let cloudPartialDeltaBeforeError: String?
    nonisolated let onDeviceStreamError: Error?
    nonisolated let onDeviceAvailable: Bool
    private(set) var readClients: [ObjectIdentifier] = []
    private(set) var loadedURLs: [URL] = []
    private(set) var counted: [CopilotTurnInput] = []
    private(set) var submitted: [CopilotTurnInput] = []
    private(set) var cloudCounted: [CopilotTurnInput] = []
    private(set) var cloudSubmitted: [CopilotTurnInput] = []
    init(
      pausedStage: Stage? = nil,
      imageCannotFit: Bool = false,
      failAfterPause: Bool = false,
      toolActivityAction: (@Sendable (ToolContext) async throws -> Void)? = nil,
      cloudImageUnavailableReason: String? = nil,
      cloudStreamError: Error? = nil,
      cloudPartialDeltaBeforeError: String? = nil,
      onDeviceStreamError: Error? = nil,
      onDeviceAvailable: Bool = true
    ) {
      self.pausedStage = pausedStage
      self.imageCannotFit = imageCannotFit
      self.failAfterPause = failAfterPause
      self.toolActivityAction = toolActivityAction
      self.cloudImageUnavailableReason = cloudImageUnavailableReason
      self.cloudStreamError = cloudStreamError
      self.cloudPartialDeltaBeforeError = cloudPartialDeltaBeforeError
      self.onDeviceStreamError = onDeviceStreamError
      self.onDeviceAvailable = onDeviceAvailable
    }
    nonisolated func hooks(withCloud: Bool = false) -> CopilotTurnHooks {
      let cloudRuntime: CopilotTurnRuntime? = withCloud ? CopilotTurnRuntime(
        contextSize: 32_768,
        reservedTokenCount: 2_000,
        countsFullPrompt: true,
        imageUnavailableReason: cloudImageUnavailableReason,
        tokenCount: { try await self.countCloud($0) },
        stream: { input in
          AsyncThrowingStream { continuation in
            let task = Task {
              do {
                try await self.submitCloud(input)
                if let partial = self.cloudPartialDeltaBeforeError {
                  continuation.yield(partial)
                }
                if let cloudErr = self.cloudStreamError {
                  throw cloudErr
                }
                continuation.yield("Cloud fixture answer")
                continuation.finish()
              } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
          }
        }
      ) : nil
      return .init(
        runtime: .init(contextSize: 4_096, reservedTokenCount: 1_000, countsFullPrompt: true,
          imageUnavailableReason: nil, tokenCount: { try await self.count($0) }, stream: { input in
            AsyncThrowingStream { continuation in
              let task = Task {
                do {
                  try await self.submit(input)
                  if let localErr = self.onDeviceStreamError {
                    throw localErr
                  }
                  continuation.yield("Fixture answer")
                  continuation.finish()
                } catch { continuation.finish(throwing: error) }
              }
              continuation.onTermination = { @Sendable _ in task.cancel() }
            }
          }),
        cloudRuntime: cloudRuntime,
        onDeviceAvailable: onDeviceAvailable,
        read: { try await self.read($0, context: $1) },
        loadImage: { try await self.load($0) },
        onToolContext: toolActivityAction
      )
    }
    private func pause(_ stage: Stage) async throws {
      if pausedStage == stage {
        await gate.pause()
        if failAfterPause { throw FixtureError.failed }
      }
    }
    private func read(_ client: ATProtoClient, context: CopilotContext) async throws -> CopilotTurnHooks.Material {
      readClients.append(ObjectIdentifier(client))
      try await pause(.read)
      return .init(evidence: [.init(origin: "fixture_source", text: "Supplied source",
        sources: [.init(label: "Source", uri: "at://did:plc:a/app.bsky.feed.post/source")], wasTruncated: false)],
        proposal: .preparePostDraft(text: "Draft"))
    }
    private func load(_ url: URL) async throws -> CGImage {
      loadedURLs.append(url)
      try await pause(.load)
      let context = try #require(CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8, bytesPerRow: 12,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      return try #require(context.makeImage())
    }
    private func count(_ input: CopilotTurnInput) async throws -> Int {
      counted.append(input)
      try await pause(.count)
      return imageCannotFit && input.attachmentCount == 1 ? 4_000 : 100
    }
    private func submit(_ input: CopilotTurnInput) async throws {
      submitted.append(input)
      try await pause(.stream)
    }
    private func countCloud(_ input: CopilotTurnInput) async throws -> Int {
      cloudCounted.append(input)
      return 200 + input.attachmentCount * 500
    }
    private func submitCloud(_ input: CopilotTurnInput) async throws {
      cloudSubmitted.append(input)
    }
    private enum FixtureError: Error { case failed }
  }
}
#endif
