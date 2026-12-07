//
//  ComposerAccessoryBar.swift
//  Catbird
//

import SwiftUI

struct ComposerBarActions {
  let onPhotos: () -> Void
  let onVideo: () -> Void
  let onGif: () -> Void
  let onAudio: () -> Void
  let onLink: () -> Void
  let onThreadgate: () -> Void
  let onLanguage: () -> Void
  let onTags: () -> Void
  let onLabels: () -> Void
  let onAddToThread: () -> Void
  var onTightenDraft: (() -> Void)? = nil
  var onSplitIntoThread: (() -> Void)? = nil
  var onSummarizeLink: (() -> Void)? = nil

  var hasWritingTools: Bool {
    onTightenDraft != nil || onSplitIntoThread != nil || onSummarizeLink != nil
  }
}

struct ComposerAccessoryBar: View {
  @Binding var isPlusMenuOpen: Bool
  let characterCount: Int
  let allowTenor: Bool
  var isAddToThreadDisabled: Bool = false
  var arePhotosDisabled: Bool = false
  var isPublicMediaDisabled: Bool = false
  /// Reply settings only apply to the first post of a thread, so replies hide them.
  var showsThreadgate: Bool = true
  let threadgateValue: String
  let languageValue: String
  let actions: ComposerBarActions
  @Namespace private var glassNamespace
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AccessibilityFocusState private var menuFocused: Bool

