#if DEBUG && os(iOS)
@testable import Petrel
import SwiftData
import SwiftUI

/// Offline presentation entry point. No account bootstrap or authenticated
/// transport is available; individual action destinations are injected below,
/// and the profile screen's reads are served by `SocialFixtureProtocol`.
struct SocialActionsUIFixture: View {
  @State private var appState: AppState?
  @State private var sceneContext: SceneNavigationContext?
  @State private var failure: String?
  @State private var result = "No action selected"
  @State private var showingRecipients = false
  @State private var inspectingOwnLabels: Bool?
  @State private var stagedPost: ChatSharedPostPreview?
  @State private var message = ""
  @State private var fixtureSendCount = 0
  @State private var preview: Preview?
  private enum Preview: String, Identifiable {
    case edit, image, history, poll
    var id: String { rawValue }
  }
  @State private var showingDrafts = false
  @State private var fixtureContainer: ModelContainer?

  var body: some View {
    // These two settings flows must bypass even the existing fixture's mock session,
    // profile transport and preference store.
    if let value = ProcessInfo.processInfo.environment["CATBIRD_POST_PREVIEW"],
      let mode = SocialPermissionFixture.Mode(rawValue: value) {
      SocialPermissionFixture(mode: mode)
    } else {
      actionsContent
    }
  }

