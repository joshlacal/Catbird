import SwiftUI
#if os(iOS)
import QuartzCore
import UIKit
#endif

// The three ways a moderation decision shows on a post: a hidden row (a list
// filter the surface did not apply), a body gate (`ContentHider` upstream) and
// a media gate. A reveal is keyed by the causes it was given
// (`ModerationRevealState`), so a different set of causes is concealed again
// even when the hosting view is reused for another post. The body and media
// gates also record it for their post (`\.moderationRevealSubject`) in
// `ModerationRevealStore`, so it survives cell reuse and re-appearance.

// MARK: - Hidden row

/// Replaces a post that `contentList` filters on a surface that does not drop
/// rows (profile tabs, likes, bookmarks, thread replies, notifications). The
/// headline names who hides it: the account's adult-content setting, the
/// moderators, or the user's own label setting.
struct ModerationHiddenPostRow: View {
  let presentation: PostModerationPresentation
  let onReveal: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(alignment: .center, spacing: Space.md) {
      Image(systemName: "eye.slash")
        .catbirdSymbol(.compact)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(ModerationGateText.hiddenRowHeadline(for: presentation))
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
        Text(ModerationGateText.hiddenRowDetail(for: presentation))
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
      }
      Spacer(minLength: 0)
      if presentation.hiddenRowAllowsReveal {
        Button("Show", action: onReveal)
          .buttonStyle(.catbird(.quiet, size: .sm))
          .accessibilityHint("Shows the hidden post")
      }
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("moderation.hiddenRow")
  }
}

/// The bar above a hidden row's post once the viewer showed it. It keeps the
/// cause in view and offers Hide, so the reveal is reversible like the body
/// and media gates (upstream `PostHider` keeps its header after override).
struct ModerationRevealedPostBar: View {
  let presentation: PostModerationPresentation
  let onHide: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(alignment: .center, spacing: Space.sm) {
      Image(systemName: "eye")
        .catbirdSymbol(.compact)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)
      Text(ModerationGateText.hiddenRowDetail(for: presentation))
        .appFont(AppTextRole.subheadline.weight(.medium))
        .foregroundStyle(theme.text(.secondary))
        .lineLimit(1)
      Spacer(minLength: 0)
      Button("Hide", action: onHide)
        .buttonStyle(.catbird(.quiet, size: .sm))
        .accessibilityHint("Hides the post again")
    }
    .padding(.horizontal, Space.md)
    .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
    .catbirdCard(.embed, radius: .md)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("moderation.revealedRow")
  }
}

// MARK: - Body gate

/// One compact warning bar that conceals its content (post text and embed
/// together) until shown. Nothing inside is built while concealed.
struct ModerationContentGate<Content: View>: View {
  let ui: ModerationUI
  @ViewBuilder let content: () -> Content
  /// Show or Hide chosen in this view. `nil` until the viewer chooses, so the
  /// gate starts from `ModerationRevealStore`; setting it re-renders the gate.
  @State private var localReveal: ModerationRevealState?
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.postID) private var postID
  @Environment(\.moderationRevealSubject) private var revealSubject
  @Environment(\.invalidateFeedRowHeight) private var invalidateFeedRowHeight
  @Environment(\.embedCornerRadius) private var embedCornerRadius

  /// The post `ModerationRevealStore` records this gate's reveal under.
  private var storeSubject: String { revealSubject.isEmpty ? postID : revealSubject }

  private var revealed: Bool {
    if storeSubject.isEmpty {
      return localReveal?.isRevealed(ui) ?? false
    }
    return ModerationRevealStore.shared.isRevealed(
      ui, gate: .body, subject: storeSubject, accountDID: appState.userDID)
  }

  var body: some View {
    Group {
      if ui.blur {
        VStack(alignment: .leading, spacing: Space.sm) {
          gateBar
          if revealed {
            content()
              .postRevealFade(isEnabled: true)
          }
        }
      } else {
        content()
      }
    }
    .onChange(of: storeSubject) { _, _ in
      localReveal = nil
    }
  }

  private var gateBar: some View {
    HStack(alignment: .center, spacing: Space.sm) {
      Image(systemName: ui.noOverride ? "lock.fill" : (revealed ? "eye" : "eye.slash"))
        .catbirdSymbol(.compact)
        .foregroundStyle(ui.noOverride ? theme.semantic(.warning) : theme.text(.secondary))
        .accessibilityHidden(true)
      Text(ModerationPresentation.title(for: ui))
        .appFont(AppTextRole.subheadline.weight(.medium))
        .foregroundStyle(ui.noOverride ? theme.text(.primary) : theme.text(.secondary))
        .lineLimit(1)
      Spacer(minLength: 0)
      if ui.noOverride {
        Text(ModerationGateText.lockedLabel(for: ui))
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHint(ModerationGateText.explanation(for: ui))
      } else {
        Button(revealed ? "Hide" : "Show") {
          setRevealed(!revealed)
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
        .accessibilityHint(revealed ? "Hides the content" : "Shows the content")
        .accessibilityIdentifier("moderation.contentGate.toggle")
      }
    }
    .padding(.horizontal, Space.md)
    .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
    .catbirdCard(ui.noOverride ? .notice(.warning) : .embed, radius: embedCornerRadius)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("moderation.contentGate")
  }

  private func setRevealed(_ isRevealed: Bool) {
    withoutRevealAnimation {
      if storeSubject.isEmpty {
        localReveal = ModerationRevealState(revealing: isRevealed ? ui : nil)
      } else {
        localReveal = nil
        ModerationRevealStore.shared.setRevealed(
          isRevealed, ui: ui, gate: .body, subject: storeSubject, accountDID: appState.userDID)
      }
    }
    invalidateFeedRowHeight?()
  }
}

