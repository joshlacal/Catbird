import NukeUI
import SwiftUI

/// A picture named by a chat message. Callers check `ChatEmbedMediaPolicy` before showing it.
struct ChatEmbedImage<Placeholder: View>: View {
  let url: URL
  /// True once the viewer tapped to load this address.
  let isApproved: Bool
  @ViewBuilder let placeholder: Placeholder

  var body: some View {
    LazyImage(request: ChatEmbedMediaPolicy.imageRequest(for: url, allowsRedirects: isApproved)) { state in
      if let image = state.image {
        image
          .resizable()
          .scaledToFill()
      } else {
        placeholder
      }
    }
  }
}

/// Stands in for media that waits for the viewer's tap, and names the site the tap would contact.
struct ChatMediaLoadButton: View {
  let url: URL
  let kind: ChatEmbedMediaPolicy.Kind
  let action: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  private var host: String { ChatEmbedMediaPolicy.loadableHost(of: url) ?? "" }

  private var title: LocalizedStringResource {
    switch kind {
    case .image:
      LocalizedStringResource(
        "Load image", comment: "Button on a chat link card whose picture is not loaded until tapped.")
    case .video:
      LocalizedStringResource(
        "Load GIF", comment: "Button in a chat message whose GIF is not loaded until tapped.")
    }
  }

  var body: some View {
    Button(action: action) {
      VStack(spacing: Space.xs) {
        Image(systemName: kind == .image ? "photo" : "play.rectangle")
          .appFont(AppTextRole.title3)
          .foregroundStyle(catbirdTheme.text(.secondary))
        Text(title)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.accentText)
        Text(verbatim: host)
          .appFont(AppTextRole.caption2)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(1)
          // Keep the end of a long name: that part says whose site it is.
          .truncationMode(.head)
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, maxHeight: .infinity)
      .background(catbirdTheme.surface(.elevated))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(Text(title))
    .accessibilityValue(Text(verbatim: host))
    .accessibilityHint(
      Text("Connects to this site", comment: "Accessibility hint for a button that loads chat media from another site.")
    )
    .accessibilityIdentifier(kind == .image ? "chat.media.loadImage" : "chat.media.loadGIF")
  }
}

/// Shown for a GIF that is never requested.
struct ChatMediaBlockedNotice: View {
  let reason: ChatEmbedMediaPolicy.BlockReason

  @Environment(\.catbirdTheme) private var catbirdTheme

  private var detail: LocalizedStringResource {
    switch reason {
    case .setting:
      LocalizedStringResource(
        "You block this provider in External Media settings.",
        comment: "Explains why a chat GIF is not shown: the user's own setting.")
    case .address:
      LocalizedStringResource(
        "Its address can’t be opened safely.",
        comment: "Explains why a chat GIF is not shown: the web address is not a secure public one.")
    }
  }

  var body: some View {
    HStack(alignment: .top, spacing: Space.sm) {
      Image(systemName: "eye.slash")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text("GIF not shown", comment: "Title in place of a chat GIF that is blocked.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.primary))
        Text(detail)
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("chat.media.blocked")
  }
}
