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
    onCamera: ((CameraCaptureMode) -> Void)? = nil,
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
    self.onCamera = onCamera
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

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private var showsQuickMediaButtons: Bool {
    !dynamicTypeSize.isAccessibilitySize
  }

  private var isPhotosDisabled: Bool {
    arePhotosDisabled || photosDisabledReason != nil
  }

  var body: some View {
    ComposerGlassBarContainer {
      HStack(spacing: Space.sm) {
        leadingControls

        Spacer(minLength: Space.xs)

        trailingControls
          .catbirdGlass(.regular, in: Radius.capsule, interactive: true)
          .layoutPriority(1)
          .fixedSize(horizontal: true, vertical: false)
      }
    }
  }

  @ViewBuilder
  private var leadingControls: some View {
    #if os(iOS)
    if ExperimentalSettings.shared.composerKeyboardMenuEnabled {
      if showsQuickMediaButtons {
        HStack(spacing: Space.sm) {
          HStack(spacing: 0) {
            quickMediaButtons
          }
          .padding(.horizontal, Space.xs)
          .padding(.vertical, Space.hairline)
          .catbirdGlass(.regular, in: Radius.capsule, interactive: true)

          ComposerKeyboardMenuButton(sections: keyboardMenuSections)
        }
      } else {
        ComposerKeyboardMenuButton(sections: keyboardMenuSections)
      }
    } else {
      systemLeadingControls
    }
    #else
    systemLeadingControls
    #endif
  }

  @ViewBuilder
  private var systemLeadingControls: some View {
    if showsQuickMediaButtons {
      HStack(spacing: 0) {
        quickMediaButtons
        systemAttachmentsMenu(inCapsule: true)
      }
      .padding(.horizontal, Space.xs)
      .padding(.vertical, Space.hairline)
      .catbirdGlass(.regular, in: Radius.capsule, interactive: true)
    } else {
      systemAttachmentsMenu(inCapsule: false)
    }
  }

  @ViewBuilder
  private var quickMediaButtons: some View {
    CatbirdIconButton(
      systemImage: "photo",
      label: Text("Photos", comment: "Composer quick action button to attach photos"),
      size: .md,
      style: .quiet,
      action: actions.onPhotos
    )
    .disabled(isPhotosDisabled)
    .accessibilityHint(photosDisabledReason.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
    .accessibilityIdentifier("composer-quick-photos")
    .help(Text(verbatim: photosDisabledReason ?? String(localized: "Photos", comment: "Tooltip for composer Photos button")))

    CatbirdIconButton(
      systemImage: "video",
      label: Text("Video", comment: "Composer quick action button to attach a video"),
      size: .md,
      style: .quiet,
      action: actions.onVideo
    )
    .disabled(isVideoDisabled)
    .accessibilityHint(videoDisabledReason.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
    .accessibilityIdentifier("composer-quick-video")
    .help(Text(verbatim: videoDisabledReason ?? String(localized: "Video", comment: "Tooltip for composer Video button")))

    if allowTenor {
      CatbirdIconButton(
        systemImage: "play.rectangle",
        label: Text("GIF", comment: "Composer quick action button to attach a GIF"),
        size: .md,
        style: .quiet,
        action: actions.onGif
      )
      .disabled(isGifDisabled)
      .accessibilityHint(gifDisabledReason.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
      .accessibilityIdentifier("composer-quick-gif")
      .help(Text(verbatim: gifDisabledReason ?? String(localized: "GIF", comment: "Tooltip for composer GIF button")))
    }
  }

  private func systemAttachmentsMenu(inCapsule: Bool) -> some View {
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
      CatbirdIconCircleLabel(
        systemImage: "ellipsis",
        kind: inCapsule ? .quiet : .glass,
        size: inCapsule ? .md : .lg
      )
    }
    .accessibilityLabel(
      Text(
        "More Attachments and Post Settings",
        comment: "Accessibility label to open composer overflow attachments and post settings menu"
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
    if !showsQuickMediaButtons {
      Button(action: actions.onPhotos) {
        Label("Photos", systemImage: "photo")
        if let reason = photosDisabledReason { Text(reason) }
      }
      .disabled(isPhotosDisabled)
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

    if !showsQuickMediaButtons {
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
          tint: .lavender,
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
          tint: .twilight,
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
          tint: .aurora,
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
        tint: .twilight,
        detail: threadgateValue,
        action: actions.onThreadgate
      )
      : nil
    let language = KeyboardMenuEntry(
      id: "language",
      title: "Language",
      systemImage: "globe",
      tint: .aurora,
      detail: languageValue,
      action: actions.onLanguage
    )
    let hashtags = KeyboardMenuEntry(id: "hashtags", title: "Hashtags", systemImage: "number", tint: .catbird, action: actions.onTags)
    let labels = KeyboardMenuEntry(
      id: "labels",
      title: "Content Label",
      systemImage: "exclamationmark.triangle",
      tint: .sunrise,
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
      KeyboardMenuEntry(id: "link", title: "Link", systemImage: "link", tint: .aurora, action: actions.onLink),
      KeyboardMenuEntry(
        id: "audio",
        title: "Audio",
        systemImage: "mic",
        tint: .sunrise,
        detail: audioDisabledReason,
        isDisabled: isAudioDisabled,
        action: actions.onAudio
      ),
    ]
    if !showsQuickMediaButtons {
      if allowTenor {
        attachments.append(
          KeyboardMenuEntry(
            id: "gif",
            title: "GIF",
            systemImage: "play.rectangle",
            tint: .lavender,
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
          tint: .twilight,
          detail: videoDisabledReason,
          isDisabled: isVideoDisabled,
          action: actions.onVideo
        )
      )
    }
    if let onCamera = actions.onCamera {
      let mode = cameraRowMode
      attachments.append(
        KeyboardMenuEntry(
          id: "camera",
          title: "Camera",
          systemImage: "camera",
          tint: .dusk,
          detail: cameraRowDetail,
          isDisabled: mode == nil,
          action: { if let mode { onCamera(mode) } }
        )
      )
    }
    if !showsQuickMediaButtons {
      attachments.append(
        KeyboardMenuEntry(
          id: "photos",
          title: "Photos",
          systemImage: "photo",
          tint: .catbird,
          detail: photosDisabledReason,
          isDisabled: isPhotosDisabled,
          action: actions.onPhotos
        )
      )
    }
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
