#if os(iOS)
import Observation
import Petrel
import SwiftData
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import Catbird

/// Component captures with measured SwiftUI geometry, recognized visible text,
/// and retained state. These do not qualify whole-app window/device resizing.
@MainActor
final class SocialComponentLayoutTests: XCTestCase {
  func testProfileLabelsAreEnumeratedAtLargeTextAndRTL() async throws {
    // The chips' issuers are asserted through their VoiceOver labels, which SwiftUI builds only
    // while app accessibility is on.
    let restoreAccessibility = AppAccessibility.enable()
    defer { restoreAccessibility() }
    try await withFixture { state, client in
      let original = try XCTUnwrap(SocialActionsFixtureData.labels(owned: false).first)
      let otherIssuer = try DID(didString: "did:plc:independentlabeler")
      let otherLabel = ComAtprotoLabelDefs.Label(
        src: otherIssuer, uri: original.uri, val: original.val, cts: original.cts
      )
      let otherLabeler = AppBskyLabelerDefs.LabelerViewDetailed(
        uri: try ATProtocolURI(uriString: "at://\(otherIssuer.didString())/app.bsky.labeler.service/self"),
        cid: SocialActionsFixtureData.labeler.cid,
        creator: .init(did: otherIssuer, handle: try Handle(handleString: "independent.labels.test"), displayName: "Independent Labels"),
        policies: .init(labelValues: [.init(rawValue: original.val)], labelValueDefinitions: [
          .init(identifier: original.val, severity: "inform", blurs: "none", locales: [
            .init(lang: LanguageCodeContainer(lang: Locale.Language(identifier: "en")),
              name: "Community membership verified after participation", description: "An informational membership label")
          ])
        ]),
        indexedAt: original.cts
      )
      // Two issuers can apply the same value; both must retain their own row and details.
      let labels = AccountLabelPresentation.accountLabels(
        [original, otherLabel], subjectDID: original.uri.uriString(),
        subscribedIssuers: [original.src.didString(), otherIssuer.didString()]
      )
      let labelers = [SocialActionsFixtureData.labeler, otherLabeler]
      // Each label is one chip that shows its name; the issuer is in the chip's VoiceOver label and
      // in the details sheet the chip opens.
      let expectedChips = Dictionary(uniqueKeysWithValues: labels.map { label in
        let info = AccountLabelPresentation(label: label, labeler: labelers.first { $0.creator.did == label.src })
        return ("profileAccountLabel-\(label.id)", "\(info.name), \(info.attribution)")
      })
      XCTAssertTrue(expectedChips.values.contains(
        "Community membership verified after participation, Issued by Independent Labels (@independent.labels.test)"))
      let independentLabel = try XCTUnwrap(labels.first { $0.src == otherIssuer })
      var selections: [String] = []
      for direction in [LayoutDirection.leftToRight, .rightToLeft] {
        let rows = ProfileAccountLabelsView(
          labels: labels, viewerDID: state.userDID, isActiveViewer: { true },
          labelers: labelers,
          onSelectLabel: { selections.append($0.id) }
        )
        let content = ScrollView { rows.padding(.horizontal, 16) }
          .environment(\.layoutDirection, direction)
        try await self.captureSizes(
          component: direction == .leftToRight ? "profile-label-list-ltr" : "profile-label-list-rtl",
          state: state, content: content,
          expectedText: { name in
            name == "short" ? ["Joined May 23"] : ["Joined May 23", "Community membership verified"]
          },
          validateState: { view in
            XCTAssertEqual(labels.count, 2)
            XCTAssertEqual(Set(labels.map(\.id)).count, 2)
            XCTAssertTrue(selections.isEmpty, "Layout changes must not open an inspector")
            XCTAssertTrue(labels.allSatisfy { !ReportingService.canAppeal($0, viewerDID: state.userDID) })
            let chips = AppAccessibility.elements(in: view)
              .filter { ($0.identifier ?? "").hasPrefix("profileAccountLabel-") }
            XCTAssertEqual(chips.count, labels.count, "Every label is its own chip")
            let content = view.bounds.inset(by: view.safeAreaInsets).insetBy(dx: -1, dy: -1)
            for chip in chips {
              XCTAssertEqual(chip.label, chip.identifier.flatMap { expectedChips[$0] }, "VoiceOver names the label and its issuer")
              XCTAssertTrue(chip.traits.contains(.button))
              XCTAssertTrue(content.contains(chip.frame), "\(chip.identifier ?? "") lies inside the content: \(chip.frame)")
            }
            // Chips follow the label order in reading direction, wrapping to a new row when needed.
            let ordered = labels.compactMap { label in chips.first { $0.identifier == "profileAccountLabel-\(label.id)" } }
            if ordered.count == 2 {
              let (first, second) = (ordered[0].frame, ordered[1].frame)
              if abs(first.midY - second.midY) < 1 {
                XCTAssertTrue(direction == .leftToRight ? first.maxX <= second.minX : first.minX >= second.maxX,
                  "The first chip leads its row: \(first) then \(second)")
              } else {
                XCTAssertLessThan(first.maxY, second.minY, "A wrapped chip starts the next row")
              }
            }
          }
        )
      }

      // Activating a chip (as VoiceOver does) selects that label, and the details sheet the header
      // opens for it names the issuer.
      try await self.activateChip("profileAccountLabel-\(independentLabel.id)", in: ProfileAccountLabelsView(
        labels: labels, viewerDID: state.userDID, isActiveViewer: { true },
        labelers: labelers, onSelectLabel: { selections.append($0.id) }
      ), state: state, performed: { !selections.isEmpty })
      XCTAssertEqual(selections, [independentLabel.id])
      let details = LabelsOnMeView(
        labels: labels.filter { selections.contains($0.id) },
        targetDescription: "A profile with informational account labels",
        viewerDID: state.userDID,
        reportingService: ReportingService(
          client: client, reportTransport: { _, _ in false },
          activeAccountDID: { SocialActionsFixtureData.viewerDID }
        ),
        labelers: labelers
      )
      try await self.captureSizes(
          component: "profile-label-details", state: state, content: details,
          // Verify the title at every width. The count can wrap onto its own line, where
          // Vision can drop its punctuation. Check the exact heading in the accessibility tree.
          expectedText: { name in
            switch name {
            case "tall":
              ["Applied Labels", "Active Labels", "Community membership verified", "Issued by", "Independent Labels"]
            case "short": ["Applied Labels"]
            default: ["Applied Labels", "Active Labels"]
            }
          },
          validateState: { view in
            XCTAssertEqual(selections, [independentLabel.id], "Showing details must not select another label")
            guard view.bounds.height > 350 else { return }
            let heading = try XCTUnwrap(
              AppAccessibility.elements(in: view).first {
                $0.label == "Active Labels (1)" && $0.traits.contains(.header)
              }
            )
            XCTAssertTrue(view.bounds.contains(heading.frame), "The active label count must be fully visible")
          }
        )
      }
    }

