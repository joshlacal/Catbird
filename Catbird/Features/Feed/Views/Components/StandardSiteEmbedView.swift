import SwiftUI
import NukeUI
import Petrel

/// Labels on the link itself. System labels are unconditional; other labels are
/// evaluated by the moderation policy and gate the card as media.
struct ExternalEmbedLabelGate<Content: View>: View {
  let labels: [ComAtprotoLabelDefs.Label]?
  @ViewBuilder var content: () -> Content
  @State private var revealed = false
  @Environment(\.moderationPolicy) private var moderationPolicy
  @Environment(\.postID) private var postID
  @Environment(\.invalidateFeedRowHeight) private var invalidateFeedRowHeight

  var body: some View {
    Group {
      switch ExternalEmbedSystemLabelVisibility.resolve(labels) {
      case .hide:
        Label("Link hidden by moderation", systemImage: "eye.slash")
          .appFont(AppTextRole.subheadline)
          .padding(16)
          .frame(maxWidth: .infinity, alignment: .leading)
      case .warn where !revealed:
        VStack(alignment: .leading, spacing: 8) {
          Label("Link warning", systemImage: "exclamationmark.triangle")
          Button("Show link preview") {
            withoutRevealAnimation {
              revealed = true
            }
            invalidateFeedRowHeight?()
          }
          .frame(minHeight: 44)
        }
        .appFont(AppTextRole.subheadline)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
      default:
        ModerationMediaGate(ui: ExternalLinkModeration.mediaUI(labels: labels, policy: moderationPolicy)) {
          content()
        }
      }
    }
    .onChange(of: postID) { _, _ in
      if revealed { revealed = false }
    }
    .onChange(of: labels) { _, _ in
      if revealed { revealed = false }
    }
  }
}

