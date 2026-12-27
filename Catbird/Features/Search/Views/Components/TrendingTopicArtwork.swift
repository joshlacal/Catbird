import Nuke
import Petrel
import SwiftUI

private struct TrendingTopicRowPressedKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  var trendingTopicRowPressed: Bool {
    get { self[TrendingTopicRowPressedKey.self] }
    set { self[TrendingTopicRowPressedKey.self] = newValue }
  }
}

/// Propagates parent topic button press state to `TrendingTopicArtwork` while preserving
/// combined VoiceOver focus on the topic row button.
struct TrendingTopicRowButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .environment(\.trendingTopicRowPressed, configuration.isPressed)
  }
}

/// Tactile preview artwork for a trending topic. The topic's enclosing button owns all navigation and speech.
struct TrendingTopicArtwork: View {
  @Environment(AppState.self) private var appState
  let link: String
  /// The trend's own "who is chatting" actors from getTrends; preview authors fill any gap.
  var actors: [AppBskyActorDefs.ProfileViewBasic] = []
  var showParticipants = true

  var body: some View {
    let artwork = appState.topicArtwork(for: link, actors: showParticipants ? actors : nil)
    TrendingTopicArtworkPresentation(
      preview: artwork.preview,
      showParticipants: showParticipants,
      participants: artwork.participants
    )
    .task(id: appState.topicPreviewLabelers + "|" + appState.topicPreviewAppliedLabelers + "|\(appState.trendingTopicMediaStore.revision)|" + link) {
      await appState.loadTopicPreview(for: link)
    }
    .onReceive(NotificationCenter.default.publisher(for: PreferencesManager.acceptLabelersHeaderDidChange)) { notification in
      guard ProfileLabelRefresh.matches(notification, preferencesManager: appState.preferencesManager,
        viewerDID: appState.userDID, isActiveViewer: !appState.isAccountSwitchSuspended) else { return }
      appState.trendingTopicMediaStore.invalidate(labelers: appState.topicPreviewLabelers)
    }
  }
}

/// Moderated "who is chatting" avatars shown apart from the media stack (Search rows).
struct TrendingTopicParticipants: View {
  @Environment(AppState.self) private var appState
  let link: String
  let actors: [AppBskyActorDefs.ProfileViewBasic]

  var body: some View {
    TrendingTopicParticipantStack(participants: appState.topicParticipants(for: link, actors: actors))
  }
}

struct TrendingTopicParticipantStack: View {
  let participants: [TrendingTopicPreview.Participant]
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.displayScale) private var displayScale

  var body: some View {
    if !participants.isEmpty {
      HStack(spacing: -Space.sm) {
        ForEach(participants) { participant in
          TrendingTopicImage(request: TrendingTopicImageRequests.avatarRequest(participant.avatar,
            size: TrendingTopicImageRequests.avatarSize, displayScale: displayScale, priority: .normal)) { image in
            image.resizable().scaledToFill()
              .frame(width: 26, height: 26)
              .clipShape(Circle())
              .overlay { Circle().strokeBorder(theme.surface(.canvas), lineWidth: Space.hairline) }
          }
          .frame(width: 26, height: 26)
        }
      }
      .accessibilityHidden(true)
    }
  }
}

struct TrendingTopicArtworkPresentation: View {
  let preview: TrendingTopicPreview
  var showParticipants = true
  /// Overrides `preview.participants` (e.g. trend actors merged with preview authors).
  var participants: [TrendingTopicPreview.Participant]?
  /// Explicit press override for tests or previews; combines with `trendingTopicRowPressed`.
  var isPressed = false

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.layoutDirection) private var layoutDirection
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @Environment(\.displayScale) private var displayScale
  @Environment(\.trendingTopicRowPressed) private var rowIsPressed

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: reduceMotion)
  }

  private var isVisuallyPressed: Bool {
    (isPressed || rowIsPressed) && !effectiveReduceMotion
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      ZStack {
        if !preview.media.isEmpty {
          ForEach(Array(preview.media.enumerated()), id: \.element.id) { index, card in
            TrendingTopicImage(request: TrendingTopicImageRequests.request(card.url,
              size: TrendingTopicImageRequests.cardSize, displayScale: displayScale, priority: .normal)) { image in
              image.resizable().scaledToFill()
                .frame(width: 62, height: 72)
                .catbirdClip(.sm)
                .overlay { Radius.sm.shape.strokeBorder(theme.surface(.canvas), lineWidth: Space.hairline) }
                .catbirdElevation(.raised)
            }
            .frame(width: 62, height: 72)
            .rotationEffect(.degrees(effectiveReduceMotion ? 0 : rotation(index) * (isVisuallyPressed ? 1.15 : 1.0)))
            .offset(
              x: offset(index) * (isVisuallyPressed ? 1.08 : 1.0),
              y: (index == 1 ? -Space.hairline : Space.hairline) + (isVisuallyPressed ? -Space.hairline : 0)
            )
            .scaleEffect(isVisuallyPressed ? 1.03 : 1.0)
          }
        }
      }
      .frame(width: 108, height: 86)
      // Rasterize the rotated, shadowed stack once instead of compositing three shadows per frame.
      // The padding keeps rotated corners and shadows inside the offscreen bounds.
      .padding(Space.md)
      .drawingGroup()
      .padding(-Space.md)
      .catbirdAnimation(MotionIntent.instant, value: isVisuallyPressed)

      if showParticipants {
        TrendingTopicParticipantStack(participants: participants ?? preview.participants)
          .padding(.horizontal, Space.sm)
      }
    }
    // A late response, failed image or text-only topic cannot resize its row or hosting cell.
    .frame(width: 108, height: showParticipants ? 116 : 86, alignment: .topLeading)
    .accessibilityHidden(true)
  }

  private func offset(_ index: Int) -> CGFloat {
    let center = CGFloat(preview.media.count - 1) / 2
    return (CGFloat(index) - center) * 18 * (layoutDirection == .rightToLeft ? -1 : 1)
  }

  private func rotation(_ index: Int) -> Double {
    let angle = [-9.0, 4.0, 11.0][index % 3]
    return angle * (layoutDirection == .rightToLeft ? -1 : 1)
  }
}