  func testLabelInspectorResizesAtLargeText() async throws {
    try await withFixture { state, client in
      let labels = SocialActionsFixtureData.labels(owned: false)
      let inspector = LabelsOnMeView(
        labels: labels,
        targetDescription: "A profile with a long display name and informational account labels",
        viewerDID: state.userDID,
        reportingService: ReportingService(
          client: client, reportTransport: { _, _ in false },
          activeAccountDID: { SocialActionsFixtureData.viewerDID }
        ),
        labelers: [SocialActionsFixtureData.labeler]
      )
      try await self.captureSizes(
        component: "account-labels", state: state, content: inspector,
        expectedText: { _ in ["labels"] }
      ) { _ in
        XCTAssertEqual(labels.count, 1)
        let label = try XCTUnwrap(labels.first)
        XCTAssertEqual(AccountLabelPresentation(label: label, labeler: SocialActionsFixtureData.labeler).name, "Joined May 23")
        XCTAssertFalse(ReportingService.canAppeal(label, viewerDID: state.userDID))
      }
    }
  }

  /// The Germ action lives in the profile's More Options menu, which a hosted component capture
  /// cannot open; `SocialActionsUITests.testGermMenuActionResizesAtLargeText` covers it there.
  func testProfileHeaderResizesAtLargeText() async throws {
    try await withFixture { state, client in
      let model = ProfileViewModel(
        client: client, userDID: SocialActionsFixtureData.profile.did.didString(), currentUserDID: state.userDID
      )
      model.selectedProfileTab = .media
      let navigation = ProfileLayoutState()
        navigation.path.append(NavigationDestination.profile("retained-profile-destination"))
      let profile = ProfileLayoutContent(state: state, model: model, navigation: navigation)
      try await self.captureSizes(
        component: "profile-germ", state: state, content: profile,
        expectedText: { name in
          name == "short" ? ["River"] : ["joined-may", "Following", "Followers", "Posts"]
        }
      ) { _ in
        XCTAssertEqual(model.selectedProfileTab, .media)
        XCTAssertEqual(navigation.path.count, 1)
        XCTAssertFalse(navigation.editing)
        XCTAssertEqual(model.currentUserDID, state.userDID)
        XCTAssertEqual(AccountLabelPresentation.accountLabels(
          SocialActionsFixtureData.profile.labels ?? [],
          subjectDID: SocialActionsFixtureData.profile.did.didString(),
          subscribedIssuers: [ReportingService.officialBlueskyDID]
        ).count, 1)
        XCTAssertNotNil(GermProfileAction.make(
          metadata: SocialActionsFixtureData.profile.associated?.germ,
          profileDID: SocialActionsFixtureData.profile.did.didString(), viewerDID: state.userDID,
          loadedForViewerDID: model.currentUserDID, profileFollowsViewer: false, isBlocked: false
        ))
      }
    }
  }