// MARK: - Media gate

/// Conceals images, galleries, video and link cards behind a frosted scrim cover.
/// The media view is not built while concealed, so nothing loads or plays. Overridable
/// cards support both press-and-hold peek and accessible tap Show / Hide controls.
struct ModerationMediaGate<Content: View>: View {
  enum Style {
    /// A cover the size of a media block.
    case card
    /// A single-line bar, for thumbnails in dense lists.
    case compact
  }

  let ui: ModerationUI
  var style: Style = .card
  /// Opt in when the media's display ratio is known without building it.
  var reservedAspectRatio: CGFloat? = nil
  @ViewBuilder let content: () -> Content
  /// Show or Hide chosen in this view. `nil` until the viewer chooses, so the
  /// gate starts from `ModerationRevealStore`; setting it re-renders the gate.
  @State private var localReveal: ModerationRevealState?
  @State private var isPeeking: Bool = false
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
  @Environment(\.postID) private var postID
  @Environment(\.moderationRevealSubject) private var revealSubject
  @Environment(\.invalidateFeedRowHeight) private var invalidateFeedRowHeight
  @Environment(\.embedCornerRadius) private var embedCornerRadius

  /// The post `ModerationRevealStore` records this gate's reveal under.
  private var storeSubject: String { revealSubject.isEmpty ? postID : revealSubject }

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var allowsHoldToPeek: Bool {
    !ui.noOverride && !voiceOverEnabled && !effectiveReduceMotion
  }

  private var revealed: Bool {
    if storeSubject.isEmpty {
      return localReveal?.isRevealed(ui) ?? false
    }
    return ModerationRevealStore.shared.isRevealed(
      ui, gate: .media, subject: storeSubject, accountDID: appState.userDID)
  }

