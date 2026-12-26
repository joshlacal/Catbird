//
//  PostComposerViewUIKit+MediaAttachments.swift
//  Catbird
//

import AVFoundation
import Petrel
import SwiftUI
import os

private let pcMediaLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Catbird", category: "PostComposerMedia")

extension PostComposerViewUIKit {
  func attachPastedImages(_ providers: [NSItemProvider], to editor: PostComposerViewModel) {
    guard revision == nil, !editor.isEditingPollPost, !providers.isEmpty, !isSubmitting else { return }
    pendingPasteCount += 1
    Task { @MainActor in
      defer { pendingPasteCount -= 1 }
      await editor.handleMediaPaste(providers)
    }
  }

  func handleDroppedImageProviders(_ providers: [NSItemProvider], to editor: PostComposerViewModel) -> Bool {
    guard revision == nil, !isSubmitting, editor.canAddMoreMedia else { return false }
    let accepted = providers.filter(ComposerImageInput.canAcceptDrop)
    guard !accepted.isEmpty else { return false }
    attachPastedImages(accepted, to: editor)
    return true
  }

  enum PendingMediaReplacement: Equatable {
    case video
    case gif
    case audio
    case recordVideo

    var replacementTitle: LocalizedStringResource {
      switch self {
      case .video, .recordVideo:
        return LocalizedStringResource(
          "Replace Existing Media with Video?",
          comment: "Confirmation title when attaching video would replace existing media")
      case .gif:
        return LocalizedStringResource(
          "Replace Existing Media with GIF?",
          comment: "Confirmation title when attaching a GIF would replace existing media")
      case .audio:
        return LocalizedStringResource(
          "Replace Existing Media with Audio?",
          comment: "Confirmation title when recording audio would replace existing media")
      }
    }
  }

  @ViewBuilder
  func mediaAttachmentsSection(vm: PostComposerViewModel) -> some View {
    let hasMedia = hasActiveAttachments(vm: vm)
    VStack(alignment: .leading, spacing: Space.md) {
      pendingAudioAttachmentSection(vm: vm)
      if let gif = vm.selectedGif {
        selectedGifView(gif, vm: vm)
      }

      if !vm.mediaItems.isEmpty {
        unifiedMediaGalleryView(vm: vm)
      }

      if let videoItem = vm.videoItem {
        videoAttachmentView(videoItem: videoItem, vm: vm)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Space.lg)
    .padding(.bottom, hasMedia ? Space.md : .zero)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(ComposerAttachmentScrollPolicy.Anchor.singlePost)
    .onGeometryChange(for: CGRect.self) { proxy in
      proxy.frame(in: .named(Self.composerScrollCoordinateSpace))
    } action: { frame in
      attachmentContainerFrame = frame
    }
    .onAppear {
      pcMediaLogger.debug("PostComposerMedia: Rendering media attachments - images: \(vm.mediaItems.count), video: \(vm.videoItem != nil), gif: \(vm.selectedGif != nil)")
    }
  }

  @ViewBuilder
  func pendingAudioAttachmentSection(vm: PostComposerViewModel) -> some View {
    if let audioURL = vm.pendingAudioURL {
      ComposerPendingAudioCard(
        audioURL: audioURL,
        isDisabled: vm.isPreparingPendingAudio,
        onFinish: {
          showingAudioVisualizerPreview = true
        },
        onRemove: {
          vm.removePendingAudio()
        }
      )
    }
  }
  
  @ViewBuilder
  func unifiedMediaGalleryView(vm: PostComposerViewModel) -> some View {
    MediaGalleryView(
      mediaItems: Binding(
        get: { vm.mediaItems },
        set: { vm.mediaItems = $0 }
      ),
      currentEditingMediaId: Binding(
        get: { vm.currentEditingMediaId },
        set: { vm.currentEditingMediaId = $0 }
      ),
      isAltTextEditorPresented: Binding(
        get: { vm.isAltTextEditorPresented },
        set: { vm.isAltTextEditorPresented = $0 }
      ),
      maxImagesAllowed: vm.maxImagesAllowed,
      onAddMore: { presentPhotoPicker(vm: vm) },
      onRetry: { id in Task { await vm.retryMediaLoading(withId: id) } },
      onEditImage: { id in
        guard let index = vm.mediaItems.firstIndex(where: { $0.id == id }) else { return }
        pcMediaLogger.info("PostComposerMedia: Opening photo editor for image \(id) at index \(index)")
        vm.beginEditingImage(for: id, at: index)
      },
      onRemove: { id in
        pcMediaLogger.info("PostComposerMedia: Removing image \(id)")
        vm.removeMediaItem(withId: id)
      },
      onMoveLeft: { id in vm.moveMediaItemLeft(id: id) },
      onMoveRight: { id in vm.moveMediaItemRight(id: id) },
      onPaste: nil,
      hasClipboardMedia: false,
      onReorder: { from, to in vm.moveMediaItem(from: from, to: to) }
    )
  }
  
  @ViewBuilder
  func videoAttachmentView(videoItem: PostComposerViewModel.MediaItem, vm: PostComposerViewModel) -> some View {
    PostComposerUIKitVideoAttachmentView(videoItem: videoItem, vm: vm)
  }
  
  @ViewBuilder
  func selectedGifView(_ gif: TenorGif, vm: PostComposerViewModel) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      ZStack(alignment: .topTrailing) {
        GifVideoView(gif: gif, onTap: {})
          .frame(maxHeight: 200)
          .catbirdClip(.md)

        Button(action: {
          pcMediaLogger.info("PostComposerMedia: Removing GIF attachment")
          vm.removeSelectedGif()
        }) {
          ComposerAttachmentRemoveLabel()
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel("Remove GIF")
      }
    }
  }
}

