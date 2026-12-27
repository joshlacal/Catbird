import CoreGraphics
import SwiftUI
import Testing

@testable import Catbird

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

@MainActor
@Suite("Audio visualizer export isolation")
struct AudioVisualizerExportTests {
  private let size = CGSize(width: 640, height: 360)
  private let visible = AudioVisualizerExportStyle(
    username: "first.test", accentColor: .orange, foregroundColor: .purple,
    showProfileOverlay: true, avatarURL: "first-avatar"
  )
  private let hidden = AudioVisualizerExportStyle(
    username: "second.test", accentColor: .purple, foregroundColor: .orange,
    showProfileOverlay: false, avatarURL: "second-avatar"
  )

  @Test("An overlapping export with the picture off keeps its own handle and colors and never loads an avatar")
  func overlappingExportsKeepSeparateFrames() async throws {
    let image = try self.fixtureAvatar()
    var secondFrame: AudioVisualizerStudioFrame?
    let first = try await self.visible.prepareFrame(duration: 7, waveformPoints: [], videoSize: self.size) { address in
      #expect(address == "first-avatar")
      // Start the second export while the first is still waiting for its avatar.
      secondFrame = try? await self.hidden.prepareFrame(duration: 9, waveformPoints: [], videoSize: self.size) { _ in
        Issue.record("An export with the picture off requested an avatar")
        return image
      }
      return image
    }
    let second = try #require(secondFrame)
    #expect(second.avatar == nil)
    #expect(!second.spec.showProfileOverlay)
    #expect(second.spec.username == "second.test")
    #expect(second.spec.accentColor == self.hidden.accentColor)
    #expect(second.spec.foregroundColor == self.hidden.foregroundColor)
    #expect(first.avatar === image)
    #expect(first.spec.showProfileOverlay)
    #expect(first.spec.username == "first.test")
    #expect(first.spec.accentColor == self.visible.accentColor)
    #expect(first.spec.foregroundColor == self.visible.foregroundColor)
  }

  @Test("An avatar delivered after cancellation cannot produce a frame")
  func cancelledAvatarLoadStopsExport() async throws {
    let image = try self.fixtureAvatar()
    let export = Task { @MainActor in
      try await self.visible.prepareFrame(duration: 7, waveformPoints: [], videoSize: self.size) { _ in
        withUnsafeCurrentTask { $0?.cancel() }
        return image
      }
    }
    await #expect(throws: CancellationError.self) { try await export.value }
  }

  @Test("Cancelled and superseded preview loads cannot repopulate the avatar cache")
  func stalePreviewAvatarIsDiscarded() async throws {
    let service = AudioVisualizerService()
    let image = try self.fixtureAvatar()
    await service.loadAvatar(from: "old") { _ in
      await service.loadAvatar(from: nil)
      return image
    }
    #expect(service.profileImageCache == nil)

    let preview = Task { @MainActor in
      await service.loadAvatar(from: "cancelled") { _ in
        withUnsafeCurrentTask { $0?.cancel() }
        return image
      }
    }
    await preview.value
    #expect(service.profileImageCache == nil)
  }

  private func fixtureAvatar() throws -> CGImage {
    #if os(iOS)
      return try #require(UIImage(named: "LaunchIcon")?.cgImage)
    #else
      return try #require(NSImage(named: "LaunchIcon")?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    #endif
  }
}
