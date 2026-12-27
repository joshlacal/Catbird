import NukeUI
import Petrel
import SwiftUI

/// The columns of a notification row. They are a post row's columns, so a mark stands where a post
/// has its avatar, and the sentence starts where a post's text does.
enum NotificationRowMetrics {
  /// Puts a post's avatar 11pt from the edge, the same column as in the home feed.
  static let leadingInset: CGFloat = 5
  /// The avatar column of `PostView`, with its side padding.
  static let markColumnWidth: CGFloat = PostAvatarScale.regular.containerWidth + 6
  /// From the row's edge to its text.
  static let textLeading: CGFloat = leadingInset + markColumnWidth + textGap
  /// Between the mark column and the text.
  static let textGap: CGFloat = 7
  /// From the row's edge to the trailing edge of a post's avatar.
  static let avatarTrailing: CGFloat = leadingInset + 6 + PostAvatarScale.regular.avatarSize
}

// MARK: - Marks

/// What happened, as a mark in the avatar column.
struct NotificationIcon: View {
  let type: NotificationType

  var body: some View {
    CatbirdKindMark(systemImage: type.icon, hue: type.hue)
      .frame(height: ControlHeight.minHitTarget)
  }
}

/// The dot on a new notification, set into the edge of its mark or avatar.
struct NotificationNewBadge: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    CatbirdNewDot()
      .padding(Space.hairline)
      .background(theme.surface(.canvas), in: Circle())
      .accessibilityElement()
      .accessibilityLabel(Text("Unread"))
  }
}

// MARK: - Media Thumbnail Support

struct MediaThumbnailInfo {
  let url: URL
  let mediaType: MediaType

  enum MediaType {
    case image
    case video
    case gif
    case external

    var placeholderIcon: String {
      switch self {
      case .image, .gif: "photo.fill"
      case .video: "play.rectangle.fill"
      case .external: "link"
      }
    }
  }
}

struct NotificationMediaThumbnail: View {
  let thumbnails: [MediaThumbnailInfo]
  @Environment(\.catbirdTheme) private var theme

  private static let side = AvatarSize.lg
  private static let maxCount = 3

  var body: some View {
    HStack(spacing: Space.xs) {
      ForEach(Array(thumbnails.prefix(Self.maxCount).enumerated()), id: \.offset) { _, thumbnail in
        image(thumbnail)
          .overlay { if thumbnail.mediaType == .video { playGlyph } }
          .accessibilityLabel(accessibilityLabel(for: thumbnail))
      }
      if thumbnails.count > Self.maxCount {
        Text(verbatim: "+\((thumbnails.count - Self.maxCount).formatted())")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(theme.text(.secondary))
          .frame(width: Self.side, height: Self.side)
          .background(theme.surface(.grouped))
          .catbirdClip(.sm)
      }
    }
  }

  private func image(_ thumbnail: MediaThumbnailInfo) -> some View {
    LazyImage(
      request: ImageLoadingManager.imageRequest(
        for: thumbnail.url,
        targetSize: CGSize(width: Self.side * 2, height: Self.side * 2)
      )
    ) { state in
      if let image = state.image {
        image
          .resizable().scaledToFill()
      } else {
        // The same quiet tile while it loads and if it fails, so nothing spins in the list.
        Image(systemName: thumbnail.mediaType.placeholderIcon)
          .catbirdSymbol(.row)
          .foregroundStyle(theme.text(.tertiary))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(theme.surface(.grouped))
      }
    }
    .pipeline(ImageLoadingManager.shared.pipeline)
    .frame(width: Self.side, height: Self.side)
    .catbirdClip(.sm)
  }

  private var playGlyph: some View {
    Image(systemName: "play.circle.fill")
      .catbirdSymbol(.row, weight: .semibold)
      .symbolRenderingMode(.palette)
      .foregroundStyle(theme.text(.primary), theme.surface(.canvas))
      .accessibilityHidden(true)
  }