struct StandardSiteEmbedView: View {
  let card: StandardSiteCard
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.displayScale) private var displayScale
  @Environment(\.embedCornerRadius) private var embedCornerRadius

  private var innerControlRadius: Radius {
    ConcentricCornerRadius.inner(outer: embedCornerRadius, inset: Space.md)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !card.isPublicationOnly {
        Link(destination: card.articleURL) {
          article
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Open article: \(card.external.title)"))
        .accessibilityValue(articleAccessibilityValue)
      }
      if let publicationURL = card.publicationURL {
        if !card.isPublicationOnly { Divider() }
        publication(url: publicationURL)
      } else {
        metadata.padding([.horizontal, .bottom], 12)
      }
    }
    .feedEmbedCardStyle()
    .fixedSize(horizontal: false, vertical: true)
  }

  private var article: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let thumbnailURL = card.thumbnailURL {
        // The image and its loading/error state occupy identical geometry.
        Rectangle()
          .fill(Color.gray.opacity(0.12))
          .aspectRatio(1.91, contentMode: .fit)
          .overlay {
            LazyImage(url: thumbnailURL) { state in
              if let image = state.image {
                image.resizable().scaledToFill()
              }
            }
          }
          .clipped()
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 6) {
        if !card.external.title.isEmpty {
          Text(card.external.title)
            .appFont(AppTextRole.headline)
            .foregroundStyle(.primary)
            .lineLimit(3)
        }
        if !card.external.description.isEmpty {
          Text(card.external.description)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(card.thumbnailURL == nil ? 4 : 2)
        }
        HStack(spacing: 8) {
          if let date = card.external.createdAt?.date {
            Text(date, format: .dateTime.month(.abbreviated).day().year())
          }
          if let minutes = card.readingMinutes {
            Text(
              "\(minutes) min read",
              comment: "Estimated reading time badge on a post — variable is the number of minutes"
            )
          }
        }
        .appFont(AppTextRole.caption)
        .foregroundStyle(.secondary)
      }
      .padding(12)
    }
  }

  private func publication(url: URL) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Link(destination: url) {
        HStack(alignment: .top, spacing: 10) {
          publicationIcon
          VStack(alignment: .leading, spacing: 4) {
            Text(card.publicationTitle)
              .appFont(AppTextRole.headline)
              .foregroundStyle(.primary)
              .lineLimit(2)
            if card.isPublicationOnly, !card.external.description.isEmpty {
              Text(card.external.description)
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(4)
            }
            metadata
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text("Open publication: \(card.publicationTitle)"))
      .accessibilityValue(publicationAccessibilityValue)

      Link(destination: url) {
        Group {
          if let publisher = card.publisher {
            Text("Subscribe on \(publisher)")
          } else {
            Text("View publication")
          }
        }
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
        .padding(.horizontal, Space.sm)
        .foregroundStyle(buttonForeground)
        .background(buttonBackground, in: innerControlRadius.shape)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        card.publisher.map { publisher in
          Text(
            "Subscribe to \(card.publicationTitle) on \(publisher)",
            comment: "Accessibility label for standard site subscribe button — first variable is publication title, second is publisher platform"
          )
        } ?? Text(
          "View publication: \(card.publicationTitle)",
          comment: "Accessibility label for standard site publication button — variable is publication title"
        )
      )
    }
    .padding(Space.md)
  }

  private var publicationIcon: some View {
    ZStack {
      innerControlRadius.shape.fill(Color.gray.opacity(0.15))
      Text(String(card.publicationTitle.prefix(1)).uppercased())
        .appFont(AppTextRole.title2)
        .foregroundStyle(.secondary)
      if let iconURL = card.iconURL {
        LazyImage(request: ImageRequestFactory.image(iconURL, pointSize: CGSize(width: 44, height: 44), scale: displayScale)) { state in
          if let image = state.image { image.resizable().scaledToFill() }
        }
      }
    }
    .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
    .catbirdClip(innerControlRadius)
    .accessibilityHidden(true)
  }

  private var metadata: some View {
    VStack(alignment: .leading, spacing: 2) {
      if let handle = card.authorHandle {
        Text("by @\(handle)", comment: "Publication owner attribution — variable is the author's handle")
      }
      if let domain = card.displayDomain { Text(domain) }
    }
    .appFont(AppTextRole.caption)
    .foregroundStyle(.secondary)
    .lineLimit(1)
  }

  private var buttonBackground: Color {
    guard colorSchemeContrast != .increased, let colors = card.buttonColors else {
      return Color.primary.opacity(0.08)
    }
    return color(colors.background)
  }

  private var articleAccessibilityValue: String {
    var parts: [String] = []
    if !card.external.description.isEmpty {
      parts.append(card.external.description)
    }
    if let date = card.external.createdAt?.date {
      parts.append(date.formatted(.dateTime.month(.abbreviated).day().year()))
    }
    if let minutes = card.readingMinutes {
      parts.append(
        String(
          localized: "\(minutes) min read",
          comment: "Estimated reading time badge on a post — variable is the number of minutes"
        )
      )
    }
    return parts.joined(separator: ". ")
  }

  private var publicationAccessibilityValue: String {
    var parts: [String] = []
    if card.isPublicationOnly && !card.external.description.isEmpty {
      parts.append(card.external.description)
    }
    if let handle = card.authorHandle {
      parts.append(
        String(
          localized: "by @\(handle)",
          comment: "Publication owner attribution — variable is the author's handle"
        )
      )
    }
    if let domain = card.displayDomain {
      parts.append(domain)
    }
    return parts.joined(separator: ". ")
  }

  private var buttonForeground: Color {
    guard colorSchemeContrast != .increased, let colors = card.buttonColors else { return .primary }
    return color(colors.foreground)
  }

  private func color(_ value: AppBskyEmbedExternal.ColorRGB) -> Color {
    Color(.sRGB, red: Double(value.r) / 255, green: Double(value.g) / 255, blue: Double(value.b) / 255, opacity: 1)
  }
}
