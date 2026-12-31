//
//  PostEmbed.swift
//  Catbird
//
//  Created by Josh LaCalamito on 7/28/24.
//

import SwiftUI
import Petrel
import NukeUI
import Observation

/// Disable media navigation while leaving its enclosing moderation gate usable.
struct ReadOnlyPostMediaModifier: ViewModifier {
  @Environment(\.isReadOnlyPostPreview) private var isReadOnly

  func body(content: Content) -> some View {
    content
      .allowsHitTesting(!isReadOnly)
      .disabled(isReadOnly)
  }
}

/// A discovery preview never instantiates a player or starts autoplay.
struct PostVideoEmbedContent: View {
  let video: AppBskyEmbedVideo.View
  let postID: String
  @Environment(\.isReadOnlyPostPreview) private var isReadOnly
  @Environment(\.embedCornerRadius) private var embedCornerRadius
  @Environment(\.catbirdTheme) private var theme

  private var aspectRatio: CGFloat {
    guard let ratio = video.aspectRatio, ratio.width > 0, ratio.height > 0 else { return 16.0 / 9.0 }
    return min(max(CGFloat(ratio.width) / CGFloat(ratio.height), 0.75), 2)
  }

  private var previewBadgeRadius: Radius {
    ConcentricCornerRadius.inner(
      outer: embedCornerRadius,
      inset: ConcentricCornerRadius.mediaOverlayInset
    )
  }

  var body: some View {
    if isReadOnly {
      Group {
        if let thumbnail = video.thumbnail?.url {
          VideoThumbnailView(thumbnailURL: thumbnail, aspectRatio: aspectRatio)
        } else {
          Rectangle().fill(theme.surface(.card))
            .aspectRatio(aspectRatio, contentMode: .fit)
        }
      }
      .overlay(alignment: .bottomLeading) {
        Label("Video preview", systemImage: "video")
          .appFont(AppTextRole.caption)
          .foregroundStyle(CatbirdScrim.inkPrimary)
          .padding(.horizontal, Space.sm)
          .padding(.vertical, Space.xs)
          .background(CatbirdScrim.statusBackdrop, in: previewBadgeRadius.shape)
          .padding(ConcentricCornerRadius.mediaOverlayInset)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        video.alt.flatMap { $0.isEmpty ? nil : $0 }
          ?? String(localized: "Video preview", comment: "Fallback accessibility label for an embedded video preview without alt text")
      )
    } else if let player = ModernVideoPlayerView(bskyVideo: video, postID: postID) {
      player.frame(maxWidth: .infinity)
    } else {
      Text("Unable to load video")
        .appFont(AppTextRole.caption)
        .foregroundStyle(.secondary)
    }
  }
}

/// Uses supplied link metadata in discovery; never loads a third-party player.
struct PostExternalEmbedContent: View {
  let external: AppBskyEmbedExternal.ViewExternal
  var atmosphereData: AppBskyEmbedExternal.ViewDataUnion?
  let postID: String
  var enclosingAuthorDID: String? = nil
  var presentationMode: TilePresentationMode = .inlineWithSheetExpand
  @Environment(\.isReadOnlyPostPreview) private var isReadOnly
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if let atmosphereData {
      AtmospherePostPreview(data: atmosphereData, external: external, readOnly: isReadOnly)
    } else if isReadOnly {
      ExternalEmbedLabelGate(labels: external.labels) {
        if let tileRef = TileReference.detect(external: external) {
          TileCardView(reference: tileRef, onActivate: nil)
        } else {
          VStack(alignment: .leading, spacing: Space.sm) {
            if let thumbnail = external.thumb?.url {
              LazyImage(url: thumbnail) { state in
                if let image = state.image {
                  image.resizable().scaledToFill()
                } else {
                  theme.surface(.card)
                }
              }
              .pipeline(ImageLoadingManager.shared.pipeline)
              .frame(maxWidth: .infinity)
              .frame(height: 150)
              .clipped()
              .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Space.xs) {
              if !external.title.isEmpty {
                Text(external.title).appFont(AppTextRole.headline)
              }
              if !external.description.isEmpty {
                Text(external.description)
                  .appFont(AppTextRole.subheadline)
                  .foregroundStyle(.secondary)
              }
              if let host = external.uri.url?.host {
                Label(host, systemImage: "link")
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(.secondary)
              }
            }
            .padding(Space.md)
          }
          .feedEmbedCardStyle()
        }
      }
    } else {
      ExternalEmbedView(
        external: external,
        shouldBlur: false,
        postID: postID,
        enclosingAuthorDID: enclosingAuthorDID,
        presentationMode: presentationMode
      )
    }
  }
}

