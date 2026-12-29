//
//  VideoAssetManager.swift
//  Catbird
//
//  Created by Josh LaCalamito on 10/24/24.
//

import AVKit
import Foundation
import Observation
import os.log
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Single-owner transfer box for AVFoundation reference types (`AVURLAsset`, `AVPlayer`) created
/// or torn down off the main actor.
private struct VideoTransferBox<Value>: @unchecked Sendable {
  let value: Value
}

/// Shares immutable assets across posts while keeping each player's playback state independent.
@MainActor
final class VideoAssetManager {
  static let shared = VideoAssetManager()

  private struct PendingLoad {
    let id = UUID()
    let task: Task<AVURLAsset, Error>
  }

  private let assetCache = NSCache<NSURL, AVURLAsset>()
  private var pendingLoads: [URL: PendingLoad] = [:]
  private let prewarmedPlayers = NSCache<NSURL, AVPlayer>()

  init() {
    setupCache()
    AudioSessionManager.shared.configureForSilentPlayback()

    #if os(iOS)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleMemoryWarning(_:)),
      name: UIApplication.didReceiveMemoryWarningNotification,
      object: nil
    )
    #endif
  }

  func prepareAsset(for model: VideoModel) async throws -> AVURLAsset {
    let asset = try await asset(for: model.url)
    switch model.type {
    case .tenorGif, .giphyGif:
      guard try await asset.load(.isPlayable) else { throw VideoError.notPlayable }
    case .hlsStream, .bskyGif:
      break
    }
    return asset
  }

  private func asset(for url: URL) async throws -> AVURLAsset {
    let key = url as NSURL
    if let cached = assetCache.object(forKey: key) { return cached }
    if let pending = pendingLoads[url] { return try await pending.task.value }

    let pending = PendingLoad(task: Task { try await Self.loadAsset(for: url) })
    pendingLoads[url] = pending
    defer {
      if pendingLoads[url]?.id == pending.id { pendingLoads[url] = nil }
    }
    let asset = try await pending.task.value
    if pendingLoads[url]?.id == pending.id { assetCache.setObject(asset, forKey: key) }
    return asset
  }

  private nonisolated static func loadAsset(for url: URL) async throws -> AVURLAsset {
    let options: [String: Any] = [
      AVURLAssetPreferPreciseDurationAndTimingKey: false,
      AVURLAssetAllowsCellularAccessKey: true,
      AVURLAssetAllowsConstrainedNetworkAccessKey: true,
      AVURLAssetAllowsExpensiveNetworkAccessKey: true,
    ]
    let asset = CatbirdHLSManifestPrioritizer.shared.makeAsset(for: url, options: options)
    try await withTimeout(seconds: 15) {
      _ = try await asset.load(.isPlayable, .duration)
    }
    return asset
  }

  func preparePlayer(for model: VideoModel) async throws -> AVPlayer {
    switch model.type {
    case .hlsStream, .bskyGif:
      let key = model.url as NSURL
      if let warm = prewarmedPlayers.object(forKey: key) {
        prewarmedPlayers.removeObject(forKey: key)
        if warm.currentItem != nil && warm.status != .failed { return warm }
      }
      let asset = try await prepareAsset(for: model)
      return await Self.makeHLSPlayerOffMain(asset: asset)
    case .tenorGif, .giphyGif:
      let asset = try await prepareAsset(for: model)
      return await Self.makeGifPlayerOffMain(asset: asset)
    }
  }

  /// Feed prefetchers request HLS streams. Coalesce the load and create at most one spare player per URL.
  func prewarm(_ model: VideoModel) async {
    guard case .hlsStream = model.type else { return }
    let key = model.url as NSURL
    guard prewarmedPlayers.object(forKey: key) == nil,
          let asset = try? await prepareAsset(for: model),
          !Task.isCancelled,
          prewarmedPlayers.object(forKey: key) == nil else { return }
    let player = await Self.makeHLSPlayerOffMain(asset: asset)
    guard !Task.isCancelled, prewarmedPlayers.object(forKey: key) == nil else {
      let box = VideoTransferBox(value: player)
      Task.detached(priority: .utility) {
        box.value.pause()
        box.value.replaceCurrentItem(with: nil)
      }
      return
    }
    prewarmedPlayers.setObject(player, forKey: key)
  }

  /// Constructs `AVPlayerItem` + `AVPlayer` off the main actor so CoreMedia initialization never
  /// blocks 120Hz scroll commits.
  private static func makeHLSPlayerOffMain(asset: AVURLAsset) async -> AVPlayer {
    let assetBox = VideoTransferBox(value: asset)
    let playerBox = await Task.detached(priority: .userInitiated) { () -> VideoTransferBox<AVPlayer> in
      let playerItem = AVPlayerItem(asset: assetBox.value)
      let silentMix = AVMutableAudioMix()
      silentMix.inputParameters = []
      playerItem.audioMix = silentMix

      let player = AVPlayer(playerItem: playerItem)
      player.configureForFeedPreview()
      player.actionAtItemEnd = .none
      player.preventsDisplaySleepDuringVideoPlayback = false
      return VideoTransferBox(value: player)
    }.value
    return playerBox.value
  }

  private static func makeGifPlayerOffMain(asset: AVURLAsset) async -> AVPlayer {
    let assetBox = VideoTransferBox(value: asset)
    let playerBox = await Task.detached(priority: .userInitiated) { () -> VideoTransferBox<AVPlayer> in
      let playerItem = AVPlayerItem(asset: assetBox.value)
      playerItem.preferredForwardBufferDuration = 1.0
      playerItem.canUseNetworkResourcesForLiveStreamingWhilePaused = false
      playerItem.seekingWaitsForVideoCompositionRendering = false
      playerItem.preferredPeakBitRate = Double.infinity
      let silentMix = AVMutableAudioMix()
      silentMix.inputParameters = []
      playerItem.audioMix = silentMix

      let player = AVPlayer(playerItem: playerItem)
      player.volume = 0
      player.isMuted = true
      player.preventsDisplaySleepDuringVideoPlayback = false
      player.actionAtItemEnd = .none
      player.automaticallyWaitsToMinimizeStalling = true
      return VideoTransferBox(value: player)
    }.value
    return playerBox.value
  }

  private nonisolated static func withTimeout<T: Sendable>(
    seconds: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
      group.addTask {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        throw VideoError.timeout
      }
      group.addTask {
        try await operation()
      }
      do {
        let result = try await group.next()
        group.cancelAll()
        if let result {
          return result
        }
        throw VideoError.unknown
      } catch {
        group.cancelAll()
        throw error
      }
    }
  }

  private func setupCache() {
    assetCache.countLimit = 64
    prewarmedPlayers.countLimit = 3
    let memoryLimit = ProcessInfo.processInfo.physicalMemory
    let maxCacheMB = memoryLimit > 4_000_000_000 ? 200 : 120
    assetCache.totalCostLimit = maxCacheMB * 1024 * 1024
  }

  @objc func handleMemoryWarning(_ notification: Notification) {
    let coordinator = VideoCoordinator.shared
    for id in coordinator.activeVideos.keys where !coordinator.visibleVideoIDs.contains(id) {
      coordinator.forceUnregister(id)
    }
    assetCache.removeAllObjects()
    prewarmedPlayers.removeAllObjects()
    for pending in pendingLoads.values { pending.task.cancel() }
    pendingLoads.removeAll()
  }

  enum VideoError: LocalizedError {
    case timeout
    case notPlayable
    case noTracks
    case noPlayerItem
    case playerFailed
    case unknown
    case trackCreationFailed

    var errorDescription: String? {
      switch self {
      case .timeout:
        return String(localized: "Video loading timed out", comment: "Error when a video stream takes too long to load")
      case .notPlayable:
        return String(localized: "Video is not playable", comment: "Error when a video asset cannot be played")
      case .noTracks:
        return String(localized: "No playable tracks found", comment: "Error when a video asset contains no media tracks")
      case .noPlayerItem:
        return String(localized: "Unable to create player item", comment: "Error when AVPlayerItem creation fails")
      case .playerFailed:
        return String(localized: "Player initialization failed", comment: "Error when the video player fails to initialize")
      case .unknown:
        return String(localized: "An unknown error occurred", comment: "Fallback video playback error")
      case .trackCreationFailed:
        return String(localized: "Video track creation failed", comment: "Error when video track composition fails")
      }
    }
  }
}

extension DispatchQueue {
  func asyncResult<T>(execute work: @escaping () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      self.async {
        Task {
          do {
            let result = try await work()
            continuation.resume(returning: result)
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    }
  }
}
