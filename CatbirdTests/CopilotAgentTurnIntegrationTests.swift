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

    @Test(.enabled(if: supported))
    func authorizedLinksArriveBeforeTheFirstDelta() async throws {
      guard #available(iOS 26.0, macOS 26.0, *) else { return }
      let url = try #require(URL(string: "https://example.com/report"))
      let client = await ATProtoClient(baseURL: url)
      let fixture = Fixture()
      let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks())
      let stream = await agent.streamTurn(
        conversationID: UUID(), accountDID: "did:plc:a", prompt: "Read \(url.absoluteString)",
        context: .search(query: "report"), history: [], route: .onDevice,
        currentClient: client, imageAuthorization: .denied
      )
      let events = try await collect(stream)
      let firstText = try #require(
        events.firstIndex {
          if case .textDelta = $0 { return true }
          return false
        })
      #expect(
        events[..<firstText].contains { event in
          guard case .allowedLinks(let keys) = event else { return false }
          return keys.contains(AskCatbirdLinkRegistry.key(for: url))
        })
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

  private static let hotPostURI = "at://did:plc:rep/app.bsky.feed.post/hot"
  private static let replyPostURI = "at://did:plc:rep/app.bsky.feed.post/reply1"

  /// Records a search result on the first attempt only: one widely shared post with a
  /// link and one low-engagement reply that only insults.
  @available(iOS 26.0, macOS 26.0, *)
  private func searchEvidenceAction() -> @Sendable (ToolContext) async throws -> Void {
    actor Once {
      var done = false
      func claim() -> Bool {
        defer { done = true }
        return !done
      }
    }
    let once = Once()
    return { toolContext in
      guard await once.claim() else { return }
      await toolContext.recordSource(label: "@reporter.bsky.social", uri: Self.hotPostURI)
      await toolContext.recordSource(label: "@troll.bsky.social", uri: Self.replyPostURI)
      _ = try await toolContext.read("search_posts") {
        """
        {"coverage":"c","posts":[\
        {"id":"\(Self.hotPostURI)","author":"@reporter.bsky.social","text":"Senate briefing on trade tariffs","likes":120,"links":["https://example.com/briefing"]},\
        {"id":"\(Self.replyPostURI)","author":"@troll.bsky.social","text":"you are an idiot","isReply":true,"likes":1}]}
        """
      }
    }
  }

  @available(iOS 26.0, macOS 26.0, *)
  private func streamSearchTurn(_ agent: BlueskyIntelligenceAgent, client: ATProtoClient) async throws -> [CopilotTurnEvent] {
    try await collect(await agent.streamTurn(
      conversationID: UUID(), accountDID: "did:plc:a", prompt: "What are people saying about the Senate briefing?",
      context: .search(query: "Senate briefing"), history: [], route: .privateCloudCompute,
      currentClient: client, imageAuthorization: .denied
    ))
  }

  @Test(.enabled(if: imageSupported))
  func pccSafetyBlockRetriesOnceOnPCCWithNarrowedEvidenceAndNeverOnDevice() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let suiteName = "CopilotNarrowedRetryTest.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let pref = CopilotRoutePreference(defaults: defaults)
    pref.setRoute(.privateCloudCompute, for: "did:plc:a")

    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-narrowed.invalid")!)
    let fixture = Fixture(
      toolActivityAction: searchEvidenceAction(),
      cloudStreamErrors: [CopilotCloudTurnError.safetyBlocked, nil],
      cloudPartialDeltaBeforeError: "Partial cloud text"
    )
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks(withCloud: true))
    let events = try await streamSearchTurn(agent, client: client)

    #expect(await fixture.cloudSubmitted.count == 2)
    #expect(await fixture.submitted.isEmpty, "A safety block must never fall back to the on-device model")
    let retry = try #require(await fixture.cloudSubmitted.last)
    #expect(retry.text.contains("Senate briefing on trade tariffs"))
    #expect(!retry.text.contains("idiot"))
    #expect(retry.text.contains(AskCatbirdEvidenceNarrowing.retryPromptNote))

    #expect(events.contains { if case .responseReset = $0 { return true }; return false })
    #expect(!events.contains { if case .route(.onDevice) = $0 { return true }; return false })
    #expect(events.contains { if case .completed = $0 { return true }; return false })
    func activity(_ phase: CopilotToolActivity.Phase) -> Bool {
      events.contains {
        if case .toolActivity(let act) = $0 {
          return act.toolName == CopilotToolActivity.pccNarrowedRetryToolName && act.phase == phase
        }
        return false
      }
    }
    #expect(activity(.started))
    #expect(activity(.completed))
    let sourceURIs = events.compactMap { event -> String? in
      if case .source(let source) = event { return source.uri }
      return nil
    }
    #expect(!sourceURIs.contains(Self.replyPostURI))
    #expect(pref.storedRoute(for: "did:plc:a") == .privateCloudCompute)
  }

  @Test(.enabled(if: imageSupported))
  func pccSafetyBlockedTwiceEndsWithNarrowingErrorAndNoOnDeviceCall() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-double-block.invalid")!)
    let fixture = Fixture(
      toolActivityAction: searchEvidenceAction(),
      cloudStreamErrors: [CopilotCloudTurnError.safetyBlocked, CopilotCloudTurnError.safetyBlocked]
    )
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks(withCloud: true))
    do {
      _ = try await streamSearchTurn(agent, client: client)
      Issue.record("Expected safetyBlockedAfterNarrowing")
    } catch let error as CopilotCloudTurnError {
      #expect(error == .safetyBlockedAfterNarrowing)
      #expect(error.isSafetyBlocked)
      #expect(error.canOfferOnDeviceRetry)
      #expect(error.localizedDescription.contains("widely shared posts and links"))
    }
    #expect(await fixture.cloudSubmitted.count == 2)
    #expect(await fixture.submitted.isEmpty)
  }

  @Test(.enabled(if: imageSupported))
  func pccSafetyBlockWithoutPostEvidenceEndsWithoutRetry() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-no-evidence.invalid")!)
    let fixture = Fixture(
      cloudStreamError: LanguageModelSession.GenerationError.guardrailViolation(.init(debugDescription: "PCC filter")),
      cloudPartialDeltaBeforeError: "Partial cloud text"
    )
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks(withCloud: true))
    let context = quadImageContext()
    do {
      _ = try await collect(await agent.streamTurn(
        conversationID: UUID(), accountDID: "did:plc:a", prompt: "Analyze this post",
        context: context, history: [], route: .privateCloudCompute,
        selectedImageIDs: context.imageCandidates.map(\.id),
        currentClient: client, imageAuthorization: .init { _, _ in true }
      ))
      Issue.record("Expected safetyBlocked")
    } catch let error as CopilotCloudTurnError {
      // No narrowed retry ran, so the error must not claim one did.
      #expect(error == .safetyBlocked)
    }
    #expect(await fixture.cloudSubmitted.count == 1)
    #expect(await fixture.submitted.isEmpty)
  }

  @Test(.enabled(if: imageSupported))
  func pccSafetyBlockDoesNotRetryWhenQuotaIsReached() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-quota-gate.invalid")!)
    let reset = Date(timeIntervalSince1970: 1_800_000_000)
    let fixture = Fixture(
      toolActivityAction: searchEvidenceAction(),
      cloudStreamErrors: [CopilotCloudTurnError.safetyBlocked],
      cloudQuota: .limitReached(resetDate: reset)
    )
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks(withCloud: true))
    do {
      _ = try await streamSearchTurn(agent, client: client)
      Issue.record("Expected quotaReached")
    } catch let error as CopilotCloudTurnError {
      #expect(error == .quotaReached(resetDate: reset))
    }
    #expect(await fixture.cloudSubmitted.count == 1)
    #expect(await fixture.submitted.isEmpty)
  }

  @Test(.enabled(if: imageSupported))
  func pccQuotaReachedDuringNarrowedRetrySurfacesAsQuota() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-quota-retry.invalid")!)
    let fixture = Fixture(
      toolActivityAction: searchEvidenceAction(),
      cloudStreamErrors: [
        CopilotCloudTurnError.safetyBlocked,
        LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "429"))
      ]
    )
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks(withCloud: true))
    do {
      _ = try await streamSearchTurn(agent, client: client)
      Issue.record("Expected quotaReached")
    } catch let error as CopilotCloudTurnError {
      #expect(error == .quotaReached(resetDate: nil))
    }
    #expect(await fixture.cloudSubmitted.count == 2)
    #expect(await fixture.submitted.isEmpty)
  }

  @Test(.enabled(if: imageSupported))
  func pccRateLimitedFirstAttemptMapsToQuotaWithoutRetry() async throws {
    guard #available(iOS 27.0, macOS 27.0, *) else { return }
    let client = await ATProtoClient(baseURL: URL(string: "https://pcc-rate-limited.invalid")!)
    let fixture = Fixture(
      toolActivityAction: searchEvidenceAction(),
      cloudStreamError: LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "429"))
    )
    let agent = BlueskyIntelligenceAgent(client: client, turnHooks: fixture.hooks(withCloud: true))
    do {
      _ = try await streamSearchTurn(agent, client: client)
      Issue.record("Expected quotaReached")
    } catch let error as CopilotCloudTurnError {
      #expect(error.isQuota)
    }
    #expect(await fixture.cloudSubmitted.count == 1)
    #expect(await fixture.submitted.isEmpty)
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

    // MARK: - The saved private-read mark

    private actor TaintSeen {
      private(set) var values: [Bool] = []
      func record(_ value: Bool) { values.append(value) }
    }

    private func makeHistoryDirectory() -> URL {
      FileManager.default.temporaryDirectory
        .appendingPathComponent("CopilotPrivateReadTests-\(UUID().uuidString)", isDirectory: true)
    }

    /// Runs one on-device turn with no history and reports whether it started off the web.
    @available(iOS 26.0, macOS 26.0, *)
    private func nextTurnIsTainted(
      conversationID: UUID, accountDID: String = "did:plc:a", directory: URL, client: ATProtoClient,
      history: [CopilotStoredTurn] = []
    ) async throws -> Bool {
      let seen = TaintSeen()
      let fixture = Fixture(toolActivityAction: { context in
        await seen.record(await context.isTaintedByPrivateData)
      })
      // A new store and agent each time, as after a relaunch.
      let agent = BlueskyIntelligenceAgent(
        client: client, turnHooks: fixture.hooks(), historyStore: CopilotHistoryStore(baseDirectory: directory))
      _ = try await collect(
        await agent.streamTurn(
          conversationID: conversationID, accountDID: accountDID, prompt: "Read https://example.com/a",
          context: .search(query: "text"), history: history, route: .onDevice, currentClient: client,
          imageAuthorization: .denied))
      return try #require(await seen.values.last)
    }

    @Test(.enabled(if: supported))
    func aPrivateReadMarksTheConversationAcrossRelaunchButNotOtherAccountsOrConversations() async throws {
      guard #available(iOS 26.0, macOS 26.0, *) else { return }
      let directory = makeHistoryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let client = await ATProtoClient(baseURL: URL(string: "https://private-mark.invalid")!)
      let conversation = UUID()
      #expect(try await !nextTurnIsTainted(conversationID: conversation, directory: directory, client: client))

      let fixture = Fixture(toolActivityAction: { context in
        _ = try await context.read("get_notifications") { "{}" }
      })
      let agent = BlueskyIntelligenceAgent(
        client: client, turnHooks: fixture.hooks(), historyStore: CopilotHistoryStore(baseDirectory: directory))
      _ = try await collect(
        await agent.streamTurn(
          conversationID: conversation, accountDID: "did:plc:a", prompt: "Catch me up",
          context: .search(query: "text"), history: [], route: .onDevice, currentClient: client,
          imageAuthorization: .denied))

      // Nothing in the history says so any more: only the saved mark does.
      #expect(try await nextTurnIsTainted(conversationID: conversation, directory: directory, client: client))
      #expect(
        try await !nextTurnIsTainted(
          conversationID: conversation, accountDID: "did:plc:b", directory: directory, client: client))
      #expect(try await !nextTurnIsTainted(conversationID: UUID(), directory: directory, client: client))
    }

    @Test(.enabled(if: supported))
    func privateReadsInTheHistoryTaintTheTurnAndSaveTheMark() async throws {
      guard #available(iOS 26.0, macOS 26.0, *) else { return }
      let directory = makeHistoryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let client = await ATProtoClient(baseURL: URL(string: "https://private-history.invalid")!)
      let conversation = UUID()
      var answer = CopilotStoredTurn(role: .assistant, text: "Your timeline")
      answer.researchSteps = [
        CopilotToolActivity(toolName: "get_following_timeline", phase: .completed, label: "Read")
      ]
      #expect(
        try await nextTurnIsTainted(
          conversationID: conversation, directory: directory, client: client, history: [answer]))
      #expect(try await nextTurnIsTainted(conversationID: conversation, directory: directory, client: client))
    }

    @Test(.enabled(if: imageSupported))
    func aPrivateReadBeforeASafetyRetryStillMarksTheConversation() async throws {
      guard #available(iOS 27.0, macOS 27.0, *) else { return }
      let directory = makeHistoryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let client = await ATProtoClient(baseURL: URL(string: "https://private-retry.invalid")!)
      let conversation = UUID()
      let posts = searchEvidenceAction()
      let seen = TaintSeen()
      let fixture = Fixture(
        toolActivityAction: { context in
          if await seen.values.isEmpty {
            _ = try await context.read("get_notifications") { "{}" }
            try await posts(context)
          }
          await seen.record(await context.isTaintedByPrivateData)
        },
        cloudStreamErrors: [CopilotCloudTurnError.safetyBlocked, nil]
      )
      let agent = BlueskyIntelligenceAgent(
        client: client, turnHooks: fixture.hooks(withCloud: true),
        historyStore: CopilotHistoryStore(baseDirectory: directory))
      _ = try await collect(
        await agent.streamTurn(
          conversationID: conversation, accountDID: "did:plc:a", prompt: "What are people saying?",
          context: .search(query: "Senate briefing"), history: [], route: .privateCloudCompute,
          currentClient: client, imageAuthorization: .denied))

      #expect(await seen.values == [true, true])
      #expect(try await nextTurnIsTainted(conversationID: conversation, directory: directory, client: client))
    }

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
    /// Outcome of each cloud call in order: an error to throw, or nil to answer. The last entry repeats.
    nonisolated let cloudStreamErrors: [Error?]
    nonisolated let cloudQuota: CopilotCloudStatus.Quota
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
      cloudStreamErrors: [Error?]? = nil,
      cloudQuota: CopilotCloudStatus.Quota = .available,
      cloudPartialDeltaBeforeError: String? = nil,
      onDeviceStreamError: Error? = nil,
      onDeviceAvailable: Bool = true
    ) {
      self.pausedStage = pausedStage
      self.imageCannotFit = imageCannotFit
      self.failAfterPause = failAfterPause
      self.toolActivityAction = toolActivityAction
      self.cloudImageUnavailableReason = cloudImageUnavailableReason
      self.cloudStreamErrors = cloudStreamErrors ?? [cloudStreamError]
      self.cloudQuota = cloudQuota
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
                let attempt = try await self.submitCloud(input)
                if let partial = self.cloudPartialDeltaBeforeError {
                  continuation.yield(partial)
                }
                let outcomes = self.cloudStreamErrors
                if let cloudErr = outcomes[min(attempt, outcomes.count - 1)] {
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
        onToolContext: toolActivityAction,
        cloudQuota: { [cloudQuota] in cloudQuota }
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
    /// Records the call and returns its zero-based position.
    private func submitCloud(_ input: CopilotTurnInput) async throws -> Int {
      cloudSubmitted.append(input)
      return cloudSubmitted.count - 1
    }
    private enum FixtureError: Error { case failed }
  }
}
#endif
