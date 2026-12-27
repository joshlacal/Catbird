#if DEBUG && os(iOS)
  @testable import Petrel
  import Foundation

  enum SocialActionsFixtureData {
    private static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) -> Value {
      do {
        return try JSONDecoder().decode(type, from: data)
      } catch {
        preconditionFailure("Invalid social preview fixture for \(type): \(error)")
      }
    }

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
    @MainActor static var linkDraft: PostComposerDraft {
      let address = "https://example.org/walk"
      var entry = ThreadEntry()
      entry.text = "Birds by the river " + address
      entry.detectedURLs = [address]
      entry.selectedEmbedURL = address
      entry.urlCards[address] = URLCardResponse(
        error: "", likelyType: "html", url: address,
        title: "Riverside walk", description: "A guide to the kingfishers along the trail.", image: "")
      return PostComposerDraft(
        postText: entry.text, mediaItems: [], videoItem: nil, selectedGif: nil,
        selectedLanguages: [], selectedLabels: [], outlineTags: [],
        threadEntries: [CodableThreadEntry(from: entry, parentPost: nil, quotedPost: nil)],
        isThreadMode: false, currentThreadIndex: 0, parentPostURI: nil, quotedPostURI: nil)
    }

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
    static let viewer = decode(
      AppBskyActorDefs.ProfileViewBasic.self,
      from: Data(#"{"did":"did:plc:socialfixtureviewer","handle":"viewer.test","displayName":"Fixture Viewer"}"#.utf8))
    static let profileJSON = Data(
      #"{"did":"did:plc:socialfixtureauthor","handle":"river.test","displayName":"River","description":"A profile with a declared external messaging action.","followersCount":12,"followsCount":24,"postsCount":50,"labels":[{"src":"did:plc:ar7c4by46qjdydhdevvrndac","uri":"did:plc:socialfixtureauthor","val":"joined-may","cts":"2026-05-28T00:00:00Z"}],"associated":{"germ":{"showButtonTo":"everyone","messageMeUrl":"https://germ.example/message"}}}"#
        .utf8)
    static let profile = decode(AppBskyActorDefs.ProfileViewDetailed.self, from: profileJSON)

    static func labels(owned: Bool) -> [ComAtprotoLabelDefs.Label] {
      guard let source = try? DID(didString: ReportingService.officialBlueskyDID),
        let subject = try? URI(uriString: owned ? viewerDID : profile.did.didString())
      else { preconditionFailure("Invalid social preview label identifier") }
      return [
        ComAtprotoLabelDefs.Label(
          src: source,
          uri: subject,
          val: "joined-may",
          cts: ATProtocolDate(date: Date(timeIntervalSince1970: 1_780_000_000))
        )
      ]
    }

    static let labeler: AppBskyLabelerDefs.LabelerViewDetailed = {
      let creator = decode(
        AppBskyActorDefs.ProfileView.self,
        from: Data(
          #"{"did":"did:plc:ar7c4by46qjdydhdevvrndac","handle":"labels.test","displayName":"Community Labels"}"#.utf8))
      return AppBskyLabelerDefs.LabelerViewDetailed(
        uri: #atURI("at://did:plc:ar7c4by46qjdydhdevvrndac/app.bsky.labeler.service/self"),
        cid: CIDString(CID.fromDAGCBOR(Data("labeler-fixture".utf8))),
        creator: creator,
        policies: .init(
          labelValues: [.init(rawValue: "joined-may")],
          labelValueDefinitions: [
            .init(
              identifier: "joined-may", severity: "inform", blurs: "none",
              locales: [
                .init(
                  lang: LanguageCodeContainer(lang: Locale.Language(identifier: "en")), name: "Joined May 23",
                  description: "This account joined the community in May. This is an informational label.")
              ])
          ]),
        indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_780_000_000))
      )
    }()
    static let post: AppBskyFeedDefs.PostView = {
      let author = decode(
        AppBskyActorDefs.ProfileViewBasic.self,
        from: Data(
          #"{"did":"did:plc:socialfixtureauthor","handle":"river.test","displayName":"River","associated":{"chat":{"allowIncoming":"all"}}}"#
            .utf8
        ))
      let date = ATProtocolDate(date: Date(timeIntervalSince1970: 1_780_000_000))
      return AppBskyFeedDefs.PostView(
        uri: #atURI("at://did:plc:socialfixtureauthor/app.bsky.feed.post/3socialfixture"),
        cid: CIDString(CID.fromDAGCBOR(Data("social-fixture".utf8))),
        author: author,
        record: .record(
          AppBskyFeedPost(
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
    static let profilePosts: [AppBskyFeedDefs.FeedViewPost] =
      (try? (0..<30).map { index in
        AppBskyFeedDefs.FeedViewPost(
          post: try makePost(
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
      let friend = try JSONDecoder().decode(
        AppBskyActorDefs.ProfileViewBasic.self,
        from: Data(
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
        record: .record(
          AppBskyFeedPost(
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
