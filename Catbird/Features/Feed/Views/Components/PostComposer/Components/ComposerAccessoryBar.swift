//
//  ComposerAccessoryBar.swift
//  Catbird
//

import SwiftUI

struct ComposerBarActions {
  let onPhotos: () -> Void
  let onTakePhoto: (() -> Void)?
  let onRecordVideo: (() -> Void)?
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

  init(
    onPhotos: @escaping () -> Void,
    onTakePhoto: (() -> Void)? = nil,
    onRecordVideo: (() -> Void)? = nil,
    onVideo: @escaping () -> Void,
    onGif: @escaping () -> Void,
    onAudio: @escaping () -> Void,
    onLink: @escaping () -> Void,
    onThreadgate: @escaping () -> Void,
    onLanguage: @escaping () -> Void,
    onTags: @escaping () -> Void,
    onLabels: @escaping () -> Void,
    onAddToThread: @escaping () -> Void,
    onTightenDraft: (() -> Void)? = nil,
    onSplitIntoThread: (() -> Void)? = nil,
    onSummarizeLink: (() -> Void)? = nil
  ) {
    self.onPhotos = onPhotos
    self.onTakePhoto = onTakePhoto
    self.onRecordVideo = onRecordVideo
    self.onVideo = onVideo
    self.onGif = onGif
    self.onAudio = onAudio
    self.onLink = onLink
    self.onThreadgate = onThreadgate
    self.onLanguage = onLanguage
    self.onTags = onTags
    self.onLabels = onLabels
    self.onAddToThread = onAddToThread
    self.onTightenDraft = onTightenDraft
    self.onSplitIntoThread = onSplitIntoThread
    self.onSummarizeLink = onSummarizeLink
  }
}

