#if os(iOS)
  import Petrel
  import SwiftUI

  struct PostImageCard: View {
    let post: AppBskyFeedDefs.PostView
    let images: [String: UIImage]
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(alignment: .leading, spacing: Space.md) {
        author(post.author)
        if let record = post.record.decoded(AppBskyFeedPost.self), !record.text.isEmpty {
          Text(verbatim: record.text)
            .appFont(AppTextRole.title3)
            .fixedSize(horizontal: false, vertical: true)
        }
        attachments(PostImageMedia(post.embed))
        if let quote = PostModerationPresentation.quotedRecord(in: post) {
          VStack(alignment: .leading, spacing: Space.sm) {
            author(quote.author)
            if let record = quote.value.decoded(AppBskyFeedPost.self), !record.text.isEmpty {
              Text(verbatim: record.text)
                .appFont(AppTextRole.body)
                .fixedSize(horizontal: false, vertical: true)
            }
            attachments(PostImageMedia(quote))
          }
          .padding(Space.md)
          .background(theme.surface(.grouped))
          .catbirdClip(.md)
        }
        HStack(spacing: Space.sm) {
          Text(post.indexedAt.date, format: .dateTime.month().day().year())
          if post.editedAt != nil { Text("Edited") }
          Spacer(minLength: Space.xs)
          Label("Catbird", systemImage: "bird.fill")
            .foregroundStyle(theme.accentText)
        }
        .foregroundStyle(theme.text(.secondary))
        .appFont(AppTextRole.caption)
      }
      .foregroundStyle(theme.text(.primary))
      .padding(Space.lg)
      .background(theme.surface(.card))
      .catbirdClip(.xl)
    }

    private func author(_ profile: AppBskyActorDefs.ProfileViewBasic) -> some View {
      HStack(spacing: Space.sm) {
        if let key = profile.avatar?.uriString(), let avatar = images[key] {
          Image(uiImage: avatar)
            .resizable().scaledToFill()
            .frame(width: AvatarSize.md, height: AvatarSize.md)
            .clipShape(Circle())
        }
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(verbatim: profile.displayName ?? profile.handle.description)
            .appFont(AppTextRole.headline).lineLimit(1)
          Text(verbatim: "@\(profile.handle.description)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        Spacer(minLength: 0)
      }
    }

    @ViewBuilder private func attachments(_ media: PostImageMedia) -> some View {
      let photos = media.photos.compactMap { images[$0.uriString()] }
      if photos.count == 1, let first = photos.first {
        Image(uiImage: first)
          .resizable().scaledToFit()
          .frame(maxWidth: .infinity, maxHeight: 200)
          .catbirdClip(.md)
      } else if photos.count > 1 {
        let columns = photos.count > 4 ? 3 : 2
        let rows = (photos.count + columns - 1) / columns
        VStack(spacing: Space.xs) {
          ForEach(0..<rows, id: \.self) { row in
            HStack(spacing: Space.xs) {
              ForEach(0..<columns, id: \.self) { column in
                let index = row * columns + column
                if index < photos.count {
                  theme.surface(.grouped)
                    .frame(height: 200 / CGFloat(rows))
                    .overlay { Image(uiImage: photos[index]).resizable().scaledToFill() }
                    .clipped()
                }
              }
            }
          }
        }
        .catbirdClip(.md)
      }
      if media.video {
        Label("Video", systemImage: "play.circle").appFont(AppTextRole.caption)
      }
      if let link = media.external {
        Label(link.title.isEmpty ? link.uri.uriString() : link.title, systemImage: "link")
          .appFont(AppTextRole.subheadline)
          .lineLimit(2)
      }
    }
  }
#endif
