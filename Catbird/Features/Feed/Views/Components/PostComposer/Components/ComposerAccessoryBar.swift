//
//  ComposerAccessoryBar.swift
//  Catbird
//

import SwiftUI

struct ComposerBarActions {
  let onPhotos: () -> Void
  let onTakePhoto: (() -> Void)?
  let onRecordVideo: (() -> Void)?
  /// Opens the camera for the keyboard menu's single Camera row, in the mode the row
  /// worked out from what can be attached right now.
  let onCamera: ((CameraCaptureMode) -> Void)?
  let onVideo: () -> Void
  let onGif: () -> Void
  let onBluemoji: (() -> Void)?
  let onAudio: () -> Void
  let onLink: () -> Void
  let onThreadgate: () -> Void
  let onLanguage: () -> Void
  let onTags: () -> Void
  let onLabels: () -> Void
  let onAddToThread: () -> Void
  var onPoll: (() -> Void)?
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
    onCamera: ((CameraCaptureMode) -> Void)? = nil,
    onVideo: @escaping () -> Void,
    onGif: @escaping () -> Void,
    onBluemoji: (() -> Void)? = nil,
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
    self.onCamera = onCamera
    self.onVideo = onVideo
    self.onGif = onGif
    self.onBluemoji = onBluemoji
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
  let characterCount: Int
  let allowTenor: Bool
  var isAddToThreadDisabled: Bool = false
  var arePhotosDisabled: Bool = false
  var isPublicMediaDisabled: Bool = false
  var showsThreadgate: Bool = true
  var isThreadMode: Bool = false
  var isReply: Bool = false
  var isCompact: Bool = false
  var photosDisabledReason: String? = nil
  var videoDisabledReason: String? = nil
  var gifDisabledReason: String? = nil
  var audioDisabledReason: String? = nil
  var takePhotoDisabledReason: String? = nil
  var recordVideoDisabledReason: String? = nil
  let threadgateValue: String
  let languageValue: String
  let actions: ComposerBarActions

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private var iconButtonSize: CatbirdButtonSize {
    (isCompact || dynamicTypeSize.isAccessibilitySize) ? .sm : .md
  }

  var body: some View {
    ComposerGlassBarContainer {
      HStack(spacing: Space.sm) {
        leadingControls

        if !isCompact {
          Spacer(minLength: Space.xs)
        }

        trailingControls
          .catbirdGlass(.regular, in: Radius.capsule, interactive: true)
          .layoutPriority(1)
      }
    }
  }

  @ViewBuilder
  private var leadingControls: some View {
    #if os(iOS)
    ComposerKeyboardMenuButton(sections: keyboardMenuSections)
    #else
    quickMediaCapsule
    #endif
  }

  private var quickMediaCapsule: some View {
    ViewThatFits(in: .horizontal) {
      quickMediaRow
      ScrollView(.horizontal, showsIndicators: false) {
        quickMediaRow
      }
    }
    .catbirdGlass(.regular, in: Radius.capsule, interactive: true)
  }

  private var quickMediaRow: some View {
    HStack(spacing: isCompact ? .zero : Space.hairline) {
      CatbirdIconButton(
        systemImage: "photo",
        label: Text("Photos", comment: "Quick action button to attach photos in post composer"),
        kind: .quiet,
        size: iconButtonSize,
        action: actions.onPhotos
      )
      .disabled(isPhotosDisabled)
      .accessibilityHint(photosDisabledReason ?? "")
      .help(photosDisabledReason ?? String(localized: "Photos", comment: "Tooltip for Photos quick button in post composer"))
      .accessibilityIdentifier("composer-quick-photos")

      CatbirdIconButton(
        systemImage: "video",
        label: Text("Video", comment: "Quick action button to attach a video in post composer"),
        kind: .quiet,
        size: iconButtonSize,
        action: actions.onVideo
      )
      .disabled(isVideoDisabled)
      .accessibilityHint(videoDisabledReason ?? "")
      .help(videoDisabledReason ?? String(localized: "Video", comment: "Tooltip for Video quick button in post composer"))
      .accessibilityIdentifier("composer-quick-video")

      if allowTenor {
        CatbirdIconButton(
          systemImage: "play.rectangle",
          label: Text("GIF", comment: "Quick action button to attach a GIF in post composer"),
          kind: .quiet,
          size: iconButtonSize,
          action: actions.onGif
        )
        .disabled(isGifDisabled)
        .accessibilityHint(gifDisabledReason ?? "")
        .help(gifDisabledReason ?? String(localized: "GIF", comment: "Tooltip for GIF quick button in post composer"))
        .accessibilityIdentifier("composer-quick-gif")
      }

      systemOverflowMenu
    }
    .padding(.horizontal, Space.xs)
    .padding(.vertical, Space.hairline)
  }

