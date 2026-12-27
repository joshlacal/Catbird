//
//  PostComposerAudioRecordingView.swift
//  Catbird
//
//  Created by Claude on 8/26/25.
//

import SwiftUI
import AVFoundation
import Observation
import OSLog

private let composerAudioLogger = Logger(subsystem: "blue.catbird", category: "ComposerAudio")

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct PostComposerAudioRecordingView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  @State private var audioRecorder = AudioRecorderService()
  @State private var recordingStart = ComposerRecordingStart()
  @State private var showingPermissionAlert = false
  @State private var recordingPhase: RecordingPhase = .ready
  @State private var showingRerecordAlert = false
  @State private var showingCancelDiscardAlert = false
  @State private var audioPlaybackService = AudioPlaybackService()

  let onAudioRecorded: (URL) -> Void
  let onCancel: () -> Void

  // MARK: - Body

  var body: some View {
    NavigationStack {
      ViewThatFits(in: .vertical) {
        content
        ScrollView { content }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle("Record Audio")
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", systemImage: "xmark") {
            handleCancel()
          }
        }

        if recordingPhase == .finished, let url = audioRecorder.currentRecordingURL {
          ToolbarItem(placement: .primaryAction) {
            Button("Next") {
              onAudioRecorded(url)
              dismiss()
            }
          }
        }
      }
      .task {
        await audioRecorder.checkMicrophonePermission()
        guard !Task.isCancelled, recordingStart.isPresented else { return }
        if !audioRecorder.hasPermission {
          showingPermissionAlert = true
        }
      }
      .alert("Microphone Permission Required", isPresented: $showingPermissionAlert) {
        Button("Settings") {
          openAppSettings()
        }
        Button("Cancel", role: .cancel) {
          recordingStart.cancelPendingStart()
          onCancel()
          dismiss()
        }
      } message: {
        Text("Please allow microphone access in Settings to record audio.")
      }
      .alert("Start New Recording?", isPresented: $showingRerecordAlert) {
        Button("Start New Recording", role: .destructive) {
          recordingStart.cancelPendingStart()
          audioPlaybackService.stop()
          audioRecorder.cancelRecording()
          recordingPhase = .ready
        }
        Button("Keep Current", role: .cancel) { }
      } message: {
        Text("This will replace your current recording.")
      }
      .alert("Discard Recording?", isPresented: $showingCancelDiscardAlert) {
        Button("Discard & Close", role: .destructive) {
          recordingStart.cancelPendingStart()
          audioPlaybackService.stop()
          audioRecorder.cancelRecording()
          recordingPhase = .ready
          onCancel()
          dismiss()
        }
        Button("Keep Recording", role: .cancel) { }
      } message: {
        Text("Closing now will discard your current audio recording.")
      }
    }
    .onAppear { recordingStart.activate() }
    .onChange(of: audioRecorder.isRecording) { _, isRecording in
      if !isRecording, recordingStart.isPresented, !recordingStart.isPending,
         recordingPhase == .recording {
        recordingPhase = .finished
      }
    }
    .onDisappear {
      recordingStart.invalidate()
      audioRecorder.stopRecording()
      audioPlaybackService.stop()
    }
    .catbirdSheetChrome()
  }

  // MARK: - View Sections

  private var content: some View {
    VStack(spacing: Space.xxl) {
      accountSection
      Spacer(minLength: 0)
      recordingSection
      Spacer(minLength: 0)
      controlsSection
    }
    .padding(Space.xl)
  }

  private var accountSection: some View {
    let profile = appState.currentUserProfile
    return HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: profile?.finalAvatarURL(),
        displayName: profile?.displayName,
        handle: profile?.handle.description,
        size: AvatarSize.lg,
        did: appState.userDID,
        labels: profile?.labels
      )
      VStack(alignment: .leading, spacing: Space.hairline) {
        if let name = profile?.displayName, !name.isEmpty {
          Text(verbatim: name)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
        }
        if let handle = profile?.handle.description {
          Text(verbatim: "@\(handle)")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
      }
      .lineLimit(1)
      Spacer(minLength: 0)
    }
    .accessibilityElement(children: .combine)
  }

  private var recordingSection: some View {
    VStack(spacing: Space.xxl) {
      VStack(spacing: Space.xs) {
        Text(recordingStatusText)
          .appFont(AppTextRole.prominentHeading)
          .foregroundStyle(theme.text(.primary))
        Text(verbatim: formatTime(clock.elapsed))
          .appFont(AppTextRole.largeTitle.monospacedDigits())
          .foregroundStyle(theme.text(.primary))
          .accessibilityAddTraits(.updatesFrequently)
        Text(
          "\(formatTime(clock.total - clock.elapsed)) remaining",
          comment: "Remaining audio recording time; placeholder is formatted mm:ss"
        )
        .appFont(AppTextRole.subheadline.monospacedDigits())
        .foregroundStyle(theme.text(.secondary))
        .opacity(isReviewing ? 0 : 1)
        .accessibilityHidden(isReviewing)
      }

      WaveformView(
        samples: recordingPhase == .ready ? [] : audioRecorder.waveformSamples,
        currentLevel: audioRecorder.recordingLevel,
        isRecording: audioRecorder.isRecording,
        accentColor: theme.accentChrome
      )
      .accessibilityHidden(true)
    }
    .multilineTextAlignment(.center)
  }

  private var controlsSection: some View {
    VStack(spacing: Space.xxl) {
      mainButton

      // It keeps its place, so that the button above never moves.
      Button("New Recording", systemImage: "arrow.clockwise") {
        showingRerecordAlert = true
      }
      .buttonStyle(.catbird(.tonal, size: .md))
      .opacity(recordingPhase == .finished ? 1 : 0)
      .disabled(recordingPhase != .finished)
      .accessibilityHidden(recordingPhase != .finished)
    }
  }

  /// Records, stops and then plays the recording. Its ring fills with the time that has passed.
  private var mainButton: some View {
    Button(action: handleMainButtonTap) {
      ZStack {
        Circle()
          .stroke(theme.border(.subtle), lineWidth: Space.xs)
        Circle()
          .trim(from: 0, to: recordingPhase == .ready ? 1 : clock.elapsed / max(clock.total, 0.1))
          .stroke(mainButtonColor, style: StrokeStyle(lineWidth: Space.xs, lineCap: .round))
          .rotationEffect(.degrees(-90))
          .catbirdAnimation(Motion.instant, value: clock.elapsed)
        RoundedRectangle(
          cornerRadius: recordingPhase == .recording ? Radius.sm.value : AvatarSize.lg, style: .continuous
        )
        .fill(mainButtonColor)
        .padding(recordingPhase == .recording ? Space.x4l : Space.lg)
        if recordingPhase == .finished {
          Image(systemName: audioPlaybackService.isPlaying ? "pause.fill" : "play.fill")
            .catbirdSymbol(.prominent, weight: .semibold)
            .foregroundStyle(theme.onAccent)
            .catbirdSymbolReplace()
        }
      }
      .frame(width: AvatarSize.xxl + Space.lg, height: AvatarSize.xxl + Space.lg)
      .contentShape(Circle())
      .catbirdAnimation(Motion.enter, value: recordingPhase)
    }
    .buttonStyle(.plain)
    .disabled(!audioRecorder.hasPermission || recordingStart.isPending)
    .accessibilityLabel(Text(mainButtonLabel))
  }

  // MARK: - Computed Properties

  /// The time on the clock: how much of the minute is recorded, or how much of the recording has played.
  private var clock: (elapsed: TimeInterval, total: TimeInterval) {
    switch recordingPhase {
    case .ready:
      return (0, audioRecorder.maxDuration)
    case .recording:
      return (min(audioRecorder.recordingDuration, audioRecorder.maxDuration), audioRecorder.maxDuration)
    case .finished:
      let length = audioRecorder.recordingDuration
      let hasActivePosition = audioPlaybackService.isPlaying || audioPlaybackService.progress > 0
      return (hasActivePosition ? min(audioPlaybackService.progress, length) : length, length)
    }
  }

  /// The recording is finished and not playing or paused mid-preview.
  private var isReviewing: Bool {
    recordingPhase == .finished && !audioPlaybackService.isPlaying && audioPlaybackService.progress == 0
  }

  private var recordingStatusText: LocalizedStringResource {
    if recordingStart.isPending { return "Starting Recording…" }
    switch recordingPhase {
    case .ready:
      return "Tap to Record"
    case .recording:
      return "Recording"
    case .finished:
      return "Ready to Share"
    }
  }

  private var mainButtonColor: Color {
    guard audioRecorder.hasPermission else { return theme.text(.disabled) }
    return recordingPhase == .recording ? theme.semantic(.danger) : theme.accentChrome
  }

  private var mainButtonLabel: LocalizedStringResource {
    if recordingStart.isPending { return "Starting recording" }
    switch recordingPhase {
    case .ready:
      return "Record audio"
    case .recording:
      return "Stop recording"
    case .finished:
      return audioPlaybackService.isPlaying ? "Pause" : "Preview"
    }
  }
}

