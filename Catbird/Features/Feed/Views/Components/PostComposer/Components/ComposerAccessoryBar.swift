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

  var body: some View {
    ComposerGlassBarContainer {
      HStack(spacing: Space.sm) {
        attachmentsMenu

        Spacer()

        trailingControls
          .catbirdGlass(.regular, in: Radius.capsule, interactive: true)
      }
    }
  }

  @ViewBuilder
  private var attachmentsMenu: some View {
    #if os(iOS)
    if ExperimentalSettings.shared.composerKeyboardMenuEnabled {
      ComposerKeyboardMenuButton(sections: keyboardMenuSections)
    } else {
      systemAttachmentsMenu
    }
    #else
    systemAttachmentsMenu
    #endif
  }

  private var systemAttachmentsMenu: some View {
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
      CatbirdIconCircleLabel(systemImage: "paperclip", kind: .glass, size: .lg)
    }
    .accessibilityLabel(
      Text(
        "Attachments and Post Settings",
        comment: "Accessibility label to open composer attachments and post settings menu"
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

  /// The same rows as the system menu, top to bottom as they appear above the keyboard,
  /// so Photos sits nearest the paperclip button.
  private var keyboardMenuSections: [ComposerMenuSection] {
    var sections: [ComposerMenuSection] = []

    var writingTools: [ComposerMenuEntry] = []
    if let onTightenDraft = actions.onTightenDraft {
      writingTools.append(
        ComposerMenuEntry(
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
        ComposerMenuEntry(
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
        ComposerMenuEntry(
          id: "summarize-link",
          title: "Summarize attached link",
          systemImage: "doc.text.magnifyingglass",
          tint: .aurora,
          action: onSummarizeLink
        )
      )
    }
    if !writingTools.isEmpty {
      sections.append(ComposerMenuSection(id: "writing-tools", title: "Writing Tools", entries: writingTools))
    }

    let threadgate: ComposerMenuEntry? = showsThreadgate
      ? ComposerMenuEntry(
        id: "threadgate",
        title: interactionSettingsLabel,
        systemImage: "bubble.left.and.bubble.right",
        tint: .twilight,
        detail: threadgateValue,
        action: actions.onThreadgate
      )
      : nil
    let language = ComposerMenuEntry(
      id: "language",
      title: "Language",
      systemImage: "globe",
      tint: .aurora,
      detail: languageValue,
      action: actions.onLanguage
    )
    let hashtags = ComposerMenuEntry(id: "hashtags", title: "Hashtags", systemImage: "number", tint: .catbird, action: actions.onTags)
    let labels = ComposerMenuEntry(
      id: "labels",
      title: "Content Label",
      systemImage: "exclamationmark.triangle",
      tint: .sunrise,
      action: actions.onLabels
    )

    if isThreadMode {
      sections.append(
        ComposerMenuSection(id: "thread-settings", title: "Thread Settings", entries: [threadgate, labels].compactMap { $0 })
      )
      sections.append(ComposerMenuSection(id: "this-post", title: "This Post", entries: [language, hashtags]))
    } else {
      sections.append(
        ComposerMenuSection(id: "settings", entries: [threadgate, language, hashtags, labels].compactMap { $0 })
      )
    }

    var attachments: [ComposerMenuEntry] = [
      ComposerMenuEntry(id: "link", title: "Link", systemImage: "link", tint: .aurora, action: actions.onLink),
      ComposerMenuEntry(
        id: "audio",
        title: "Audio",
        systemImage: "mic",
        tint: .sunrise,
        detail: audioDisabledReason,
        isDisabled: isAudioDisabled,
        action: actions.onAudio
      ),
    ]
    if allowTenor {
      attachments.append(
        ComposerMenuEntry(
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
      ComposerMenuEntry(
        id: "video",
        title: "Video",
        systemImage: "video",
        tint: .twilight,
        detail: videoDisabledReason,
        isDisabled: isVideoDisabled,
        action: actions.onVideo
      )
    )
    if let onCamera = actions.onCamera {
      let mode = cameraRowMode
      attachments.append(
        ComposerMenuEntry(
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
    attachments.append(
      ComposerMenuEntry(
        id: "photos",
        title: "Photos",
        systemImage: "photo",
        tint: .catbird,
        detail: photosDisabledReason,
        isDisabled: arePhotosDisabled || photosDisabledReason != nil,
        action: actions.onPhotos
      )
    )
    sections.append(ComposerMenuSection(id: "attachments", iconStyle: .filled, entries: attachments))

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
