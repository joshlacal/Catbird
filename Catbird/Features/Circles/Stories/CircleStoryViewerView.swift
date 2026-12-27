import SwiftUI

/// Full-screen viewer, always dark.
struct CircleStoryViewerView: View {
  let request: CircleStoryViewerRequest

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var appTheme
  @Environment(\.displayScale) private var displayScale
  @State private var model: CircleStoryViewerModel?

  private var theme: CatbirdThemeColors {
    CatbirdThemeColors(
      colorScheme: .dark, darkThemeMode: .black, accentOption: appTheme.accentOption,
      isHighContrast: appTheme.isHighContrast)
  }

  var body: some View {
    GeometryReader { proxy in
      ZStack {
        theme.surface(.canvas).ignoresSafeArea()
        if let model {
          CircleStoryStage(model: model)
        }
      }
      .task {
        guard model == nil else { return }
        model = CircleStoryViewerModel(
          stories: request.stories, startAt: request.startAt, service: appState.circleStoryService,
          maxPixelSize: Int(max(proxy.size.width, proxy.size.height) * displayScale))
      }
    }
    .environment(\.catbirdTheme, theme)
    .environment(\.colorScheme, .dark)
    .onDisappear { model?.close() }
  }
}

/// The picture or its failure, under the chrome, with the gestures.
private struct CircleStoryStage: View {
  let model: CircleStoryViewerModel

  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
  @State private var touchStarted: ContinuousClock.Instant?
  /// Falls back to false even when the system cancels the gesture.
  @GestureState private var isTouching = false
  @State private var drag: CGFloat = 0
  @State private var isHeaderAsking = false
  @State private var isReplyHoldingPlayback = false
  @State private var wasReplyFocusedOnTouchStart = false
  @State private var presentedAltText: AltTextSheetItem?
  @FocusState private var isFocused: Bool
  @FocusState private var isReplyFocused: Bool

  private struct AltTextSheetItem: Identifiable {
    let id = UUID()
    let text: String
  }

  private var isAsking: Bool {
    isHeaderAsking || presentedAltText != nil || isReplyFocused || isReplyHoldingPlayback
  }

  private var isShowingPicture: Bool {
    if case .showing = model.phase { true } else { false }
  }

  private static let holdThreshold: Duration = .milliseconds(300)
  private static let dismissDistance: CGFloat = 100
  /// Stays in place while the story follows the finger. Measured against the story itself, a slow swipe
  /// would count for only part of its length.
  private static let fixedSpace = "circleStoryStage"

  /// App Lock keeps the viewer mounted under its cover.
  private var isContentWithheld: Bool {
    let manager = AppStateManager.shared
    return manager.appLock.shouldWithholdContent(for: manager.lifecycle)
  }

  /// VoiceOver users move by button; the pictures never move on by themselves.
  private var usesButtons: Bool {
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("--e2e-story-manual") { return true }
    #endif
    return voiceOverEnabled
  }