  private func accessibilityLabel(for thumbnail: MediaThumbnailInfo) -> LocalizedStringKey {
    switch thumbnail.mediaType {
    case .image: "Image thumbnail"
    case .video: "Video thumbnail"
    case .gif: "GIF thumbnail"
    case .external: "Link thumbnail"
    }
  }
}

// MARK: - People

/// A notification author's avatar. When the policy blurs it (`ui(.avatar)`:
/// `!warn`, `!hide` or an adult or graphic account label set to warn or hide)
/// the neutral placeholder is drawn and no image is requested.
struct NotificationAuthorAvatar: View {
  let author: AppBskyActorDefs.ProfileView
  let size: CGFloat
  @Environment(\.moderationPolicy) private var moderationPolicy

  var body: some View {
    if NotificationModeration.concealsAvatar(of: author, policy: moderationPolicy) {
      ModeratedAvatarPlaceholder(size: size)
    } else {
      CatbirdAvatar(
        url: author.finalAvatarURL(),
        displayName: author.displayName,
        handle: author.handle.description,
        size: size,
        did: author.did.didString()
      )
    }
  }
}

/// The people in a notification. Each face opens that person's profile.
struct AvatarStack: View {
  let notifications: [AppBskyNotificationListNotifications.Notification]
  var totalCount: Int?
  var onInspectActors: (() -> Void)?

  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var theme
  #if os(iOS)
    @Environment(\.tabRootNavigationPath) private var tabRootNavigationPath
  #endif

  private static let maxFaces = 3
  private static let faceSize = AvatarSize.md

  private var avatarNavigationPath: Binding<CatbirdNavigationPath> {
    #if os(iOS)
      tabRootNavigationPath ?? sceneContext.navigationManager.pathBinding(for: 2)
    #else
      sceneContext.navigationManager.pathBinding(for: 2)
    #endif
  }

  var body: some View {
    let navigationPath = avatarNavigationPath
    let renderedCount = min(Self.maxFaces, notifications.count)
    let effectiveTotalCount = max(totalCount ?? notifications.count, notifications.count)
    let extraCount = NotificationActorInspection.overflowCount(
      renderedCount: renderedCount,
      totalCount: effectiveTotalCount
    )

    HStack(spacing: 0) {
      ForEach(Array(notifications.prefix(Self.maxFaces).enumerated()), id: \.offset) { _, notification in
        NotificationAuthorAvatar(author: notification.author, size: Self.faceSize)
          .modifier(NotificationFaceTarget())
          .onTapGesture {
            navigationPath.wrappedValue.append(
              NavigationDestination.profile(notification.author.did.didString())
            )
          }
      }

      if extraCount > 0 {
        if let onInspectActors {
          Button(action: onInspectActors) {
            overflowCountBadge(extraCount: extraCount)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(
            NotificationActorInspection.overflowAccessibilityLabel(totalCount: effectiveTotalCount)
          )
        } else {
          overflowCountBadge(extraCount: extraCount)
        }
      }
    }
    // The touch areas are wider than the faces. This puts the first face in line with the text.
    .padding(.leading, (Self.faceSize - ControlHeight.minHitTarget) / 2)
  }

  private func overflowCountBadge(extraCount: Int) -> some View {
    Text(verbatim: "+\(extraCount.formatted())")
      .appFont(AppTextRole.footnote.weight(.semibold))
      .foregroundStyle(theme.text(.secondary))
      .lineLimit(1)
      .minimumScaleFactor(0.6)
      .frame(width: Self.faceSize, height: Self.faceSize)
      .background(theme.hue(.slate).wash, in: Circle())
      .modifier(NotificationFaceTarget())
  }
}

/// A full-size touch area around a face.
private struct NotificationFaceTarget: ViewModifier {
  func body(content: Content) -> some View {
    content
      .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
  }
}
