//
//  BirdSpinner.swift
//  Catbird
//
//  A tactile living 3D Catbird mascot rendered by RealityKit (virtual camera,
//  transparent background). Articulates the continuous neck, wings,
//  tail and feet. Layers
//  organic songbird micro-life (blinks, snappy avian saccades, curious
//  double-takes, Z-roll head-cocks, breathing, glint lead, and BirdVoice-synced
//  beak chirps) with quiet contextual moods, earned one-shot emotes, drag-to-look,
//  and a discoverable head-scritch petting Easter egg.
//
//  Reduce Motion shows a still front three-quarter pose (`BirdPose.rest`).
//  That three-quarter pose is his rest pose, and the static launch art
//  (`LaunchIcon`) is a capture of the live model in it. He starts there and
//  holds still until the art has faded out, so the still image becomes the
//  live bird without a jump. Change the pose, the lighting or the model and
//  the art must be captured again: `tools/bird-art/capture.sh`.
//
//  The bird is drawn on a stage larger than the view's own frame (`1.4×`), so
//  a turned beak or hop overhangs the frame instead of being cut off at its
//  edge. Layout and touches still use the frame.
//
//  As `.companion` he keeps someone company on a friendly empty screen instead
//  of standing in for progress: he hops once silently to say hello (unless
//  `greetsOnAppear` is false), drifts into a cozy sleepy loaf after sustained
//  untouched idle, and is hidden from VoiceOver where the words do the talking.
//
//  Debug playground: `simctl launch <udid> blue.catbird -BirdSpinnerPlayground 1`
//  (add `-BirdSpinnerPinYaw 30 -BirdSpinnerPinPitch 0 -BirdSpinnerPinRoll 16
//  -BirdSpinnerPinBlink 1 -BirdSpinnerPinDroop 53 -BirdSpinnerPinSquint 1
//  -BirdSpinnerPinBeak 1` to hold an exact expression, or
//  `-BirdSpinnerPlaygroundArt onion` to lay the launch art over him).
//

#if os(iOS)
import Combine
import UIKit
#endif
import OSLog
import RealityKit
import SwiftUI

struct BirdSpinner: View {
  /// What the bird is doing on screen.
  enum Role: Sendable {
    /// Standing in for progress. Announced to VoiceOver as "Loading".
    case loading
    /// Keeping a friendly screen company. Decorative: hidden from VoiceOver.
    case companion
  }

  /// How the bird first comes into view.
  enum Arrival: Sendable {
    /// Already on his perch, as in the launch art.
    case perched
    /// Flies in from the viewer's left and lands. Under Reduce Motion he is
    /// simply there.
    case fliesIn
  }

  private var perchWidth: CGFloat?
  var size: CGFloat = 120
  var role: Role = .loading
  var mood: BirdMood = .neutral
  var emote: BirdEmoteTrigger?
  var attention: BirdAttentionTarget?
  /// Honored when `role == .companion`. Pass `false` when handing off directly
  /// from the launch screen so the bird does not double-hop.
  var greetsOnAppear: Bool = true
  /// How the companion comes to a wide perch. Flying in needs room to either
  /// side, so it only applies with a `perchWidth`.
  var arrival: Arrival = .perched
  /// Called once the live bird has replaced the static art and may move.
  var onAwake: (@MainActor () -> Void)?

