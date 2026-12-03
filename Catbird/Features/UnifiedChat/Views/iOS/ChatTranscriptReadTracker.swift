#if os(iOS)
import UIKit

/// Runs a `ChatReadGate` for one transcript: feeds it the transcript's on-screen,
/// bottom and scene state, runs its debounce, and carries out its effects on the
/// data source.
@MainActor
final class ChatTranscriptReadTracker {
  private var gate = ChatReadGate()
  private var settleTask: Task<Void, Never>?
  private let setEligible: (Bool) -> Void
  private let markRead: () -> Void
  private weak var scene: UIScene?
  private var sceneObservers: [NSObjectProtocol] = []

  init(setEligible: @escaping (Bool) -> Void, markRead: @escaping () -> Void) {
    self.setEligible = setEligible
    self.markRead = markRead
  }

  isolated deinit {
    settleTask?.cancel()
    for observer in sceneObservers { NotificationCenter.default.removeObserver(observer) }
  }

  var isEligible: Bool { gate.isEligible }

  /// Follows activation of the scene that shows the transcript.
  func attach(to scene: UIScene?) {
    guard scene !== self.scene else { return }
    for observer in sceneObservers { NotificationCenter.default.removeObserver(observer) }
    sceneObservers = []
    self.scene = scene
    guard let scene else { return }
    let center = NotificationCenter.default
    for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification] {
      sceneObservers.append(center.addObserver(forName: name, object: scene, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.sceneActivationChanged() }
      })
    }
  }

  /// Re-checks the read condition with the transcript's current state.
  func update(isOnScreen: Bool, isAtBottom: Bool) {
    var conditions = gate.conditions
    conditions.isOnScreen = isOnScreen
    conditions.isAtBottom = isAtBottom
    conditions.isSceneActive = scene?.activationState == .foregroundActive
    perform(gate.update(conditions))
  }

  /// A message from someone else landed in the transcript.
  func incomingMessageArrived() {
    perform(gate.incomingMessageArrived())
  }

  private func sceneActivationChanged() {
    var conditions = gate.conditions
    conditions.isSceneActive = scene?.activationState == .foregroundActive
    perform(gate.update(conditions))
  }

  private func perform(_ effects: [ChatReadGate.Effect]) {
    for effect in effects {
      switch effect {
      case .scheduleSettle:
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self] in
          try? await Task.sleep(for: ChatReadGate.settleDelay)
          guard !Task.isCancelled, let self else { return }
          self.settleTask = nil
          self.perform(self.gate.settleElapsed())
        }
      case .cancelSettle:
        settleTask?.cancel()
        settleTask = nil
      case .setEligible(let eligible):
        setEligible(eligible)
      case .markRead:
        markRead()
      }
    }
  }
}
#endif