  func testSavedDraftsResizeWithoutChangingDrafts() async throws {
    try await withFixture { state, _ in
      let container = try ModelContainer(for: DraftPost.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
      let local = try DraftPost.create(from: SocialActionsFixtureData.draft("A draft saved on this device."), accountDID: state.userDID)
      let recovery = try DraftPost.create(from: SocialActionsFixtureData.draft("My earlier wording, preserved after another device edited the draft."), accountDID: state.userDID)
      var syncState = DraftSyncState()
      syncState.recoveryReason = "Changed on another device. Your local version was preserved."
      recovery.syncMetadata = try JSONEncoder().encode(syncState)
      let media = try DraftPost.create(from: SocialActionsFixtureData.draft("A draft with a photo saved in another app."), accountDID: state.userDID)
      media.remoteId = "3fixturemedia"
      media.remoteMediaDeviceName = "Bluesky on iPhone"
      let drafts = [local, recovery, media]
      for draft in drafts { container.mainContext.insert(draft) }
      try container.mainContext.save()
      // This DEBUG seam bypasses legacy migration and disables remote sync.
      state.composerDraftManager.configureForTesting(modelContext: container.mainContext)
      let originalIDs = state.composerDraftManager.savedDrafts.map(\.id)
      let originalBytes = Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0.draftData) })
      var selectedIDs: [UUID] = []
      let list = DraftsListView(appState: state) { selectedIDs.append($0.id) }
      try await self.captureSizes(
        component: "saved-drafts", state: state, content: list,
        expectedText: { _ in ["Drafts", "Sync with Bluesky"] }
      ) { _ in
        XCTAssertFalse(state.composerDraftManager.isDraftSyncEnabled)
        XCTAssertEqual(state.composerDraftManager.savedDrafts.map(\.id), originalIDs)
        XCTAssertTrue(selectedIDs.isEmpty, "Resizing must not select or publish a draft")
        let stored = try container.mainContext.fetch(FetchDescriptor<DraftPost>())
        XCTAssertEqual(stored.count, 3)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: stored.map { ($0.id, $0.draftData) }), originalBytes)
        XCTAssertEqual(media.remoteId, "3fixturemedia")
        XCTAssertEqual(media.remoteMediaDeviceName, "Bluesky on iPhone")
        XCTAssertNotNil(recovery.syncMetadata)
      }
    }
  }

  func testSavedDraftsSyncEnabledHidesBlanketRecoveryAndRendersCleanRows() async throws {
    try await withFixture { state, _ in
      let container = try ModelContainer(for: DraftPost.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
      let synced = try DraftPost.create(from: SocialActionsFixtureData.draft("i use my own app idk what you guys are talking about."), accountDID: state.userDID)
      let syncedDraft = try synced.decodeDraft()
      let syncedPayload = try DraftWireEnvelope.encode(DraftSyncTranslator.remoteDraft(
        from: syncedDraft, deviceId: DraftSyncService.deviceId, deviceName: DraftSyncService.deviceName
      ))
      synced.remoteId = "3k4duaz5vfs2b"
      var syncedState = DraftSyncState()
      syncedState.baselineLocal = syncedDraft
      syncedState.baselineRemote = syncedPayload
      synced.syncMetadata = try JSONEncoder().encode(syncedState)
      synced.modifiedDate = Date().addingTimeInterval(-3600)

      let quoteDraft = PostComposerDraft(
        postText: "THIS GUY DOESNT EVEN LIKE CHINA! LET ME GO INSTEAD",
        mediaItems: [], videoItem: nil, selectedGif: nil,
        selectedLanguages: [], selectedLabels: [], outlineTags: [], threadEntries: [],
        isThreadMode: false, currentThreadIndex: 0,
        parentPostURI: nil,
        quotedPostURI: "at://did:plc:author/app.bsky.feed.post/3k4duaz5vfs2b",
        quotedPostCID: "bafyreia6lqbkx5cocvtf4pbbmbfyosfwf54izqgiqbbiudqlhjcxkhbxie"
      )
      let legacyQuote = try DraftPost.create(from: quoteDraft, accountDID: state.userDID)
      var legacyState = DraftSyncState()
      legacyState.recoveryReason = "Recovered from an earlier composer session."
      legacyQuote.syncMetadata = try JSONEncoder().encode(legacyState)
      legacyQuote.modifiedDate = Date().addingTimeInterval(-7200)

      let replyDraft = PostComposerDraft(
        postText: "Great point, will follow up later.",
        mediaItems: [], videoItem: nil, selectedGif: nil,
        selectedLanguages: [], selectedLabels: [], outlineTags: [], threadEntries: [],
        isThreadMode: false, currentThreadIndex: 0,
        parentPostURI: "at://did:plc:author/app.bsky.feed.post/3k4duaz5vfs2b",
        quotedPostURI: nil
      )
      let reply = try DraftPost.create(from: replyDraft, accountDID: state.userDID)
      reply.modifiedDate = Date().addingTimeInterval(-60)

      let conflict = try DraftPost.create(from: SocialActionsFixtureData.draft("Earlier wording kept after another app edited this draft."), accountDID: state.userDID)
      var conflictState = DraftSyncState()
      conflictState.recoveryReason = "Another app changed this draft. Your previous version was kept here."
      conflict.syncMetadata = try JSONEncoder().encode(conflictState)
      conflict.modifiedDate = Date().addingTimeInterval(-10_800)

      for draft in [synced, legacyQuote, reply, conflict] { container.mainContext.insert(draft) }
      try container.mainContext.save()

      state.composerDraftManager.configureForTesting(modelContext: container.mainContext)
      let persistence = DraftPersistence(modelContext: container.mainContext)
      let emptyTransport = EmptyCursorDraftTransport(records: [
        DraftRemoteRecord(id: "3k4duaz5vfs2b", payload: syncedPayload, createdAt: synced.createdDate, updatedAt: synced.modifiedDate)
      ])
      state.composerDraftManager.useDraftSyncServiceForTesting(
        DraftSyncService(
          persistence: persistence,
          clientProvider: { nil },
          accountProvider: { state.userDID },
          enabledProvider: { true },
          transportProvider: { _ in emptyTransport }
        )
      )

      let list = DraftsListView(appState: state) { _ in }
        .preferredColorScheme(.dark)
      try await self.captureSizes(
        component: "saved-drafts-synced-dark", state: state, content: list,
        expectedText: { name in
          name == "short"
            ? ["Drafts"]
            : ["Drafts", "On this device", "my own app", "THIS GUY DOESNT EVEN LIKE CHINA"]
        }
      ) { _ in
        XCTAssertTrue(state.composerDraftManager.isDraftSyncEnabled)
        XCTAssertNil(state.composerDraftManager.draftSyncIssue)
        XCTAssertEqual(state.composerDraftManager.savedDrafts.count, 4)
        let byID = Dictionary(uniqueKeysWithValues: state.composerDraftManager.savedDrafts.map { ($0.id, $0) })
        XCTAssertNil(byID[legacyQuote.id]?.recoveryReason)
        XCTAssertEqual(byID[legacyQuote.id]?.isLocalOnly, true)
        XCTAssertEqual(byID[legacyQuote.id]?.canSyncToBluesky, true)
        XCTAssertNil(byID[synced.id]?.recoveryReason)
        XCTAssertEqual(byID[conflict.id]?.recoveryReason, "Another app changed this draft. Your previous version was kept here.")
        XCTAssertEqual(byID[reply.id]?.isLocalOnly, true)
      }
    }
  }

  func testShareRecipientSearchRetainsQueryAndResultsAcrossSizes() async throws {
    try await withFixture { state, _ in
      var queries: [String] = []
      var resolvedRecipients: [String] = []
      var selectedConversations: [String] = []
      var dismissCount = 0
      let sceneContext = SceneNavigationContext(appState: state, sceneID: UUID())
      let model = ShareRecipientSelectionModel(
        accountDID: state.userDID,
        originSceneID: sceneContext.sceneID,
        isOriginValid: { !sceneContext.isInvalidated && sceneContext.accountDID == state.userDID },
        search: { query in queries.append(query); return [SocialActionsFixtureData.post.author] },
        resolve: { recipient in resolvedRecipients.append(recipient); return "fixtureconversation" }
      )
      let picker = ModernChatSelectionView(
        post: SocialActionsFixtureData.post, appState: state, sceneContext: sceneContext, model: model,
        conversations: [], onSelectConversation: { selectedConversations.append($0) },
        onDismiss: { dismissCount += 1 }
      )
      try await self.captureSizes(
        component: "share-recipients", state: state, content: picker,
        expectedText: { _ in ["Sharing as", "viewer.test"] },
        prepare: { hostView in
          let searchField = try XCTUnwrap(self.descendants(of: hostView).compactMap { $0 as? UITextField }.first)
          searchField.text = "river"
          searchField.sendActions(for: .editingChanged)
          try await self.eventually {
            queries == ["river"] && !model.isSearching && model.searchResults.count == 1
          }
        }
      ) { hostView in
        let searchField = try XCTUnwrap(self.descendants(of: hostView).compactMap { $0 as? UITextField }.first)
        XCTAssertEqual(searchField.text, "river")
        XCTAssertEqual(queries, ["river"], "Changing geometry must not restart the search")
        XCTAssertEqual(model.searchResults.map(\.did), [SocialActionsFixtureData.post.author.did])
        XCTAssertTrue(model.isCurrent)
        XCTAssertFalse(model.isSelecting)
        XCTAssertTrue(resolvedRecipients.isEmpty, "A resize must not start a chat")
        XCTAssertTrue(selectedConversations.isEmpty)
        XCTAssertEqual(dismissCount, 0)
      }
    }
  }

  private func withFixture(_ operation: (AppState, ATProtoClient) async throws -> Void) async throws {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:9")!)
    let state = AppState(userDID: SocialActionsFixtureData.viewerDID, client: client)
    state.currentUserProfile = SocialActionsFixtureData.viewer
    let oldLifecycle = AppStateManager.shared.lifecycle
    AppStateManager.shared.setLifecycleForTesting(.authenticated(state))
    defer { AppStateManager.shared.setLifecycleForTesting(oldLifecycle) }
    try await operation(state, client)
  }

  private func captureSizes<Content: View>(
    component: String,
    state: AppState,
    content: Content,
    expectedText: (String) -> [String],
    prepare: ((UIView) async throws -> Void)? = nil,
    validateState: (UIView) throws -> Void
  ) async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
    let window = UIWindow(windowScene: scene)
    let parent = UIViewController()
    window.rootViewController = parent
    window.makeKeyAndVisible()
    defer { window.isHidden = true; previousKeyWindow?.makeKey() }
    let probe = ComponentLayoutProbe()
    let sceneContext = SceneNavigationContext(appState: state, sceneID: UUID())
    let host = UIHostingController(rootView: ObservedLayoutContent(content: content, probe: probe)
      .environment(state)
      .environment(sceneContext)
      .dynamicTypeSize(.accessibility2))
    // Deliberately asymmetric; do not derive one side from the opposite side.
    let extraInsets = UIEdgeInsets(top: 17, left: 23, bottom: 11, right: 5)
    host.additionalSafeAreaInsets = extraInsets
    parent.addChild(host)
    parent.view.addSubview(host.view)
    host.didMove(toParent: parent)
    defer {
      host.willMove(toParent: nil)
      host.view.removeFromSuperview()
      host.removeFromParent()
    }

    let sizes: [(String, CGSize)] = [
      ("narrow", CGSize(width: 320, height: 640)),
      ("wide", CGSize(width: 700, height: 450)),
      ("short", CGSize(width: 390, height: 350)),
      ("tall", CGSize(width: 390, height: 900)),
      ("square", CGSize(width: 500, height: 500)),
      ("returned-narrow", CGSize(width: 320, height: 640)),
    ]
    var measurements: [[String: Any]] = []
    var initialMeasuredSize: CGSize?
    for (index, entry) in sizes.enumerated() {
      let (name, size) = entry
      window.frame = CGRect(origin: .zero, size: size)
      parent.view.frame = window.bounds
      host.view.frame = CGRect(origin: .zero, size: size)
      host.view.setNeedsLayout()
      window.layoutIfNeeded()
      host.view.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(180))
      if index == 0, let prepare { try await prepare(host.view) }
      host.view.layoutIfNeeded()
      XCTAssertEqual(host.view.bounds.size, size, "Capture must match the requested component size")
      XCTAssertEqual(host.additionalSafeAreaInsets, extraInsets)
      XCTAssertGreaterThan(probe.size.width, 0, "SwiftUI must report its rendered size")
      XCTAssertGreaterThan(probe.size.height, 0)
      XCTAssertLessThanOrEqual(probe.size.width, size.width + 1)
      XCTAssertLessThanOrEqual(probe.size.height, size.height + 1)
      if index == 0 { initialMeasuredSize = probe.size }
      if name == "returned-narrow", let initialMeasuredSize { XCTAssertEqual(probe.size, initialMeasuredSize) }
      try validateState(host.view)

      let format = UIGraphicsImageRendererFormat()
      // At 1x, Vision runs short adjacent words together ("JoinedMay 23" for a chip that draws
      // "Joined May 23"); 2x keeps word gaps legible.
      format.scale = 2
      let image = UIGraphicsImageRenderer(bounds: host.view.bounds, format: format).image { _ in
        host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
      }
      XCTAssertEqual(image.size, size)
      let screenshot = XCTAttachment(image: image)
      screenshot.name = "\(component)-\(name)-\(Int(size.width))x\(Int(size.height))-accessibility2-asymmetric"
      screenshot.lifetime = .keepAlways
      add(screenshot)
      let recognized = try recognizedText(in: image)
      let text = recognized.map(\.text).joined(separator: " ")
      for expected in expectedText(name) {
        XCTAssertTrue(text.localizedStandardContains(expected), "\(component)/\(name) must visibly render '\(expected)'; OCR found: \(text)")
      }
      measurements.append([
        "component": component, "case": name,
        "requestedWidth": size.width, "requestedHeight": size.height,
        "hostWidth": host.view.bounds.width, "hostHeight": host.view.bounds.height,
        "swiftUIWidth": probe.size.width, "swiftUIHeight": probe.size.height,
        "windowWidth": window.bounds.width, "windowHeight": window.bounds.height,
        "safeArea": ["top": host.view.safeAreaInsets.top, "left": host.view.safeAreaInsets.left,
                     "bottom": host.view.safeAreaInsets.bottom, "right": host.view.safeAreaInsets.right],
        "swiftUISafeArea": ["top": probe.insets.top, "left": probe.insets.leading,
                            "bottom": probe.insets.bottom, "right": probe.insets.trailing],
        "recognizedText": recognized.map { ["text": $0.text, "normalizedBounds": NSCoder.string(for: $0.bounds)] },
      ])
    }
    let receipt = XCTAttachment(data: try JSONSerialization.data(withJSONObject: measurements, options: [.prettyPrinted, .sortedKeys]), uniformTypeIdentifier: "public.json")
    receipt.name = "\(component)-measured-component-layouts"
    receipt.lifetime = .keepAlways
    add(receipt)
  }

  /// Hosts `content`, finds the accessibility element with `identifier`, activates it, and keeps the
  /// host alive until `performed` reports the action ran (SwiftUI runs it on a later turn).
  private func activateChip<Content: View>(
    _ identifier: String, in content: Content, state: AppState, performed: () -> Bool
  ) async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
    let host = UIHostingController(rootView: content.environment(state).dynamicTypeSize(.accessibility2))
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer { window.isHidden = true; previousKeyWindow?.makeKey() }
    var chip: AppAccessibility.Element?
    for _ in 0..<30 where chip == nil {
      host.view.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(50))
      chip = AppAccessibility.elements(in: host.view).first { $0.identifier == identifier }
    }
    let element = try XCTUnwrap(chip, "\(identifier) must be reachable by VoiceOver")
    XCTAssertTrue(element.object.accessibilityActivate(), "Activating \(identifier) must perform its action")
    for _ in 0..<40 where !performed() {
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  private func descendants(of view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap { descendants(of: $0) }
  }

  private func eventually(_ predicate: () -> Bool) async throws {
    for _ in 0..<30 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(100))
    }
    XCTFail("The injected recipient search did not settle")
  }

  private func recognizedText(in image: UIImage) throws -> [(text: String, bounds: CGRect)] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    let cgImage = try XCTUnwrap(image.cgImage)
    try VNImageRequestHandler(cgImage: cgImage).perform([request])
    return (request.results ?? []).compactMap { observation in
      observation.topCandidates(1).first.map { (text: $0.string, bounds: observation.boundingBox) }
    }.sorted { lhs, rhs in
      abs(lhs.bounds.midY - rhs.bounds.midY) > 0.01 ? lhs.bounds.midY > rhs.bounds.midY : lhs.bounds.minX < rhs.bounds.minX
    }
  }
}