  #if DEBUG
  fileprivate var debugBridge: BirdSpinnerDebugBridge?
  #endif

  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  private var reduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }
  @Environment(\.scenePhase) private var scenePhase
  @State private var stageID = UUID()
  @State private var appearanceSequence: UInt64 = 0
  @State private var motion = BirdSpinnerMotion()
  @State private var hasStageLease = false
  @State private var hasRendered = false
  /// Set once the bird has been let onto his perch, so a stage rebuilt after
  /// a memory warning shows him there instead of flying him in again.
  @State private var hasLanded = false
  @State private var isVisible = false
  @State private var reloadToken = 0
  @State private var retryAttempt = 0
  @State private var installFailed = false
  @State private var retryTask: Task<Void, Never>?

  init(
    size: CGFloat = 120,
    role: Role = .loading,
    perchWidth: CGFloat? = nil,
    mood: BirdMood = .neutral,
    emote: BirdEmoteTrigger? = nil,
    attention: BirdAttentionTarget? = nil,
    greetsOnAppear: Bool = true,
    arrival: Arrival = .perched,
    onAwake: (@MainActor () -> Void)? = nil
  ) {
    self.perchWidth = perchWidth
    self.arrival = arrival
    self.size = size
    self.role = role
    self.mood = mood
    self.emote = emote
    self.attention = attention
    self.greetsOnAppear = greetsOnAppear
    self.onAwake = onAwake
  }

  #if DEBUG
    fileprivate init(
      size: CGFloat = 120,
      role: Role = .loading,
      perchWidth: CGFloat? = nil,
      mood: BirdMood = .neutral,
      emote: BirdEmoteTrigger? = nil,
      attention: BirdAttentionTarget? = nil,
      greetsOnAppear: Bool = true,
      arrival: Arrival = .perched,
      debugBridge: BirdSpinnerDebugBridge?,
      onAwake: (@MainActor () -> Void)? = nil
    ) {
      self.perchWidth = perchWidth
      self.arrival = arrival
      self.size = size
      self.role = role
      self.mood = mood
      self.emote = emote
      self.attention = attention
      self.greetsOnAppear = greetsOnAppear
      self.debugBridge = debugBridge
      self.onAwake = onAwake
    }
  #endif

  /// The width of the stage when the bird is to fly in across it.
  private var flightWidth: CGFloat? {
    guard arrival == .fliesIn, role == .companion, !reduceMotion, !hasLanded else { return nil }
    return perchWidth
  }

  private var shouldMountStage: Bool {
    !UnitTestHost.isActive() && isVisible && hasStageLease && scenePhase != .background && size > 0
  }

  var body: some View {
    Color.clear
      .frame(width: size, height: size)
      .overlay {
        if shouldMountStage {
          stage
        }
      }
      .overlay {
        // Same art as the static launch screen, held until the 3D bird has
        // drawn settled frames into a valid viewport (and shown seamlessly
        // whenever the 3D stage is evicted or suspended for memory safety).
        // A bird that is about to fly in must not be seen on the perch first.
        if !hasRendered, flightWidth == nil {
          Image("LaunchIcon")
            .resizable()
            .scaledToFit()
            .transition(.opacity)
        }
      }
      .contentShape(Rectangle())
      .gesture(dragGesture, isEnabled: !reduceMotion)
      .onTapGesture(coordinateSpace: .local) { point in
        guard !reduceMotion else { return }
        motion.poke()
        if point.x < size * 0.32, point.y < size * 0.6 {
          motion.flickTail()
        }
      }
      .modifier(BirdSpinnerHoverModifier(
        isEnabled: !reduceMotion,
        viewSize: size,
        onHover: { point in motion.hover(at: point, viewSize: size) },
        onHoverEnded: { motion.hoverEnded() }
      ))
      .onAppear {
        isVisible = true
        appearanceSequence = BirdSpinnerStageRegistry.shared.nextAppearanceSequence()
        retryAttempt = 0
        installFailed = false
        syncMotionConfiguration()
        #if DEBUG
        debugBridge?.attach(motion)
        #endif
        if scenePhase != .background {
          acquireStageLease()
        }
      }
      .onDisappear {
        isVisible = false
        releaseStageLease()
        motion.setPaused(true)
        motion.release()
        #if DEBUG
        debugBridge?.detach(motion)
        #endif
      }
      .onChange(of: scenePhase) { _, phase in
        switch phase {
        case .background:
          releaseStageLease()
          motion.setPaused(true)
        case .active:
          BirdSpinnerStageRegistry.shared.didEnterForeground()
          motion.setPaused(!isVisible || size <= 0)
          if isVisible {
            retryAttempt = 0
            if !hasStageLease {
              acquireStageLease()
            } else {
              retryInstallIfNeeded(immediate: true)
            }
          }
        case .inactive:
          motion.setPaused(true)
        @unknown default:
          motion.setPaused(true)
        }
      }
      .onChange(of: size) { _, newSize in
        motion.setPaused(scenePhase != .active || !isVisible || newSize <= 0)
      }
      .onChange(of: reduceMotion) { _, newValue in
        motion.setReduceMotion(newValue)
      }
      .onChange(of: role) { _, newRole in
        motion.setRole(newRole)
      }
      .onChange(of: mood) { _, newMood in
        motion.setMood(newMood)
      }
      .onChange(of: attention) { _, newAttention in
        motion.setAttention(newAttention)
      }
      .onChange(of: emote?.id) { _, _ in
        if let trigger = emote {
          motion.play(trigger.emote)
        }
      }
      .modifier(BirdSpinnerAccessibility(role: role))
  }

  /// The 3D bird. Wider than the view's frame by `stageScale` and centred on
  /// it, so it overhangs evenly; it takes no touches of its own.
  private var stage: some View {
    BirdStageView(
      motion: motion,
      reduceMotion: reduceMotion,
      onPrepareInstall: prepareStageInstall
    )
    .id(reloadToken)
    .frame(
      width: max(perchWidth ?? 0, size * BirdSpinnerMotion.stageScale),
      height: size * BirdSpinnerMotion.stageScale
    )
    // The empty perch fades in, and then he flies to it.
    .opacity(flightWidth != nil && !hasRendered ? 0 : 1)
    .allowsHitTesting(false)
  }

  @MainActor
  private func prepareStageInstall() {
    motion.perchStyle = perchWidth == nil ? .compact : .wide
    let fliesIn = flightWidth != nil
    let shouldGreet = role == .companion && greetsOnAppear && !fliesIn
    syncMotionConfiguration()
    if let flightWidth {
      motion.awaitArrival(acrossStageWidth: flightWidth, birdSize: size)
    }
    #if DEBUG
    debugBridge?.attach(motion)
    #endif
    motion.onFirstFrame = {
      installFailed = false
      retryAttempt = 0
      retryTask?.cancel()
      retryTask = nil
      // The art fades on SwiftUI's clock, which at launch can start well
      // after the 3D scene's. The bird keeps still until the fade has
      // really finished, so nothing moves under the art.
      withAnimation(Motion.exit) {
        hasRendered = true
      } completion: {
        guard isVisible, hasStageLease, hasRendered else { return }
        hasLanded = true
        motion.wake()
        onAwake?()
        if shouldGreet { motion.greet() }
      }
    }
    motion.onInstallFailed = {
      installFailed = true
      retryInstallIfNeeded(immediate: false)
    }
  }

  private func acquireStageLease() {
    let order = appearanceSequence > 0
      ? appearanceSequence
      : BirdSpinnerStageRegistry.shared.nextAppearanceSequence()
    appearanceSequence = order
    let granted = BirdSpinnerStageRegistry.shared.acquire(id: stageID, order: order) { leased in
      if leased {
        guard isVisible, scenePhase != .background else {
          BirdSpinnerStageRegistry.shared.release(id: stageID)
          return
        }
        retryAttempt = 0
        installFailed = false
        hasStageLease = true
      } else {
        retryTask?.cancel()
        retryTask = nil
        installFailed = false
        hasStageLease = false
        hasRendered = false
        motion.teardown()
      }
    }
    hasStageLease = granted
    if !granted {
      hasRendered = false
    }
  }

  private func releaseStageLease() {
    retryTask?.cancel()
    retryTask = nil
    installFailed = false
    BirdSpinnerStageRegistry.shared.release(id: stageID)
    hasStageLease = false
    hasRendered = false
    motion.teardown()
  }

  private func retryInstallIfNeeded(immediate: Bool) {
    guard installFailed, isVisible, hasStageLease, scenePhase == .active,
          let delayMs = BirdSpinnerRenderBudgetPolicy.retryDelayMilliseconds(forAttempt: retryAttempt)
    else {
      return
    }
    retryTask?.cancel()
    if immediate {
      installFailed = false
      retryAttempt += 1
      reloadToken &+= 1
    } else {
      retryTask = Task {
        try? await Task.sleep(for: .milliseconds(delayMs))
        guard !Task.isCancelled, installFailed, isVisible, hasStageLease, scenePhase == .active else {
          return
        }
        installFailed = false
        retryAttempt += 1
        reloadToken &+= 1
      }
    }
  }

  private var dragGesture: some Gesture {
    DragGesture(minimumDistance: 2)
      .onChanged { value in
        motion.dragged(at: value.location, viewSize: size, allowPetting: size >= 64)
      }
      .onEnded { _ in motion.release() }
  }

  private func syncMotionConfiguration() {
    motion.setRole(role)
    motion.setReduceMotion(reduceMotion)
    motion.setMood(mood)
    motion.setAttention(attention)
    motion.setPaused(scenePhase != .active || !isVisible || size <= 0)
  }
}

// MARK: - Stage Registry (Concurrency & Memory Budget)

/// Coordinates live 3D rendering leases across all mounted `BirdSpinner` views
/// so overlapping sheets (such as `LoginView` over an empty tab) or memory
/// warnings never stack multiple `CoreRE` / Metal engines or leave blank holes.
@MainActor
final class BirdSpinnerStageRegistry {
  static let shared = BirdSpinnerStageRegistry()

  private var policy: BirdSpinnerRenderBudgetPolicy
  private var listeners: [UUID: @MainActor (Bool) -> Void] = [:]
  private var appearanceCounter: UInt64 = 0
  private var memoryObserverTask: Task<Void, Never>?

