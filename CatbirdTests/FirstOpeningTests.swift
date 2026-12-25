#if os(iOS)
  @testable import Petrel
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  /// SwiftUI builds a sheet or the next page when it opens. What was chosen or loaded just before has to be in it the
  /// first time too.
  @Suite("Pages and sheets that open for the first time")
  @MainActor
  struct FirstOpeningTests {
    private actor SentReports {
      private(set) var reasons: [String] = []
      func append(_ reason: String) { reasons.append(reason) }
    }

    @Test("the report form's last page names the chosen reason, and the report has it")
    func chosenReason() async throws {
      let sent = SentReports()
      try await withReportForm(sending: sent) { form in
        try await form.press("Misleading, Spam, or Scams")
        try await form.press("Spam")
        try await form.wait { $0.contains("Violation") }
        #expect(form.value(after: "Violation") == "Spam")

        try await form.press("Submit Report")
        try await form.wait { $0.contains("Report Submitted") }
        #expect(await sent.reasons == ["tools.ozone.report.defs#reasonMisleadingSpam"])
      }
    }

    @Test("the report form's last page offers the moderation services that loaded while choosing")
    func loadedServices() async throws {
      try await withReportForm(sending: SentReports()) { form in
        try await form.press("Misleading, Spam, or Scams")
        try await form.press("Spam")
        try await form.wait { $0.contains("Violation") }
        #expect(form.labels.contains { $0.hasPrefix("Service, State Fixture Labeler") }, "\(form.labels)")
        #expect(!form.labels.contains { $0.contains("couldn’t be loaded") }, "\(form.labels)")
      }
    }

    @Test("a report about a child’s safety says that it goes to Bluesky")
    func childSafety() async throws {
      try await withReportForm(sending: SentReports()) { form in
        try await form.press("Child Safety")
        try await form.press("Grooming / Exploitation")
        try await form.wait { $0.contains("Violation") }
        #expect(form.labels.contains { $0.contains("always routed directly to official Bluesky") }, "\(form.labels)")
      }
    }

    @Test("Browse All Conversations lists the saved conversations with Ask Catbird")
    func savedConversations() async throws {
      let harness = try ModerationStateHarness()
      defer { harness.tearDown() }
      let account = try await harness.makeAccount(did: ModerationStateFixtures.uniqueDID("askcatbird"))
      let question = "Which birds sing at night?"
      try await CopilotHistoryStore.shared.save(
        CopilotConversation(
          accountDID: account.did, context: .search(query: "birds"),
          turns: [CopilotStoredTurn(role: .user, text: question)]))

      var listed: [String] = []
      try await withPage(NavigationStack { AskCatbirdSettingsView() }, appState: account.appState) { settings in
        try await settings.press("Browse All Conversations")
        let sheet = try await settings.sheet()
        try await sheet.wait { $0.contains { $0.contains(question) || $0.contains("No Past Chats") } }
        listed = sheet.labels
      }
      await CopilotHistoryStore.shared.clear(accountDID: account.did)
      #expect(listed.contains { $0.contains(question) }, "\(listed)")
    }

    /// Shows the form for a made-up post until its moderation services have loaded, then lets `check` use it.
    private func withReportForm(
      sending sent: SentReports, _ check: (SpokenPage) async throws -> Void
    ) async throws {
      let harness = try ModerationStateHarness()
      defer { harness.tearDown() }
      let account = try await harness.makeAccount(did: ModerationStateFixtures.uniqueDID("reportform"))
      // Only the form asks this server, so its requests show how far the form is.
      let server = ModerationStateProtocol.makeServer()
      defer { ModerationStateProtocol.release(server) }
      server.publishLabeler(did: ReportingService.officialBlueskyDID)
      let client = try await ModerationStateNetworkHook.withProtocol(ModerationStateProtocol.self) {
        await ATProtoClient(baseURL: server.baseURL)
      }

      let post = "at://did:plc:statefixtureauthor/app.bsky.feed.post/3statefixturereport"
      let service = ReportingService(
        client: client,
        reportTransport: { input, _ in
          await sent.append(input.reasonType.rawValue)
          return true
        })
      let subject = service.createPostSubject(
        uri: try ATProtocolURI(uriString: post), cid: CID.fromDAGCBOR(Data(post.utf8)))
      let form = ReportFormView(
        reportingService: service, subject: subject, contentDescription: "Post by @author.state.test")

      try await withPage(form, appState: account.appState) { page in
        // The services are complete soon after the answer to the last of the form's two requests.
        try await page.wait { _ in !server.requests(forPath: "getPreferences").isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        try await check(page)
      }
    }

    /// Shows `content` on a screen of its own, tall enough for a whole form, while `check` uses it.
    private func withPage(
      _ content: some View, appState: AppState, _ check: (SpokenPage) async throws -> Void
    ) async throws {
      let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let restore = AppAccessibility.enable()
      let window = UIWindow(windowScene: windowScene)
      window.frame = CGRect(x: 0, y: 0, width: 402, height: 1600)
      let controller = UIHostingController(rootView: content.applyAppStateEnvironment(appState))
      window.rootViewController = controller
      window.makeKeyAndVisible()
      defer {
        window.isHidden = true
        window.rootViewController = nil
        restore()
      }
      try await check(SpokenPage(page: controller.view))
    }
  }

  /// A page as VoiceOver reads it.
  @MainActor
  private struct SpokenPage {
    let page: UIView

    var labels: [String] { AppAccessibility.elements(in: page).compactMap(\.label) }

    func value(after title: String) -> String? {
      let labels = labels
      guard let index = labels.lastIndex(of: title), index + 1 < labels.count else { return nil }
      return labels[index + 1]
    }

    func wait(until condition: ([String]) -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
      let end = ContinuousClock.now + .seconds(5)
      while !condition(labels), ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(20))
        page.layoutIfNeeded()
      }
      try #require(condition(labels), "The page says: \(labels)", sourceLocation: sourceLocation)
    }

    /// Presses the button that is called `title`, or whose label starts with it.
    func press(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
      func button() -> AppAccessibility.Element? {
        AppAccessibility.elements(in: page).last { element in
          guard let label = element.label, element.traits.contains(.button) else { return false }
          return label == title || label.hasPrefix("\(title), ")
        }
      }
      try await wait(until: { _ in button() != nil }, sourceLocation: sourceLocation)
      #expect(button()?.object.accessibilityActivate() == true, sourceLocation: sourceLocation)
    }

    /// The sheet in front of this page, once it is there.
    func sheet(sourceLocation: SourceLocation = #_sourceLocation) async throws -> SpokenPage {
      let end = ContinuousClock.now + .seconds(5)
      while page.window?.rootViewController?.presentedViewController == nil, ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(20))
      }
      let sheet = try #require(
        page.window?.rootViewController?.presentedViewController, "No sheet opened", sourceLocation: sourceLocation)
      return SpokenPage(page: sheet.view)
    }
  }
#endif
