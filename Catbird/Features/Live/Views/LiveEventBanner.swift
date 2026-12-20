import OSLog
import Petrel
import SwiftUI

private let liveEventBannerLogger = Logger(subsystem: "blue.catbird", category: "LiveEventBanner")

/// Service-owned slot that renders either the active live event banner or the 5-second Undo card
/// so hiding an event never destroys the Undo affordance when the event leaves `activeEvents`.
struct LiveEventBannerSlot: View {
    let style: LiveEventBanner.Style
    @Environment(AppState.self) private var appState

    init(style: LiveEventBanner.Style = .wide) {
        self.style = style
    }

    var body: some View {
        if let undo = appState.liveEventService.pendingUndo {
            LiveEventUndoBanner(undo: undo, style: style)
        } else if let event = appState.liveEventService.activeEvents.first {
            LiveEventBanner(event: event, style: style)
        }
    }
}

/// Service-backed 5-second Undo card shown after hiding one or all live event banners.
struct LiveEventUndoBanner: View {
    let undo: LiveEventService.PendingUndo
    let style: LiveEventBanner.Style

    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme
    @State private var isUndoing = false
    @State private var showErrorAlert = false
    @State private var errorMessage: String?

    init(undo: LiveEventService.PendingUndo, style: LiveEventBanner.Style = .wide) {
        self.undo = undo
        self.style = style
    }

    var body: some View {
        HStack(spacing: Space.md) {
            Image(systemName: "eye.slash")
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(theme.text(.secondary))
                .accessibilityHidden(true)

            Text(undo.message)
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(theme.text(.primary))
                .lineLimit(2)

            Spacer(minLength: Space.sm)

            Button {
                Task { await undoHide() }
            } label: {
                if isUndoing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text("Undo", comment: "Action button to undo hiding a live event banner")
                }
            }
            .buttonStyle(.catbird(.quiet, size: .sm))
            .disabled(isUndoing)
            .accessibilityIdentifier("liveEvent.undo")
        }
        .padding(.horizontal, Space.lg)
        .frame(minHeight: style == .wide ? 60 : ControlHeight.minHitTarget)
        .catbirdCard(.panel, radius: .md)
        .padding(.horizontal, Space.screenMargin)
        .alert("Error", isPresented: $showErrorAlert) {
            Button("Retry") {
                Task { await undoHide() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(errorMessage ?? String(localized: "Failed to restore live event.", comment: "Fallback error message when undoing a live event hide fails"))
        }
    }

    private func undoHide() async {
        guard !isUndoing else { return }
        isUndoing = true
        defer { isUndoing = false }
        do {
            try await appState.liveEventService.undoLastHide()
            appState.toastManager.show(
                ToastItem(
                    message: String(localized: "Live event restored", comment: "Toast confirming hidden live event was restored"),
                    icon: "arrow.uturn.backward.circle.fill",
                    duration: 3.0
                )
            )
        } catch {
      liveEventBannerLogger.error("Failed to undo live event hide: \(error.localizedDescription, privacy: .public)")
      let message =
        UserFacingError.message(
          for: error,
          action: String(
            localized: "restore this live event", comment: "Action phrase when undoing live event hide fails")
        )
        ?? String(
          localized: "Couldn’t restore this live event. Try again.",
          comment: "Fallback error when undoing live event hide fails")
      errorMessage = message
            showErrorAlert = true
            appState.toastManager.show(
                ToastItem(
          message: message,
                    icon: "exclamationmark.triangle.fill"
                )
            )
        }
    }
}

struct LiveEventBanner: View {
    enum Style {
        case wide
        case compact
    }

    let event: LiveEventFeed
    let style: Style
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.catbirdTheme) private var theme
    @State private var showErrorAlert = false
    @State private var errorMessage: String? = nil
    @State private var retryHideAll = false

    init(event: LiveEventFeed, style: Style = .wide) {
        self.event = event
        self.style = style
    }

    private var layout: LiveEventFeedLayout? {
        style == .wide ? (event.wideLayout ?? event.compactLayout) : (event.compactLayout ?? event.wideLayout)
    }

