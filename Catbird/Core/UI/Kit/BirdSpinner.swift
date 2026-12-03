//
//  BirdSpinner.swift
//  Catbird
//
//  A tactile loading indicator: the 3D Catbird mascot rendered by RealityKit
//  (virtual camera, transparent background). The bird pivots about the centre
//  of its head and looks around: idle, it glances in different directions
//  with a slight forward tilt and a gentle bob; drag, and it follows your
//  finger (up, down, left, right); tap, and it looks at you and bounces.
//  Reduce Motion shows a still front three-quarter pose.
//
//  That three-quarter pose is his rest pose, and the static launch art
//  (`LaunchIcon`) is a capture of the live model in it. He starts there and
//  holds still until the art has faded out, so the still image becomes the
//  live bird without a jump. Change the pose, the lighting or the model and
//  the art must be captured again: `tools/bird-art/capture.sh`.
//
//  The bird is drawn on a stage larger than the view's own frame, so a beak
//  turned all the way to one side overhangs the frame instead of being cut
//  off at its edge. Layout and touches still use the frame.
//
//  As `.companion` he keeps someone company on an empty screen instead of
//  standing in for progress: he hops once to say hello and is hidden from
//  VoiceOver, where the words on screen do the talking.
//
//  Debug playground: `simctl launch <udid> blue.catbird -BirdSpinnerPlayground 1`
//  (add `-BirdSpinnerPinYaw 55 -BirdSpinnerPinPitch 0` to hold one pose,
//  `-BirdSpinnerPlaygroundArt onion` to lay the launch art over him).
//

import OSLog
import RealityKit
import SwiftUI

struct BirdSpinner: View {
  /// What the bird is doing on screen.
  enum Role: Sendable {
    /// Standing in for progress. Announced to VoiceOver as "Loading".
    case loading
    /// Keeping an empty screen company. Decorative: hidden from VoiceOver.
    case companion
  }

  var size: CGFloat = 120
  var role: Role = .loading
  /// Called once the live bird has replaced the static art and may move.
  var onAwake: (@MainActor () -> Void)?

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var motion = BirdSpinnerMotion()
  @State private var hasRendered = false


  var body: some View {
    Color.clear
      .frame(width: size, height: size)
      .overlay { stage }
      .overlay {
        // Same art as the static launch screen, held until the 3D bird has
        // drawn its first frame, so a cold launch never shows a blank square.
        if !hasRendered {
          Image("LaunchIcon")
            .resizable()
            .scaledToFit()
            .transition(.opacity)
        }
      }
      .contentShape(Rectangle())
      .gesture(dragGesture, isEnabled: !reduceMotion)
      .onTapGesture { if !reduceMotion { motion.bounce() } }
      .onAppear { motion.reduceMotion = reduceMotion }
      .modifier(BirdSpinnerAccessibility(role: role))
  }

  /// The 3D bird. Wider than the view's frame by `stageScale` and centred on
  /// it, so it overhangs evenly; it takes no touches of its own.
  private var stage: some View {
    RealityView { content in
      content.camera = .virtual
      content.environment = .default
      let greets = role == .companion
      motion.onFirstFrame = {
        // The art fades on SwiftUI's clock, which at launch can start well
        // after the 3D scene's. The bird keeps still until the fade has
        // really finished, so nothing moves under the art.
        withAnimation(Motion.exit) {
          hasRendered = true
        } completion: {
          motion.wake()
          onAwake?()
          if greets { motion.greet() }
        }
      }
      await motion.install(in: &content)
    } update: { _ in
      motion.reduceMotion = reduceMotion
    } placeholder: {
      Color.clear
    }
    .frame(width: size * BirdSpinnerMotion.stageScale, height: size * BirdSpinnerMotion.stageScale)
    .allowsHitTesting(false)
  }

  private var dragGesture: some Gesture {
    DragGesture(minimumDistance: 2)
      .onChanged { value in motion.look(at: value.location, viewSize: size) }
      .onEnded { _ in motion.release() }
  }
}

// MARK: - Accessibility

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

// MARK: - Motion

/// Per-instance motion state, advanced once per rendered frame. Deliberately
/// not `@Observable`: the frame loop must not invalidate SwiftUI bodies.
@MainActor
final class BirdSpinnerMotion {
  var reduceMotion = false
  /// Called once, on the first rendered frame after the model is in the scene.
  var onFirstFrame: (@MainActor () -> Void)?
  /// False while the static art still covers him: he holds the rest pose and
  /// his clock does not run.
  private var isAwake = false

