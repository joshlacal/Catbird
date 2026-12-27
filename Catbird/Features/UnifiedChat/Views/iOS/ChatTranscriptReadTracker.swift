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
  private var notificationCenter = NotificationCenter.default
  /// Set from the scene notifications themselves: inside
  /// `willDeactivateNotification` UIKit still reports `.foregroundActive`, so
  /// re-reading `activationState` there would never see the scene go inactive.
  private var isSceneActive = false
    /// The transcript stays mounted under the lock screen, where nobody is reading it.
    private let appLock: AppLockCoordinator
    private var lockObserver: UUID?

    init(
      appLock: AppLockCoordinator = AppStateManager.shared.appLock,
      setEligible: @escaping (Bool) -> Void, markRead: @escaping () -> Void
    ) {
      self.appLock = appLock
    self.setEligible = setEligible
    self.markRead = markRead
      lockObserver = appLock.addLockStateObserver { [weak self] _ in
        guard let self else { return }
        self.sceneActivationChanged(isActive: self.isSceneActive)
      }
  }

  isolated deinit {
    settleTask?.cancel()
    for observer in sceneObservers { notificationCenter.removeObserver(observer) }
      if let lockObserver { appLock.removeLockStateObserver(lockObserver) }
  }

  var isEligible: Bool { gate.isEligible }

  /// Follows activation of the scene that shows the transcript.
  func attach(to scene: UIScene?) {
    guard scene !== self.scene else { return }
    self.scene = scene
    observeScene(scene, isActive: scene?.activationState == .foregroundActive)
  }

  /// Starts following `sceneObject`'s activation notifications from a known
  /// state. `attach(to:)` passes the window scene; tests pass a stand-in and
  /// their own notification center.
  func observeScene(
    _ sceneObject: AnyObject?, isActive: Bool, center: NotificationCenter = .default
  ) {
    for observer in sceneObservers { notificationCenter.removeObserver(observer) }
    sceneObservers = []
    notificationCenter = center
    isSceneActive = sceneObject != nil && isActive
    guard let sceneObject else { return }
    let transitions: [(Notification.Name, Bool)] = [
      (UIScene.didActivateNotification, true),
      (UIScene.willDeactivateNotification, false),
      (UIScene.didEnterBackgroundNotification, false)
    ]
    for (name, isActive) in transitions {
      sceneObservers.append(center.addObserver(forName: name, object: sceneObject, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.sceneActivationChanged(isActive: isActive) }
      })
    }
  }

  /// Re-checks the read condition with the transcript's current state.
  func update(isOnScreen: Bool, isAtBottom: Bool) {
    var conditions = gate.conditions
    conditions.isOnScreen = isOnScreen
    conditions.isAtBottom = isAtBottom
      conditions.isSceneActive = isSceneActive && !appLock.isLocked
    perform(gate.update(conditions))
  }

  /// A message from someone else landed in the transcript.
  func incomingMessageArrived() {
    perform(gate.incomingMessageArrived())
  }

  private func sceneActivationChanged(isActive: Bool) {
    isSceneActive = isActive
    var conditions = gate.conditions
      conditions.isSceneActive = isActive && !appLock.isLocked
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