  private var actionsContent: some View {
    NavigationStack {
      if let appState, let sceneContext {
        ScrollView {
          VStack(alignment: .leading, spacing: 20) {
            Text(verbatim: "Post actions")
              .appFont(AppTextRole.title2.weight(.bold))
            Text(verbatim: "A quiet afternoon by the water. A post to share with a friend.")
              .appFont(AppTextRole.body)
            HStack {
              Text(verbatim: "@river.test")
                .foregroundStyle(.secondary)
              Spacer()
              PostShareMenu(
                post: SocialActionsFixtureData.post,
                appState: appState,
                onChooseChat: { showingRecipients = true },
                onCopyLink: { result = $0.absoluteString }
              )
            }
            Divider()
            Text(result)
              .appFont(AppTextRole.callout)
              .textSelection(.enabled)
              .accessibilityIdentifier("socialFixtureResult")
            if stagedPost != nil {
              ChatComposerFixtureView(
                text: $message,
                attachedPost: $stagedPost,
                onSend: {
                  fixtureSendCount += 1
                  result = "Fixture Send tapped \(fixtureSendCount) time"
                }
              )
            }
            Divider()
            Button { showingDrafts = true } label: { Text(verbatim: "Saved drafts") }
              .accessibilityIdentifier("fixtureSavedDrafts")
            Button { inspectingOwnLabels = true } label: { Text(verbatim: "Own account labels") }
              .accessibilityIdentifier("fixtureOwnLabels")
            Button { inspectingOwnLabels = false } label: { Text(verbatim: "Other account labels") }
              .accessibilityIdentifier("fixtureOtherLabels")
            NavigationLink {
              SocialFixtureProfile(appState: appState, sceneContext: sceneContext)
            } label: {
              Text(verbatim: "Profile with Germ")
            }
            .accessibilityIdentifier("fixtureGermProfile")
          }
          .padding()
        }
        .environment(appState)
        .environment(sceneContext)
        .navigationTitle(Text(verbatim: "Social actions"))
        .sheet(item: $preview) { target in
          Group {
            switch target {
            case .edit:
              PostComposerViewUIKit(
                editing: SocialActionsFixtureData.original, appState: appState,
                editingSession: sceneContext.composerEditingSession
              ) { _ in }
            case .poll:
              PostComposerViewUIKit(
                restoringFromDraft: SocialActionsFixtureData.pollDraft, appState: appState,
                editingSession: sceneContext.composerEditingSession
              )
            case .image:
              PostImageShareSheet(post: SocialActionsFixtureData.post)
            case .history:
              PostRevisionHistory(uri: SocialActionsFixtureData.original.uri)
            }
          }
          .applyAppStateEnvironment(appState)
          .environment(sceneContext)
        }
        .sheet(isPresented: $showingDrafts) {
          DraftsListView(appState: appState) { draft in
            result = "Selected draft: \(draft.previewText)"
          }
          .environment(appState)
          .environment(sceneContext)
        }
        .sheet(isPresented: $showingRecipients) {
          ModernChatSelectionView(
            post: SocialActionsFixtureData.post,
            appState: appState,
            sceneContext: sceneContext,
            model: ShareRecipientSelectionModel(
              accountDID: SocialActionsFixtureData.viewerDID,
              originSceneID: sceneContext.sceneID,
              isOriginValid: { !sceneContext.isInvalidated },
              search: { query in
                if query.lowercased().contains("fail") { throw URLError(.notConnectedToInternet) }
                return [SocialActionsFixtureData.post.author]
              },
              resolve: { _ in "fixtureconversation" }
            ),
            conversations: [],
            onSelectConversation: { _ in
              stagedPost = PendingChatShare.makePreviewEmbed(from: SocialActionsFixtureData.post)
              result = "Post staged. No message sent."
              showingRecipients = false
            },
            onDismiss: { showingRecipients = false }
          )
          .environment(appState)
          .environment(sceneContext)
        }
        .sheet(isPresented: Binding(
          get: { inspectingOwnLabels != nil },
          set: { if !$0 { inspectingOwnLabels = nil } }
        )) {
          LabelsOnMeView(
            labels: SocialActionsFixtureData.labels(owned: inspectingOwnLabels == true),
            targetDescription: inspectingOwnLabels == true ? "Your fixture account" : "@river.test",
            viewerDID: SocialActionsFixtureData.viewerDID,
            reportingService: ReportingService(
              client: appState.atProtoClient!,
              reportTransport: { _, _ in false },
              activeAccountDID: { SocialActionsFixtureData.viewerDID }
            ),
            labelers: [SocialActionsFixtureData.labeler]
          )
          .environment(appState)
          .environment(sceneContext)
        }
      } else if let failure {
        Text(failure)
      } else {
        ProgressView { Text(verbatim: "Loading fixture") }
      }
    }
    .dynamicTypeSize(ProcessInfo.processInfo.arguments.contains("--social-large-text") ? .accessibility3 : .large)
    .task {
      guard URLProtocol.registerClass(SocialFixtureProtocol.self) else {
        failure = "The fixture transport could not be registered."
        return
      }
      NetworkService.setNetworkTestProtocolClasses([SocialFixtureProtocol.self])
      // 127.0.0.1 is the only host Petrel's URL policy accepts without DNS.
      let client = await ATProtoClient(baseURL: URL(string: "https://127.0.0.1")!)
      let state = AppState(userDID: SocialActionsFixtureData.viewerDID, client: client)
      state.currentUserProfile = SocialActionsFixtureData.viewer
      AppStateManager.shared.setLifecycleForTesting(.authenticated(state))
      do {
        let container = try ModelContainer(for: DraftPost.self, Preferences.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let prefs = Preferences(accountDID: SocialActionsFixtureData.viewerDID)
        prefs.hasConfirmedServerPreferences = true
        container.mainContext.insert(prefs)
        state.preferencesManager.configure(accountDID: SocialActionsFixtureData.viewerDID)
        state.preferencesManager.setModelContext(container.mainContext)
        state.refreshModerationPolicy()
        let local = try DraftPost.create(from: SocialActionsFixtureData.draft("A draft saved on this device."), accountDID: state.userDID)
        let recovery = try DraftPost.create(from: SocialActionsFixtureData.draft("My earlier wording, kept after an edit on another device."), accountDID: state.userDID)
        var recoveryState = DraftSyncState()
        recoveryState.recoveryReason = "Changed on another device. Your local version was preserved."
        recovery.syncMetadata = try JSONEncoder().encode(recoveryState)
        let media = try DraftPost.create(from: SocialActionsFixtureData.draft("A draft with a photo saved in another app."), accountDID: state.userDID)
        media.remoteId = "3fixturemedia"
        media.remoteMediaDeviceName = "Bluesky on iPhone"
        for draft in [local, recovery, media] { container.mainContext.insert(draft) }
        try container.mainContext.save()
        fixtureContainer = container
        state.composerDraftManager.configureForTesting(modelContext: container.mainContext)
      } catch {
        result = "Fixture storage error: \(error.localizedDescription)"
      }
      sceneContext = SceneNavigationContext(appState: state, sceneID: UUID())
      appState = state
      if let value = ProcessInfo.processInfo.environment["CATBIRD_POST_PREVIEW"] {
        preview = Preview(rawValue: value)
      }
    }
  }
}

/// Passive production sections with no AppState, coordinator, account, or OAuth session.
/// Every action stays local, including retry and backup navigation.
private struct SocialPermissionFixture: View {
  enum Mode: String {
    case chat, circle
    case unreadableBackup = "circle-backup"
  }