  /// Starts the bird moving. Called once the static art has faded out.
  func wake() {
    isAwake = true
  }

  /// Which way the bird is looking, coarsely; a change while dragging ticks.
  private enum Facing: Equatable {
    case front, left, right, upward, downward
  }

  /// A damped spring's stiffness (1/s²) and damping ratio.
  private struct Spring {
    let stiffness: Float
    let dampingRatio: Float
    var damping: Float { 2 * stiffness.squareRoot() * dampingRatio }
  }

  // MARK: Tuning
  /// Furthest the head turns left/right and up/down while following a finger.
  private let maxYaw: Float = 55 * .pi / 180
  private let maxPitch: Float = 38 * .pi / 180
  /// Range of the idle glances, kept well inside the drag limits.
  private let idleYaw: Float = 32 * .pi / 180
  private let idlePitch: Float = 16 * .pi / 180
  /// How long each idle glance is held, in seconds.
  private let idleHold: ClosedRange<Float> = 1.1...2.6
  /// Forward tilt (top toward the viewer) in radians.
  private let forwardTilt: Float = 0.10
  /// Rest pose: beak turned 30° toward the viewer's right. The pose of the
  /// launch art, of the first frame, and of Reduce Motion.
  private static let restYaw: Float = 30 * .pi / 180
  /// How long he keeps perfectly still after waking, in seconds: a few
  /// frames, so the first movement never lands on the art's last frame.
  private static let stillness: Float = 0.1
  private let bobAmplitude: Float = 0.025
  private let bobPeriod: Float = 2.6
  /// Snappy while a finger leads, softer for idle glances.
  private let followSpring = Spring(stiffness: 140, dampingRatio: 0.8)
  private let idleSpring = Spring(stiffness: 34, dampingRatio: 0.75)

  // MARK: State
  private var yaw: Float = BirdSpinnerMotion.restYaw
  private var pitch: Float = 0
  private var yawRate: Float = 0
  private var pitchRate: Float = 0
  private var targetYaw: Float = BirdSpinnerMotion.restYaw
  private var targetPitch: Float = 0
  /// Seconds until the next idle glance.
  private var holdRemaining: Float = 1.2
  private var clock: Float = 0
  private var bounceAge: Float?
  /// Seconds until a companion's hello hop, once the art has faded.
  private var greetingIn: Float?
  private var isDragging = false
  private var facing: Facing = .front

  private var bird: Entity?
  private var subscription: EventSubscription?

  #if DEBUG
  /// `-BirdSpinnerPinYaw <degrees> -BirdSpinnerPinPitch <degrees>` holds every
  /// bird at one look, for screenshots of a known pose. The art capture screen
  /// pins the rest pose.
  private static let pinnedLook: SIMD2<Float>? = {
    let defaults = UserDefaults.standard
    if defaults.string(forKey: BirdSpinnerArtCapture.argument) != nil { return SIMD2(restYaw, 0) }
    guard defaults.object(forKey: "BirdSpinnerPinYaw") != nil
      || defaults.object(forKey: "BirdSpinnerPinPitch") != nil else { return nil }
    return SIMD2(defaults.float(forKey: "BirdSpinnerPinYaw"), defaults.float(forKey: "BirdSpinnerPinPitch")) * (.pi / 180)
  }()
  private static let logger = Logger(subsystem: "blue.catbird", category: "BirdSpinner")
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

  /// Camera sits on +Z looking at the origin; the bird is 1 unit tall.
  private static let cameraDistance: Float = 2.8
  /// Field of view across the view's own frame, in degrees: 1.5 units at the bird.
  private static let frameFieldOfView: Float = 30
  /// How much wider the rendered stage is than the view's frame. The beak tip
  /// is 0.87 units from the pivot; turned 55° it comes toward the camera and
  /// lands 0.86 units off-centre, and a nod puts it 0.80 below. The frame
  /// alone shows 0.75 either way; 1.4 shows 1.05, which also covers the
  /// spring's overshoot and a bounce's squash.
  static let stageScale: CGFloat = 1.4
  /// The stage's field of view: wider than the frame's by `stageScale`, so
  /// the bird is drawn exactly as large as it would be in the frame alone.
  private static let fieldOfView: Float = {
    let half = tan(frameFieldOfView * .pi / 360) * Float(stageScale)
    return 2 * atan(half) * 180 / .pi
  }()
  /// Exposure of the studio environment, in stops.
  private static let lightExponent: Float = 0.4

