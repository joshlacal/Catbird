#if os(iOS)
  import AVFoundation
  import Foundation
  import Petrel
  import Testing

  @testable import Catbird

  @MainActor
  @Suite("Videos under the App Lock screen")
  struct AppLockVideoCoverTests {
    @Test("A tapped video that becomes ready under the lock screen stays stopped")
    func forcedPlaybackWaitsForTheCover() {
      let coordinator = VideoCoordinator(observeLifecycle: false)
      let url = URL(fileURLWithPath: "/app-lock-fixture/video.mp4")
      let model = VideoModel(
        id: "app-lock-\(UUID().uuidString)",
        url: url,
        type: .hlsStream(
          playlistURL: url, cid: CIDString(CID.fromDAGCBOR(Data("app-lock-cid".utf8))), aspectRatio: nil),
        aspectRatio: 16.0 / 9.0
      )
      let player = AVPlayer()
      defer { coordinator.forceUnregister(model.id) }

      coordinator.setAppLockCovered(true)
      coordinator.register(model, player: player)
      coordinator.forcePlayVideo(model.id)
      #expect(!model.isPlaying)
      #expect(player.rate == 0)

      // The same call plays once the cover is gone, so the check above is not vacuous.
      coordinator.setAppLockCovered(false)
      coordinator.forcePlayVideo(model.id)
      #expect(model.isPlaying)
    }
  }
#endif