  var body: some View {
    #if os(iOS)
    if #available(iOS 26.0, *) {
      glassBar
    } else {
      legacyBar
    }
    #else
    legacyBar
    #endif
  }

  #if os(iOS)
  @available(iOS 26.0, *)
  private var glassBar: some View {
    GlassEffectContainer(spacing: 8) {
      HStack {
        plusButton
          .padding(4)
          .glassEffect(.regular.interactive())
          .glassEffectID("plus", in: glassNamespace)

        Spacer()

        trailingControls
          .padding(.horizontal, 4)
          .glassEffect(.regular.interactive())
          .glassEffectID("controls", in: glassNamespace)
      }
      .overlay(alignment: .bottomLeading) {
        if isPlusMenuOpen {
          plusMenu
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .glassEffectID("plusMenu", in: glassNamespace)
            .glassEffectTransition(.matchedGeometry)
            .padding(.bottom, 56)
        }
      }
    }
  }
  #endif

  private var legacyBar: some View {
    HStack {
      Menu {
        attachmentMenuItems
        Divider()
        settingsMenuItems
        if actions.hasWritingTools {
          Divider()
          Menu("Writing Tools", systemImage: "sparkles") {
            writingToolsMenuItems
          }
        }
      } label: {
        CatbirdIconCircleLabel(systemImage: "paperclip", kind: .glass, size: .md)
      }
      .accessibilityLabel("Attachments and Post Settings")

      Spacer()

      trailingControls
        .catbirdGlass(.regular, in: Capsule(style: .continuous))
    }
  }

  private var plusButton: some View {
    Button(action: { setMenu(!isPlusMenuOpen) }) {
      Image(systemName: isPlusMenuOpen ? "xmark" : "paperclip")
        .font(.system(size: 20, weight: .semibold))
        .frame(width: 44, height: 44)
        .contentTransition(.symbolEffect(.replace))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(isPlusMenuOpen ? Text("Close Menu", comment: "Accessibility label to close composer attachments menu") : Text("Attachments and Post Settings", comment: "Accessibility label to open composer attachments and post settings menu"))
    .accessibilityValue(isPlusMenuOpen ? Text("Expanded", comment: "Accessibility state when menu is expanded") : Text("Collapsed", comment: "Accessibility state when menu is collapsed"))
  }

  private var trailingControls: some View {
    HStack(spacing: Space.sm) {
      Button {
        guard !isAddToThreadDisabled else { return }
        setMenu(false)
        actions.onAddToThread()
      } label: {
        Image(systemName: "plus.circle")
          .font(.system(size: 20, weight: .semibold))
          .padding(.trailing, Space.hairline)
          .frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(isAddToThreadDisabled)
      .opacity(isAddToThreadDisabled ? 0.3 : 1.0)
      .accessibilityLabel("Add Post to Thread")
      .accessibilityIdentifier("composer-add-thread-post")
      CharacterLimitIndicatorWrapper(currentCount: characterCount)
    }
    .padding(.leading, Space.xs)
    .padding(.trailing, Space.md)
    .padding(.vertical, 4)
  }

  private var plusMenu: some View {
    VStack(alignment: .leading, spacing: 0) {
      menuRow("Photos", systemImage: "photo", action: actions.onPhotos)
        .disabled(arePhotosDisabled)
      menuRow("Video", systemImage: "video", action: actions.onVideo)
        .disabled(isPublicMediaDisabled)
      if allowTenor {
        menuRow("GIF", systemImage: "play.rectangle", action: actions.onGif)
        .disabled(isPublicMediaDisabled)
      }
      menuRow("Audio", systemImage: "mic", action: actions.onAudio)
        .disabled(isPublicMediaDisabled)
      menuRow("Link", systemImage: "link", action: actions.onLink)

      Divider()
        .padding(.horizontal, 14)
        .padding(.vertical, 4)

      if showsThreadgate {
        menuRow(
          "Who Can Reply",
          systemImage: "bubble.left.and.bubble.right",
          value: threadgateValue,
          action: actions.onThreadgate
        )
      }
      menuRow("Language", systemImage: "globe", value: languageValue, action: actions.onLanguage)
      menuRow("Hashtags", systemImage: "number", action: actions.onTags)
      menuRow(
        "Content Label",
        systemImage: "exclamationmark.triangle",
        action: actions.onLabels
      )

      if actions.hasWritingTools {
        CatbirdHairline(extent: .fullWidth)
          .padding(.horizontal, Space.md)
          .padding(.vertical, Space.xs)

        HStack(spacing: Space.xs) {
          Image(systemName: "sparkles")
            .appFont(AppTextRole.caption)
            .accessibilityHidden(true)
          Text("Writing Tools", comment: "Section header for Ask Catbird Writing Tools inside composer plus menu.")
            .appFont(AppTextRole.caption.weight(.semibold))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, Space.lg)
        .padding(.top, Space.xs)
        .padding(.bottom, Space.hairline)

        if let onTightenDraft = actions.onTightenDraft {
          menuRow(
            "Tighten to fit",
            systemImage: "arrow.down.right.and.arrow.up.left",
            action: onTightenDraft
          )
        }
        if let onSplitIntoThread = actions.onSplitIntoThread {
          menuRow(
            "Split into thread",
            systemImage: "text.line.first.and.arrowtriangle.forward",
            action: onSplitIntoThread
          )
        }
        if let onSummarizeLink = actions.onSummarizeLink {
          menuRow(
            "Summarize attached link",
            systemImage: "doc.text.magnifyingglass",
            action: onSummarizeLink
          )
        }
      }
    }
    .padding(.vertical, 8)
    .frame(minWidth: 250, alignment: .leading)
    .fixedSize(horizontal: true, vertical: false)
    .accessibilityFocused($menuFocused)
    .accessibilityAction(.escape) { setMenu(false) }
  }

  @ViewBuilder
  private var attachmentMenuItems: some View {
    Button(action: actions.onPhotos) { Label("Photos", systemImage: "photo") }
      .disabled(arePhotosDisabled)
    Button(action: actions.onVideo) { Label("Video", systemImage: "video") }
        .disabled(isPublicMediaDisabled)
    if allowTenor {
      Button(action: actions.onGif) { Label("GIF", systemImage: "play.rectangle") }
        .disabled(isPublicMediaDisabled)
    }
    Button(action: actions.onAudio) { Label("Audio", systemImage: "mic") }
        .disabled(isPublicMediaDisabled)
    Button(action: actions.onLink) { Label("Link", systemImage: "link") }
  }

  @ViewBuilder
  private var settingsMenuItems: some View {
    if showsThreadgate {
      Button(action: actions.onThreadgate) {
        Label("Who Can Reply", systemImage: "bubble.left.and.bubble.right")
        Text(threadgateValue)
      }
    }
    Button(action: actions.onLanguage) {
      Label("Language", systemImage: "globe")
      Text(languageValue)
    }
    Button(action: actions.onTags) { Label("Hashtags", systemImage: "number") }
    Button(action: actions.onLabels) {
      Label("Content Label", systemImage: "exclamationmark.triangle")
    }
  }

  @ViewBuilder
  private var writingToolsMenuItems: some View {
    if let onTightenDraft = actions.onTightenDraft {
      Button(action: onTightenDraft) {
        Label("Tighten to fit", systemImage: "arrow.down.right.and.arrow.up.left")
      }
    }
    if let onSplitIntoThread = actions.onSplitIntoThread {
      Button(action: onSplitIntoThread) {
        Label("Split into thread", systemImage: "text.line.first.and.arrowtriangle.forward")
      }
    }
    if let onSummarizeLink = actions.onSummarizeLink {
      Button(action: onSummarizeLink) {
        Label("Summarize attached link", systemImage: "doc.text.magnifyingglass")
      }
    }
  }

  private func menuRow(
    _ title: LocalizedStringResource,
    systemImage: String,
    value: String? = nil,
    action: @escaping () -> Void
  ) -> some View {
    let resolvedTitle = String(localized: title)
    return Button {
      setMenu(false)
      action()
    } label: {
      HStack(spacing: 12) {
        Image(systemName: systemImage)
          .appFont(AppTextRole.body)
          .foregroundStyle(Color.accentColor)
          .frame(width: 26)
        Text(title)
          .appFont(AppTextRole.body)
          .foregroundStyle(.primary)
        Spacer(minLength: 12)
        if let value {
          Text(value)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 11)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      value.map {
        Text("\(resolvedTitle), currently \($0)", comment: "Accessibility label for composer setting row; first variable is setting name, second is current value")
      } ?? Text(title)
    )
  }

  static func menuAnimation(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.8)
  }

  private func setMenu(_ isOpen: Bool) {
    withAnimation(Self.menuAnimation(reduceMotion: reduceMotion)) {
      isPlusMenuOpen = isOpen
    }
    if isOpen {
      menuFocused = true
    }
  }
}