  func install(in content: inout RealityViewCameraContent) async {
    // The bird is on the launch screen, so his voice is warm before anything can use it.
    BirdVoice.prepare()
    guard let bird = try? await BirdSpinnerAssets.makeBird() else { return }
    let environment = try? await BirdSpinnerAssets.studioEnvironment()
    let beakEnvironment = try? await BirdSpinnerAssets.beakEnvironment()
    self.bird = bird

    let rig = Entity()
    rig.addChild(bird)

    // All light is image-based: the environment carries Blender's sky,
    // softbox, rim and soft sun (see BirdSpinnerLighting).
    if let environment {
      let studio = Entity()
      studio.components.set(ImageBasedLightComponent(
        source: .single(environment), intensityExponent: Self.lightExponent))
      rig.addChild(studio)
      bird.components.set(ImageBasedLightReceiverComponent(imageBasedLight: studio))
    }
    // The beak is lit by its own environment so the sky does not fog it.
    if let beakEnvironment, let beak = bird.findEntity(named: BirdSpinnerAssets.beakName) {
      let beakStudio = Entity()
      beakStudio.components.set(ImageBasedLightComponent(
        source: .single(beakEnvironment), intensityExponent: Self.lightExponent))
      rig.addChild(beakStudio)
      beak.components.set(ImageBasedLightReceiverComponent(imageBasedLight: beakStudio))
    }

    let camera = PerspectiveCamera()
    camera.camera.fieldOfViewInDegrees = Self.fieldOfView
    camera.position = [0, 0, Self.cameraDistance]
    rig.addChild(camera)

    content.add(rig)
    apply(delta: 0)
    subscription = content.subscribe(to: SceneEvents.Update.self) { [weak self] event in
      MainActor.assumeIsolated {
        self?.apply(delta: Float(event.deltaTime))
      }
    }
  }

  // MARK: Gestures

  /// Points the bird's gaze at a finger, given in the view's own coordinates.
  /// The head turns further the further the finger is from the centre, easing
  /// into its limits so a finger outside the view never snaps it around.
  func look(at location: CGPoint, viewSize: CGFloat) {
    if !isDragging {
      isDragging = true
      PlatformHaptics.light()
      PlatformHaptics.prepare(.soft)
    }
    let half = Float(max(viewSize, 1)) / 2
    let offsetX = (Float(location.x) - half) / half
    let offsetY = (Float(location.y) - half) / half
    // Positive yaw turns the beak (+Z) toward +X, the viewer's right; positive
    // pitch about X tips it down, so a finger below the centre looks down.
    targetYaw = maxYaw * tanh(offsetX * 1.2)
    targetPitch = maxPitch * tanh(offsetY * 1.2)
    tickIfFacingChanged()
  }

  /// Lets go: the bird holds the last look for a beat, then resumes glancing.
  func release() {
    isDragging = false
    holdRemaining = 0.7
  }

  /// Says hello with a silent hop, once the launch art has finished fading.
  func greet() {
    greetingIn = Self.stillness
  }

  /// Looks at the viewer and bounces. A poke gets a peep and a tap back; a
  /// bounce the bird starts himself (`feedback: false`) is silent.
  func bounce(feedback: Bool = true) {
    guard !reduceMotion else { return }
    bounceAge = 0
    targetYaw = 0
    targetPitch = 0
    holdRemaining = 1.4
    if feedback { CatbirdFeedback.play(.birdPoke) }
  }

  // MARK: Frame loop