/// The composer's video tile. Internal rather than private so ComposerAttachmentTileRefreshTests
/// can host the real view.
struct PostComposerUIKitVideoAttachmentView: View {
  let videoItem: PostComposerViewModel.MediaItem
  let vm: PostComposerViewModel
  @State private var showingCaptionEditor = false
  @Environment(\.locale) private var locale
  @Environment(\.catbirdTheme) private var theme

  private var activeUploadProgress: (label: LocalizedStringResource, fraction: Double)? {
    guard let status = vm.mediaUploadManager?.uploadStatus else {
      return vm.isVideoUploading
        ? (LocalizedStringResource("Uploading video…", comment: "Status label while a composer video is uploading"), 0)
        : nil
    }
    switch status {
    case .uploading(let progress):
      let percent = Int((max(0, min(1, progress)) * 100).rounded())
      return (
        LocalizedStringResource("Uploading video… \(percent)%", comment: "Status label showing video upload percentage"),
        max(0, min(1, progress))
      )
    case .processing(let progress):
      let percent = Int((max(0, min(1, progress)) * 100).rounded())
      return (
        LocalizedStringResource("Processing video… \(percent)%", comment: "Status label showing server video processing percentage"),
        max(0, min(1, progress))
      )
    default:
      if vm.isVideoUploading {
        return (LocalizedStringResource("Preparing video upload…", comment: "Status label while video upload starts"), 0)
      }
      return nil
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      MediaItemView(
        item: videoItem,
        onRemove: {
          pcMediaLogger.info("PostComposerMedia: Removing video attachment")
          vm.removeMediaItem(withId: videoItem.id)
        },
        onEditAlt: {
          pcMediaLogger.info("PostComposerMedia: Opening alt text editor for video \(videoItem.id)")
          vm.beginEditingAltText(for: videoItem.id)
        },
        isVideo: true,
        onRetry: { Task { await vm.retryMediaLoading(withId: videoItem.id) } }
      )

      if let upload = activeUploadProgress {
        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(spacing: Space.sm) {
            Text(upload.label)
              .appFont(AppTextRole.caption.weight(.medium))
              .foregroundStyle(theme.text(.secondary))
            Spacer(minLength: 0)
          }
          if upload.fraction > 0 {
            ProgressView(value: upload.fraction, total: 1.0)
              .tint(theme.accentChrome)
          } else {
            ProgressView()
              .progressViewStyle(.linear)
              .tint(theme.accentChrome)
          }
        }
        .padding(.vertical, Space.xs)
        .accessibilityElement(children: .combine)
      }

      // Captions control button
      HStack(spacing: Space.sm) {
        if let caption = videoItem.caption {
          let langCode = caption.lang.lang.languageCode?.identifier ?? caption.lang.lang.minimalIdentifier
          let langName = locale.localizedString(forLanguageCode: langCode) ?? caption.lang.lang.minimalIdentifier

          CatbirdChip(
            title: Text(langName),
            systemImage: "captions.bubble.fill",
            size: .sm
          ) {
            showingCaptionEditor = true
          }

          CatbirdIconButton(
            systemImage: "xmark.circle.fill",
            label: "Remove Captions",
            kind: .quiet,
            size: .sm
          ) {
            vm.updateVideoCaption(nil)
          }
        } else {
          CatbirdChip(
            title: Text("Add Captions"),
            systemImage: "captions.bubble",
            size: .sm
          ) {
            showingCaptionEditor = true
          }
        }
      }
    }
    .sheet(isPresented: $showingCaptionEditor) {
      VideoCaptionEditorView(
        caption: videoItem.caption,
        onSave: { newCaption in
          vm.updateVideoCaption(newCaption)
        },
        onRemove: {
          vm.updateVideoCaption(nil)
        }
      )
    }
  }
}

