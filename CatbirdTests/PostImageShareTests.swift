#if os(iOS)
  import Petrel
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("Share a post as an image")
  struct PostImageShareTests {
    private let policy = ModerationPolicy(
      accountDID: ModerationFixtures.selfDID, serverAdultContentEnabled: false,
      contentLabelPrefs: [], labelerDIDs: [ModerationFixtures.labelerDID], labelerDefinitions: [:], isConfirmed: true)

    @Test func requiresConfirmedModeration() throws {
      let post = try ModerationFixtures.post(author: ModerationFixtures.profile("alice"))
      #expect(PostImagePolicy.canShare(post, policy: policy))
      #expect(!PostImagePolicy.canShare(post, policy: .failClosed))
    }

    @Test func protectsLoggedInOnlyAuthorsAndQuotes() throws {
      let author = try ModerationFixtures.profile(
        "alice", labels: [ModerationFixtures.accountLabel("!no-unauthenticated", name: "alice")])
      let post = try ModerationFixtures.post(author: author)
      #expect(!PostImagePolicy.canShare(post, policy: policy))
      let quote = try ModerationFixtures.quotedRecord(author: author)
      for style in [ModerationFixtures.QuoteStyle.plain, .withMedia, .blocked] {
        let quoting = try ModerationFixtures.post(
          author: ModerationFixtures.profile("bob"), quote: quote, style: style)
        #expect(!PostImagePolicy.canShare(quoting, policy: policy))
      }
    }

    @Test func respectsContentGates() throws {
      let post = try ModerationFixtures.post(
        author: ModerationFixtures.profile("alice"),
        labels: [ModerationFixtures.postLabel("!hide", name: "alice")])
      #expect(!PostImagePolicy.canShare(post, policy: policy))
    }

    @Test func rendersQuoteAtRequestedResolution() throws {
      let quote = try ModerationFixtures.quotedRecord(author: ModerationFixtures.profile("alice"))
      let post = try ModerationFixtures.post(author: ModerationFixtures.profile("bob"), quote: quote)
      #expect(PostImagePolicy.canShare(post, policy: policy))
      for format in PostImageFormat.allCases {
        let image = PostImageShareSheet.renderImage(
          post: post, images: [:], format: format, gradient: true,
          style: (.environmentDefault, .environmentDefault))
        let cgImage = try #require(image?.cgImage)
        #expect(cgImage.width == Int(format.pixels.width))
        #expect(cgImage.height == Int(format.pixels.height))
      }
    }

    #if DEBUG
      @Test("An exported image keeps Catbird's font choices across iPhone text sizes")
      func exportTypography() throws {
        let previous = FontManager.overrideContentSizeCategory
        defer { FontManager.overrideContentSizeCategory = previous }
        let quote = try ModerationFixtures.quotedRecord(author: ModerationFixtures.profile("alice"))
        let post = try ModerationFixtures.post(author: ModerationFixtures.profile("bob"), quote: quote)
        let fonts = FontManager()
        fonts.maxDynamicTypeSize = "accessibility5"

        func render(_ category: UIContentSizeCategory) throws -> Data {
          FontManager.overrideContentSizeCategory = category
          fonts.refreshContentSizeCategory()
          let generation = fonts.generation
          let image = PostImageShareSheet.renderImage(
            post: post, images: [:], format: .square, gradient: false,
            style: (.environmentDefault, fonts))
          #expect(fonts.generation == generation)
          #expect(fonts.dynamicTypeEnabled)
          return try #require(image?.pngData())
        }

        let regular = try render(.large)
        let largest = try render(.accessibilityExtraExtraExtraLarge)
        Attachment.record(regular, named: "post-image-regular.png")
        Attachment.record(largest, named: "post-image-accessibility5.png")
        #expect(regular == largest)
        fonts.fontStyle = "serif"
        let serif = try render(.accessibilityExtraExtraExtraLarge)
        #expect(serif != regular)
      }
    #endif

    @Test func socialSizes() {
      #expect(PostImageFormat.square.pixels == CGSize(width: 1080, height: 1080))
      #expect(PostImageFormat.portrait.pixels == CGSize(width: 1080, height: 1350))
      #expect(PostImageFormat.story.pixels == CGSize(width: 1080, height: 1920))
    }
  }
#endif