  private func apply(delta rawDelta: Float) {
    guard let bird else { return }
    if rawDelta > 0, let onFirstFrame {
      self.onFirstFrame = nil
      onFirstFrame()
    }
    #if DEBUG
    if rawDelta > 0 { recordFrame(delta: rawDelta) }
    #endif
    let delta = min(rawDelta, 1 / 30)  // don't jump after a hitch or pause

    if reduceMotion || !isAwake {
      bird.transform = Transform(
        scale: .one,
        rotation: simd_quatf(angle: Self.restYaw, axis: [0, 1, 0])
          * simd_quatf(angle: forwardTilt, axis: [1, 0, 0]),
        translation: .zero)
      return
    }

    clock += delta
    #if DEBUG
    if let pinned = Self.pinnedLook, !isDragging {
      // Exactly the pinned look: no spring, no bob.
      bird.transform = Transform(
        scale: .one,
        rotation: simd_quatf(angle: pinned.x, axis: [0, 1, 0])
          * simd_quatf(angle: forwardTilt + pinned.y, axis: [1, 0, 0]),
        translation: .zero)
      return
    }
    #endif
    if let wait = greetingIn {
      greetingIn = wait > delta ? wait - delta : nil
      if greetingIn == nil { bounce(feedback: false) }
    }
    if !isDragging {
      holdRemaining -= delta
      if holdRemaining <= 0 { pickIdleGlance() }
    }

    let spring = isDragging ? followSpring : idleSpring
    step(&yaw, rate: &yawRate, toward: targetYaw, spring: spring, delta: delta)
    step(&pitch, rate: &pitchRate, toward: targetPitch, spring: spring, delta: delta)

    var scale = SIMD3<Float>(repeating: 1)
    var hop: Float = 0
    if var age = bounceAge {
      age += delta
      bounceAge = age < 1.2 ? age : nil
      // Squash first, then stretch, settling out; volume roughly preserved.
      let stretch = 1 - 0.22 * exp(-5.5 * age) * sin(17 * age)
      let squash = 1 / stretch.squareRoot()
      scale = [squash, stretch, squash]
      hop = 0.10 * exp(-6 * age) * max(0, sin(10 * age - 0.6))
    }

    // The bob starts from rest, after the art has faded.
    let bob = bobAmplitude * sin(max(0, clock - Self.stillness) * 2 * .pi / bobPeriod)
    // Pitch in the head's own frame, then turn: a nod stays a nod at any yaw.
    bird.transform = Transform(
      scale: scale,
      rotation: simd_quatf(angle: yaw, axis: [0, 1, 0])
        * simd_quatf(angle: forwardTilt + pitch, axis: [1, 0, 0]),
      translation: [0, bob + hop, 0])
  }

  /// Semi-implicit Euler step of a damped spring; stable at frame-rate steps.
  private func step(_ value: inout Float, rate: inout Float, toward target: Float, spring: Spring, delta: Float) {
    rate += (spring.stiffness * (target - value) - spring.damping * rate) * delta
    value += rate * delta
  }

  /// Chooses the next idle glance: often back at the viewer, otherwise
  /// somewhere new and clearly different from where it is looking now.
  private func pickIdleGlance() {
    holdRemaining = Float.random(in: idleHold)
    if abs(targetYaw) + abs(targetPitch) > 0.05, Float.random(in: 0...1) < 0.35 {
      targetYaw = 0
      targetPitch = 0
      return
    }
    var nextYaw: Float
    repeat {
      nextYaw = Float.random(in: -idleYaw...idleYaw)
    } while abs(nextYaw - targetYaw) < idleYaw * 0.5
    targetYaw = nextYaw
    targetPitch = Float.random(in: -idlePitch...idlePitch)
  }

  // MARK: Haptic ticks

  private func currentFacing() -> Facing {
    let horizontal = targetYaw / maxYaw
    let vertical = targetPitch / maxPitch
    guard max(abs(horizontal), abs(vertical)) > 0.5 else { return .front }
    if abs(horizontal) >= abs(vertical) { return horizontal > 0 ? .right : .left }
    return vertical > 0 ? .downward : .upward
  }

  /// A soft tick each time the dragged gaze swings into a new direction.
  private func tickIfFacingChanged() {
    let next = currentFacing()
    if next != facing {
      facing = next
      PlatformHaptics.soft()
    }
  }
}

// MARK: - Playground

#if DEBUG
/// Debug screen for trying the spinner at several sizes.
struct BirdSpinnerPlayground: View {
  @State private var size: CGFloat = 220
  /// `-BirdSpinnerPlaygroundSingle 1` shows only the main instance, for
  /// measuring the cost of one spinner.
  @State private var showsSizes = !UserDefaults.standard.bool(forKey: "BirdSpinnerPlaygroundSingle")
  private let art = UserDefaults.standard.string(forKey: "BirdSpinnerPlaygroundArt")

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 32) {
          BirdSpinner(size: size)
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
          Slider(value: $size, in: 60...320) {
            Text(verbatim: "Size")
          }
          .padding(.horizontal, 32)
          Toggle(isOn: $showsSizes) { Text(verbatim: "Show small sizes") }
            .padding(.horizontal, 32)
          if showsSizes {
            HStack(spacing: 24) {
              BirdSpinner(size: 44)
              BirdSpinner(size: 80)
              BirdSpinner(size: 120)
            }
          }
          Text(verbatim: "Drag to look around · tap to bounce")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
      }
      .navigationTitle(Text(verbatim: "Bird Spinner"))
    }
  }
}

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