/// A unified component for displaying different types of post embeds.
///
/// Media (images, galleries, video, link cards) sits behind one media gate
/// driven by the post's `contentMedia` decision. Quoted records decide for
/// themselves in `RecordEmbedView`.
struct PostEmbed: View {
    // MARK: - Properties
    let embed: AppBskyFeedDefs.PostViewEmbedUnion
    /// The post's `ui(.contentMedia)`.
    let mediaModeration: ModerationUI
  @Binding var path: CatbirdNavigationPath
    var visibilityContext: PostVisibilityContext = .public
    var authorDID: DID? = nil
  var parentRecord: ATProtocolUnknown?
    @Environment(\.postID) private var postID
    @Environment(\.embedCornerRadius) private var embedCornerRadius

    init(
    embed: AppBskyFeedDefs.PostViewEmbedUnion,
    mediaModeration: ModerationUI = .empty,
    path: Binding<CatbirdNavigationPath>,
    visibilityContext: PostVisibilityContext = .public,
    authorDID: DID? = nil,
    parentRecord: ATProtocolUnknown? = nil
  ) {
        self.embed = embed
        self.mediaModeration = mediaModeration
        self._path = path
        self.visibilityContext = visibilityContext
        self.authorDID = authorDID
    self.parentRecord = parentRecord
    }

  private var isEncryptedCircle: Bool {
    if case .circle(let circle) = visibilityContext {
      return circle.isEncrypted
    }
    return false
  }

  /// Whether `embed` is permitted to render in `visibilityContext`.
  /// Encrypted Circles allow only image embeds (rendered via `CircleMediaView`)
  /// so external link cards, videos, galleries, and quote records cannot trigger
  /// external network requests.
  static func allowsEmbed(
    _ embed: AppBskyFeedDefs.PostViewEmbedUnion,
    in visibilityContext: PostVisibilityContext
  ) -> Bool {
    if case .circle(let circle) = visibilityContext, circle.isEncrypted {
      if case .appBskyEmbedImagesView = embed {
        return true
      }
      return false
    }
    return true
  }