  var body: some View {
    Group {
      if !ui.blur {
        content()
      } else if case .card = style, let ratio = reservedAspectRatio, ratio.isFinite, ratio > 0 {
        // Keep the larger of the image and the warning's intrinsic height on
        // both sides of Show/Hide. Only lightweight warning UI is measured while
        // concealed; the media closure is still built exclusively after Show or Peek.
        ZStack {
          Color.clear.aspectRatio(ratio, contentMode: .fit)
          cover
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .overlay(alignment: .top) {
          gatedContent.frame(maxHeight: revealed ? nil : .infinity)
        }
      } else {
        gatedContent
      }
    }
    .onChange(of: storeSubject) { _, _ in
      localReveal = nil
      isPeeking = false
    }
    .onDisappear {
      isPeeking = false
    }
  }

  @ViewBuilder
  private var gatedContent: some View {
    ZStack {
      if revealed || isPeeking {
        content()
          .overlay(alignment: .topTrailing) {
            if revealed {
              hideControl
            }
          }
          .overlay(alignment: .topLeading) {
            if isPeeking && !revealed {
              peekingIndicator
            }
          }
          .postRevealFade(isEnabled: revealed)
      }
      if !revealed {
        cover
          .opacity(isPeeking ? 0 : 1)
      }
    }
  }

  private var title: String { ModerationPresentation.title(for: ui) }
  private var explanation: String { ModerationGateText.explanation(for: ui) }

  @ViewBuilder
  private var cover: some View {
    switch style {
    case .card:
      cardCover
    case .compact:
      compactCover
    }
  }

  @ViewBuilder
  private var cardCover: some View {
    if ui.noOverride {
      VStack(spacing: Space.sm) {
        Image(systemName: "lock.fill")
          .catbirdSymbol(.prominent)
          .foregroundStyle(theme.semantic(.warning))
          .accessibilityHidden(true)
        Text(title)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .multilineTextAlignment(.center)
        Text(explanation)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(Space.lg)
      .frame(maxWidth: .infinity, minHeight: 160)
      .catbirdCard(.notice(.warning), radius: embedCornerRadius)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("moderation.mediaGate")
    } else {
      // The text is the sized content, so the cover is at least the height of
      // a media block and grows with Dynamic Type instead of clipping.
      VStack(spacing: Space.sm) {
        Image(systemName: "eye.slash.fill")
          .catbirdSymbol(.toolbar)
          .foregroundStyle(CatbirdScrim.inkSecondary)
          .accessibilityHidden(true)
        Text(title)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(CatbirdScrim.inkPrimary)
          .multilineTextAlignment(.center)
        Text(explanation)
          .appFont(AppTextRole.caption)
          .foregroundStyle(CatbirdScrim.inkSecondary)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: Space.sm) {
          Button("Show", action: show)
            .buttonStyle(.catbird(.glass, size: .sm))
            .accessibilityIdentifier("moderation.mediaGate.show")

          if allowsHoldToPeek {
            holdToPeekControl
          }
        }
        .padding(.top, Space.xs)
      }
      .padding(Space.lg)
      .frame(maxWidth: .infinity, minHeight: 160)
      .background {
        ZStack {
          CatbirdScrim.statusBackdrop
          CatbirdScrim.bottomGradient
        }
      }
      .catbirdCard(.embed, radius: embedCornerRadius)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("moderation.mediaGate")
    }
  }

  private var holdToPeekControl: some View {
    Label("Hold to Peek", systemImage: "hand.tap")
      .appFont(AppTextRole.footnote.weight(.semibold))
      .foregroundStyle(CatbirdScrim.inkPrimary)
      .padding(.horizontal, Space.md)
      .frame(minHeight: ControlHeight.minHitTarget)
      .background(CatbirdScrim.captionBackdrop, in: Radius.capsule)
      .contentShape(Rectangle())
      .onLongPressGesture(
        minimumDuration: 0.25,
        maximumDistance: 12,
        perform: {},
        onPressingChanged: { pressing in
          Motion.withAnimation(MotionIntent.instant, reduceMotion: effectiveReduceMotion) {
            isPeeking = pressing
          }
        }
      )
      .accessibilityHidden(true)
  }

  private var peekingIndicator: some View {
    Label("Peeking", systemImage: "eye")
      .appFont(AppTextRole.caption2.weight(.semibold))
      .foregroundStyle(CatbirdScrim.inkPrimary)
      .padding(.horizontal, Space.sm)
      .padding(.vertical, Space.xs)
      .background(CatbirdScrim.captionBackdrop, in: Radius.capsule)
      .padding(Space.sm)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private var compactCover: some View {
    HStack(alignment: .center, spacing: Space.sm) {
      Image(systemName: ui.noOverride ? "lock.fill" : "eye.slash")
        .catbirdSymbol(.compact)
        .foregroundStyle(ui.noOverride ? theme.semantic(.warning) : theme.text(.secondary))
        .accessibilityHidden(true)
      Text(title)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(ui.noOverride ? theme.text(.primary) : theme.text(.secondary))
        .lineLimit(1)
      Spacer(minLength: 0)
      if ui.noOverride {
        Text(ModerationGateText.lockedLabel(for: ui))
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHint(explanation)
      } else {
        Button("Show", action: show)
          .buttonStyle(.catbird(.quiet, size: .sm))
          .accessibilityIdentifier("moderation.mediaGate.show")
      }
    }
    .padding(.horizontal, Space.md)
    .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
    .catbirdCard(ui.noOverride ? .notice(.warning) : .embed, radius: .sm)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("moderation.mediaGate")
  }

  private var hideControl: some View {
    Button {
      setRevealed(false)
    } label: {
      Label("Hide", systemImage: "eye.slash")
    }
    .buttonStyle(.catbird(.glass, size: .sm))
    .padding(Space.sm)
    .accessibilityHint("Hides the media again")
    .accessibilityIdentifier("moderation.mediaGate.hide")
  }

  private func show() {
    isPeeking = false
    setRevealed(true)
  }

  private func setRevealed(_ isRevealed: Bool) {
    withoutRevealAnimation {
      if storeSubject.isEmpty {
        localReveal = ModerationRevealState(revealing: isRevealed ? ui : nil)
      } else {
        localReveal = nil
        ModerationRevealStore.shared.setRevealed(
          isRevealed, ui: ui, gate: .media, subject: storeSubject, accountDID: appState.userDID)
      }
    }
    invalidateFeedRowHeight?()
  }
}

// MARK: - Reveal subject

extension EnvironmentValues {
  /// The AT URI of the post whose moderation a gate shows, set where a post is
  /// rendered: `PostView`, the thread anchor and a quote card. Body and media
  /// gates record Show and Hide for it in `ModerationRevealStore`, so a reveal
  /// survives cell reuse and applies wherever the same post appears again.
  /// When it is empty a gate uses `\.postID`, and keeps its reveal in view
  /// state only when that is empty too.
  @Entry var moderationRevealSubject = ""
}

// MARK: - Reveal helpers

private extension ModerationRevealState {
  /// Revealed for `ui`'s causes, or concealed when `ui` is `nil`.
  init(revealing ui: ModerationUI?) {
    self.init()
    if let ui { show(ui) }
  }
}

/// Applies an in-row Show or Hide without SwiftUI, UIKit, or CoreAnimation
/// geometry animation so self-sizing cells step cleanly in one frame.
@MainActor
func withoutRevealAnimation(_ change: () -> Void) {
  var transaction = Transaction(animation: nil)
  transaction.disablesAnimations = true
  #if os(iOS)
  CATransaction.begin()
  CATransaction.setDisableActions(true)
  defer { CATransaction.commit() }
  UIView.performWithoutAnimation {
    withTransaction(transaction, change)
  }
  #else
  withTransaction(transaction, change)
  #endif
}

// MARK: - Shared copy

enum ModerationGateText {
  static var adultContentOffExplanation: String {
    String(
      localized: "Adult content is turned off for this account. You can change this at bsky.app.",
      comment: "Explanation shown when media or a post cannot be revealed because adult content is disabled"
    )
  }
  static var moderatorsExplanation: String {
    String(
      localized: "This content was hidden by the moderators.",
      comment: "Explanation shown when media or a post was hidden by the moderation service and cannot be overridden"
    )
  }

  /// The highest-priority blur cause, which a cover or a locked bar names.
  static func primaryCause(of ui: ModerationUI) -> ModerationCause? {
    ui.blurs.min { $0.priority < $1.priority }
  }

  /// Why media is covered and, when it cannot be shown, why not: adult content
  /// turned off (changeable at bsky.app) or a label from the moderators.
  static func explanation(for ui: ModerationUI) -> String {
    guard let cause = primaryCause(of: ui) else { return "" }
    if ui.noOverride {
      return cause.isAdultContentDisabled ? adultContentOffExplanation : moderatorsExplanation
    }
    return ModerationPresentation.description(for: cause.definition)
  }

  /// The short label a locked bar shows in place of Show: who locked it.
  static func lockedLabel(for ui: ModerationUI) -> String {
    primaryCause(of: ui)?.isAdultContentDisabled == true
      ? String(localized: "Adult content off", comment: "Short badge shown on a locked moderation gate when adult content is disabled")
      : String(localized: "Hidden by moderators", comment: "Short badge shown on a locked moderation gate when hidden by moderators")
  }

  /// The hidden row's headline, naming who hides the post.
  static func hiddenRowHeadline(for presentation: PostModerationPresentation) -> String {
    switch presentation.hiddenRowReason {
    case .adultContentOff:
      return String(localized: "Post hidden while adult content is off", comment: "Headline on a hidden post row when adult content is disabled")
    case .moderators:
      return String(localized: "Post hidden by moderators", comment: "Headline on a hidden post row when hidden by moderators")
    case .userSetting:
      return String(localized: "Post hidden by your moderation settings", comment: "Headline on a hidden post row when hidden by the user's label preferences")
    }
  }

  /// The hidden row's second line: the cause, and where to change an
  /// adult-content lock.
  static func hiddenRowDetail(for presentation: PostModerationPresentation) -> String {
    let title = presentation.hiddenRowCause.map { ModerationPresentation.title(for: $0) }
      ?? ModerationPresentation.fallbackTitle
    switch presentation.hiddenRowReason {
    case .adultContentOff:
      return String(
        localized: "\(title) · Change this at bsky.app",
        comment: "Subheadline on a hidden adult-content post row — variable is the moderation label title."
      )
    case .moderators, .userSetting:
      return title
    }
  }
}

// MARK: - Avatar placeholder

/// The neutral avatar shown instead of a moderated avatar. The same artwork
/// `AsyncProfileImage` uses while an avatar loads, so no image is fetched.
struct ModeratedAvatarPlaceholder: View {
  let size: CGFloat

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Circle()
      .fill(theme.surface(.elevated))
      .overlay {
        Image(systemName: "person.crop.circle.fill")
          .resizable()
          .scaledToFill()
          .foregroundStyle(theme.text(.tertiary))
          .padding(size * 0.08)
      }
      .frame(width: size, height: size)
      .clipShape(Circle())
      .accessibilityHidden(true)
  }
}