// MARK: - Interactive Pending Audio Card

private struct ComposerPendingAudioCard: View {
  let audioURL: URL
  let isDisabled: Bool
  let onFinish: () -> Void
  let onRemove: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var player = ComposerPendingAudioPlayer()
  @State private var waveformBars: [CGFloat] = Self.defaultBars

  private static let barCount = 24
  private static let minBarHeight: CGFloat = 6
  private static let maxBarHeight: CGFloat = 24
  private static let defaultBars: [CGFloat] = [
    0.35, 0.55, 0.78, 0.45, 0.92, 0.62, 0.38, 0.72,
    0.50, 0.68, 0.30, 0.58, 0.44, 0.76, 0.36, 0.52,
    0.28, 0.64, 0.48, 0.70, 0.42, 0.56, 0.34, 0.25
  ]

  private var progressFraction: Double {
    guard player.duration > 0 else { return 0 }
    return min(max(player.currentTime / player.duration, 0), 1)
  }

  private var formattedDuration: String {
    let displaySeconds = player.isPlaying || player.currentTime > 0
      ? player.currentTime
      : player.duration
    let clamped = max(0, Int(displaySeconds.rounded()))
    let minutes = clamped / 60
    let seconds = clamped % 60
    return String(format: "%d:%02d", minutes, seconds)
  }

  var body: some View {
    HStack(spacing: Space.md) {
      CatbirdIconButton(
        systemImage: player.isPlaying ? "pause.fill" : "play.fill",
        label: player.isPlaying ? "Pause Audio" : "Play Audio",
        size: .md,
        style: .primary
      ) {
        player.togglePlayback(url: audioURL)
      }

      waveformScrubber

      Text(verbatim: formattedDuration)
        .appFont(AppTextRole.caption.weight(.medium).monospacedDigits())
        .foregroundStyle(theme.text(.secondary))
        .fixedSize()

      Button(action: onFinish) {
        Text("Finish", comment: "Compact button on pending audio card to open visualizer and attach recording")
      }
      .buttonStyle(.catbird(.tonal, size: .sm))
      .accessibilityLabel("Finish Audio Attachment")
      .accessibilityHint("Opens your saved recording to create a video attachment.")

      CatbirdIconButton(
        systemImage: "xmark.circle.fill",
        label: "Remove Audio Attachment",
        size: .sm,
        style: .quiet
      ) {
        player.stop()
        onRemove()
      }
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .catbirdCard(.embed, radius: .md)
    .disabled(isDisabled)
    .task(id: audioURL) {
      await loadWaveformAndMetadata()
    }
    .onDisappear {
      player.stop()
    }
  }

  private var waveformScrubber: some View {
    GeometryReader { geometry in
      let totalWidth = max(geometry.size.width, 1)
      let barSpacing: CGFloat = Space.hairline
      let totalSpacing = barSpacing * CGFloat(max(waveformBars.count - 1, 0))
      let barWidth = max(2, (totalWidth - totalSpacing) / CGFloat(max(waveformBars.count, 1)))
      let playedThreshold = Int((progressFraction * Double(waveformBars.count)).rounded(.down))

      HStack(alignment: .center, spacing: barSpacing) {
        ForEach(Array(waveformBars.enumerated()), id: \.offset) { index, level in
          let height = Self.minBarHeight + level * (Self.maxBarHeight - Self.minBarHeight)
          let isPlayed = index < playedThreshold || (progressFraction > 0 && index == 0)
          Radius.capsule
            .fill(isPlayed ? theme.accentChrome : theme.border(.prominent))
            .frame(width: barWidth, height: height)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            let fraction = min(max(value.location.x / totalWidth, 0), 1)
            player.seek(toFraction: Double(fraction), url: audioURL)
          }
      )
    }
    .frame(height: ControlHeight.minHitTarget)
    .accessibilityElement()
    .accessibilityLabel("Audio waveform")
    .accessibilityValue(formattedDuration)
    .accessibilityAdjustableAction { direction in
      let step = 0.1
      switch direction {
      case .increment:
        player.seek(toFraction: min(1, progressFraction + step), url: audioURL)
      case .decrement:
        player.seek(toFraction: max(0, progressFraction - step), url: audioURL)
      @unknown default:
        break
      }
    }
  }

  private func loadWaveformAndMetadata() async {
    player.loadDuration(from: audioURL)
    let analyzer = AudioWaveformAnalyzer()
    do {
      let result = try await analyzer.analyzeAudioFile(at: audioURL)
      guard !Task.isCancelled else { return }
      if result.duration > 0 {
        player.duration = result.duration
      }
      let points = result.waveformPoints
      guard !points.isEmpty else { return }
      var resampled: [CGFloat] = []
      resampled.reserveCapacity(Self.barCount)
      for idx in 0..<Self.barCount {
        let start = Int((Double(idx) / Double(Self.barCount)) * Double(points.count))
        let end = max(start + 1, Int((Double(idx + 1) / Double(Self.barCount)) * Double(points.count)))
        let slice = points[min(start, points.count - 1)..<min(end, points.count)]
        let peak = slice.map { max($0.peak, $0.amplitude) }.max() ?? 0
        let normalized = peak.isFinite ? min(max(CGFloat(peak), 0.12), 1.0) : 0.12
        resampled.append(normalized)
      }
      waveformBars = resampled
    } catch {
      pcMediaLogger.debug("PostComposerMedia: Pending audio waveform analysis unavailable: \(error.localizedDescription, privacy: .public)")
    }
  }
}

@MainActor @Observable
private final class ComposerPendingAudioPlayer: NSObject, AVAudioPlayerDelegate {
  private var audioPlayer: AVAudioPlayer?
  private var progressTimer: Timer?
  private var playbackOwner: UUID?

