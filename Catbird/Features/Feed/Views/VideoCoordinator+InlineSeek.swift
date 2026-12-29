//
//  VideoCoordinator+InlineSeek.swift
//  Catbird
//

import AVFoundation
import Foundation

extension VideoCoordinator {
  /// Seek a registered video inline and retain the chosen position so subsequent
  /// playback resumption starts from `time` without issuing a second stale seek.
  @discardableResult
  func seekVideo(_ modelId: String, to time: CMTime) -> Bool {
    guard let (_, player, _) = activeVideos[modelId] else { return false }
    let seconds = CMTimeGetSeconds(time)
    let sanitizedTime: CMTime
    if seconds.isFinite && seconds >= 0 {
      sanitizedTime = time
      positionCache.setObject(NSNumber(value: seconds), forKey: modelId as NSString)
    } else {
      sanitizedTime = .zero
      positionCache.setObject(NSNumber(value: 0.0), forKey: modelId as NSString)
    }
    setLastPlaybackTime(sanitizedTime, for: modelId)
    seekSyncedVideoIDs.insert(modelId)
    player.seek(to: sanitizedTime, toleranceBefore: .zero, toleranceAfter: .zero)
    return true
  }

  /// Starts playback, skipping a seek when `seekVideo(_:to:)` already positioned the player.
  func playFromStoredPosition(for modelId: String, player: AVPlayer, fallbackTime: CMTime) {
    if seekSyncedVideoIDs.remove(modelId) == nil {
      player.seek(to: fallbackTime)
    }
    player.safePlay()
  }

  /// Records the player's current time on pause unless the video was already paused at an explicit seek target.
  func recordPlaybackTimeOnPause(for modelId: String, player: AVPlayer, wasPlaying: Bool) {
    guard wasPlaying || !seekSyncedVideoIDs.contains(modelId) else { return }
    let currentTime = player.currentTime()
    if CMTimeGetSeconds(currentTime).isFinite {
      setLastPlaybackTime(currentTime, for: modelId)
    }
  }

  /// Returns the effective playback time, honoring an explicit seek target that has not resumed yet.
  func effectivePlaybackTime(for modelId: String, player: AVPlayer, storedTime: CMTime) -> CMTime {
    seekSyncedVideoIDs.contains(modelId) ? storedTime : player.currentTime()
  }

  /// Caches the effective playback position and clears seek-sync state before unregistering a player.
  func cachePositionBeforeUnregister(for modelId: String, player: AVPlayer, storedTime: CMTime) {
    let seconds = CMTimeGetSeconds(effectivePlaybackTime(for: modelId, player: player, storedTime: storedTime))
    if seconds.isFinite && seconds >= 0 {
      positionCache.setObject(NSNumber(value: seconds), forKey: modelId as NSString)
    }
    seekSyncedVideoIDs.remove(modelId)
  }
}