  // MARK: - Body
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if Self.allowsEmbed(embed, in: visibilityContext) {
        switch embed {
        case .appBskyEmbedImagesView(let imagesView):
          imageEmbed(imagesView)

        case .appBskyEmbedGalleryView(let galleryView):
          galleryEmbed(galleryView)

        case .appBskyEmbedExternalView(let externalView):
          externalEmbed(externalView)

        case .appBskyEmbedRecordView(let recordView):
          RecordEmbedView(
            record: recordView.record,
            path: $path,
            enclosingAuthorDID: authorDID?.didString(),
            parentRecord: parentRecord
          )

        case .appBskyEmbedRecordWithMediaView(let recordWithMediaView):
          recordWithMediaEmbed(recordWithMediaView)

        case .appBskyEmbedVideoView(let videoView):
          videoEmbed(videoView)

        case .unexpected:
          EmptyView()
        }
      }
    }
    // Force calculated height to prevent layout jumps
    .fixedSize(horizontal: false, vertical: true)
  }

    // MARK: - Embed Type Views

    @ViewBuilder
    private func imageEmbed(_ imagesView: AppBskyEmbedImages.View) -> some View {
        ModerationMediaGate(ui: mediaModeration) {
            Group {
                if case .circle(let circle) = visibilityContext {
                    circleImageGridView(imagesView: imagesView, circle: circle)
                } else {
                    ViewImageGridView(viewImages: imagesView.images, shouldBlur: false)
                }
            }
            .modifier(ReadOnlyPostMediaModifier())
        }
        .catbirdClip(embedCornerRadius)
    }

  @ViewBuilder
  private func galleryEmbed(_ galleryView: AppBskyEmbedGallery.View) -> some View {
    if isEncryptedCircle {
      EmptyView()
    } else {
      ModerationMediaGate(ui: mediaModeration) {
        GalleryEmbedView(
          gallery: galleryView,
          shouldBlur: false,
          visibilityContext: visibilityContext,
          authorDID: authorDID
        )
        .modifier(ReadOnlyPostMediaModifier())
      }
      .catbirdClip(embedCornerRadius)
    }
  }

  @ViewBuilder
  private func externalEmbed(_ externalView: AppBskyEmbedExternal.View) -> some View {
    if isEncryptedCircle {
      EmptyView()
    } else {
      ModerationMediaGate(ui: mediaModeration) {
        PostExternalEmbedContent(
          external: externalView.external,
          atmosphereData: externalView.data,
          postID: postID,
          enclosingAuthorDID: authorDID?.didString()
        )
      }
    }
  }

  @ViewBuilder
  private func recordWithMediaEmbed(_ recordWithMediaView: AppBskyEmbedRecordWithMedia.View) -> some View {
    if isEncryptedCircle {
      EmptyView()
    } else {
      VStack(spacing: Space.sm) {
        switch recordWithMediaView.media {
        case .appBskyEmbedImagesView(let imagesView):
          imageEmbed(imagesView)

        case .appBskyEmbedGalleryView(let galleryView):
          galleryEmbed(galleryView)

        case .appBskyEmbedExternalView(let externalView):
          externalEmbed(externalView)

        case .appBskyEmbedVideoView(let videoView):
          videoEmbed(videoView)

        case .unexpected:
          EmptyView()
        }

        RecordEmbedView(
          record: recordWithMediaView.record.record,
          path: $path,
          enclosingAuthorDID: authorDID?.didString(),
          parentRecord: parentRecord
        )
      }
    }
  }

  @ViewBuilder
  private func videoEmbed(_ videoView: AppBskyEmbedVideo.View) -> some View {
    if isEncryptedCircle {
      EmptyView()
    } else {
      ModerationMediaGate(ui: mediaModeration) {
        PostVideoEmbedContent(video: videoView, postID: postID)
      }
      .catbirdClip(embedCornerRadius)
    }
  }

    @ViewBuilder
    private func circleImageGridView(imagesView: AppBskyEmbedImages.View, circle: CircleSummary) -> some View {
        let images = imagesView.images
        if images.count == 1, let first = images.first {
            CircleMediaView(
                viewImage: first,
                circle: circle,
                authorDID: authorDID,
                cornerRadius: ConcentricCornerRadius.flushInnerCorner,
                shouldBlur: false
            )
        } else {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: Space.hairline) {
                ForEach(Array(images.enumerated()), id: \.element.id) { _, img in
                    CircleMediaView(
                        viewImage: img,
                        circle: circle,
                        authorDID: authorDID,
                        cornerRadius: ConcentricCornerRadius.flushInnerCorner,
                        shouldBlur: false
                    )
                    .frame(minHeight: 120)
                }
            }
        }
    }
}

#if DEBUG
#Preview("Post Embed") {
  AsyncPreviewContent { appState in
    PostEmbedPreviewLoader(appState: appState)
  }
}

private struct PostEmbedPreviewLoader: View {
  let appState: AppState
  @State private var data: (post: AppBskyFeedDefs.PostView, embed: AppBskyFeedDefs.PostViewEmbedUnion)?

  var body: some View {
    Group {
      if let data {
        PostEmbed(
          embed: data.embed,
          mediaModeration: appState.moderationPolicy.decide(post: data.post).ui(.contentMedia),
            path: .constant(CatbirdNavigationPath()),
          authorDID: data.post.author.did
        )
        .environment(\.postID, data.post.cid.string)
        .padding()
      } else {
        ProgressView("Loading embed…")
      }
    }
    .task {
      data = await PreviewData.firstPostWithEmbed(from: appState)
    }
  }
}
#endif
