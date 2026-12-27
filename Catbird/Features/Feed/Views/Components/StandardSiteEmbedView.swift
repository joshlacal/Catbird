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
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  var body: some View {
    Group {
      switch ExternalEmbedSystemLabelVisibility.resolve(labels) {
      case .hide:
        Label("Link hidden by moderation", systemImage: "eye.slash")
          .appFont(AppTextRole.subheadline)
          .padding(Space.lg)
          .frame(maxWidth: .infinity, alignment: .leading)
      case .warn where !revealed:
        VStack(alignment: .leading, spacing: Space.sm) {
          Label("Link warning", systemImage: "exclamationmark.triangle")
          Button("Show link preview") {
            Motion.withAnimation(.enter, reduceMotion: effectiveReduceMotion) {
              revealed = true
            }
            invalidateFeedRowHeight?()
          }
          .buttonStyle(.catbird(.muted, size: .sm))
          .frame(minHeight: ControlHeight.minHitTarget)
        }
        .appFont(AppTextRole.subheadline)
        .padding(Space.lg)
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

private struct StandardSiteTactileButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    StandardSiteTactileButtonBody(configuration: configuration)
  }
}

private struct StandardSiteTactileButtonBody: View {
  let configuration: ButtonStyleConfiguration
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  var body: some View {
    let pressed = configuration.isPressed
    configuration.label
      .scaleEffect(pressed && !effectiveReduceMotion ? 0.985 : 1.0)
      .opacity(pressed ? 0.88 : 1.0)
      .catbirdAnimation(.instant, value: pressed)
  }
}

struct StandardSiteEmbedView: View {
  let card: StandardSiteCard
  @Environment(\.catbirdTheme) private var theme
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
        .buttonStyle(StandardSiteTactileButtonStyle())
        .accessibilityLabel(Text("Open article: \(card.external.title)"))
        .accessibilityValue(articleAccessibilityValue)
      }
      if let publicationURL = card.publicationURL {
        if !card.isPublicationOnly { CatbirdHairline() }
        publication(url: publicationURL)
      } else {
        metadata.padding([.horizontal, .bottom], Space.md)
      }
    }
    .feedEmbedCardStyle()
    .fixedSize(horizontal: false, vertical: true)
  }

  private var article: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if let thumbnailURL = card.thumbnailURL {
        // The image and its loading/error state occupy identical geometry.
        Rectangle()
          .fill(theme.surface(.elevated))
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
      VStack(alignment: .leading, spacing: Space.xs) {
        if !card.external.title.isEmpty {
          Text(card.external.title)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(3)
        }
        if !card.external.description.isEmpty {
          Text(card.external.description)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(card.thumbnailURL == nil ? 4 : 2)
        }
        articleBylineRow
      }
      .padding(Space.md)
    }
  }

  @ViewBuilder
  private var articleBylineRow: some View {
    let date = card.external.createdAt?.date
    let minutes = card.readingMinutes
    if date != nil || minutes != nil {
      HStack(spacing: Space.xs) {
        if let date {
          Text(date, format: .dateTime.month(.abbreviated).day().year())
        }
        if date != nil && minutes != nil {
          Text("·")
            .accessibilityHidden(true)
        }
        if let minutes {
          Text(
            "\(minutes) min read",
            comment: "Estimated reading time badge on a post — variable is the number of minutes"
          )
        }
      }
      .appFont(AppTextRole.caption)
      .monospacedDigit()
      .foregroundStyle(theme.text(.secondary))
    }
  }

  private func publication(url: URL) -> some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .top, spacing: Space.md) {
        publicationIcon
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(card.publicationTitle)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)
          if card.isPublicationOnly, !card.external.description.isEmpty {
            Text(card.external.description)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(4)
          }
          metadata
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(Text(card.publicationTitle))
      .accessibilityValue(publicationAccessibilityValue)

      publicationCTAButton(url: url)
    }
    .padding(Space.md)
  }

  private func publicationCTAButton(url: URL) -> some View {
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
      .background(buttonBackground, in: Radius.capsule)
      .overlay {
        if card.buttonColors == nil || colorSchemeContrast == .increased {
          Radius.capsule.strokeBorder(theme.border(.subtle), lineWidth: 1)
        }
      }
    }
    .buttonStyle(StandardSiteTactileButtonStyle())
    .accessibilityLabel(
      card.publisher.map { publisher in
        Text(
          "Subscribe to \(card.publicationTitle) on \(publisher)",
          comment:
            "Accessibility label for standard site subscribe button — first variable is publication title, second is publisher platform"
        )
      }
        ?? Text(
          "View publication: \(card.publicationTitle)",
          comment:
            "Accessibility label for standard site publication button — variable is publication title"
        )
    )
  }

  private var publicationIcon: some View {
    ZStack {
      innerControlRadius.shape.fill(theme.surface(.elevated))
      Text(String(card.publicationTitle.prefix(1)).uppercased())
        .appFont(AppTextRole.title2)
        .foregroundStyle(theme.text(.secondary))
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
    VStack(alignment: .leading, spacing: Space.hairline) {
      if let handle = card.authorHandle {
        Text("by @\(handle)", comment: "Publication owner attribution — variable is the author's handle")
      }
      if let domain = card.displayDomain { Text(domain) }
    }
    .appFont(AppTextRole.caption)
    .foregroundStyle(theme.text(.secondary))
    .lineLimit(1)
  }

  private var buttonBackground: Color {
    guard colorSchemeContrast != .increased, let colors = card.buttonColors else {
      return theme.surface(.elevated)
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
    guard colorSchemeContrast != .increased, let colors = card.buttonColors else {
      return theme.text(.primary)
    }
    return color(colors.foreground)
  }

  private func color(_ value: AppBskyEmbedExternal.ColorRGB) -> Color {
    CatbirdSRGBColor(
      red: Double(value.r) / 255,
      green: Double(value.g) / 255,
      blue: Double(value.b) / 255
    ).swiftUIColor
  }
}