@MainActor
@Observable
private final class ComponentLayoutProbe {
  var size = CGSize.zero
  var insets = EdgeInsets()
}

private struct ObservedLayoutContent<Content: View>: View {
  let content: Content
  let probe: ComponentLayoutProbe

  var body: some View {
    content.background {
      GeometryReader { geometry in
        Color.clear
          .onAppear { record(geometry) }
          .onChange(of: geometry.size) { _, _ in record(geometry) }
          .onChange(of: geometry.safeAreaInsets) { _, _ in record(geometry) }
      }
    }
  }

  private func record(_ geometry: GeometryProxy) {
    probe.size = geometry.size
    probe.insets = geometry.safeAreaInsets
  }
}

@MainActor
@Observable
private final class ProfileLayoutState {
    var path = CatbirdNavigationPath()
  var editing = false
}

private struct ProfileLayoutContent: View {
  let state: AppState
  let model: ProfileViewModel
  let navigation: ProfileLayoutState

  var body: some View {
    GeometryReader { geometry in
      ScrollView {
        ProfileHeader(
          profile: SocialActionsFixtureData.profile, viewModel: model, appState: state,
          isEditingProfile: Binding(get: { navigation.editing }, set: { navigation.editing = $0 }),
          path: Binding(get: { navigation.path }, set: { navigation.path = $0 }),
          screenWidth: geometry.size.width, hideAvatar: true
        )
        .padding(.top, 20)
      }
    }
  }
}
#endif

#if os(iOS)
@MainActor
private final class EmptyCursorDraftTransport: DraftSyncTransport {
  var records: [DraftRemoteRecord]
  init(records: [DraftRemoteRecord]) { self.records = records }
  func list(cursor: String?) async throws -> DraftRemotePage {
    // Mirrors live Bluesky AppView returning empty string cursor on final page.
    DraftRemotePage(records: records, cursor: "")
  }
  func create(payload: Data) async throws -> String {
    let id = "3k4duaz5vfs2c"
    records.append(DraftRemoteRecord(id: id, payload: payload, createdAt: Date(), updatedAt: Date()))
    return id
  }
  func update(id: String, payload: Data) async throws {}
  func delete(id: String) async throws {}
}
#endif
