#if os(iOS)
  import Foundation
  import Petrel
  import Testing

  @testable import Catbird

  @Suite("Post share policy")
  @MainActor
  struct PostSharePolicyTests {
    private let viewer = "did:plc:viewer"

    @Test func excludesPrivateSpacesAndOtherRecordTypes() throws {
      let author = try DID(didString: "did:plc:author")
      func link(_ uri: String) throws -> URL? {
        let post = PublicPostTestFixtures.makePostView(uri: try ATProtocolURI(uriString: uri), authorDID: author)
        return PostSharePolicy.publicLink(for: post)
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
        return PostSharePolicy.canSend(to: chat, account: account)
      }
      #expect(allowed(.accepted, account: viewer))
      #expect(!allowed(.accepted, account: "did:plc:other"))
      #expect(!allowed(.accepted, locked: true, account: viewer))
      #expect(!allowed(.request, account: viewer))
      #expect(!allowed(nil, account: viewer))
    }
  }
#endif