    var body: some View {
        bannerContent
    }

    private var bannerContent: some View {
        Button {
            openEventFeed()
        } label: {
            ZStack(alignment: .bottomLeading) {
                // Background image or gradient
                if let imageStr = layout?.image, let imageURL = URL(string: imageStr) {
                    AsyncImage(url: imageURL) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        default:
                            fallbackBackground
                        }
                    }
                } else {
                    fallbackBackground
                }

                // Gradient overlay
                LinearGradient(
                    colors: [Color.black.opacity(0.1), Color.black.opacity(0.75)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Content
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack(spacing: Space.xs) {
                            Circle()
                                .fill(theme.semantic(.danger))
                                .frame(width: Space.sm, height: Space.sm)
                            Text("LIVE", comment: "Badge indicating an active live event")
                                .appFont(AppTextRole.caption2.weight(.bold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, Space.sm)
                        .padding(.vertical, Space.hairline)
                        .background(Color.black.opacity(0.6))
                        .clipShape(Capsule())

                        Text(layout?.title ?? event.title)
                            .appFont((style == .wide ? AppTextRole.headline : AppTextRole.subheadline).weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                    }

                    Spacer()

                    Menu {
                        Button {
                            Task { await hideThisEvent() }
                        } label: {
                            Label("Hide this event", systemImage: "eye.slash")
                        }

                        Button(role: .destructive) {
                            Task { await hideAllEvents() }
                        } label: {
                            Label("Hide all live events", systemImage: "xmark.circle")
                        }
                    } label: {
                        CatbirdIconCircleLabel(
                            systemImage: "xmark",
                            kind: .glass,
                            size: .sm
                        )
                    } primaryAction: {
                        Task { await hideThisEvent() }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss live event")
                }
                .padding(style == .wide ? Space.md : Space.sm)
            }
            .frame(height: style == .wide ? 120 : 80)
            .catbirdClip(.md)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Space.screenMargin)
        .alert("Error", isPresented: $showErrorAlert) {
            Button("Retry") {
                Task {
                    if retryHideAll {
                        await hideAllEvents()
                    } else {
                        await hideThisEvent()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let errorMessage {
                Text(errorMessage)
            } else {
                Text("Failed to update live event preferences.")
            }
        }
    }

    private var fallbackBackground: some View {
        BrandGradient.current(theme: theme)
    }

    private func openEventFeed() {
        if let url = URL(string: event.url) {
            _ = sceneContext.urlHandler.handle(url)
        }
    }

    private func hideThisEvent() async {
        retryHideAll = false
        errorMessage = nil
        do {
            try await appState.liveEventService.hideEvent(id: event.id)
        } catch {
      liveEventBannerLogger.error(
        "Failed to hide live event \(event.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
      let message =
        UserFacingError.message(
          for: error,
          action: String(localized: "hide this live event", comment: "Action phrase when hiding a live event fails")
        )
        ?? String(
          localized: "Couldn’t hide this live event. Try again.",
          comment: "Fallback error when hiding a live event fails")
      errorMessage = message
            showErrorAlert = true
            appState.toastManager.show(
                ToastItem(
          message: message,
                    icon: "exclamationmark.triangle.fill"
                )
            )
        }
    }

    private func hideAllEvents() async {
        retryHideAll = true
        errorMessage = nil
        do {
            try await appState.liveEventService.hideAllEvents()
        } catch {
      liveEventBannerLogger.error("Failed to hide all live events: \(error.localizedDescription, privacy: .public)")
      let message =
        UserFacingError.message(
          for: error,
          action: String(localized: "hide live events", comment: "Action phrase when hiding all live events fails")
        )
        ?? String(
          localized: "Couldn’t hide live events. Try again.",
          comment: "Fallback error when hiding all live events fails")
      errorMessage = message
            showErrorAlert = true
            appState.toastManager.show(
                ToastItem(
          message: message,
                    icon: "exclamationmark.triangle.fill"
                )
            )
        }
    }
}