// MARK: - Actions

extension PostComposerAudioRecordingView {
  private func handleMainButtonTap() {
    switch recordingPhase {
    case .ready:
      startRecording()
    case .recording:
      stopRecording()
    case .finished:
      togglePlayback()
    }
  }

  private func startRecording() {
    guard audioRecorder.hasPermission else { 
      showingPermissionAlert = true
      return 
    }
    
    recordingStart.start(
      operation: {
        try await audioRecorder.startRecording()
        return audioRecorder.isRecording
      },
      cancel: { audioRecorder.cancelRecording() },
      onStarted: { recordingPhase = .recording },
      onFailure: { recordingPhase = .ready }
    )
  }
  
  private func stopRecording() {
    audioRecorder.stopRecording()
    recordingPhase = .finished
  }
  
  private func togglePlayback() {
    guard let url = audioRecorder.currentRecordingURL else { return }

    if audioPlaybackService.isPlaying {
      audioPlaybackService.pause()
    } else if audioPlaybackService.hasLoadedAudio {
      try? audioPlaybackService.resume()
    } else {
      try? audioPlaybackService.play(url: url)
    }
  }
  
  private func handleCancel() {
    recordingStart.cancelPendingStart()
    // Stop any playback first
    audioPlaybackService.stop()
    
    if audioRecorder.isRecording {
      // If actively recording, stop and then confirm discarding and closing
      audioRecorder.stopRecording()
      recordingPhase = .finished
      showingCancelDiscardAlert = true
    } else if recordingPhase == .finished {
      // If finished recording, confirm discarding and closing
      showingCancelDiscardAlert = true
    } else {
      // If ready state or no recording, just close immediately
      onCancel()
      dismiss()
    }
  }
  
  private func formatTime(_ timeInterval: TimeInterval) -> String {
    let safeSeconds = timeInterval.isFinite ? max(0, Int(timeInterval)) : 0
    return Duration.seconds(safeSeconds).formatted(.time(pattern: .minuteSecond))
  }
  
  private func openAppSettings() {
    #if os(iOS)
    if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
      UIApplication.shared.open(settingsURL)
    }
    #endif
  }
}

// MARK: - Supporting Types

enum RecordingPhase {
  case ready
  case recording
  case finished
}

// MARK: - Preview

#if DEBUG
  #Preview("PostComposerAudioRecordingView") {
    PostComposerAudioRecordingView(
      onAudioRecorded: { _ in },
      onCancel: {}
    )
}
#endif