struct ComposerAccessoryBar: View {
  @Binding var isPlusMenuOpen: Bool
  let characterCount: Int
  let allowTenor: Bool
  var isAddToThreadDisabled: Bool = false
  var arePhotosDisabled: Bool = false
  var isPublicMediaDisabled: Bool = false
  var showsThreadgate: Bool = true
  var isThreadMode: Bool = false
  var isReply: Bool = false
  var photosDisabledReason: String? = nil
  var videoDisabledReason: String? = nil
  var gifDisabledReason: String? = nil
  var audioDisabledReason: String? = nil
  var takePhotoDisabledReason: String? = nil
  var recordVideoDisabledReason: String? = nil
  let threadgateValue: String
  let languageValue: String
  let actions: ComposerBarActions
  @Namespace private var glassNamespace
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdTheme) private var theme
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

  private var interactionSettingsLabel: LocalizedStringResource {
    isReply
      ? LocalizedStringResource("Quote Settings", comment: "Composer menu row label for editing quote settings on a reply")
      : LocalizedStringResource("Reply & Quote Settings", comment: "Composer menu row label for editing reply and quote interaction settings")
  }

  private var isVideoDisabled: Bool {
    isPublicMediaDisabled || videoDisabledReason != nil
  }

  private var isGifDisabled: Bool {
    isPublicMediaDisabled || gifDisabledReason != nil
  }

  private var isAudioDisabled: Bool {
    isPublicMediaDisabled || audioDisabledReason != nil
  }

  private var isTakePhotoDisabled: Bool {
    arePhotosDisabled || takePhotoDisabledReason != nil
  }

  private var isRecordVideoDisabled: Bool {
    isVideoDisabled || recordVideoDisabledReason != nil
  }

  private var plusMenu: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        menuRow(
          "Photos",
          systemImage: "photo",
          subtitle: photosDisabledReason,
          action: actions.onPhotos
        )
        .disabled(arePhotosDisabled || photosDisabledReason != nil)

        if let onTakePhoto = actions.onTakePhoto {
          menuRow(
            "Take Photo",
            systemImage: "camera",
            subtitle: takePhotoDisabledReason ?? photosDisabledReason,
            action: onTakePhoto
          )
          .disabled(isTakePhotoDisabled)
        }

        if let onRecordVideo = actions.onRecordVideo {
          menuRow(
            "Record Video",
            systemImage: "video.badge.plus",
            subtitle: recordVideoDisabledReason ?? videoDisabledReason,
            action: onRecordVideo
          )
          .disabled(isRecordVideoDisabled)
        }

        menuRow(
          "Video",
          systemImage: "video",
          subtitle: videoDisabledReason,
          action: actions.onVideo
        )
        .disabled(isVideoDisabled)

        if allowTenor {
          menuRow(
            "GIF",
            systemImage: "play.rectangle",
            subtitle: gifDisabledReason,
            action: actions.onGif
          )
          .disabled(isGifDisabled)
        }

        menuRow(
          "Audio",
          systemImage: "mic",
          subtitle: audioDisabledReason,
          action: actions.onAudio
        )
        .disabled(isAudioDisabled)

        menuRow("Link", systemImage: "link", action: actions.onLink)

        CatbirdHairline()
          .padding(.horizontal, Space.lg)
          .padding(.vertical, Space.xs)

        if isThreadMode {
          menuSectionHeader("This Post")
        }
        menuRow("Language", systemImage: "globe", value: languageValue, action: actions.onLanguage)
        menuRow("Hashtags", systemImage: "number", action: actions.onTags)

        if isThreadMode {
          CatbirdHairline()
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.xs)
          menuSectionHeader("Thread Settings")
        }

        if showsThreadgate {
          menuRow(
            interactionSettingsLabel,
            systemImage: "bubble.left.and.bubble.right",
            value: threadgateValue,
            action: actions.onThreadgate
          )
        }
        menuRow(
          "Content Label",
          systemImage: "exclamationmark.triangle",
          action: actions.onLabels
        )

        if actions.hasWritingTools {
          CatbirdHairline()
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.xs)

          HStack(spacing: Space.xs) {
            Image(systemName: "sparkles")
              .appFont(AppTextRole.caption)
              .accessibilityHidden(true)
            Text("Writing Tools", comment: "Section header for Ask Catbird Writing Tools inside composer plus menu.")
              .appFont(AppTextRole.caption.weight(.semibold))
          }
          .foregroundStyle(theme.text(.secondary))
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
      .padding(.vertical, Space.sm)
    }
    .scrollIndicators(.hidden)
    .frame(minWidth: 264, maxHeight: 440, alignment: .leading)
    .fixedSize(horizontal: true, vertical: false)
    .accessibilityFocused($menuFocused)
    .accessibilityAction(.escape) { setMenu(false) }
  }

  private func menuSectionHeader(_ title: LocalizedStringResource) -> some View {
    Text(title)
      .appFont(AppTextRole.caption.weight(.semibold))
      .foregroundStyle(theme.text(.tertiary))
      .padding(.horizontal, Space.lg)
      .padding(.top, Space.xs)
      .padding(.bottom, Space.hairline)
  }

  @ViewBuilder
  private var attachmentMenuItems: some View {
    Button(action: actions.onPhotos) {
      Label("Photos", systemImage: "photo")
      if let reason = photosDisabledReason { Text(reason) }
    }
    .disabled(arePhotosDisabled || photosDisabledReason != nil)

    if let onTakePhoto = actions.onTakePhoto {
      Button(action: onTakePhoto) {
        Label("Take Photo", systemImage: "camera")
        if let reason = takePhotoDisabledReason ?? photosDisabledReason { Text(reason) }
      }
      .disabled(isTakePhotoDisabled)
    }

    if let onRecordVideo = actions.onRecordVideo {
      Button(action: onRecordVideo) {
        Label("Record Video", systemImage: "video.badge.plus")
        if let reason = recordVideoDisabledReason ?? videoDisabledReason { Text(reason) }
      }
      .disabled(isRecordVideoDisabled)
    }

    Button(action: actions.onVideo) {
      Label("Video", systemImage: "video")
      if let reason = videoDisabledReason { Text(reason) }
    }
    .disabled(isVideoDisabled)

    if allowTenor {
      Button(action: actions.onGif) {
        Label("GIF", systemImage: "play.rectangle")
        if let reason = gifDisabledReason { Text(reason) }
      }
      .disabled(isGifDisabled)
    }

    Button(action: actions.onAudio) {
      Label("Audio", systemImage: "mic")
      if let reason = audioDisabledReason { Text(reason) }
    }
    .disabled(isAudioDisabled)

    Button(action: actions.onLink) { Label("Link", systemImage: "link") }
  }

  @ViewBuilder
  private var settingsMenuItems: some View {
    if isThreadMode {
      Section("This Post") {
        Button(action: actions.onLanguage) {
          Label("Language", systemImage: "globe")
          Text(languageValue)
        }
        Button(action: actions.onTags) { Label("Hashtags", systemImage: "number") }
      }
      Section("Thread Settings") {
        if showsThreadgate {
          Button(action: actions.onThreadgate) {
            Label(interactionSettingsLabel, systemImage: "bubble.left.and.bubble.right")
            Text(threadgateValue)
          }
        }
        Button(action: actions.onLabels) {
          Label("Content Label", systemImage: "exclamationmark.triangle")
        }
      }
    } else {
      if showsThreadgate {
        Button(action: actions.onThreadgate) {
          Label(interactionSettingsLabel, systemImage: "bubble.left.and.bubble.right")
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
    subtitle: String? = nil,
    action: @escaping () -> Void
  ) -> some View {
    let resolvedTitle = String(localized: title)
    return Button {
      setMenu(false)
      action()
    } label: {
      HStack(spacing: Space.md) {
        Image(systemName: systemImage)
          .appFont(AppTextRole.body)
          .foregroundStyle(subtitle == nil ? theme.accentChrome : theme.text(.disabled))
          .frame(width: 26)
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(title)
            .appFont(AppTextRole.body)
            .foregroundStyle(subtitle == nil ? theme.text(.primary) : theme.text(.secondary))
          if let subtitle {
            Text(subtitle)
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.tertiary))
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        Spacer(minLength: Space.md)
        if let value {
          Text(value)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.md)
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      subtitle.map {
        Text("\(resolvedTitle), unavailable: \($0)", comment: "Accessibility label for disabled composer row; first variable is control name, second is reason")
      } ?? value.map {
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