  private var systemOverflowMenu: some View {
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
      CatbirdIconCircleLabel(systemImage: "ellipsis", kind: .quiet, size: iconButtonSize)
    }
    .accessibilityLabel(
      Text(
        "More Attachments and Post Settings",
        comment: "Accessibility label to open composer overflow menu for secondary attachments and post settings"
      )
    )
    .accessibilityIdentifier("composer-attachments-menu")
  }

  private var trailingControls: some View {
    HStack(spacing: Space.sm) {
      Button {
        guard !isAddToThreadDisabled else { return }
        actions.onAddToThread()
      } label: {
        Image(systemName: "plus.circle")
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(isAddToThreadDisabled ? theme.text(.disabled) : theme.text(.primary))
          .padding(.trailing, Space.hairline)
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(isAddToThreadDisabled)
      .accessibilityLabel("Add Post to Thread")
      .accessibilityIdentifier("composer-add-thread-post")

      CharacterLimitIndicatorWrapper(currentCount: characterCount)
    }
    .padding(.leading, Space.xs)
    .padding(.trailing, Space.md)
    .padding(.vertical, Space.hairline)
  }

  private var interactionSettingsLabel: LocalizedStringResource {
    isReply
      ? LocalizedStringResource("Quote Settings", comment: "Composer menu row label for editing quote settings on a reply")
      : LocalizedStringResource("Reply & Quote Settings", comment: "Composer menu row label for editing reply and quote interaction settings")
  }

  private var isPhotosDisabled: Bool {
    arePhotosDisabled || photosDisabledReason != nil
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

  /// What the keyboard menu's Camera row opens: the camera with its photo and video
  /// switch when both can be attached, one of them when only that one can, nothing when
  /// neither can.
  private var cameraRowMode: CameraCaptureMode? {
    switch (isTakePhotoDisabled, isRecordVideoDisabled) {
    case (false, false): .photoOrVideo
    case (false, true): .photo
    case (true, false): .video
    case (true, true): nil
    }
  }

  private var cameraRowDetail: String? {
    switch cameraRowMode {
    case .photoOrVideo:
      nil
    case .photo:
      String(localized: "Photo only", comment: "Composer menu detail when the camera can take a photo but not record a video for this post")
    case .video:
      String(localized: "Video only", comment: "Composer menu detail when the camera can record a video but not take a photo for this post")
    case nil:
      takePhotoDisabledReason ?? photosDisabledReason ?? recordVideoDisabledReason ?? videoDisabledReason
    }
  }

  @ViewBuilder
  private var attachmentMenuItems: some View {
    if let onBluemoji = actions.onBluemoji {
      Button(action: onBluemoji) { Label("Bluemoji & Stickers", systemImage: "face.smiling") }
        .accessibilityIdentifier("composer-bluemoji")
    }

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

    Button(action: actions.onAudio) {
      Label("Audio", systemImage: "mic")
      if let reason = audioDisabledReason { Text(reason) }
    }
    .disabled(isAudioDisabled)

    Button(action: actions.onLink) { Label("Link", systemImage: "link") }

    if let onPoll = actions.onPoll {
      Button(action: onPoll) { Label("Poll draft", systemImage: "chart.bar") }
        .accessibilityIdentifier("composer-poll-menu")
    }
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

  /// The same rows as the system menu, top to bottom as they appear above the keyboard,
  /// so Photos sits nearest the paperclip button.
  private var keyboardMenuSections: [KeyboardMenuSection] {
    var sections: [KeyboardMenuSection] = []

    var writingTools: [KeyboardMenuEntry] = []
    if let onTightenDraft = actions.onTightenDraft {
      writingTools.append(
        KeyboardMenuEntry(
          id: "tighten",
          title: "Tighten to fit",
          systemImage: "arrow.down.right.and.arrow.up.left",
          hue: .slate,
          action: onTightenDraft
        )
      )
    }
    if let onSplitIntoThread = actions.onSplitIntoThread {
      writingTools.append(
        KeyboardMenuEntry(
          id: "split",
          title: "Split into thread",
          systemImage: "text.line.first.and.arrowtriangle.forward",
          hue: .thistle,
          action: onSplitIntoThread
        )
      )
    }
    if let onSummarizeLink = actions.onSummarizeLink {
      writingTools.append(
        KeyboardMenuEntry(
          id: "summarize-link",
          title: "Summarize attached link",
          systemImage: "doc.text.magnifyingglass",
          hue: .pond,
          action: onSummarizeLink
        )
      )
    }
    if !writingTools.isEmpty {
      sections.append(KeyboardMenuSection(id: "writing-tools", title: "Writing Tools", entries: writingTools))
    }

    let threadgate: KeyboardMenuEntry? = showsThreadgate
      ? KeyboardMenuEntry(
        id: "threadgate",
        title: interactionSettingsLabel,
        systemImage: "bubble.left.and.bubble.right",
        hue: .goldenrod,
        detail: threadgateValue,
        action: actions.onThreadgate
      )
      : nil
    let language = KeyboardMenuEntry(
      id: "language",
      title: "Language",
      systemImage: "globe",
      hue: .pond,
      detail: languageValue,
      action: actions.onLanguage
    )
    let hashtags = KeyboardMenuEntry(
      id: "hashtags", title: "Hashtags", systemImage: "number", hue: .sky, action: actions.onTags)
    let labels = KeyboardMenuEntry(
      id: "labels",
      title: "Content Label",
      systemImage: "exclamationmark.triangle",
      hue: .laurel,
      action: actions.onLabels
    )

    if isThreadMode {
      sections.append(
        KeyboardMenuSection(id: "thread-settings", title: "Thread Settings", entries: [threadgate, labels].compactMap { $0 })
      )
      sections.append(KeyboardMenuSection(id: "this-post", title: "This Post", entries: [language, hashtags]))
    } else {
      sections.append(
        KeyboardMenuSection(id: "settings", entries: [threadgate, language, hashtags, labels].compactMap { $0 })
      )
    }

    var attachments: [KeyboardMenuEntry] = [
      KeyboardMenuEntry(id: "link", title: "Link", systemImage: "link", hue: .pond, action: actions.onLink),
      KeyboardMenuEntry(
        id: "audio",
        title: "Audio",
        systemImage: "mic",
        hue: .rosehip,
        detail: audioDisabledReason,
        isDisabled: isAudioDisabled,
        action: actions.onAudio
      )
    ]
    if let onPoll = actions.onPoll {
      attachments.append(
        KeyboardMenuEntry(
          id: "poll",
          title: "Poll draft",
          systemImage: "chart.bar",
          hue: .laurel,
          detail: String(localized: "Save on this device"),
          action: onPoll
        )
      )
    }
    if let onBluemoji = actions.onBluemoji {
      attachments.append(
        KeyboardMenuEntry(
          id: "bluemoji", title: "Bluemoji & Stickers", systemImage: "face.smiling",
          hue: .mulberry, action: onBluemoji)
      )
    }
    if allowTenor {
      attachments.append(
        KeyboardMenuEntry(
          id: "gif",
          title: "GIF",
          systemImage: "play.rectangle",
          hue: .goldenrod,
          detail: gifDisabledReason,
          isDisabled: isGifDisabled,
          action: actions.onGif
        )
      )
    }
    attachments.append(
      KeyboardMenuEntry(
        id: "video",
        title: "Video",
        systemImage: "video",
        hue: .mulberry,
        detail: videoDisabledReason,
        isDisabled: isVideoDisabled,
        action: actions.onVideo
      )
    )
    if let onCamera = actions.onCamera {
      let mode = cameraRowMode
      attachments.append(
        KeyboardMenuEntry(
          id: "camera",
          title: "Camera",
          systemImage: "camera",
          hue: .sky,
          detail: cameraRowDetail,
          isDisabled: mode == nil,
          action: { if let mode { onCamera(mode) } }
        )
      )
    }
    attachments.append(
      KeyboardMenuEntry(
        id: "photos",
        title: "Photos",
        systemImage: "photo",
        hue: .mulberry,
        detail: photosDisabledReason,
        isDisabled: arePhotosDisabled || photosDisabledReason != nil,
        action: actions.onPhotos
      )
    )
    sections.append(KeyboardMenuSection(id: "attachments", iconStyle: .filled, entries: attachments))

    return sections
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
}

private struct ComposerGlassBarContainer<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    #if os(iOS)
    if #available(iOS 26.0, *) {
      GlassEffectContainer(spacing: Space.sm) {
        content()
      }
    } else {
      content()
    }
    #else
    content()
    #endif
  }
}