/// Resolves only the current moderated request. Resolved stills survive tab switches,
/// navigation push/pop, and row recreation with zero blank frames: memory-retained stills
/// paint synchronously on frame 0 without `LazyImage`'s `onAppear` reset flash, while true
/// cache misses load once through the shared Nuke pipeline and retain for the preview TTL.
private struct TrendingTopicImage<Content: View>: View {
  private struct LoadKey: Equatable {
    let identity: TrendingTopicImageRequests.Identity
    let revision: Int
    let viewerDID: String
  }

  private struct LoadedStill {
    let key: LoadKey
    let image: Nuke.PlatformImage
  }

  @Environment(AppState.self) private var appState
  let request: ImageRequest
  @ViewBuilder let content: (Image) -> Content
  @State private var loaded: LoadedStill?

  var body: some View {
    let store = appState.trendingTopicMediaStore
    let revision = store.revision
    let viewerDID = appState.userDID
    let identity = TrendingTopicImageRequests.identity(request)
    let key = LoadKey(identity: identity, revision: revision, viewerDID: viewerDID)
    let displayImage: Nuke.PlatformImage? = resolvedImage(
      store: store,
      key: key
    )

    Group {
      if let displayImage {
        content(Image(platformImage: displayImage))
      } else {
        Color.clear
      }
    }
    .task(id: key) {
      guard !appState.isAccountSwitchSuspended else { return }
      if let existing = store.image(for: request) {
        if loaded?.key != key {
          loaded = LoadedStill(key: key, image: existing)
        }
        retain(existing, store: store, revision: revision, viewerDID: viewerDID)
        return
      }
      if let loaded, loaded.key == key {
        retain(loaded.image, store: store, revision: revision, viewerDID: viewerDID)
        return
      }
      do {
        let response = try await ImageLoadingManager.shared.pipeline.imageTask(with: request).response
        guard !Task.isCancelled, !response.container.isPreview,
              TrendingTopicImageRequests.identity(response.request) == identity else { return }
        guard !appState.isAccountSwitchSuspended,
              appState.userDID == viewerDID,
              store.revision == revision else { return }
        loaded = LoadedStill(key: key, image: response.image)
        retain(response.image, store: store, revision: revision, viewerDID: viewerDID)
      } catch {
        // Failed thumbnails stay empty without breaking topic row layout.
      }
    }
  }

  private func resolvedImage(
    store: TrendingTopicMediaStore,
    key: LoadKey
  ) -> Nuke.PlatformImage? {
    guard !appState.isAccountSwitchSuspended else { return nil }
    if let cached = store.image(for: request) {
      return cached
    }
    if let loaded, loaded.key == key {
      return loaded.image
    }
    return nil
  }

  private func retain(_ image: Nuke.PlatformImage, store: TrendingTopicMediaStore, revision: Int, viewerDID: String) {
    guard !appState.isAccountSwitchSuspended, appState.userDID == viewerDID,
          appState.appSettings.showTrendingTopics, appState.topicPreviewLabelerScopeIsCurrent else { return }
    store.retainImage(image, for: request, revision: revision)
  }
}

/// Reuses Catbird's existing variable-width accent typography and font preferences.
struct TrendingTopicTitle: View {
  @Environment(\.fontManager) private var fontManager
  let title: String
  var size: CGFloat = 22
  /// nil wraps freely; uniform cards pass a bound and truncate the tail.
  var lineLimit: Int?

  var body: some View {
    Text(title)
      .appFont(fontManager.scaledCustomFont(size: size, weight: .bold, width: 120, relativeTo: .title3))
      .foregroundStyle(.primary)
      .multilineTextAlignment(.leading)
      .lineLimit(lineLimit)
      .truncationMode(.tail)
      .fixedSize(horizontal: false, vertical: true)
  }
}
