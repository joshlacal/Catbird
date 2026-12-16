#if os(iOS)
  import Foundation
  import Petrel
  import Testing

  @testable import Catbird

  @MainActor
  @Suite("Post share menu shortcuts")
  struct PostShareShortcutTests {
    private let viewer = "did:plc:viewer"

    @Test func probesOnlyDeclaredInstalledAppSchemes() {
      var probes: [String] = []
      let destinations = PostLinkApp.allCases.filter { app in
        app.available(canMessage: false, hasGerm: false) { probe in
          probes.append(probe.absoluteString)
          return probe.scheme == "tg"
        }
      }
      #expect(
        probes == [
          "whatsapp://app", "discord://", "tg://msg_url", "sgnl://", "mailto:", "googlegmail:///co",
          "fb://", "fb-messenger://", "snapchat://", "reddit://"
        ])
      let schemes = Bundle.main.object(forInfoDictionaryKey: "LSApplicationQueriesSchemes") as? [String] ?? []
      for probe in probes {
        #expect(schemes.contains(URL(string: probe)?.scheme ?? ""))
      }
      #expect(destinations == [.telegram, .line, .threads, .twitter])
      #expect(PostLinkApp.germ.available(canMessage: false, hasGerm: true) { _ in false })
      #expect(PostLinkApp.messages.available(canMessage: true, hasGerm: false) { _ in false })
    }

    @Test func linksStayOneEncodedValueWithoutARecipient() throws {
      let link = try #require(URL(string: "https://bsky.app/profile/did:plc:test/post/abc?key=a+b&next=%23#part"))
      let encoded =
        "https%3A%2F%2Fbsky.app%2Fprofile%2Fdid%3Aplc%3Atest%2Fpost%2Fabc%3Fkey%3Da%2Bb%26next%3D%2523%23part"
      for (app, prefix): (PostLinkApp, String) in [
        (.whatsapp, "whatsapp://send?text="),
        (.telegram, "tg://msg_url?url="),
        (.germ, "https://germdm.app/s/#url="),
        (.mail, "mailto:?body="),
        (.gmail, "googlegmail:///co?body="),
        (.snapchat, "https://snapchat.com/scan?attachmentUrl="),
        (.reddit, "https://www.reddit.com/submit?url="),
        (.line, "https://line.me/R/share?text="),
        (.threads, "https://www.threads.com/intent/post?text="),
        (.twitter, "https://twitter.com/intent/tweet?url=")
      ] {
        #expect(app.handoff(for: link)?.absoluteString == prefix + encoded)
      }
      #expect(PostLinkApp.messages.handoff(for: link) == nil)
    }

    @Test func copyActionsOpenOnlyTheAppAndIdentifyTheClipboardStep() throws {
      let link = try #require(URL(string: "https://bsky.app/profile/someone.test/post/abc"))
      let actions = PostLinkApp.allCases.filter { $0.copyDestination != nil }
      #expect(actions == [.discord, .signal, .facebook, .messenger])
      for app in actions {
        #expect(app.actionTitle != app.title)
        #expect(app.handoff(for: link) == app.copyDestination)
        #expect(app.available(canMessage: false, hasGerm: false) { $0 == app.copyDestination })
        #expect(!app.available(canMessage: false, hasGerm: false) { _ in false })
      }
    }

    @Test func excludesPrivateSpacesAndOtherRecordTypes() throws {
      let author = try DID(didString: "did:plc:author")
      func link(_ uri: String) throws -> URL? {
        let post = PublicPostTestFixtures.makePostView(uri: try ATProtocolURI(uriString: uri), authorDID: author)
        return PostShareShortcuts.publicLink(for: post)
      }
      #expect(
        try link("at://did:plc:author/app.bsky.feed.post/abc")?.absoluteString
          == "https://bsky.app/profile/author.test/post/abc")
      #expect(try link("at://did:plc:author/app.bsky.feed.like/abc") == nil)
      #expect(try link("at:space/did:plc:author/blue.catbird.circle/abc/did:plc:author/app.bsky.feed.post/abc") == nil)
    }

    @Test func recentChatsRequireAcceptedUnlockedMembership() throws {
      let viewerProfile = try ChatBskyActorDefs.ProfileViewBasic(
        did: DID(didString: viewer), handle: Handle(handleString: "viewer.test"))
      let peer = try ChatBskyActorDefs.ProfileViewBasic(
        did: DID(didString: "did:plc:peer"), handle: Handle(handleString: "peer.test"))
      func allowed(_ status: ChatBskyConvoDefs.ConvoStatus?, locked: Bool = false, account: String) -> Bool {
        let chat = ChatBskyConvoDefs.ConvoView(
          id: "chat", rev: "1", members: [viewerProfile, peer], muted: false, status: status, unreadCount: 0,
          kind: locked
            ? .chatBskyConvoDefsGroupConvo(
              .init(
                createdAt: ATProtocolDate(date: Date()), lockStatus: .locked, lockStatusModerationOverride: false,
                memberCount: 2, memberLimit: 10, name: "Group"
              )) : nil)
        return PostShareShortcuts.canStage(chat, account: account)
      }
      #expect(allowed(.accepted, account: viewer))
      #expect(!allowed(.accepted, account: "did:plc:other"))
      #expect(!allowed(.accepted, locked: true, account: viewer))
      #expect(!allowed(.request, account: viewer))
      #expect(!allowed(nil, account: viewer))
    }

    @Test func tabSwitchMustNotStageIntoAnInvalidatedScene() async throws {
      let client = await ATProtoClient(baseURL: URL(string: "https://example.invalid")!)
      let state = AppState(userDID: viewer, client: client)
      let scene = SceneNavigationContext(appState: state, sceneID: UUID())
      defer { scene.invalidate() }
      let post = PublicPostTestFixtures.makePostView(
        uri: try ATProtocolURI(uriString: "at://did:plc:author/app.bsky.feed.post/abc"),
        authorDID: try DID(didString: "did:plc:author"))
      var valid = true
      scene.navigationManager.tabSelection = { _ in valid = false }
      ModernChatSelectionView.stage(
        post: post, destination: (convoId: "chat", isMLS: false), sceneContext: scene, accountDID: viewer,
        isValidOrigin: { valid })
      #expect(!valid)
      #expect(PendingChatShareStore.shared.peek(sceneID: scene.sceneID, accountDID: viewer, convoId: "chat") == nil)
    }
  }
#endif