  private init() {
    #if os(iOS)
    let defaultCapacity = UIDevice.current.userInterfaceIdiom == .pad ? 2 : 1
    #else
    let defaultCapacity = 2
    #endif
    self.policy = BirdSpinnerRenderBudgetPolicy(baseCapacity: defaultCapacity)
    startMemoryMonitoring()
  }

  deinit {
    memoryObserverTask?.cancel()
  }

  func nextAppearanceSequence() -> UInt64 {
    appearanceCounter &+= 1
    return appearanceCounter
  }

  func acquire(
    id: UUID,
    order: UInt64,
    onLeaseChanged: @escaping @MainActor (Bool) -> Void
  ) -> Bool {
    listeners[id] = onLeaseChanged
    let decision = policy.requestStage(id: id, order: order)
    for evictedID in decision.evicted where evictedID != id {
      listeners[evictedID]?(false)
    }
    return policy.activeStageIDs.contains(id)
  }

  func release(id: UUID) {
    listeners[id] = nil
    let decision = policy.releaseStage(id: id)
    apply(decision)
  }

  func didEnterForeground() {
    let decision = policy.handleForegroundActive()
    apply(decision)
  }

  func handleMemoryWarning() {
    let decision = policy.handleMemoryWarning()
    apply(decision)
  }

  #if DEBUG
  func setDebugMinimumCapacity(_ minimum: Int?) {
    let decision = policy.setDebugMinimumCapacity(minimum)
    apply(decision)
  }
  #endif

  private func apply(_ decision: BirdSpinnerStageDecision) {
    for evictedID in decision.evicted {
      listeners[evictedID]?(false)
    }
    if decision.shouldPurgeAssetCache {
      BirdSpinnerAssets.purgeCachedResources()
    }
    for activatedID in decision.activated {
      listeners[activatedID]?(true)
    }
  }

  private func startMemoryMonitoring() {
    #if os(iOS)
    memoryObserverTask = Task { [weak self] in
      for await _ in NotificationCenter.default.notifications(
        named: UIApplication.didReceiveMemoryWarningNotification
      ) {
        await MainActor.run {
          self?.handleMemoryWarning()
        }
      }
    }
    #endif
  }
}

// MARK: - Platform Stage Host

/// Dedicated platform stage wrapper (avoids inline `#if` inside SwiftUI modifier chains).
/// On iOS, uses `ARView(cameraMode: .nonAR, automaticallyConfigureSession: false)` so
/// RealityKit never initializes an `ARSession` or `RealityFusion` `EnvironmentProbeConsumer`
/// localized anchor loop, and deterministically dismantles its Metal/CoreRE scene on unmount.
private struct BirdStageView: View {
  let motion: BirdSpinnerMotion
  let reduceMotion: Bool
  let onPrepareInstall: @MainActor () -> Void

  var body: some View {
    #if os(iOS)
    BirdARStageView(
      motion: motion,
      reduceMotion: reduceMotion,
      onPrepareInstall: onPrepareInstall
    )
    #else
    BirdRealityStageView(
      motion: motion,
      reduceMotion: reduceMotion,
      onPrepareInstall: onPrepareInstall
    )
    #endif
  }
}

#if os(iOS)
private struct BirdARStageView: UIViewRepresentable {
  let motion: BirdSpinnerMotion
  let reduceMotion: Bool
  let onPrepareInstall: @MainActor () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeUIView(context: Context) -> ARView {
    let arView = ARView(
      frame: .zero,
      cameraMode: .nonAR,
      automaticallyConfigureSession: false
    )
    arView.environment.background = .color(.clear)
    arView.environment.lighting.resource = nil
    arView.environment.reverb = .noReverb
    arView.environment.sceneUnderstanding.options = []
    arView.renderOptions = [
      .disableAREnvironmentLighting,
      .disableCameraGrain,
      .disableDepthOfField,
      .disableMotionBlur,
      .disableGroundingShadows,
      .disableFaceMesh,
      .disablePersonOcclusion,
    ]
    arView.isOpaque = false
    arView.backgroundColor = .clear
    arView.isUserInteractionEnabled = false

    context.coordinator.startInstallIfNeeded(
      in: arView,
      motion: motion,
      onPrepareInstall: onPrepareInstall
    )
    return arView
  }

  func updateUIView(_ uiView: ARView, context: Context) {
    motion.setReduceMotion(reduceMotion)
    context.coordinator.startInstallIfNeeded(
      in: uiView,
      motion: motion,
      onPrepareInstall: onPrepareInstall
    )
  }

  static func dismantleUIView(_ uiView: ARView, coordinator: Coordinator) {
    coordinator.teardown(arView: uiView)
  }

  @MainActor
  final class Coordinator {
    private let ownerID = UUID()
    private var hasStartedInstall = false
    private var installTask: Task<Void, Never>?
    private weak var motion: BirdSpinnerMotion?

    deinit {
      installTask?.cancel()
    }

    func startInstallIfNeeded(
      in arView: ARView,
      motion: BirdSpinnerMotion,
      onPrepareInstall: @escaping @MainActor () -> Void
    ) {
      guard !hasStartedInstall else { return }
      hasStartedInstall = true
      self.motion = motion
      let ownerID = self.ownerID
      motion.claimStageOwner(ownerID)
      installTask = Task { [weak arView, weak motion] in
        guard let arView, let motion, !Task.isCancelled else { return }
        onPrepareInstall()
        await motion.install(in: arView, owner: ownerID)
      }
    }

    func teardown(arView: ARView) {
      installTask?.cancel()
      installTask = nil
      hasStartedInstall = false
      motion?.teardown(ifOwnedBy: ownerID)
      motion = nil
      arView.scene.anchors.removeAll()
    }
  }
}
#else
private struct BirdRealityStageView: View {
  let motion: BirdSpinnerMotion
  let reduceMotion: Bool
  let onPrepareInstall: @MainActor () -> Void
  @State private var ownerID = UUID()

  var body: some View {
    RealityView { content in
      content.camera = .virtual
      onPrepareInstall()
      await motion.install(in: &content, owner: ownerID)
    } update: { _ in
      motion.setReduceMotion(reduceMotion)
    } placeholder: {
      Color.clear
    }
    .onDisappear {
      motion.teardown(ifOwnedBy: ownerID)
    }
  }
}
#endif

// MARK: - Accessibility & Platform Modifiers

private struct BirdSpinnerAccessibility: ViewModifier {
  let role: BirdSpinner.Role

  @ViewBuilder
  func body(content: Content) -> some View {
    switch role {
    case .loading:
      content
        .accessibilityElement()
        .accessibilityLabel(Text("Loading", comment: "Accessibility label for the 3D bird loading spinner."))
        .accessibilityAddTraits(.updatesFrequently)
    case .companion:
      content.accessibilityHidden(true)
    }
  }
}

/// Native macOS subtle pointer hover gaze bias, isolated in its own modifier so
/// there is never an inline `#if` inside SwiftUI modifier chains.
private struct BirdSpinnerHoverModifier: ViewModifier {
  let isEnabled: Bool
  let viewSize: CGFloat
  let onHover: @MainActor (CGPoint) -> Void
  let onHoverEnded: @MainActor () -> Void

