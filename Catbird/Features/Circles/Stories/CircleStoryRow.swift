import Petrel
import SwiftUI

/// One ring per Circle with running stories, after "New Story" for owners.
struct CircleStoryRow: View {
  let rings: [CircleStoryRing]
  /// Encrypted Circles this account may post to; empty hides "New Story".
  let postable: [CircleSummary]
  let onOpen: (CircleStoryRing) -> Void
  let onNew: (CircleSummary) -> Void

  var body: some View {
    ScrollView(.horizontal) {
      HStack(alignment: .top, spacing: Space.md) {
        if !postable.isEmpty {
          CircleStoryNewTile(circles: postable, onNew: onNew)
        }
        ForEach(rings) { ring in
          CircleStoryRingButton(ring: ring) { onOpen(ring) }
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
    }
    .scrollIndicators(.hidden)
    .accessibilityIdentifier("circles.story.row")
  }
}

/// The owner's picture inside a ring that is accented while something is unseen.
struct CircleStoryRingAvatar: View {
  let ring: CircleStoryRing
  var size: CGFloat = AvatarSize.xl

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    CatbirdAvatar(
      url: (ring.author?.avatar?.uriString()).flatMap { URL(string: $0) },
      displayName: ring.author?.displayName, handle: ring.author?.handle.description,
      size: size, did: ring.author?.did.didString(), labels: ring.author?.labels
    )
    .padding(Space.xs)
    .overlay {
      Circle().strokeBorder(
        ring.hasUnseen ? theme.accentChrome : theme.border(.prominent),
        lineWidth: ring.hasUnseen ? Space.hairline + 1 : 1)
    }
    .accessibilityHidden(true)
  }
}

private struct CircleStoryRingButton: View {
  let ring: CircleStoryRing
  let action: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @ScaledMetric private var width: CGFloat = 84

  var body: some View {
    Button(action: action) {
      VStack(spacing: Space.xs) {
        CircleStoryRingAvatar(ring: ring)
        CircleStoryTileLabel(
          text: Text(verbatim: ring.circle.name),
          color: theme.text(ring.hasUnseen ? .primary : .secondary))
      }
      .frame(width: width)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(ring.accessibilityLabel)
    .accessibilityIdentifier("circles.story.ring.\(ring.circle.name)")
  }
}

private struct CircleStoryNewTile: View {
  let circles: [CircleSummary]
  let onNew: (CircleSummary) -> Void

  var body: some View {
    Group {
      if circles.count == 1, let circle = circles.first {
        Button {
          onNew(circle)
        } label: {
          CircleStoryNewLabel()
        }
      } else {
        Menu {
          ForEach(circles, id: \.uri) { circle in
            Button {
              onNew(circle)
            } label: {
              Label(circle.name, systemImage: "lock.fill")
            }
          }
        } label: {
          CircleStoryNewLabel()
        }
      }
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("circles.story.new")
  }
}

private struct CircleStoryNewLabel: View {
  @Environment(\.catbirdTheme) private var theme
  @ScaledMetric private var width: CGFloat = 84

  var body: some View {
    VStack(spacing: Space.xs) {
      Image(systemName: "plus")
        .appFont(AppTextRole.title3.weight(.semibold))
        .foregroundStyle(theme.accentText)
        .frame(width: AvatarSize.xl, height: AvatarSize.xl)
        .background(theme.surface(.elevated), in: Circle())
        // The surface alone is white on white in light mode.
        .overlay { Circle().strokeBorder(theme.border(.prominent), lineWidth: 1) }
        .padding(Space.xs)
        .accessibilityHidden(true)
      CircleStoryTileLabel(
        text: Text("New Story", comment: "Starts making a story for a Circle."),
        color: theme.text(.primary))
    }
    .frame(width: width)
    .contentShape(Rectangle())
  }
}

private struct CircleStoryTileLabel: View {
  let text: Text
  let color: Color

  var body: some View {
    text
      .appFont(AppTextRole.caption)
      .foregroundStyle(color)
      .lineLimit(2)
      .multilineTextAlignment(.center)
  }
}
