//
//  ModernVideoPlayerView+InlineControls.swift
//  Catbird
//

import AVKit
import SwiftUI

extension ModernVideoPlayerView {
  var effectiveControlsVisible: Bool {
    InlineVideoControlsPolicy.shouldRevealControls(
      showControls: showControls,
      isPlaying: model.isPlaying,
      isScrubbing: isScrubbing,
      voiceOverEnabled: voiceOverEnabled
    )
  }

  var shouldShowCenteredPlayOverlay: Bool {
    InlineVideoControlsPolicy.shouldShowCenteredPlayOverlay(
      hasPlayer: player != nil,
      isPlaying: model.isPlaying,
      autoplayVideos: appState.appSettings.autoplayVideos,
      loadFailed: loadFailed,
      isGif: model.type.isGif
    )
  }

  @ViewBuilder
  func videoControls(player: AVPlayer) -> some View {
    InlineVideoTransportBar(
      isPlaying: model.isPlaying,
      isMuted: model.isMuted,
      currentTime: currentTime,
      duration: duration,
      bufferedTime: bufferedTime,
      isControlsVisible: effectiveControlsVisible,
      onTogglePlayPause: {
        toggleInlinePlayback()
        revealControlsAndScheduleAutoHide()
      },
      onToggleMute: {
        VideoCoordinator.shared.setUnmuted(model.id, unmuted: model.isMuted)
        revealControlsAndScheduleAutoHide()
      },
      onExpandFullscreen: {
        cancelControlsAutoHide()
        showFullscreen = true
      },
      onScrubBegin: {
        isScrubbing = true
        showControls = true
        cancelControlsAutoHide()
        inlineScrub.beginScrub(model: model, player: player)
      },
      onSeek: { seconds in
        cancelControlsAutoHide()
        seekInline(player: player, to: seconds)
      },
      onScrubEnd: { seconds in
        isScrubbing = false
        let clamped = inlineScrub.endScrub(
          at: seconds,
          duration: duration,
          model: model,
          player: player,
          coordinator: VideoCoordinator.shared
        )
        currentTime = clamped
        recordPlaybackPosition(clamped)
        revealControlsAndScheduleAutoHide()
      }
    )
    .catbirdClip(embedCornerRadius)
    .allowsHitTesting(effectiveControlsVisible)
    .zIndex(5)
  }

  private func toggleInlinePlayback() {
    inlineScrub.togglePlayback(model: model, coordinator: VideoCoordinator.shared)
  }

  private func seekInline(player: AVPlayer, to seconds: Double) {
    let clamped = inlineScrub.seek(
      to: seconds,
      duration: duration,
      model: model,
      player: player,
      coordinator: VideoCoordinator.shared
    )
    currentTime = clamped
    recordPlaybackPosition(clamped)
  }

  func toggleControlsVisibility() {
    if showControls {
      showControls = false
      cancelControlsAutoHide()
    } else {
      revealControlsAndScheduleAutoHide()
    }
  }

  func revealControlsAndScheduleAutoHide() {
    showControls = true
    refreshControlsAutoHide()
  }

  func refreshControlsAutoHide() {
    let shouldSchedule = InlineVideoControlsPolicy.shouldScheduleAutoHide(
      showControls: showControls,
      isPlaying: model.isPlaying,
      isScrubbing: isScrubbing,
      voiceOverEnabled: voiceOverEnabled,
      isFullscreen: showFullscreen
    )
    if shouldSchedule {
      controlsAutoHideTimer.schedule {
        showControls = false
      }
    } else {
      controlsAutoHideTimer.cancel()
    }
  }

  func cancelControlsAutoHide() {
    controlsAutoHideTimer.cancel()
  }
}