  func body(content: Content) -> some View {
    #if os(macOS)
    content.onContinuousHover { phase in
      guard isEnabled else { return }
      switch phase {
      case .active(let location):
        onHover(location)
      case .ended:
        onHoverEnded()
      }
    }
    #else
    content
    #endif
  }
}

// MARK: - Motion Host

/// Per-instance motion host, advanced once per rendered frame. Deliberately
/// not `@Observable`: the 60/120 Hz frame loop must never invalidate SwiftUI bodies.
@MainActor
final class BirdSpinnerMotion {
  /// Called once, on the first rendered frame after the model and studio IBL
  /// are installed and the view is active.
  var onFirstFrame: (@MainActor () -> Void)?
  /// Called if loading the model or building the studio IBL fails (e.g. Metal
  /// background GPU restriction) so the host can keep `LaunchIcon` visible and
  /// retry automatically once active.
  var onInstallFailed: (@MainActor () -> Void)?

  private static let logger = Logger(subsystem: "blue.catbird", category: "BirdSpinner")

  private var core = BirdMotionCore()
  private var bird: Entity?
  private var rig: BirdRig?
  var perchStyle: BirdPerch.Style = .compact
  private var perch: BirdPerch?
  #if os(iOS)
  private var rigAnchor: AnchorEntity?
  private var sceneSubscription: (any Cancellable)?
  #else
  private var subscription: EventSubscription?
  #endif
  private var installGeneration: UInt64 = 0
  private var activeStageOwner: UUID?
  private var renderedFrameCount = 0
  private var hasValidViewport: (@MainActor () -> Bool)?
  private var hasAppliedRestPose = false
  private var isConstrainedPower = false
  private var powerThrottleAccumulator: Float = 0
  private var powerMonitorTask: Task<Void, Never>?

  #if DEBUG
  var onDiagnosticsReady: (@MainActor (BirdRigDiagnostics) -> Void)?

  /// Launch-arg pinned pose for deterministic screenshots & `tools/bird-art/capture.sh`.
  /// When `BirdSpinnerArtCapture` is active, locks strictly to `BirdPose.rest` so
  /// white and black matte frames match pixel-for-pixel across the 6 s capture window.
  private static let launchPinnedPose: BirdPose? = {
    let defaults = UserDefaults.standard
    if defaults.string(forKey: BirdSpinnerArtCapture.argument) != nil {
      return .rest
    }
    let keys = [
      "BirdSpinnerPinYaw", "BirdSpinnerPinPitch", "BirdSpinnerPinRoll",
      "BirdSpinnerPinBlink", "BirdSpinnerPinDroop", "BirdSpinnerPinSquint",
      "BirdSpinnerPinBeak",
    ]
    guard keys.contains(where: { defaults.object(forKey: $0) != nil }) else { return nil }
    let yawDeg = defaults.object(forKey: "BirdSpinnerPinYaw") != nil
      ? defaults.float(forKey: "BirdSpinnerPinYaw")
      : 30
    return BirdPose.pinned(
      yaw: yawDeg * .pi / 180,
      pitch: defaults.float(forKey: "BirdSpinnerPinPitch") * .pi / 180,
      roll: defaults.float(forKey: "BirdSpinnerPinRoll") * .pi / 180,
      blink: defaults.float(forKey: "BirdSpinnerPinBlink"),
      lidDroopDeg: defaults.float(forKey: "BirdSpinnerPinDroop"),
      happySquint: defaults.float(forKey: "BirdSpinnerPinSquint"),
      beakOpen: defaults.float(forKey: "BirdSpinnerPinBeak")
    )
  }()

  private var statFrames = 0
  private var statTime: Float = 0

  /// Logs the instance's render-loop rate every 2 s (DEBUG builds only).
  private func recordFrame(delta: Float) {
    statFrames += 1
    statTime += delta
    guard statTime >= 2 else { return }
    let fps = Float(statFrames) / statTime
    Self.logger.debug("BirdSpinner fps=\(fps, format: .fixed(precision: 1), privacy: .public)")
    statFrames = 0
    statTime = 0
  }
  #endif

  /// Long lens for the three-quarter silhouette. The model is one unit tall.
  private static let cameraDistance: Float = 11
  private static let frameFieldOfView: Float = 7.05
  /// The extra stage gives the wing tips and raised tail room to move.
  static let stageScale: CGFloat = 1.4
  /// Room for a spread wing beyond the edge of the stage, in bird heights.
  private static let wingClearance: Float = 0.7
  /// The stage's field of view: wider than the frame's by `stageScale`, so
  /// the bird is drawn exactly as large as it would be in the frame alone.
  private static let fieldOfView: Float = {
    let half = tan(frameFieldOfView * .pi / 360) * Float(stageScale)
    return 2 * atan(half) * 180 / .pi
  }()
  /// Exposure of the studio environment, in stops.
  private static let lightExponent: Float = 0.83
  private static let beakLightExponent: Float = 0.62

  init() {
    #if DEBUG
    core.pinnedPose = Self.launchPinnedPose
    #endif
  }

  deinit {
    powerMonitorTask?.cancel()
  }

  // MARK: Configuration

  func setRole(_ role: BirdSpinner.Role) {
    core.role = role
  }

  func setReduceMotion(_ reduceMotion: Bool) {
    if core.reduceMotion != reduceMotion {
      core.reduceMotion = reduceMotion
      hasAppliedRestPose = false
    }
  }

  func setPaused(_ paused: Bool) {
    core.isPaused = paused
  }

  func setMood(_ mood: BirdMood) {
    core.setMood(mood)
  }

  func setAttention(_ attention: BirdAttentionTarget?) {
    core.setAttention(attention)
  }

  /// Starts the bird moving. Called once the static art has faded out.
  func wake() {
    core.wake()
    hasAppliedRestPose = false
  }

  /// Keeps the bird off stage until `wake()` and then flies him in from
  /// beyond the left edge of a stage `stageWidth` points wide.
  func awaitArrival(acrossStageWidth stageWidth: CGFloat, birdSize: CGFloat) {
    guard birdSize > 0 else { return }
    // The frame shows this many bird heights from top to bottom.
    let frameHeight = 2 * Self.cameraDistance * tan(Self.frameFieldOfView * .pi / 360)
    let halfStage = Float(stageWidth / birdSize) * frameHeight / 2
    core.awaitArrival(from: halfStage + Self.wingClearance)
    hasAppliedRestPose = false
  }

  // MARK: RealityKit Installation & Teardown

  /// Claims ownership synchronously on mount so a dismantled prior stage
  /// cannot tear down a replacement stage before its async install begins.
  func claimStageOwner(_ owner: UUID) {
    activeStageOwner = owner
  }

