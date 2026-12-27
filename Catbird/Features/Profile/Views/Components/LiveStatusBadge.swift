import Petrel
import SwiftUI

extension AppBskyActorDefs.StatusView {
  /// Whether this status is the live status and currently active, including a
  /// client-side expiry check against `expiresAt`.
  var isLiveNow: Bool {
    guard status == "app.bsky.actor.status#live", isActive == true else { return false }
    if let expiresAt = expiresAt {
      return expiresAt.date > Date()
    }
    return true
  }

  /// The external URL attached to the status embed, if any.
  var liveEmbedURL: URL? {
    guard case let .appBskyEmbedExternalView(view) = embed else { return nil }
    return view.external.uri.url ?? URL(string: view.external.uri.uriString())
  }
}

/// Red "LIVE" capsule shown over a profile avatar while the account has an
/// active live status. Tapping opens the status embed's external URL via the
/// app's URL handling; without an embed the badge is non-interactive.
struct LiveStatusBadge: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var theme
  let embedURL: URL?

  init(embedURL: URL? = nil) {
    self.embedURL = embedURL
  }

  var body: some View {
    if let embedURL {
      Button {
        _ = sceneContext.urlHandler.handle(embedURL)
      } label: {
        badgeLabel
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Live now")
      .accessibilityHint("Opens the live stream link")
    } else {
      badgeLabel
        .accessibilityLabel("Live now")
    }
  }

  private var badgeLabel: some View {
    Text("LIVE", comment: "Uppercase badge overlaid on a profile avatar when the user is currently live streaming.")
      .appFont(
        size: Typography.Size.micro,
        weight: .bold,
        relativeTo: .caption2
      )
      .tracking(Typography.LetterSpacing.wide)
      .foregroundStyle(theme.onDanger)
      .padding(.horizontal, Space.sm)
      .padding(.vertical, Space.hairline)
      .background(Radius.capsule.fill(theme.semantic(.danger)))
      .padding(Space.hairline)
      .background(Radius.capsule.fill(theme.surface(.canvas)))
      .contentShape(Radius.capsule)
  }
}

#if DEBUG
#Preview("LiveStatusBadge") {
    VStack(spacing: Space.md) {
    LiveStatusBadge()
    LiveStatusBadge(embedURL: URL(string: "https://example.com/live"))
  }
  .padding()
  .previewWithAuthenticatedState()
}
#endif
