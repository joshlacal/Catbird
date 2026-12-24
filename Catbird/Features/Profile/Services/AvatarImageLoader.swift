//
//  AvatarImageLoader.swift
//  Catbird
//
//  Created by Josh LaCalamito on 3/30/25.
//

import Nuke
import OSLog
import Petrel
import SwiftUI

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

// MARK: - Cross-Platform Image Extensions

extension PlatformImage {
  // Prefer the centralized implementation in CrossPlatformImage.swift.
  // Keep this as a thin adapter to the shared API name to avoid duplication.
  func circularCropped(to size: CGSize) -> PlatformImage? {
    return self.circularCroppedImage(to: size)
  }
}

private actor AvatarTaskStore {
  private var tasks: [String: Task<PlatformImage?, Error>] = [:]

  func task(for key: String) -> Task<PlatformImage?, Error>? {
    tasks[key]
  }

  func set(_ task: Task<PlatformImage?, Error>, for key: String) {
    tasks[key] = task
  }

  func remove(for key: String) {
    tasks.removeValue(forKey: key)
  }

  func removeAll() {
    tasks.values.forEach { $0.cancel() }
    tasks.removeAll()
  }
}

final class AvatarImageLoader: Sendable {
  static let shared = AvatarImageLoader()

  private static let defaultDisplayScale: CGFloat = 2.0
  private let taskStore = AvatarTaskStore()
  private let maxRetryAttempts = 3
  private let baseBackoffNanoseconds: UInt64 = 200_000_000  // 0.2s
  private let logger = Logger(subsystem: "blue.catbird", category: "AvatarImageLoader")

  func clearCache() {
    ImageLoadingManager.shared.pipeline.cache.removeAll()
    Task {
      await taskStore.removeAll()
    }
  }

  private func taskKey(for did: String?, avatarURL: URL?, size: CGFloat) -> String {
    let identifier = avatarURL?.absoluteString ?? did ?? "unknown"
    return "avatar-\(identifier)-\(size)"
  }

  private func backoffDelay(for attempt: Int) -> UInt64 {
    let base = Double(baseBackoffNanoseconds) * pow(2.0, Double(attempt))
    let jitter = Double.random(in: 0...(base * 0.25))
    return UInt64(base + jitter)
  }

  private func fetchImage(from url: URL, size: CGFloat) async throws -> PlatformImage? {
    guard
      let request = CatbirdAvatar.resizedRequest(
        for: url,
        sizeInPoints: size,
        displayScale: Self.defaultDisplayScale
      )
    else {
      return nil
    }
    let image = try await ImageLoadingManager.shared.pipeline.image(for: request)
    let targetSize = CGSize(width: size, height: size)
    return image.circularCroppedImage(to: targetSize) ?? image
  }

  func resolveAvatarURL(for did: String, client: ATProtoClient) async -> URL? {
    do {
      let profile = try await client.app.bsky.actor.getProfile(
        input: .init(actor: try ATIdentifier(string: did))
      ).data
      return profile?.finalAvatarURL()
    } catch {
      logger.debug("Avatar URL resolution failed for \(did): \(String(describing: error))")
      return nil
    }
  }

  /// Returns an already-decoded avatar from `ImageLoadingManager.shared.pipeline`'s
  /// memory cache without starting a network load.
  func cachedAvatar(did: String?, avatarURL: URL?, size: CGFloat = 24) -> PlatformImage? {
    guard let avatarURL,
      let request = CatbirdAvatar.resizedRequest(
        for: avatarURL,
        sizeInPoints: size,
        displayScale: Self.defaultDisplayScale
      ),
      let cached = ImageLoadingManager.cachedImage(for: request)
    else {
      return nil
    }
    let targetSize = CGSize(width: size, height: size)
    return cached.circularCroppedImage(to: targetSize) ?? cached
  }

  func loadAvatar(
    did: String?,
    client: ATProtoClient?,
    avatarURL: URL?,
    size: CGFloat = 24
  ) async -> PlatformImage? {
    guard did != nil || avatarURL != nil else {
      return nil
    }

    if let cachedImage = cachedAvatar(did: did, avatarURL: avatarURL, size: size) {
      return cachedImage
    }

    let key = taskKey(for: did, avatarURL: avatarURL, size: size)

    if let existingTask = await taskStore.task(for: key) {
      if let image = try? await existingTask.value {
        return image
      }
    }

    let task = Task<PlatformImage?, Error> { [weak self] in
      guard let self else { return nil }

      var attempt = 0
      while true {
        do {
          try Task.checkCancellation()

          let resolvedURL: URL?
          if let avatarURL {
            resolvedURL = avatarURL
          } else if let did, let client {
            resolvedURL = await self.resolveAvatarURL(for: did, client: client)
          } else {
            resolvedURL = nil
          }

          if let resolvedURL, let image = try await self.fetchImage(from: resolvedURL, size: size) {
            return image
          }
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          self.logger.debug("Avatar load failed for \(did ?? "unknown"): \(String(describing: error))")
        }

        guard attempt < self.maxRetryAttempts else { break }
        let delay = self.backoffDelay(for: attempt)
        try await Task.sleep(nanoseconds: delay)
        attempt += 1
      }

      return nil
    }

    await taskStore.set(task, for: key)

    do {
      let image = try await task.value
      await taskStore.remove(for: key)
      return image
    } catch is CancellationError {
      await taskStore.remove(for: key)
      return nil
    } catch {
      await taskStore.remove(for: key)
      self.logger.debug("Avatar load aborted after retries for \(did ?? "unknown"): \(String(describing: error))")
      return nil
    }
  }
}

// MARK: - Cross-Platform Avatar View

/// Cross-platform avatar view routed through `CatbirdAvatar` and `ImageLoadingManager.shared.pipeline`.
public struct AvatarView: View {
  let did: String?
  let client: ATProtoClient?
  let displayName: String?
  let handle: String?
  let size: CGFloat
  let avatarURL: URL?
  let labels: [ComAtprotoLabelDefs.Label]?

  @State private var resolvedURL: URL?
  /// The account `resolvedURL` belongs to, set once its lookup finished with or without a photo.
  @State private var lookedUpDID: String?

  public init(
    did: String?,
    client: ATProtoClient?,
    displayName: String? = nil,
    handle: String? = nil,
    size: CGFloat = 24,
    avatarURL: URL? = nil,
    labels: [ComAtprotoLabelDefs.Label]? = nil
  ) {
    self.did = did
    self.client = client
    self.displayName = displayName
    self.handle = handle
    self.size = size
    self.avatarURL = avatarURL
    self.labels = labels
  }

  public var body: some View {
    Group {
      if isLookingUpURL {
        CatbirdAvatarLoadingFill()
          .frame(width: size, height: size)
          .clipShape(Circle())
      } else {
        CatbirdAvatar(
          url: avatarURL ?? resolvedURL,
          displayName: displayName,
          handle: handle,
          size: size,
          shape: .circle,
          did: did,
          labels: labels
        )
      }
    }
    .task(id: "\(did ?? ""):\(avatarURL?.absoluteString ?? "")") {
      guard avatarURL == nil, let did, let client else {
        resolvedURL = nil
        return
      }
      if lookedUpDID != did { resolvedURL = nil }
      let url = await AvatarImageLoader.shared.resolveAvatarURL(for: did, client: client)
      guard !Task.isCancelled else { return }
      resolvedURL = url
      lookedUpDID = did
    }
  }

  /// Whether there may still be a photo, so the initial would only flash before it.
  private var isLookingUpURL: Bool {
    avatarURL == nil && resolvedURL == nil && did != nil && client != nil && lookedUpDID != did
  }
}