  var isPlaying = false
  var currentTime: TimeInterval = 0
  var duration: TimeInterval = 0

  func loadDuration(from url: URL) {
    if let loaded = try? AVAudioPlayer(contentsOf: url), loaded.duration > 0 {
      duration = loaded.duration
    }
  }

  func togglePlayback(url: URL) {
    if isPlaying {
      pause()
    } else {
      play(url: url)
    }
  }

  func play(url: URL) {
    do {
      let player = try ensurePlayer(for: url)
      let owner = playbackOwner ?? UUID()
      try AudioSessionManager.shared.acquireImmediatePlayback(owner: owner)
      playbackOwner = owner
      if duration <= 0 {
        duration = player.duration
      }
      player.currentTime = min(max(currentTime, 0), max(player.duration - 0.05, 0))
      guard player.prepareToPlay(), player.play() else {
        stop()
        return
      }
      isPlaying = true
      startTimer()
    } catch {
      pcMediaLogger.debug("PostComposerMedia: Failed to play pending audio: \(error.localizedDescription, privacy: .public)")
      stop()
    }
  }

  func pause() {
    audioPlayer?.pause()
    isPlaying = false
    progressTimer?.invalidate()
    progressTimer = nil
    if let owner = playbackOwner {
      playbackOwner = nil
      AudioSessionManager.shared.releaseVideoPlayback(owner: owner)
    }
  }

  func seek(toFraction fraction: Double, url: URL) {
    let clamped = min(max(fraction, 0), 1)
    if let player = try? ensurePlayer(for: url) {
      if duration <= 0 {
        duration = player.duration
      }
      let target = clamped * max(duration, player.duration)
      player.currentTime = target
      currentTime = target
    } else if duration > 0 {
      currentTime = clamped * duration
    }
  }

  func stop() {
    audioPlayer?.stop()
    audioPlayer = nil
    isPlaying = false
    currentTime = 0
    progressTimer?.invalidate()
    progressTimer = nil
    if let owner = playbackOwner {
      playbackOwner = nil
      AudioSessionManager.shared.releaseVideoPlayback(owner: owner)
    }
  }

  private func ensurePlayer(for url: URL) throws -> AVAudioPlayer {
    if let existing = audioPlayer, existing.url == url {
      return existing
    }
    let player = try AVAudioPlayer(contentsOf: url)
    player.delegate = self
    audioPlayer = player
    if player.duration > 0 {
      duration = player.duration
    }
    return player
  }

  private func startTimer() {
    progressTimer?.invalidate()
    progressTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
      Task { @MainActor in
        guard let self, let player = self.audioPlayer, self.isPlaying else { return }
        self.currentTime = player.currentTime
      }
    }
  }

  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor in
      self.stop()
    }
  }

  nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    Task { @MainActor in
      self.stop()
    }
  }

  isolated deinit {
    audioPlayer?.stop()
    progressTimer?.invalidate()
    if let owner = playbackOwner {
      AudioSessionManager.shared.releaseVideoPlayback(owner: owner)
    }
  }
}