  let mode: Mode
  @State private var showingExplanation = false
  @State private var name = "River walks"
  @State private var members = [SocialActionsFixtureData.post.author]

  var body: some View {
    NavigationStack {
      if mode == .chat {
        SettingsFocusedForm(initialFocus: nil) {
          Section { LabeledContent("Applies to", value: "@viewer.test") }
          EncryptedChatAccessSection(
            isOptedIn: Binding(get: { true }, set: { _ in explain() }),
            busy: false, missingGrant: true, allowAccess: explain
          )
        }
        .navigationTitle("Messages")
      } else {
        Form {
          NewCircleFields(name: $name, selectedMembers: $members, addMembers: explain)
          Section("Encryption") {
            NewCircleEncryptionSummary(
              supportsImages: true, needsPermission: mode == .circle && !members.isEmpty,
              eligibilityMessage: mode == .unreadableBackup ? CircleManagementCopy.archiveUnreadable : nil,
              hasDetails: mode == .unreadableBackup, checkMembers: explain, openBackups: explain
            )
          }
          NewCirclePrivacySection()
        }
        .navigationTitle("New Circle")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: explain) }
          ToolbarItem(placement: .confirmationAction) { Button("Create", action: explain) }
        }
      }
    }
    .dynamicTypeSize(ProcessInfo.processInfo.arguments.contains("--social-large-text") ? .accessibility3 : .large)
    .alert("Offline preview", isPresented: $showingExplanation) {
      Button("OK", role: .cancel) {}
    } message: {
      Text("No permissions were requested and no account data changed.")
    }
  }

  private func explain() { showingExplanation = true }
}

/// The production profile screen for the fixture's Germ profile, loaded through
/// `SocialFixtureProtocol`.
private struct SocialFixtureProfile: View {
  let appState: AppState
  let sceneContext: SceneNavigationContext
    @State private var path = CatbirdNavigationPath()

  var body: some View {
    UnifiedProfileView(
      did: SocialActionsFixtureData.profile.did.didString(),
      appState: appState,
      path: $path
    )
    .environment(appState)
    .environment(sceneContext)
  }
}

// MARK: - Transport

/// Serves the profile screen's declared reads from fixture data. Every other
/// request, and every write, fails locally without reaching a real service.
private final class SocialFixtureProtocol: URLProtocol, @unchecked Sendable {
  private static let responses: [String: Data] = [
    "app.bsky.actor.getProfile": SocialActionsFixtureData.profileJSON,
    "app.bsky.graph.getKnownFollowers": Data(
      #"{"subject":{"did":"did:plc:socialfixtureauthor","handle":"river.test"},"followers":[]}"#.utf8)
  ]

  /// Enough posts and replies to scroll the profile past its tab picker; no media posts,
  /// so the Media tab is a short one.
  private static let authorFeeds: [String: Data] = [
    "posts_and_author_threads": SocialActionsFixtureData.authorFeed(SocialActionsFixtureData.profilePosts),
    "posts_with_replies": SocialActionsFixtureData.authorFeed(SocialActionsFixtureData.profileReplies),
    "posts_with_media": SocialActionsFixtureData.authorFeed([])
  ].compactMapValues { $0 }

  private static func body(for url: URL) -> Data? {
    let method = String(url.path.dropFirst("/xrpc/".count))
    if method == "app.bsky.feed.getPostVersions" {
      let original = SocialActionsFixtureData.original
      return try? JSONEncoder().encode(AppBskyFeedGetPostVersions.Output(
        uri: original.uri, versions: [SocialActionsFixtureData.revision, original]))
    }
    guard method == "app.bsky.feed.getAuthorFeed" else { return responses[method] }
    let filter = URLComponents(url: url, resolvingAgainstBaseURL: false)?
      .queryItems?.first { $0.name == "filter" }?.value
    return authorFeeds[filter ?? "posts_with_replies"]
  }

  override class func canInit(with request: URLRequest) -> Bool {
    ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "")
  }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, url.scheme == "https", url.host == "127.0.0.1",
          request.httpMethod == "GET", url.path.hasPrefix("/xrpc/"),
          let body = Self.body(for: url) else {
      client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
      return
    }
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
      headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

enum SocialActionsFixtureData {
  static let original = version(edited: false)
  static let revision = version(edited: true)
  private static func version(edited: Bool) -> AppBskyFeedDefs.PostView {
    let text = edited ? "The kingfisher is back by the river." : "The kingfisher is back by the rive."
    let date = ATProtocolDate(date: Date().addingTimeInterval(-60))
    return AppBskyFeedDefs.PostView(
      uri: #atURI("at://did:plc:socialfixtureviewer/app.bsky.feed.post/3revisiontest"),
      cid: CIDString(CID.fromDAGCBOR(Data(text.utf8))), author: viewer,
      record: .record(AppBskyFeedPost(text: text, createdAt: date)),
      indexedAt: date, editedAt: edited ? ATProtocolDate(date: Date()) : nil)
  }