  /// Releases the active scene subscription, anchor, rig, and power observer,
  /// and invalidates any in-flight asynchronous install so torn-down or evicted
  /// views never leak entities or callbacks. Pass `ifOwnedBy` from stage
  /// dismantle hooks so an old dismantled stage never tears down a replacement
  /// stage that already took ownership.
  func teardown(ifOwnedBy owner: UUID? = nil) {
    if let owner, activeStageOwner != owner {
      return
    }
    activeStageOwner = nil
    installGeneration &+= 1
    clearSceneState()
    onFirstFrame = nil
    onInstallFailed = nil
  }

  private func clearSceneState() {
    #if os(iOS)
    sceneSubscription?.cancel()
    sceneSubscription = nil
    rigAnchor?.removeFromParent()
    rigAnchor = nil
    #else
    subscription = nil
    #endif
    powerMonitorTask?.cancel()
    powerMonitorTask = nil
    bird = nil
    perch = nil
    rig = nil
    hasValidViewport = nil
    renderedFrameCount = 0
    hasAppliedRestPose = false
    powerThrottleAccumulator = 0
    core.isAwake = false
  }

  #if os(iOS)
  func install(in arView: ARView, owner: UUID) async {
    activeStageOwner = owner
    installGeneration &+= 1
    let generation = installGeneration
    clearSceneState()

    // The bird is on the launch screen, so his voice is warm before anything can use it.
    BirdVoice.prepare()

    let loadedBird: Entity
    let studioEnv: EnvironmentResource
    let beakEnv: EnvironmentResource
    do {
      // Require BOTH the model AND its studio IBL environments to succeed so we
      // never fade out `LaunchIcon` over an unlit/black or missing 3D bird.
      let resources = try await BirdSpinnerAssets.loadInstallResources()
      loadedBird = resources.bird
      studioEnv = resources.studio
      beakEnv = resources.beak
    } catch {
      guard !Task.isCancelled, generation == installGeneration else { return }
      Self.logger.error("BirdSpinner install deferred: \(error.localizedDescription, privacy: .public)")
      onInstallFailed?()
      return
    }

    guard !Task.isCancelled, generation == installGeneration else { return }

      let rigRoot = await buildRigRoot(
        loadedBird: loadedBird,
        studioEnv: studioEnv,
        beakEnv: beakEnv,
        generation: generation
      )
      guard let rigRoot else { return }

    // Reuse one deterministic world anchor at the origin (zero ARKit /
    // RealityFusion localized probe anchors).
    arView.scene.anchors.removeAll()
    let anchor = AnchorEntity(world: .zero)
    anchor.addChild(rigRoot)
    arView.scene.addAnchor(anchor)
    rigAnchor = anchor
    hasValidViewport = { [weak arView] in
      guard let arView else { return false }
      return arView.window != nil
        && arView.bounds.width >= 1
        && arView.bounds.height >= 1
        && !arView.isHidden
    }

    startPowerStateMonitoring()
    sceneSubscription = arView.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
      MainActor.assumeIsolated {
        self?.apply(delta: Float(event.deltaTime))
      }
    }
  }
  #else
  func install(in content: inout RealityViewCameraContent, owner: UUID) async {
    activeStageOwner = owner
    installGeneration &+= 1
    let generation = installGeneration
    clearSceneState()

    // The bird is on the launch screen, so his voice is warm before anything can use it.
    BirdVoice.prepare()

    let loadedBird: Entity
    let studioEnv: EnvironmentResource
    let beakEnv: EnvironmentResource
    do {
      // Require BOTH the model AND its studio IBL environments to succeed so we
      // never fade out `LaunchIcon` over an unlit/black or missing 3D bird.
      let resources = try await BirdSpinnerAssets.loadInstallResources()
      loadedBird = resources.bird
      studioEnv = resources.studio
      beakEnv = resources.beak
    } catch {
      guard !Task.isCancelled, generation == installGeneration else { return }
      Self.logger.error("BirdSpinner install deferred: \(error.localizedDescription, privacy: .public)")
      onInstallFailed?()
      return
    }

    guard !Task.isCancelled, generation == installGeneration else { return }

      let rigRoot = await buildRigRoot(
        loadedBird: loadedBird,
        studioEnv: studioEnv,
        beakEnv: beakEnv,
        generation: generation
      )
      guard let rigRoot else { return }

    content.add(rigRoot)
    hasValidViewport = { true }
    startPowerStateMonitoring()
    subscription = content.subscribe(to: SceneEvents.Update.self) { [weak self] event in
      MainActor.assumeIsolated {
        self?.apply(delta: Float(event.deltaTime))
      }
    }
  }
  #endif

  private func buildRigRoot(
    loadedBird: Entity,
    studioEnv: EnvironmentResource,
    beakEnv: EnvironmentResource,
    generation: UInt64
  ) async -> Entity? {
    // A missing optional prop should never block the sign-in screen.
    var prop: BirdPerch?
    do {
      prop = try await BirdPerch.load(perchStyle)
    } catch {
      Self.logger.error("Perch unavailable: \(error.localizedDescription, privacy: .public)")
    }
    guard !Task.isCancelled, generation == installGeneration else { return nil }
    self.perch = prop
    self.bird = loadedBird
    let boundRig = BirdRig(bird: loadedBird)
    self.rig = boundRig

    #if DEBUG
    onDiagnosticsReady?(boundRig.diagnostics)
    #endif

    let rigRoot = Entity()
    rigRoot.addChild(loadedBird)

    // All light is image-based: the environment carries Blender's sky,
    // softbox, rim and soft sun (see BirdSpinnerLighting).
    let studio = Entity()
    studio.components.set(ImageBasedLightComponent(
      source: .single(studioEnv), intensityExponent: Self.lightExponent))
    rigRoot.addChild(studio)
    loadedBird.components.set(ImageBasedLightReceiverComponent(imageBasedLight: studio))

    if let prop {
      rigRoot.addChild(prop.root)
      prop.root.components.set(ImageBasedLightReceiverComponent(imageBasedLight: studio))
    }

    // The beak is lit by its own environment so the sky does not fog it.
    // Attaching to the parent `Beak` Xform propagates hierarchically to
    // `BeakUpper`, `BeakLower`, and `BeakThroat`; fall back to matching prefix
    // if a custom asset places beak halves directly under `Catbird`.
    let beakStudio = Entity()
    beakStudio.components.set(
      ImageBasedLightComponent(source: .single(beakEnv), intensityExponent: Self.beakLightExponent)
    )
    rigRoot.addChild(beakStudio)
    if let beakParent = loadedBird.findEntity(named: BirdSpinnerAssets.beakName) {
      beakParent.components.set(ImageBasedLightReceiverComponent(imageBasedLight: beakStudio))
    } else {
      Self.attachBeakIBLByPrefix(in: loadedBird, studio: beakStudio)
    }

    let camera = PerspectiveCamera()
    camera.camera.fieldOfViewInDegrees = Self.fieldOfView
    camera.camera.fieldOfViewOrientation = .vertical
    camera.position = [0, 0, Self.cameraDistance]
    rigRoot.addChild(camera)

    // Always write exact `BirdPose.rest` unconditionally before adding to the
    // scene so the first rendered frame matches `LaunchIcon` even if paused.
    loadedBird.orientation =
      simd_quatf(angle: BirdPose.forwardTilt, axis: [1, 0, 0])
      * simd_quatf(angle: 52 * .pi / 180, axis: [0, 1, 0])
    applyPose(core.idlePose, to: loadedBird)
    hasAppliedRestPose = true
    return rigRoot
  }

  private static func attachBeakIBLByPrefix(in entity: Entity, studio: Entity) {
    if entity.name.hasPrefix(BirdSpinnerAssets.beakName) {
      entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: studio))
      return
    }
    for child in entity.children {
      attachBeakIBLByPrefix(in: child, studio: studio)
    }
  }

  private func startPowerStateMonitoring() {
    refreshPowerState()
    powerMonitorTask?.cancel()
    powerMonitorTask = Task { [weak self] in
      await withTaskGroup(of: Void.self) { group in
        group.addTask { [weak self] in
          for await _ in NotificationCenter.default.notifications(
            named: Notification.Name.NSProcessInfoPowerStateDidChange
          ) {
            await MainActor.run { self?.refreshPowerState() }
          }
        }
        group.addTask { [weak self] in
          for await _ in NotificationCenter.default.notifications(
            named: ProcessInfo.thermalStateDidChangeNotification
          ) {
            await MainActor.run { self?.refreshPowerState() }
          }
        }
      }
    }
  }

  private func refreshPowerState() {
    let info = ProcessInfo.processInfo
    let thermal = info.thermalState
    isConstrainedPower = info.isLowPowerModeEnabled
      || thermal == .serious
      || thermal == .critical
  }

  // MARK: Gestures & Emotes

  /// Tracks drag-to-look and disambiguates gentle crown rubs into petting bliss.
  func dragged(at location: CGPoint, viewSize: CGFloat, allowPetting: Bool) {
    let effects = core.pointerDragged(
      locationX: Float(location.x),
      locationY: Float(location.y),
      viewSize: Float(viewSize),
      allowPetting: allowPetting
    )
    if effects.hapticLight {
      PlatformHaptics.light()
      PlatformHaptics.prepare(.soft)
    }
    if effects.hapticSoft {
      PlatformHaptics.soft()
    }
    if effects.hapticPetPurr {
      PlatformHaptics.softImpact(intensity: 0.40)
    }
  }

  /// Releases an active drag or pet gesture.
  func release() {
    core.releaseDrag()
  }

  /// Native macOS subtle pointer hover gaze.
  func hover(at location: CGPoint, viewSize: CGFloat) {
    core.pointerHovered(
      locationX: Float(location.x),
      locationY: Float(location.y),
      viewSize: Float(viewSize)
    )
  }

  func hoverEnded() {
    core.hoverEnded()
  }

  /// Says hello with a silent hop, once the launch art has finished fading.
  func greet() {
    core.triggerGreet()
  }

  /// Direct user poke: bounces, reflex-blinks, and syncs the beak jaw to the
  /// exact `BirdVoice.Sound` take selected by `CatbirdFeedback`. Rapid 3rd taps
  /// within 1.4 s escalate into a joyful double-hop flutter.
  func poke(feedback: Bool = true, explicitSound: BirdVoice.Sound? = nil) {
    guard !core.reduceMotion else { return }
    let escalated = core.registerPokeTap()
    let chirpSound: BirdVoice.Sound?
    if let explicitSound {
      if feedback {
        PlatformHaptics.light()
        BirdVoice.play(explicitSound)
      }
      chirpSound = explicitSound
    } else if feedback {
      chirpSound = CatbirdFeedback.play(.birdPoke, preferring: escalated ? .peep3 : nil)
    } else {
      chirpSound = nil
    }
    core.triggerPoke(escalatedToFlutter: escalated, chirpSound: chirpSound)
  }

  func flickTail() {
    core.flickTail()
  }

  /// Plays an earned one-shot `BirdEmote` triggered from SwiftUI.
  func play(_ emote: BirdEmote) {
    guard !core.reduceMotion else { return }
    switch emote {
    case .greet:
      greet()
    case .happy(let feedback):
      let sound = feedback.flatMap { CatbirdFeedback.play($0) }
      core.triggerHappy(chirpSound: sound)
    case .poke(let sound):
      poke(feedback: true, explicitSound: sound)
    }
  }

  // MARK: Debug Playground Controls

  #if DEBUG
  func debugTriggerBlink(double: Bool = false) { core.triggerBlink(double: double) }
  func debugTriggerDoubleTake() { core.triggerDoubleTake() }
  func debugTriggerFlutter() {
    let sound = CatbirdFeedback.play(.birdPoke, preferring: .peep3)
    core.triggerPoke(escalatedToFlutter: true, chirpSound: sound)
  }
  func debugTriggerSleepyLoaf() { core.triggerSleepyLoafNow() }
  func debugTriggerWakeRuffle() { core.triggerWakeRuffle() }
  func debugTriggerPet() { core.triggerSimulatedPet() }
  func debugPlaySoundAndChirp(_ sound: BirdVoice.Sound) {
    PlatformHaptics.light()
    BirdVoice.play(sound)
    core.startChirp(sound: sound)
  }
  func debugSetTimeScale(_ scale: Float) { core.timeScale = scale }
  func debugSetManualPose(_ pose: BirdPose?) {
    core.debugManualPose = pose
    hasAppliedRestPose = false
  }
  #endif

  // MARK: Frame Loop

  private func revealWhenReady(delta rawDelta: Float) {
    let viewportReady = hasValidViewport?() ?? true
    if rawDelta > 0 && viewportReady {
      renderedFrameCount += 1
    }

    if BirdSpinnerRenderBudgetPolicy.shouldRevealLiveBird(
      renderedFrames: renderedFrameCount,
      hasValidViewport: viewportReady,
      isPaused: core.isPaused
    ), let onFirstFrame {
      self.onFirstFrame = nil
      onFirstFrame()
    }
  }

  private func apply(delta rawDelta: Float) {
    guard let bird else { return }
    #if DEBUG
      if rawDelta > 0 { recordFrame(delta: rawDelta) }
    #endif

    // Do not reveal or advance while backgrounded/off-screen; keep LaunchIcon
    // covering until settled frames have rendered into a valid non-zero viewport.
    if core.isPaused { return }

    revealWhenReady(delta: rawDelta)

    if core.reduceMotion {
      perch?.update(delta: 0, reduceMotion: true)
    }
    // Under Reduce Motion or before wake, apply exact rest pose once and stop writing.
    if core.reduceMotion || !core.isAwake {
      if !hasAppliedRestPose {
        applyPose(core.idlePose, to: bird)
        hasAppliedRestPose = true
      }
      return
    }
    hasAppliedRestPose = false

    // Under Low Power Mode or .serious/.critical thermal state, throttle step rate to 30 Hz.
    let stepDelta: Float
    if isConstrainedPower && rawDelta > 0 && !core.isDragging {
      powerThrottleAccumulator += rawDelta
      guard powerThrottleAccumulator >= (1.0 / 30.0) else { return }
      stepDelta = powerThrottleAccumulator
      powerThrottleAccumulator = 0
    } else {
      powerThrottleAccumulator = 0
      stepDelta = rawDelta
    }

    perch?.update(delta: stepDelta, reduceMotion: core.pinnedPose != nil)
    let (pose, effects) = core.step(delta: stepDelta)
    if let moment = effects.deferredFeedback {
      if let sound = CatbirdFeedback.play(moment) {
        core.startChirp(sound: sound)
      }
    }
    applyPose(pose, to: bird)
  }

  private func applyPose(_ pose: BirdPose, to bird: Entity) {
    // The body rig carries the whole model when a hop or flight calls for it.
    rig?.apply(pose)
  }
}

