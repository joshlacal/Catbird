#if os(iOS)
  import Petrel
  import SwiftUI

  /// Exporting a permanent image must respect the original gates, even after a local reveal.
  @MainActor
  enum PostImagePolicy {
    static func canShare(_ post: AppBskyFeedDefs.PostView, appState: AppState) -> Bool {
      let policy = appState.moderationPolicy
      return policy.accountDID == appState.userDID && canShare(post, policy: policy)
    }

    static func canShare(_ post: AppBskyFeedDefs.PostView, policy: ModerationPolicy) -> Bool {
      guard policy.isConfirmed, post.uri.spaceRef == nil, post.uri.collectionNSID == AppBskyFeedPost.typeNSID,
        post.record.decoded(AppBskyFeedPost.self) != nil,
        allows(post.author, .make(post: post, policy: policy), PostImageMedia(post.embed), policy)
      else { return false }

      switch post.embed {
      case .appBskyEmbedRecordView, .appBskyEmbedRecordWithMediaView:
        guard let quote = PostModerationPresentation.quotedRecord(in: post),
          quote.uri.spaceRef == nil, quote.uri.collectionNSID == AppBskyFeedPost.typeNSID,
          quote.value.decoded(AppBskyFeedPost.self) != nil
        else { return false }
        return allows(quote.author, .make(quoted: quote, policy: policy), PostImageMedia(quote), policy)
      default:
        return true
      }
    }

    private static func allows(
      _ author: AppBskyActorDefs.ProfileViewBasic, _ presentation: PostModerationPresentation,
      _ media: PostImageMedia, _ policy: ModerationPolicy
    ) -> Bool {
      guard author.labels?.contains(where: { $0.val == "!no-unauthenticated" }) != true,
        !presentation.body.filter, !presentation.concealsBody, !presentation.concealsMedia,
        !presentation.concealsAvatar, !presentation.decision.ui(.contentView).blur
      else { return false }
      let labels = media.external?.labels
      let gate = ExternalLinkModeration.mediaUI(labels: labels, policy: policy)
      return ExternalEmbedSystemLabelVisibility.resolve(labels) == .show && !gate.blur && !gate.filter
    }
  }

  struct PostImageMedia {
    var requiredPhotos: [URI] = []
    var optionalThumbnails: [URI] = []
    var external: AppBskyEmbedExternal.ViewExternal?
    var video = false

    var photos: [URI] { requiredPhotos + optionalThumbnails }

    init(_ embed: AppBskyFeedDefs.PostViewEmbedUnion?) {
      switch embed {
      case .appBskyEmbedRecordWithMediaView(let view): self.init(media: view.media)
      case .appBskyEmbedImagesView(let images): self.init(media: .appBskyEmbedImagesView(images))
      case .appBskyEmbedGalleryView(let gallery): self.init(media: .appBskyEmbedGalleryView(gallery))
      case .appBskyEmbedExternalView(let link): self.init(media: .appBskyEmbedExternalView(link))
      case .appBskyEmbedVideoView(let video): self.init(media: .appBskyEmbedVideoView(video))
      default: self.init(media: nil)
      }
    }

    init(_ quote: AppBskyEmbedRecord.ViewRecord) {
      switch quote.embeds?.first {
      case .appBskyEmbedRecordWithMediaView(let view): self.init(media: view.media)
      case .appBskyEmbedImagesView(let images): self.init(media: .appBskyEmbedImagesView(images))
      case .appBskyEmbedGalleryView(let gallery): self.init(media: .appBskyEmbedGalleryView(gallery))
      case .appBskyEmbedExternalView(let link): self.init(media: .appBskyEmbedExternalView(link))
      case .appBskyEmbedVideoView(let video): self.init(media: .appBskyEmbedVideoView(video))
      default: self.init(media: nil)
      }
    }

    private init(media: AppBskyEmbedRecordWithMedia.ViewMediaUnion?) {
      switch media {
      case .appBskyEmbedImagesView(let images):
        requiredPhotos = images.images.map(\.fullsize)
      case .appBskyEmbedGalleryView(let gallery):
        requiredPhotos = gallery.items.compactMap {
          guard case .appBskyEmbedGalleryViewImage(let image) = $0 else { return nil }
          return image.fullsize
        }
      case .appBskyEmbedExternalView(let link):
        external = link.external
        if let thumb = link.external.thumb { optionalThumbnails = [thumb] }
      case .appBskyEmbedVideoView(let view):
        video = true
        if let thumbnail = view.thumbnail { optionalThumbnails = [thumbnail] }
      default: break
      }
    }
  }

  enum PostImageFormat: String, CaseIterable {
    case square, portrait, story

    var title: LocalizedStringKey {
      switch self {
      case .square: "Square"
      case .portrait: "Portrait"
      case .story: "Story"
      }
    }

    var switchTitle: LocalizedStringKey {
      switch self {
      case .square: "Switch to Square"
      case .portrait: "Switch to Portrait"
      case .story: "Switch to Story"
      }
    }

    var tallerFormats: [PostImageFormat] {
      Self.allCases.filter { $0.pixels.height > pixels.height }
    }

    /// Export at a fixed system text size while keeping Catbird's typography choices.
    /// The shared manager uses UIFontMetrics independently of SwiftUI's Dynamic Type environment.
    @MainActor
    static func exportFonts(from source: FontManager) -> FontManager {
      guard source.dynamicTypeEnabled else { return source }
      let fonts = FontManager()
      fonts.dynamicTypeEnabled = false
      fonts.fontStyle = source.fontStyle
      fonts.fontSize = source.fontSize
      fonts.lineSpacing = source.lineSpacing
      fonts.letterSpacing = source.letterSpacing
      fonts.effectiveBoldText = source.effectiveBoldText
      return fonts
    }

    var pixels: CGSize {
      switch self {
      case .square: CGSize(width: 1080, height: 1080)
      case .portrait: CGSize(width: 1080, height: 1350)
      case .story: CGSize(width: 1080, height: 1920)
      }
    }
  }
#endif