  var body: some View {
    ZStack {
      gestureSurface
      // The picture sits between the controls, never under them, so the text
      // stays readable over any picture.
      VStack(spacing: Space.sm) {
        CircleStoryHeader(model: model, isAsking: $isHeaderAsking)
        if let failure = model.deleteFailure {
          CatbirdNotice(tone: .warning, message: Text(failure))
            .padding(.horizontal, Space.screenMargin)
        }
        CircleStoryContent(model: model) { altText in
          presentedAltText = AltTextSheetItem(text: altText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        if usesButtons {
          CircleStoryStepButtons(model: model)
        }
        if !model.isOwn, let story = model.current {
          CircleStoryReplyBar(
            story: story,
            serverNow: model.serverNow,
            isFocused: $isReplyFocused,
            isHoldingPlayback: $isReplyHoldingPlayback
          )
          .id(story.id)
        }
      }
      .padding(.vertical, Space.sm)
      if model.isCovered {
        CircleStoryPrivacyCover()
      }
    }
    .offset(y: reduceMotion ? 0 : drag)
    .scaleEffect(reduceMotion ? 1 : 1 - min(drag, 300) / 3000)
    .coordinateSpace(.named(Self.fixedSpace))
    .focusable()
    .focusEffectDisabled()
    .focused($isFocused)
    .onKeyPress(.leftArrow) {
      guard !isReplyFocused else { return .ignored }
      return handle { model.previous() }
    }
    .onKeyPress(.rightArrow) {
      guard !isReplyFocused else { return .ignored }
      return handle { model.next() }
    }
    .onKeyPress(.space) {
      guard !isReplyFocused else { return .ignored }
      return handle { model.togglePause() }
    }
    .onKeyPress(.escape) {
      if isReplyFocused {
        isReplyFocused = false
        isFocused = true
        return .handled
      }
      return handle { model.close() }
    }
    .accessibilityAction(.escape) { model.close() }
    .onAppear {
      isFocused = true
      model.advancesAutomatically = !usesButtons
    }
    .onChange(of: usesButtons) { model.advancesAutomatically = !usesButtons }
    .onChange(of: isAsking) { model.setAsking(isAsking) }
    .onChange(of: isReplyFocused) {
      if !isReplyFocused { isFocused = true }
    }
    .onChange(of: presentedAltText?.id) {
      if presentedAltText == nil { isFocused = true }
    }
    .onChange(of: model.current?.id) {
      presentedAltText = nil
      isReplyFocused = false
      isReplyHoldingPlayback = false
    }
    .onChange(of: isShowingPicture) {
      if !isShowingPicture { presentedAltText = nil }
    }
    .onChange(of: isTouching) {
      if !isTouching { releaseTouch() }
    }
    .onChange(of: scenePhase, initial: true) { updateActivity() }
    .onChange(of: isContentWithheld) { updateActivity() }
    .onChange(of: model.isClosed, initial: true) {
      if model.isClosed { dismiss() }
    }
    .sheet(item: $presentedAltText) { item in
      CircleStoryAltTextSheet(altText: item.text)
    }
    .task { await runClock() }
  }

  private func updateActivity() {
    let sceneActive = scenePhase == .active
    model.setActive(sceneActive: sceneActive, contentWithheld: isContentWithheld)
    if !sceneActive || isContentWithheld { releaseTouch() }
  }

  private func releaseTouch() {
    touchStarted = nil
    wasReplyFocusedOnTouchStart = false
    model.setHolding(false)
    if drag != 0 {
      Motion.withAnimation(.gesture, reduceMotion: reduceMotion) { drag = 0 }
    }
  }

  private func handle(_ action: () -> Void) -> KeyPress.Result {
    action()
    return .handled
  }

  private func runClock() async {
    let clock = ContinuousClock()
    var last = clock.now
    while !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(50))
      let now = clock.now
      model.tick(after: now - last)
      last = now
    }
  }

  /// Tap the left third to go back and elsewhere to go on, hold to pause,
  /// swipe down to close.
  private var gestureSurface: some View {
    GeometryReader { proxy in
      Color.clear
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.fixedSpace))
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
              if touchStarted == nil {
                touchStarted = .now
                wasReplyFocusedOnTouchStart = isReplyFocused
                model.setHolding(true)
              }
              drag = max(0, value.translation.height)
            }
            .onEnded { value in
              let held = touchStarted.map { ContinuousClock.now - $0 } ?? .zero
              let replyWasFocused = isReplyFocused || wasReplyFocusedOnTouchStart
              touchStarted = nil
              wasReplyFocusedOnTouchStart = false
              model.setHolding(false)
              let distance = hypot(value.translation.width, value.translation.height)
              if value.translation.height > Self.dismissDistance {
                model.close()
              } else {
                Motion.withAnimation(.gesture, reduceMotion: reduceMotion) { drag = 0 }
                guard distance < Space.lg, held < Self.holdThreshold else { return }
                if replyWasFocused {
                  isReplyFocused = false
                  return
                }
                if value.location.x < proxy.size.width / 3 { model.previous() } else { model.next() }
              }
            }
        )
    }
    .accessibilityHidden(true)
  }
}