// MARK: - Playground & Art Capture

#if DEBUG
  /// Lightweight non-frame-loop bridge so `BirdSpinnerPlayground` can send debug
  /// triggers and read one-shot `BirdRigDiagnostics` without observing frame ticks.
  @MainActor
  @Observable
  private final class BirdSpinnerDebugBridge {
    var diagnostics: BirdRigDiagnostics?
    private weak var motion: BirdSpinnerMotion?

    func attach(_ motion: BirdSpinnerMotion) {
      self.motion = motion
      motion.onDiagnosticsReady = { [weak self] diag in
        self?.diagnostics = diag
      }
    }

    func detach(_ motion: BirdSpinnerMotion) {
      if self.motion === motion {
        self.motion = nil
      }
    }

    func triggerBlink(double: Bool = false) { motion?.debugTriggerBlink(double: double) }
    func triggerDoubleTake() { motion?.debugTriggerDoubleTake() }
    func triggerGreet() { motion?.play(.greet) }
    func triggerHappy(withTipSound: Bool) {
      motion?.play(.happy(feedback: withTipSound ? .supportThanks : nil))
    }
    func triggerPoke() { motion?.poke() }
    func triggerFlutter() { motion?.debugTriggerFlutter() }
    func triggerPet() { motion?.debugTriggerPet() }
    func triggerSleepyLoaf() { motion?.debugTriggerSleepyLoaf() }
    func triggerWakeRuffle() { motion?.debugTriggerWakeRuffle() }
    func playSound(_ sound: BirdVoice.Sound) { motion?.debugPlaySoundAndChirp(sound) }
    func setTimeScale(_ scale: Float) { motion?.debugSetTimeScale(scale) }
    func setManualPose(_ pose: BirdPose?) { motion?.debugSetManualPose(pose) }
  }

  // The debug playground lists every tuning control in one screen.
  // swiftlint:disable type_body_length
  /// Debug screen for tuning the 3D bird's moods, emotes, lip-sync, and rig joints.
  struct BirdSpinnerPlayground: View {
    @Environment(\.catbirdTheme) private var theme

    @State private var size: CGFloat = 220
    @State private var mood: BirdMood = .neutral
    @State private var slowMotion = false
    @State private var showInspector = false
    @State private var manualOverride = false
    @State private var manualBlink: Float = 0
    @State private var manualDroop: Float = 0
    @State private var manualSquint: Float = 0
    @State private var manualBeak: Float = 0
    @State private var manualRollDeg: Float = 0
    /// `-BirdSpinnerPlaygroundSingle 1` shows only the main instance, for
    /// measuring the cost of one spinner.
    @State private var showsSizes = !UserDefaults.standard.bool(forKey: "BirdSpinnerPlaygroundSingle")
    @State private var bridge = BirdSpinnerDebugBridge()
    /// `-BirdSpinnerPlaygroundFlyIn 1` starts on the sign-in screen's wide
    /// perch with the bird flying in. The Fly In button replays it.
    @State private var fliesIn = UserDefaults.standard.bool(forKey: "BirdSpinnerPlaygroundFlyIn")
    @State private var flight = 0
    @State private var stageWidth: CGFloat = 0

    private let art = UserDefaults.standard.string(forKey: "BirdSpinnerPlaygroundArt")

    var body: some View {
      NavigationStack {
        ScrollView {
          VStack(spacing: Space.x3l) {
            stagePreview
            moodSection
            triggersSection
            inspectorSection
            sizingSection
            Text(verbatim: "Drag to look · rub crown to pet · tap to poke")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          }
          .padding(.vertical, Space.xxl)
          .padding(.horizontal, Space.screenMargin)
          .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
          proxy.size.width
        } action: { width in
          stageWidth = width
        }
        .navigationTitle(Text(verbatim: "Bird Spinner"))
      }
      .onAppear {
        BirdSpinnerStageRegistry.shared.setDebugMinimumCapacity(4)
      }
      .onDisappear {
        BirdSpinnerStageRegistry.shared.setDebugMinimumCapacity(nil)
      }
      .onChange(of: slowMotion) { _, isSlow in
        bridge.setTimeScale(isSlow ? 0.25 : 1.0)
      }
    }

    @ViewBuilder
    private var stagePreview: some View {
      if fliesIn && stageWidth == 0 {
        // Wait for the width, or he would be shown perched before flying in.
        Color.clear.frame(width: size, height: size)
      } else {
        livePreview
      }
    }

    private var livePreview: some View {
      BirdSpinner(
        size: size,
        role: .companion,
        perchWidth: fliesIn && stageWidth > 0 ? stageWidth : nil,
        mood: mood,
        greetsOnAppear: false,
        arrival: fliesIn ? .fliesIn : .perched,
        debugBridge: bridge
      )
      .id(flight)
      .opacity(art == "png" ? 0 : 1)
      .overlay {
        // `-BirdSpinnerPlaygroundArt png|onion` lays the static launch
        // art over the live bird, to check the two line up.
        if art != nil {
          Image("LaunchIcon")
            .resizable()
            .scaledToFit()
            .opacity(art == "onion" ? 0.5 : 1)
            .allowsHitTesting(false)
        }
      }
      .accessibilityIdentifier("birdSpinner.main")
    }

    private var moodSection: some View {
      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdSectionHeader(title: Text(verbatim: "Mood"))
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Space.sm) {
            ForEach(BirdMood.allCases, id: \.self) { candidate in
              CatbirdChip(
                title: Text(verbatim: candidate.rawValue.capitalized),
                isSelected: mood == candidate
              ) {
                manualOverride = false
                bridge.setManualPose(nil)
                mood = candidate
              }
            }
          }
        }
      }
      .padding(Space.lg)
      .catbirdCard(.panel)
    }

    private var triggersSection: some View {
      VStack(alignment: .leading, spacing: Space.md) {
        HStack {
          CatbirdSectionHeader(title: Text(verbatim: "Emotes & Audio Sync"))
          Spacer()
          Toggle(isOn: $slowMotion) {
            Text(verbatim: "0.25× Slow-Mo")
              .appFont(AppTextRole.caption)
          }
          .labelsHidden()
          Text(verbatim: "0.25×")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }

        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 108), spacing: Space.sm)],
          spacing: Space.sm
        ) {
          triggerButton("Blink") { bridge.triggerBlink(double: false) }
          triggerButton("Double Blink") { bridge.triggerBlink(double: true) }
          triggerButton("Double-Take") { bridge.triggerDoubleTake() }
          triggerButton("Greet") { bridge.triggerGreet() }
          triggerButton("Happy") { bridge.triggerHappy(withTipSound: false) }
          triggerButton("Happy + Tip") { bridge.triggerHappy(withTipSound: true) }
          triggerButton("Poke") { bridge.triggerPoke() }
          triggerButton("Flutter") { bridge.triggerFlutter() }
          triggerButton("Fly In") {
            fliesIn = true
            flight += 1
          }
          triggerButton("Pet") { bridge.triggerPet() }
          triggerButton("Sleepy Loaf") { bridge.triggerSleepyLoaf() }
          triggerButton("Wake Ruffle") { bridge.triggerWakeRuffle() }
          triggerButton("Peep 1") { bridge.playSound(.peep1) }
          triggerButton("Peep 2") { bridge.playSound(.peep2) }
          triggerButton("Peep 3") { bridge.playSound(.peep3) }
          triggerButton("Tock") { bridge.playSound(.refreshTock2) }
          triggerButton("Chip") { bridge.playSound(.refresh2) }
        }
      }
      .padding(Space.lg)
      .catbirdCard(.panel)
    }

    private func triggerButton(_ title: String, action: @escaping () -> Void) -> some View {
      Button {
        manualOverride = false
        bridge.setManualPose(nil)
        action()
      } label: {
        Text(verbatim: title)
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.catbird(.tonal, size: .sm))
    }

    private var inspectorSection: some View {
      DisclosureGroup(isExpanded: $showInspector) {
        VStack(alignment: .leading, spacing: Space.md) {
          if let diag = bridge.diagnostics {
            VStack(alignment: .leading, spacing: Space.xs) {
              Text(verbatim: "Joints (\(diag.boundJointNames.count)): \(diag.boundJointNames.joined(separator: ", "))")
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.secondary))
              if !diag.missingJointNames.isEmpty {
                Text(verbatim: "Missing: \(diag.missingJointNames.joined(separator: ", "))")
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(theme.semantic(.warning))
              }
              Text(verbatim: "Materials (\(diag.materialNames.count)): \(diag.materialNames.joined(separator: ", "))")
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.secondary))
            }
          }

          Toggle(isOn: $manualOverride) {
            Text(verbatim: "Manual Joint Override")
              .appFont(AppTextRole.subheadline)
          }
          .onChange(of: manualOverride) { _, enabled in
            applyManualSliders(enabled: enabled)
          }

          if manualOverride {
            manualSlider("Blink", value: $manualBlink, range: 0...1)
            manualSlider("Lid Droop (°)", value: $manualDroop, range: 0...53)
            manualSlider("Happy Squint", value: $manualSquint, range: 0...1)
            manualSlider("Beak Open", value: $manualBeak, range: 0...1)
            manualSlider("Roll (°)", value: $manualRollDeg, range: -20...20)
            Button {
              manualBlink = 0
              manualDroop = 0
              manualSquint = 0
              manualBeak = 0
              manualRollDeg = 0
              applyManualSliders(enabled: true)
            } label: {
              Text(verbatim: "Reset to Rest Pose")
            }
            .buttonStyle(.catbird(.outline, size: .sm))
          }
        }
        .padding(.top, Space.sm)
      } label: {
        Text(verbatim: "Rig Inspector")
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
      }
      .padding(Space.lg)
      .catbirdCard(.panel)
    }

    private func manualSlider(
      _ label: String,
      value: Binding<Float>,
      range: ClosedRange<Float>
    ) -> some View {
      VStack(alignment: .leading, spacing: Space.xs) {
        HStack {
          Text(verbatim: label).appFont(AppTextRole.caption)
          Spacer()
          Text(verbatim: String(format: "%.2f", value.wrappedValue))
            .appFont(AppTextRole.caption.monospaced())
            .foregroundStyle(theme.text(.secondary))
        }
        Slider(value: value, in: range) {
          Text(verbatim: label)
        }
        .onChange(of: value.wrappedValue) { _, _ in
          applyManualSliders(enabled: manualOverride)
        }
      }
    }

    private func applyManualSliders(enabled: Bool) {
      guard enabled else {
        bridge.setManualPose(nil)
        return
      }
      bridge.setManualPose(
        BirdPose.pinned(
          yaw: BirdPose.restYaw,
          pitch: 0,
          roll: manualRollDeg * .pi / 180,
          blink: manualBlink,
          lidDroopDeg: manualDroop,
          happySquint: manualSquint,
          beakOpen: manualBeak
        )
      )
    }

    private var sizingSection: some View {
      VStack(spacing: Space.md) {
        Slider(value: $size, in: 60...320) {
          Text(verbatim: "Size")
        }
        Toggle(isOn: $showsSizes) {
          Text(verbatim: "Show small sizes")
            .appFont(AppTextRole.subheadline)
        }
        if showsSizes {
          HStack(spacing: Space.xxl) {
            BirdSpinner(size: 48)
            BirdSpinner(size: 80)
            BirdSpinner(size: 120)
          }
        }
      }
      .padding(Space.lg)
      .catbirdCard(.panel)
    }
  }
  // swiftlint:enable type_body_length

  #Preview("Bird spinner") {
    BirdSpinnerPlayground()
  }

  /// The bird alone in his rest pose on a flat backdrop, at the launch screen's
  /// size, for capturing the static launch art: `tools/bird-art/capture.sh`
  /// photographs it on white and on black and recovers the transparency.
  ///
  /// `simctl launch <udid> blue.catbird -BirdSpinnerArtCapture white|black`
  struct BirdSpinnerArtCapture: View {
    static let argument = "BirdSpinnerArtCapture"
    /// The launch screen shows the art at 250pt.
    static let size: CGFloat = 250

    static var backdrop: Color? {
      switch UserDefaults.standard.string(forKey: argument) {
      case "white": .white
      case "black": .black
      default: nil
      }
    }

    let backdrop: Color

    var body: some View {
      // Centred on the whole screen, not the safe area: matte.swift crops the
      // middle of the screenshot.
      ZStack {
        backdrop
        BirdSpinner(size: Self.size)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .ignoresSafeArea()
    }
  }
#endif
