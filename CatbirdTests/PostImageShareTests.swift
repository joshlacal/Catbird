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
      #expect(PostImageFormat.square.tallerFormats == [.portrait, .story])
      #expect(PostImageFormat.portrait.tallerFormats == [.story])
      #expect(PostImageFormat.story.tallerFormats.isEmpty)
    }

    @Test func classifiesRequiredImageAndGalleryPhotos() {
      let imageURI = URI(uriString: "https://cdn.example.test/photo.jpg")
      let imageEmbed: AppBskyFeedDefs.PostViewEmbedUnion = .appBskyEmbedImagesView(
        AppBskyEmbedImages.View(images: [
          AppBskyEmbedImages.ViewImage(
            thumb: URI(uriString: "https://cdn.example.test/thumb.jpg"),
            fullsize: imageURI, alt: "Photo", aspectRatio: nil)
        ]))
      let imageMedia = PostImageMedia(imageEmbed)
      #expect(imageMedia.requiredPhotos == [imageURI])
      #expect(imageMedia.optionalThumbnails.isEmpty)
      #expect(imageMedia.photos == [imageURI])

      let galleryURI = URI(uriString: "https://cdn.example.test/gallery.jpg")
      let galleryEmbed: AppBskyFeedDefs.PostViewEmbedUnion = .appBskyEmbedGalleryView(
        AppBskyEmbedGallery.View(items: [
          .appBskyEmbedGalleryViewImage(
            AppBskyEmbedGallery.ViewImage(
              thumbnail: URI(uriString: "https://cdn.example.test/gallery-thumb.jpg"),
              fullsize: galleryURI, alt: "Gallery photo",
              aspectRatio: AppBskyEmbedDefs.AspectRatio(width: 4, height: 3)))
        ]))
      let galleryMedia = PostImageMedia(galleryEmbed)
      #expect(galleryMedia.requiredPhotos == [galleryURI])
      #expect(galleryMedia.optionalThumbnails.isEmpty)
      #expect(galleryMedia.photos == [galleryURI])
    }

    @Test func classifiesOptionalLinkAndVideoThumbnails() throws {
      let linkThumb = URI(uriString: "http://insecure.example.test/link-thumb.jpg")
      let linkMedia = PostImageMedia(makeExternalEmbed(thumb: linkThumb))
      #expect(linkMedia.requiredPhotos.isEmpty)
      #expect(linkMedia.optionalThumbnails == [linkThumb])
      #expect(linkMedia.photos == [linkThumb])
      #expect(linkMedia.external != nil)

      let videoThumb = URI(uriString: "https://video.example.test/thumb.jpg")
      let videoMedia = PostImageMedia(makeVideoEmbed(thumbnail: videoThumb))
      #expect(videoMedia.requiredPhotos.isEmpty)
      #expect(videoMedia.optionalThumbnails == [videoThumb])
      #expect(videoMedia.photos == [videoThumb])
      #expect(videoMedia.video)

      let quotedLink = try makeQuotedRecord(
        embed: .appBskyEmbedExternalView(
          AppBskyEmbedExternal.View(
            external: AppBskyEmbedExternal.ViewExternal(
              uri: URI(uriString: "https://example.test/quoted"),
              title: "Quoted", description: "Summary", thumb: linkThumb))))
      let quotedMedia = PostImageMedia(quotedLink)
      #expect(quotedMedia.requiredPhotos.isEmpty)
      #expect(quotedMedia.optionalThumbnails == [linkThumb])
    }

    @Test func gatesExportOnlyOnRequiredPhotos() throws {
      let linkThumb = URI(uriString: "http://insecure.example.test/link-thumb.jpg")
      let linkPost = try makePost(text: "Check this out", embed: makeExternalEmbed(thumb: linkThumb))
      #expect(PostImageShareSheet.hasRequiredMedia(for: linkPost, in: [:]))

      let videoThumb = URI(uriString: "https://video.example.test/thumb.jpg")
      let videoPost = try makePost(text: "Watch this", embed: makeVideoEmbed(thumbnail: videoThumb))
      #expect(PostImageShareSheet.hasRequiredMedia(for: videoPost, in: [:]))

      let requiredPhoto = URI(uriString: "https://cdn.example.test/required.jpg")
      let quote = try makeQuotedRecord(
        embed: .appBskyEmbedExternalView(
          AppBskyEmbedExternal.View(
            external: AppBskyEmbedExternal.ViewExternal(
              uri: URI(uriString: "https://example.test/article"),
              title: "Article", description: "Summary", thumb: linkThumb))))
      let combinedEmbed: AppBskyFeedDefs.PostViewEmbedUnion = .appBskyEmbedRecordWithMediaView(
        AppBskyEmbedRecordWithMedia.View(
          record: AppBskyEmbedRecord.View(record: .appBskyEmbedRecordViewRecord(quote)),
          media: .appBskyEmbedImagesView(
            AppBskyEmbedImages.View(images: [
              AppBskyEmbedImages.ViewImage(
                thumb: requiredPhoto, fullsize: requiredPhoto, alt: "Required", aspectRatio: nil)
            ]))))
      let combinedPost = try makePost(text: "Photo with quoted link", embed: combinedEmbed)
      let placeholder = UIImage()
      #expect(!PostImageShareSheet.hasRequiredMedia(for: combinedPost, in: [linkThumb.uriString(): placeholder]))
      #expect(PostImageShareSheet.hasRequiredMedia(for: combinedPost, in: [requiredPhoto.uriString(): placeholder]))
    }

    @Test func rendersLinkAndVideoCardsWithoutThumbnails() throws {
      let linkPost = try makePost(
        text: "Link without loaded thumb",
        embed: makeExternalEmbed(thumb: URI(uriString: "http://insecure.example.test/thumb.jpg")))
      let videoPost = try makePost(
        text: "Video without loaded thumb",
        embed: makeVideoEmbed(thumbnail: URI(uriString: "https://video.example.test/thumb.jpg")))

      for post in [linkPost, videoPost] {
        let image = PostImageShareSheet.renderImage(
          post: post, images: [:], format: .portrait, gradient: true,
          style: (.environmentDefault, .environmentDefault))
        let cgImage = try #require(image?.cgImage)
        #expect(cgImage.width == Int(PostImageFormat.portrait.pixels.width))
        #expect(cgImage.height == Int(PostImageFormat.portrait.pixels.height))
      }
    }

    @Test func fallsBackToTallerFormatOnOverflow() throws {
      let tallText = Array(repeating: "Line of tall post content", count: 56).joined(separator: "\n")
      let tallPost = try makePost(text: tallText)
      let style: (CatbirdThemeColors, FontManager) = (.environmentDefault, .environmentDefault)

      #expect(
        PostImageShareSheet.renderImage(
          post: tallPost, images: [:], format: .square, gradient: false, style: style) == nil)
      #expect(
        PostImageShareSheet.renderImage(
          post: tallPost, images: [:], format: .portrait, gradient: false, style: style) == nil)

      for overflowingFormat in [PostImageFormat.square, .portrait] {
        let fallback = try #require(
          PostImageShareSheet.firstFittingTallerFormat(
            post: tallPost, images: [:], after: overflowingFormat, gradient: false, style: style))
        #expect(fallback.format == .story)
        let cgImage = try #require(fallback.image.cgImage)
        #expect(cgImage.width == Int(PostImageFormat.story.pixels.width))
        #expect(cgImage.height == Int(PostImageFormat.story.pixels.height))
      }

      let extremeText = Array(repeating: "Line of extreme post content", count: 110).joined(separator: "\n")
      let extremePost = try makePost(text: extremeText)
      for format in PostImageFormat.allCases {
        #expect(
          PostImageShareSheet.renderImage(
            post: extremePost, images: [:], format: format, gradient: false, style: style) == nil)
        #expect(
          PostImageShareSheet.firstFittingTallerFormat(
            post: extremePost, images: [:], after: format, gradient: false, style: style) == nil)
      }
    }
  }

  extension PostImageShareTests {
    fileprivate func makeExternalEmbed(thumb: URI?) -> AppBskyFeedDefs.PostViewEmbedUnion {
      .appBskyEmbedExternalView(
        AppBskyEmbedExternal.View(
          external: AppBskyEmbedExternal.ViewExternal(
            uri: URI(uriString: "https://example.test/article"),
            title: "Example Article", description: "Article summary", thumb: thumb)))
    }

    fileprivate func makeVideoEmbed(thumbnail: URI?) -> AppBskyFeedDefs.PostViewEmbedUnion {
      .appBskyEmbedVideoView(
        AppBskyEmbedVideo.View(
          cid: CIDString(CID.fromDAGCBOR(Data("video".utf8))),
          playlist: URI(uriString: "https://video.example.test/playlist.m3u8"),
          thumbnail: thumbnail, alt: nil, aspectRatio: nil, presentation: nil))
    }

    fileprivate func makePost(
      text: String, embed: AppBskyFeedDefs.PostViewEmbedUnion? = nil
    ) throws -> AppBskyFeedDefs.PostView {
      let author = try ModerationFixtures.profile("alice")
      let record = AppBskyFeedPost(text: text, createdAt: ATProtocolDate(date: Date()))
      return AppBskyFeedDefs.PostView(
        uri: try ATProtocolURI(uriString: "at://\(author.did)/app.bsky.feed.post/custom"),
        cid: CIDString(CID.fromDAGCBOR(Data("custom".utf8))),
        author: author, record: .record(record), embed: embed,
        indexedAt: ATProtocolDate(date: Date()))
    }

    fileprivate func makeQuotedRecord(
      embed: AppBskyEmbedRecord.ViewRecordEmbedsUnion? = nil
    ) throws -> AppBskyEmbedRecord.ViewRecord {
      let author = try ModerationFixtures.profile("bob")
      let record = AppBskyFeedPost(text: "Quoted post", createdAt: ATProtocolDate(date: Date()))
      return AppBskyEmbedRecord.ViewRecord(
        uri: try ATProtocolURI(uriString: "at://\(author.did)/app.bsky.feed.post/quoted"),
        cid: CIDString(CID.fromDAGCBOR(Data("quoted".utf8))),
        author: author, value: .record(record), labels: nil,
        embeds: embed.map { [$0] }, indexedAt: ATProtocolDate(date: Date()))
    }
  }
#endif