  static let viewerDID = "did:plc:socialfixtureviewer"
  static var pollDraft: PostComposerDraft {
    var question = draft("Which bird should we look for on our next river walk?")
    question.poll = CatbirdPollDraft(options: [.init(text: "Kingfisher"), .init(text: "Great blue heron")])
    return question
  }

  static func draft(_ text: String) -> PostComposerDraft {
    PostComposerDraft(
      postText: text, mediaItems: [], videoItem: nil, selectedGif: nil,
      selectedLanguages: [], selectedLabels: [], outlineTags: [], threadEntries: [],
      isThreadMode: false, currentThreadIndex: 0, parentPostURI: nil, quotedPostURI: nil
    )
  }
  static let viewer = try! JSONDecoder().decode(AppBskyActorDefs.ProfileViewBasic.self, from: Data(#"{"did":"did:plc:socialfixtureviewer","handle":"viewer.test","displayName":"Fixture Viewer"}"#.utf8))
  static let profileJSON = Data(#"{"did":"did:plc:socialfixtureauthor","handle":"river.test","displayName":"River","description":"A profile with a declared external messaging action.","followersCount":12,"followsCount":24,"postsCount":50,"labels":[{"src":"did:plc:ar7c4by46qjdydhdevvrndac","uri":"did:plc:socialfixtureauthor","val":"joined-may","cts":"2026-05-28T00:00:00Z"}],"associated":{"germ":{"showButtonTo":"everyone","messageMeUrl":"https://germ.example/message"}}}"#.utf8)
  static let profile = try! JSONDecoder().decode(AppBskyActorDefs.ProfileViewDetailed.self, from: profileJSON)

  static func labels(owned: Bool) -> [ComAtprotoLabelDefs.Label] {
    [ComAtprotoLabelDefs.Label(
      src: try! DID(didString: ReportingService.officialBlueskyDID),
      uri: try! URI(uriString: owned ? viewerDID : profile.did.didString()),
      val: "joined-may",
      cts: ATProtocolDate(date: Date(timeIntervalSince1970: 1_780_000_000))
    )]
  }

  static let labeler: AppBskyLabelerDefs.LabelerViewDetailed = {
    let creator = try! JSONDecoder().decode(AppBskyActorDefs.ProfileView.self, from: Data(#"{"did":"did:plc:ar7c4by46qjdydhdevvrndac","handle":"labels.test","displayName":"Community Labels"}"#.utf8))
    return AppBskyLabelerDefs.LabelerViewDetailed(
      uri: #atURI("at://did:plc:ar7c4by46qjdydhdevvrndac/app.bsky.labeler.service/self"),
      cid: CIDString(CID.fromDAGCBOR(Data("labeler-fixture".utf8))),
      creator: creator,
      policies: .init(labelValues: [.init(rawValue: "joined-may")], labelValueDefinitions: [
        .init(identifier: "joined-may", severity: "inform", blurs: "none", locales: [
          .init(lang: LanguageCodeContainer(lang: Locale.Language(identifier: "en")), name: "Joined May 23", description: "This account joined the community in May. This is an informational label."),
        ]),
      ]),
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_780_000_000))
    )
  }()
  static let post: AppBskyFeedDefs.PostView = {
    let author = try! JSONDecoder().decode(AppBskyActorDefs.ProfileViewBasic.self, from: Data(
      #"{"did":"did:plc:socialfixtureauthor","handle":"river.test","displayName":"River","associated":{"chat":{"allowIncoming":"all"}}}"#.utf8
    ))
    let date = ATProtocolDate(date: Date(timeIntervalSince1970: 1_780_000_000))
    return AppBskyFeedDefs.PostView(
      uri: #atURI("at://did:plc:socialfixtureauthor/app.bsky.feed.post/3socialfixture"),
      cid: CIDString(CID.fromDAGCBOR(Data("social-fixture".utf8))),
      author: author,
      record: .record(AppBskyFeedPost(
        text: "A quiet afternoon by the water. A post to share with a friend.",
        entities: nil, facets: nil, reply: nil, embed: nil, langs: nil,
        labels: nil, tags: nil, createdAt: date
      )),
      embed: nil, bookmarkCount: nil, replyCount: 0, repostCount: 0,
      likeCount: 0, quoteCount: nil, indexedAt: date, viewer: nil,
      labels: nil, threadgate: nil, debug: nil
    )
  }()

  // MARK: Profile feeds

  private static let sentences = [
    "Fog lifted off the river just after nine.",
    "Trying a new bread recipe. Third attempt, and the crust is finally right.",
    "Two herons on the far bank, standing perfectly still for the better part of an hour.",
    "Short walk today.",
    "Reading on the porch until the light goes. Recommendations welcome for something long and slow."
  ]

  /// The Posts tab: 30 of River's own posts, newest first.
  static let profilePosts: [AppBskyFeedDefs.FeedViewPost] = (try? (0..<30).map { index in
    AppBskyFeedDefs.FeedViewPost(post: try makePost(
      rkey: "3fixturepost\(index)", text: "\(sentences[index % sentences.count]) (\(index + 1))",
      author: post.author, age: index
    ))
  }) ?? []

  /// The Replies tab: 12 of River's replies to Brook.
  static let profileReplies: [AppBskyFeedDefs.FeedViewPost] = (try? makeReplies()) ?? []

  /// A getAuthorFeed response body with no further pages.
  static func authorFeed(_ feed: [AppBskyFeedDefs.FeedViewPost]) -> Data? {
    try? JSONEncoder().encode(AppBskyFeedGetAuthorFeed.Output(cursor: nil, feed: feed))
  }

  private static func makeReplies() throws -> [AppBskyFeedDefs.FeedViewPost] {
    let friend = try JSONDecoder().decode(AppBskyActorDefs.ProfileViewBasic.self, from: Data(
      #"{"did":"did:plc:socialfixturefriend","handle":"brook.test","displayName":"Brook"}"#.utf8
    ))
    return try (0..<12).map { index in
      let parent = try makePost(
        rkey: "3fixtureparent\(index)", text: "What are you reading this week? (\(index + 1))",
        author: friend, age: index + 1
      )
      return AppBskyFeedDefs.FeedViewPost(
        post: try makePost(
          rkey: "3fixturereply\(index)", text: "\(sentences[(index + 2) % sentences.count]) (reply \(index + 1))",
          author: post.author, age: index
        ),
        reply: .init(root: .appBskyFeedDefsPostView(parent), parent: .appBskyFeedDefsPostView(parent))
      )
    }
  }

  /// A text post `age` hours older than the fixture's reference date.
  private static func makePost(
    rkey: String, text: String, author: AppBskyActorDefs.ProfileViewBasic, age: Int
  ) throws -> AppBskyFeedDefs.PostView {
    let date = ATProtocolDate(date: Date(timeIntervalSince1970: 1_780_000_000 - Double(age) * 3_600))
    return AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: "at://\(author.did.didString())/app.bsky.feed.post/\(rkey)"),
      cid: CIDString(CID.fromDAGCBOR(Data(rkey.utf8))),
      author: author,
      record: .record(AppBskyFeedPost(
        text: text,
        entities: nil, facets: nil, reply: nil, embed: nil, langs: nil,
        labels: nil, tags: nil, createdAt: date
      )),
      embed: nil, bookmarkCount: nil, replyCount: 0, repostCount: 0,
      likeCount: 0, quoteCount: nil, indexedAt: date, viewer: nil,
      labels: nil, threadgate: nil, debug: nil
    )
  }
}
#endif
