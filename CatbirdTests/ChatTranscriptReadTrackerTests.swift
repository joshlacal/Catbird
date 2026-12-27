#if os(iOS)
import Foundation
import Testing
import UIKit
@testable import Catbird

@MainActor
@Suite("Transcript read tracker scene state", .serialized)
struct ChatTranscriptReadTrackerTests {
  private final class SceneToken {}

  /// A private center: UIKit observers on the default one expect real scenes.
  private let center = NotificationCenter()

  private final class Recorder {
    var eligibility: [Bool] = []
    var markReadCount = 0
  }

  private func makeTracker(_ recorder: Recorder) -> ChatTranscriptReadTracker {
    ChatTranscriptReadTracker(
      setEligible: { recorder.eligibility.append($0) },
      markRead: { recorder.markReadCount += 1 }
    )
  }

  private func settle() async throws {
    try await Task.sleep(for: ChatReadGate.settleDelay + .milliseconds(250))
  }

  /// Observers run on the main queue; let it drain.
  private func deliver() async throws {
    try await Task.sleep(for: .milliseconds(50))
  }

  @Test("Will-deactivate ends read eligibility")
  func willDeactivateEndsEligibility() async throws {
    let recorder = Recorder()
    let tracker = makeTracker(recorder)
    let scene = SceneToken()
    tracker.observeScene(scene, isActive: true, center: center)
    tracker.update(isOnScreen: true, isAtBottom: true)
    try await settle()
    #expect(tracker.isEligible)
    #expect(recorder.markReadCount == 1)

    center.post(name: UIScene.willDeactivateNotification, object: scene)

    try await deliver()
    #expect(!tracker.isEligible)
    #expect(recorder.eligibility.last == false)

    // A later snapshot while inactive must not restore eligibility.
    tracker.update(isOnScreen: true, isAtBottom: true)
    #expect(!tracker.isEligible)
  }

    @Test("A locked app reads nothing, and reads again once unlocked")
    func lockedAppDoesNotMarkRead() async throws {
      let suite = "ChatTranscriptReadTrackerTests.\(UUID().uuidString)"
      let store = AppLockPreferenceStore(
        keychain: FakeAppLockKeychain(), accessGroup: "test.blue.catbird.shared",
        legacyDefaults: try #require(UserDefaults(suiteName: suite)))
      defer { UserDefaults().removePersistentDomain(forName: suite) }
      store.setEnabled(true)
      let lock = AppLockCoordinator(
        preferenceStore: store, authenticator: FakeAppLockAuthenticator(outcomes: [.success]))
      let recorder = Recorder()
      let tracker = ChatTranscriptReadTracker(
        appLock: lock,
        setEligible: { recorder.eligibility.append($0) },
        markRead: { recorder.markReadCount += 1 })

      tracker.observeScene(SceneToken(), isActive: true, center: center)
      tracker.update(isOnScreen: true, isAtBottom: true)
      try await settle()
      #expect(!tracker.isEligible)
      #expect(recorder.markReadCount == 0)

      #expect(await lock.unlock())
      try await settle()
      #expect(tracker.isEligible)
      #expect(recorder.markReadCount == 1)

      lock.lockNow()
      #expect(!tracker.isEligible)
      tracker.incomingMessageArrived()
      #expect(recorder.markReadCount == 1)
    }

  @Test("Becoming active again marks read once")
  func reactivationMarksRead() async throws {
    let recorder = Recorder()
    let tracker = makeTracker(recorder)
    let scene = SceneToken()
    tracker.observeScene(scene, isActive: true, center: center)
    tracker.update(isOnScreen: true, isAtBottom: true)
    try await settle()
    center.post(name: UIScene.didEnterBackgroundNotification, object: scene)
    try await deliver()
    #expect(!tracker.isEligible)
    let before = recorder.markReadCount

    center.post(name: UIScene.didActivateNotification, object: scene)

    try await deliver()
    #expect(tracker.isEligible)
    #expect(recorder.markReadCount == before + 1)
  }

  @Test("Another scene's notifications are ignored")
  func otherSceneIgnored() async throws {
    let recorder = Recorder()
    let tracker = makeTracker(recorder)
    let scene = SceneToken()
    let otherScene = SceneToken()
    tracker.observeScene(scene, isActive: true, center: center)
    tracker.update(isOnScreen: true, isAtBottom: true)
    try await settle()
    center.post(name: UIScene.willDeactivateNotification, object: otherScene)
    try await deliver()
    #expect(tracker.isEligible)
    withExtendedLifetime(scene) {}
  }
}
#endif