private struct CircleStoryContent: View {
  let model: CircleStoryViewerModel
  let onShowAltText: (String) -> Void

  var body: some View {
    switch model.phase {
    case .loading:
      ProgressView()
        .controlSize(.large)
        .allowsHitTesting(false)
        .accessibilityLabel(Text("Loading story", comment: "Spoken while a story picture loads."))
    case .showing(let picture):
      let altText = normalizedAlt(for: picture)
      Image(platformImage: picture.image)
        .resizable()
        .scaledToFit()
        .catbirdClip(.lg)
        .allowsHitTesting(false)
        .accessibilityLabel(label(for: picture))
        .accessibilityIdentifier("circles.story.picture")
        .overlay(alignment: .bottomLeading) {
          if let altText {
            Button {
              onShowAltText(altText)
            } label: {
              Text("ALT", comment: "Short badge on a story indicating an alt-text description is available.")
            }
            .buttonStyle(.catbird(.muted, size: .sm))
            .padding(Space.md)
            .accessibilityLabel(
              Text("Alt text available", comment: "VoiceOver label for ALT badge button on a story.")
            )
            .accessibilityHint(
              Text("Double tap to view description", comment: "VoiceOver hint for ALT badge button on a story.")
            )
            .accessibilityIdentifier("circles.story.alt")
          }
        }
        .padding(.horizontal, Space.md)
    case .failed(let failure):
      CircleStoryFailureView(failure: failure, retry: { model.retry() })
    case .closed:
      EmptyView()
    }
  }

  private func normalizedAlt(for picture: CircleStoryImage) -> String? {
    guard let alt = picture.alt?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty else {
      return nil
    }
    return alt
  }

  private func label(for picture: CircleStoryImage) -> Text {
    if let alt = normalizedAlt(for: picture) { return Text(verbatim: alt) }
    return Text(
      "Story from \(model.current?.circle.name ?? "")",
      comment: "Spoken for a story picture without a description — %@ is the Circle name.")
  }
}

private struct CircleStoryAltTextSheet: View {
  let altText: String

  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase

  private var isCovered: Bool {
    let manager = AppStateManager.shared
    return scenePhase != .active || manager.appLock.shouldWithholdContent(for: manager.lifecycle)
  }

  var body: some View {
    ZStack {
      NavigationStack {
        ScrollView {
          Text(verbatim: altText)
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(.primary))
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .padding(Space.screenMargin)
        }
        .navigationTitle(Text("Image Description", comment: "Title of the alt-text reader sheet in the story viewer."))
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button {
              dismiss()
            } label: {
              Text("Done", comment: "Closes the story image description sheet.")
            }
          }
        }
      }
      if isCovered {
        CircleStoryPrivacyCover()
      }
    }
    .environment(\.catbirdTheme, theme)
    .environment(\.colorScheme, .dark)
    .catbirdSheetChrome(detents: [.medium, .large])
  }
}

private struct CircleStoryFailureView: View {
  let failure: CircleStoryError
  let retry: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @ScaledMetric private var symbolSize: CGFloat = 40

  private var symbol: String {
    switch failure {
    case .ended: "clock.badge.xmark"
    case .postedBeforeYouCouldRead: "person.badge.clock"
    case .unverifiable: "exclamationmark.shield"
    case .accessRemoved: "person.crop.circle.badge.xmark"
    case .encryptionUnavailable: "lock.slash"
    default: "wifi.exclamationmark"
    }
  }

  var body: some View {
    VStack(spacing: Space.lg) {
      VStack(spacing: Space.lg) {
        Image(systemName: symbol)
          .appFont(size: symbolSize)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHidden(true)
        Text(failure.errorDescription ?? "")
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("circles.story.failure")
      }
      .allowsHitTesting(false)
      if failure == .network || failure == .encryptionUnavailable {
        Button(action: retry) {
          Text("Try Again", comment: "Loads a story again after a network problem.")
        }
        .buttonStyle(.catbird(.primary, size: .md))
        .accessibilityIdentifier("circles.story.retry")
      }
    }
    .padding(Space.x3l)
  }
}
