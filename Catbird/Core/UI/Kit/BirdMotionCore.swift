//
//  BirdMotionCore.swift
//  Catbird
//
//  Pure Swift deterministic motion, expression, audio-sync, and petting
//  classifier for the 3D Catbird mascot. Deliberately free of RealityKit
//  imports so every animation invariant can be pinned with fake-clock Swift
//  Testing unit tests.
//

import Foundation
import simd

// MARK: - Public SwiftUI API Vocabulary

/// Ambient posture and micro-life tempo for `BirdSpinner`. All four moods are
/// silent and stay strictly inside `docs/brand/10-delight.md`'s quiet company
/// contract.
enum BirdMood: String, Equatable, Hashable, Sendable, CaseIterable {
  /// Default calm presence: crisp avian glances, occasional subtle head-cocks,
  /// organic blinks. On `.companion` screens, drifts into a cozy sleepy loaf
  /// after sustained untouched idle.
  case neutral
  /// Alert and interested: slightly livelier saccades, gentle head-cock,
  /// occasional curious two-beat double-take, optionally biased by `attention`.
  case curious
  /// Contemplative wait for deliberate loads: unhurried upward-angled glances
  /// and calmer springs.
  case thinking
  /// Quiet rest: soft half-closed upper lids (`+46°`), slower bob and blinks,
  /// waking with a crisp silent feather ruffle on interaction.
  case sleepy
}

/// Earned, bounded one-shot expressions layered over the active `BirdMood`.
enum BirdEmote: Equatable, Hashable, Sendable, CaseIterable {
  /// Silent companion hello hop on screen entry.
  case greet
  /// Warm centered `◠ ◠` happy squint with a gentle hop. Pass
  /// `feedback: .supportThanks` on Support Catbird so `BirdSpinnerMotion`
  /// routes the haptic and 2-syllable nest hello once through `CatbirdFeedback`
  /// and syncs the beak jaw; `nil` stays silent with a closed beak.
  case happy(feedback: CatbirdFeedback.Moment? = nil)
  /// Direct user tap: bounce, reflex blink, and synced chirp. Three rapid taps
  /// within 1.4 s escalate internally into a playful double-hop flutter.
  case poke(sound: BirdVoice.Sound? = nil)

  static let allCases: [BirdEmote] = [.greet, .happy(), .poke()]
}

/// Declarative one-shot trigger token so SwiftUI views fire emotes cleanly via
/// `.onChange` without replaying on unrelated body updates.
struct BirdEmoteTrigger: Equatable, Sendable {
  let id: UInt64
  let emote: BirdEmote

  @MainActor private static var nextID: UInt64 = 0

  @MainActor
  static func fire(_ emote: BirdEmote) -> Self {
    nextID &+= 1
    return Self(id: nextID, emote: emote)
  }
}

/// Optional normalized gaze bias in the bird's view space (`x: -1` left to `+1`
/// right, `y: -1` up to `+1` down). Used for coarse focus attention (never
/// keystroke tracking).
struct BirdAttentionTarget: Equatable, Hashable, Sendable {
  var x: Float
  var y: Float

  init(x: Float, y: Float) {
    self.x = min(max(x, -1), 1)
    self.y = min(max(y, -1), 1)
  }

  static let center = BirdAttentionTarget(x: 0, y: 0)
  static let below = BirdAttentionTarget(x: 0, y: 0.40)
}

// MARK: - Output Pose & Side-Effect Requests

/// One frame of a hop, a flutter or the flight in to the perch. Distances
/// are in bird heights and angles in radians.
struct BirdHopFrame: Sendable {
  var scaleY: Float = 1
  /// Extra pitch of the head alone.
  var pitchRad: Float = 0
  var rise: Float = 0
  var travel: Float = 0
  var depth: Float = 0
  var heading: Float = 0
  var crouch: Float = 0
  var lean: Float = 0
  var airborne: Float = 0
  var tuck: Float = 0
  var reach: Float = 0
  var wing: Float = 0
  var tail: Float = 0
  var spread: Float = 0
  var stroke: Float = 0
  var wingBend: Float = 0
}

/// The breast rides on jointed legs, so it can sink and spring while the
/// toes stay on the perch. Chest and feather motion are independent of the
/// rigid face. Distances are in bird heights.
struct BirdBodyPose: Equatable, Sendable {
  /// Height of the whole bird above his standing place.
  var rise: Float = 0
  /// How far the folded wings lift off the flanks, 0 to 1.
  var wingLift: Float = 0
  var tailPitch: Float = 0
  var tailSwing: Float = 0
  var turn: Float = 0
  /// How far the breast sinks over the feet. Negative stretches the legs.
  var crouch: Float = 0
  /// Pitch of the body under a level head. Positive lifts the bill.
  var pitch: Float = 0
  /// 0 with the toes on the perch, 1 with the legs free of it.
  var airborne: Float = 0
  /// Free legs fold against the belly at 1 and hang at 0.
  var legTuck: Float = 0
  /// Free legs thrown forward to meet the perch.
  var legReach: Float = 0
  /// Travel of the whole bird toward the viewer's right.
  var travel: Float = 0
  /// Travel of the whole bird toward the viewer.
  var depth: Float = 0
  /// Turn of the whole bird into his line of flight.
  var heading: Float = 0
  /// 0 with the wings folded, 1 with the flight wings spread.
  var spread: Float = 0
  /// Wingbeat: 1 at the top of the upstroke, −1 at the bottom of the downstroke.
  var stroke: Float = 0
  /// The wingtips trail the stroke: 1 lagging high, −1 trailing low.
  var wingBend: Float = 0
}

/// Complete frame pose produced by `BirdMotionCore` and consumed by `BirdRig`.
struct BirdPose: Equatable, Sendable {
  /// Rest yaw (30° toward the viewer's right): launch art, first frame, and
  /// Reduce Motion pose.
  static let restYaw: Float = 30 * .pi / 180
  /// Constant subtle forward tilt (top toward the viewer) in radians.
  static let forwardTilt: Float = 0.10

  var yaw: Float
  var pitch: Float
  var roll: Float
  var offsetY: Float
  var scale: SIMD3<Float>
  var blinkL: Float          // 0 open .. 1 closed (+82° upper, -64° lower)
  var blinkR: Float
  var lidDroopDeg: Float     // 0° open .. 46° explicit sleepy .. 53° loaf
  var happySquint: Float     // 0 .. 1 staged centered `◠ ◠` squint
  var beakOpen: Float        // 0 closed .. 1 open (-6° upper, +22° lower)
  var gazeLead: SIMD2<Float> // (yawRad, pitchRad) clamped ±5° on Eye*Gaze

  var body = BirdBodyPose()

  static let rest = BirdPose(
    yaw: restYaw,
    pitch: 0,
    roll: 0,
    offsetY: 0,
    scale: .one,
    blinkL: 0,
    blinkR: 0,
    lidDroopDeg: 0,
    happySquint: 0,
    beakOpen: 0,
    gazeLead: .zero
  )

  static func pinned(
    yaw: Float,
    pitch: Float,
    roll: Float = 0,
    blink: Float = 0,
    lidDroopDeg: Float = 0,
    happySquint: Float = 0,
    beakOpen: Float = 0
  ) -> BirdPose {
    BirdPose(
      yaw: yaw,
      pitch: pitch,
      roll: roll,
      offsetY: 0,
      scale: .one,
      blinkL: min(max(blink, 0), 1),
      blinkR: min(max(blink, 0), 1),
      lidDroopDeg: min(max(lidDroopDeg, 0), 53),
      happySquint: min(max(happySquint, 0), 1),
      beakOpen: min(max(beakOpen, 0), 1),
      gazeLead: .zero
    )
  }
}

/// Pure description of tactile/audio side effects emitted by `BirdMotionCore`
/// so the hosting `BirdSpinnerMotion` executes them on the main actor.
struct BirdMotionEffects: Equatable, Sendable {
  var hapticLight = false
  var hapticSoft = false
  var hapticPetPurr = false
  var deferredFeedback: CatbirdFeedback.Moment?
}

// MARK: - Audio-Synced Beak Chirp Envelopes

/// One vocal syllable envelope mirrored from `Catbird/tools/bird-voice/generate.py`.
struct BirdChirpSyllable: Equatable, Sendable {
  let start: Float
  let duration: Float
  let peakPosition: Float
  let amplitude: Float
  let plateauEnd: Float?

  init(
    start: Float,
    duration: Float,
    peakPosition: Float,
    amplitude: Float,
    plateauEnd: Float? = nil
  ) {
    self.start = start
    self.duration = duration
    self.peakPosition = peakPosition
    self.amplitude = amplitude
    self.plateauEnd = plateauEnd
  }

  func value(at elapsed: Float) -> Float {
    let local = elapsed - start
    guard local >= 0, local <= duration, duration > 0 else { return 0 }
    let progress = local / duration
    if let plateauEnd, progress >= peakPosition, progress <= plateauEnd {
      return amplitude
    }
    if progress < peakPosition {
      let ramp = progress / max(peakPosition, 1e-4)
      return amplitude * (0.5 - 0.5 * cos(.pi * ramp))
    }
    let fallStart = plateauEnd ?? peakPosition
    let decay = (progress - fallStart) / max(1 - fallStart, 1e-4)
    return amplitude * pow(0.5 + 0.5 * cos(.pi * decay), 1.35)
  }
}

/// Multi-syllable jaw curve matched 1:1 to `BirdVoice.Sound` clips.
struct BirdChirpEnvelope: Equatable, Sendable {
  let syllables: [BirdChirpSyllable]
  let totalDuration: Float
  let closeTau: Float

  func rawAmplitude(at elapsed: Float) -> Float {
    var peak: Float = 0
    for syllable in syllables {
      peak = max(peak, syllable.value(at: elapsed))
    }
    return peak
  }

  static func forSound(_ sound: BirdVoice.Sound) -> BirdChirpEnvelope {
    switch sound {
    case .peep1:
      // `chirrup(seconds=0.118)`: shy grace-scoop linked into a warm rising crest.
      return BirdChirpEnvelope(
        syllables: [
          BirdChirpSyllable(start: 0.000, duration: 0.044, peakPosition: 0.45, amplitude: 0.65),
          BirdChirpSyllable(start: 0.038, duration: 0.095, peakPosition: 0.34, amplitude: 0.92),
        ],
        totalDuration: 0.165,
        closeTau: 0.032
      )
    case .peep2:
      // Single crisp 84 ms peep.
      return BirdChirpEnvelope(
        syllables: [
          BirdChirpSyllable(start: 0.000, duration: 0.084, peakPosition: 0.26, amplitude: 0.85),
        ],
        totalDuration: 0.145,
        closeTau: 0.034
      )
    case .peep3:
      // Two distinct syllables (`0..56 ms` + `74..160 ms`) — reads as "peep-PEEP!".
      return BirdChirpEnvelope(
        syllables: [
          BirdChirpSyllable(start: 0.000, duration: 0.056, peakPosition: 0.28, amplitude: 0.74),
          BirdChirpSyllable(start: 0.074, duration: 0.086, peakPosition: 0.25, amplitude: 0.96),
        ],
        totalDuration: 0.220,
        closeTau: 0.022
      )
    case .follow:
      // Two-syllable warm nest hello (also used by `supportThanks`).
      return BirdChirpEnvelope(
        syllables: [
          BirdChirpSyllable(start: 0.000, duration: 0.062, peakPosition: 0.28, amplitude: 0.68),
          BirdChirpSyllable(start: 0.074, duration: 0.132, peakPosition: 0.25, amplitude: 0.94),
        ],
        totalDuration: 0.250,
        closeTau: 0.024
      )
    case .publish:
      // Three rising take-off chirps.
      return BirdChirpEnvelope(
        syllables: [
          BirdChirpSyllable(start: 0.000, duration: 0.056, peakPosition: 0.26, amplitude: 0.68),
          BirdChirpSyllable(start: 0.060, duration: 0.060, peakPosition: 0.25, amplitude: 0.84),
          BirdChirpSyllable(start: 0.124, duration: 0.134, peakPosition: 0.24, amplitude: 0.98),
        ],
        totalDuration: 0.305,
        closeTau: 0.020
      )
    case .repost:
      // Primary chirp + softer echo.
      return BirdChirpEnvelope(
        syllables: [
          BirdChirpSyllable(start: 0.000, duration: 0.058, peakPosition: 0.26, amplitude: 0.88),
          BirdChirpSyllable(start: 0.095, duration: 0.058, peakPosition: 0.28, amplitude: 0.50),
        ],
        totalDuration: 0.200,
        closeTau: 0.024
      )
    case .refreshTock1, .refreshTock2, .refreshTock3:
      // `tock()`: a 24 ms beak tap, the smallest opening the beak makes.
      return BirdChirpEnvelope(
        syllables: [
          BirdChirpSyllable(start: 0.000, duration: 0.024, peakPosition: 0.10, amplitude: 0.45),
        ],
        totalDuration: 0.070,
        closeTau: 0.018
      )
    case .refresh1, .refresh2, .refresh3:
      // `chip()`: one 46 ms rising syllable.
      return BirdChirpEnvelope(
        syllables: [
          BirdChirpSyllable(start: 0.000, duration: 0.046, peakPosition: 0.22, amplitude: 0.78),
        ],
        totalDuration: 0.095,
        closeTau: 0.024
      )
    case .refreshSoft1, .refreshSoft2, .refreshSoft3:
      // The same chip said under his breath.
      return BirdChirpEnvelope(
        syllables: [
          BirdChirpSyllable(start: 0.000, duration: 0.046, peakPosition: 0.22, amplitude: 0.50),
        ],
        totalDuration: 0.095,
        closeTau: 0.024
      )
    case .like, .messageSent, .messageReceived:
      return BirdChirpEnvelope(
        syllables: [
          BirdChirpSyllable(start: 0.000, duration: 0.086, peakPosition: 0.26, amplitude: 0.82),
        ],
        totalDuration: 0.145,
        closeTau: 0.032
      )
    }
  }
}

// MARK: - Petting / Head-Scritch Classifier

/// Zero-allocation touch-trajectory classifier embedded inside the existing
/// `DragGesture` so gentle crown rubs melt into petting bliss without ever
/// breaking normal drag-to-look or `ScrollView` gestures.
struct PetClassifier: Equatable, Sendable {
  enum Mode: Equatable, Sendable {
    case looking
    case petting
  }

  struct Update: Equatable, Sendable {
    let mode: Mode
    let enteredPetting: Bool
    let exitedPetting: Bool
    let purrPulse: Bool
    let strokeSpeed: Float
  }

  private(set) var mode: Mode = .looking
  private(set) var petDuration: Float = 0

  private var lastPosition: SIMD2<Float>?
  private var lastDirection: SIMD2<Float>?
  private var reversals: Int = 0
  private var cumulativeAngle: Float = 0
  private var pathLength: Float = 0
  private var windowElapsed: Float = 0
  private var minBounds = SIMD2<Float>(repeating: 99)
  private var maxBounds = SIMD2<Float>(repeating: -99)
  private var timeSincePurr: Float = 0.14

  /// Minimum interval between soft iPhone petting purr pulses (seconds).
  static let purrInterval: Float = 0.14
  /// Minimum sustained petting time to earn a quiet happy peep on release.
  static let releasePeepThreshold: Float = 0.45

  mutating func reset() {
    mode = .looking
    petDuration = 0
    lastPosition = nil
    lastDirection = nil
    reversals = 0
    cumulativeAngle = 0
    pathLength = 0
    windowElapsed = 0
    minBounds = SIMD2<Float>(repeating: 99)
    maxBounds = SIMD2<Float>(repeating: -99)
    timeSincePurr = Self.purrInterval
  }

  /// Feeds a normalized view-space point (`nx, ny ∈ [-1, 1]`, `ny < 0` upper
  /// head crown) and frame delta.
  mutating func feed(
    normalized point: SIMD2<Float>,
    deltaTime dt: Float,
    allowPetting: Bool
  ) -> Update {
    let safeDt = max(dt, 0)
    let radius = simd_length(point)

    if mode == .petting {
      petDuration += safeDt
      timeSincePurr += safeDt
      if !allowPetting || radius > 1.15 {
        mode = .looking
        resetWindow(at: point)
        return Update(
          mode: .looking,
          enteredPetting: false,
          exitedPetting: true,
          purrPulse: false,
          strokeSpeed: 0
        )
      }
      var speed: Float = 0
      var purr = false
      if let prev = lastPosition {
        let dist = simd_length(point - prev)
        if safeDt > 1e-4 { speed = dist / safeDt }
        if dist > 0.018 {
          lastPosition = point
          if timeSincePurr >= Self.purrInterval {
            timeSincePurr = 0
            purr = true
          }
        }
      } else {
        lastPosition = point
      }
      return Update(
        mode: .petting,
        enteredPetting: false,
        exitedPetting: false,
        purrPulse: purr,
        strokeSpeed: min(speed, 6.0)
      )
    }

    guard allowPetting else {
      resetWindow(at: point)
      return Update(
        mode: .looking,
        enteredPetting: false,
        exitedPetting: false,
        purrPulse: false,
        strokeSpeed: 0
      )
    }

    let inCrown = radius <= 0.85 && point.y <= 0.25
    guard inCrown else {
      resetWindow(at: point)
      return Update(
        mode: .looking,
        enteredPetting: false,
        exitedPetting: false,
        purrPulse: false,
        strokeSpeed: 0
      )
    }

    windowElapsed += safeDt
    minBounds = simd_min(minBounds, point)
    maxBounds = simd_max(maxBounds, point)

    if let prev = lastPosition {
      let delta = point - prev
      let dist = simd_length(delta)
      let speed = safeDt > 1e-4 ? dist / safeDt : 0
      if dist > 0.025 && speed >= 0.25 && speed <= 6.5 {
        let dir = delta / dist
        pathLength += dist
        if let prevDir = lastDirection {
          let dotVal = simd_clamp(simd_dot(prevDir, dir), -1, 1)
          if dotVal < -0.25 {
            reversals += 1
            lastDirection = dir
          } else {
            let cross = prevDir.x * dir.y - prevDir.y * dir.x
            cumulativeAngle += atan2(cross, dotVal)
            lastDirection = simd_normalize(prevDir * 0.4 + dir * 0.6)
          }
        } else {
          lastDirection = dir
        }
        lastPosition = point
      }
    } else {
      lastPosition = point
    }

    let span = max(maxBounds.x - minBounds.x, maxBounds.y - minBounds.y)
    if windowElapsed >= 0.24
      && pathLength >= 0.55
      && span <= 1.35
      && (reversals >= 2 || abs(cumulativeAngle) >= 3.8)
    {
      mode = .petting
      petDuration = 0
      timeSincePurr = 0
      lastPosition = point
      return Update(
        mode: .petting,
        enteredPetting: true,
        exitedPetting: false,
        purrPulse: true,
        strokeSpeed: 1.0
      )
    }

    if windowElapsed > 0.75 {
      windowElapsed *= 0.5
      reversals = max(0, reversals - 1)
      cumulativeAngle *= 0.5
      pathLength *= 0.5
    }

    return Update(
      mode: .looking,
      enteredPetting: false,
      exitedPetting: false,
      purrPulse: false,
      strokeSpeed: 0
    )
  }

  private mutating func resetWindow(at point: SIMD2<Float>) {
    lastPosition = point
    lastDirection = nil
    reversals = 0
    cumulativeAngle = 0
    pathLength = 0
    windowElapsed = 0
    minBounds = point
    maxBounds = point
  }
}

// MARK: - Deterministic Motion Engine

/// Seedable deterministic PRNG (SplitMix64) so `BirdMotionCore` can be driven
/// identically across fake-clock unit tests without global randomness.
struct BirdRNG: Sendable {
  private var state: UInt64

  init(seed: UInt64 = UInt64.random(in: 1...UInt64.max)) {
    self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
  }

  mutating func nextUInt64() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }

  mutating func nextUnitFloat() -> Float {
    Float(nextUInt64() >> 40) / Float(1 << 24)
  }

  mutating func range(_ bounds: ClosedRange<Float>) -> Float {
    bounds.lowerBound + (bounds.upperBound - bounds.lowerBound) * nextUnitFloat()
  }
}

/// Pure deterministic state machine for `BirdSpinner`.
struct BirdMotionCore: Sendable {
  // MARK: Configuration & Invariants

  var role: BirdSpinner.Role
  var reduceMotion: Bool = false {
    didSet {
      // The renderer stops ticking immediately on this transition.
      if reduceMotion && !oldValue {
        pendingArrival = nil
        resetVolatileTransientsForRest()
        lastPose = .rest
      }
    }
  }
  var isPaused: Bool = false
  var isAwake: Bool = false
  var mood: BirdMood = .neutral
  var attention: BirdAttentionTarget?
  /// Optional pinned pose (used by `BirdSpinnerArtCapture` and DEBUG pin flags).
  var pinnedPose: BirdPose?
  /// Debug time-scale multiplier (e.g. `0.25` for slow-mo lip-sync inspection).
  var timeScale: Float = 1.0
  /// Optional debug manual override (nil during normal playback).
  var debugManualPose: BirdPose?

  // MARK: Tuning Constants

  static let stillness: Float = 0.1
  static let sleepyAutoIdleDelay: Float = 28.0
  static let pokeEscalationWindow: Float = 1.4
  static let pokeEscalationCooldown: Float = 4.0
  static let maxGazeLeadRad: Float = 5 * .pi / 180

  private let maxYaw: Float = 55 * .pi / 180
  private let maxPitch: Float = 38 * .pi / 180
  private let idleYaw: Float = 32 * .pi / 180
  private let idlePitch: Float = 16 * .pi / 180
  private let idleHold: ClosedRange<Float> = 1.2...2.8
  private let bobAmplitude: Float = 0.025
  private let bobPeriod: Float = 2.6

  private struct Spring: Sendable {
    let stiffness: Float
    let dampingRatio: Float
    var damping: Float { 2 * stiffness.squareRoot() * dampingRatio }
  }

  /// Snappy avian saccade (~150 ms snap + ~3.8% micro-overshoot → calm hold).
  private let saccadeSpring = Spring(stiffness: 195, dampingRatio: 0.72)
  private let followSpring = Spring(stiffness: 150, dampingRatio: 0.80)
  private let thinkingSpring = Spring(stiffness: 48, dampingRatio: 0.86)
  private let sleepySpring = Spring(stiffness: 24, dampingRatio: 0.92)
  private let rollSpring = Spring(stiffness: 85, dampingRatio: 0.68)
  private let gazeSpring = Spring(stiffness: 260, dampingRatio: 0.82)

  private enum Facing: Equatable, Sendable {
    case front, left, right, upward, downward
  }

  private struct BlinkState: Sendable {
    var age: Float = 0
    let closeDuration: Float
    let dwellDuration: Float
    let openDuration: Float
    var totalDuration: Float { closeDuration + dwellDuration + openDuration }

    var value: Float {
      if age <= 0 || age >= totalDuration { return 0 }
      if age < closeDuration {
        let u = age / closeDuration
        return u * u
      }
      if age < closeDuration + dwellDuration {
        return 1
      }
      let u = (age - closeDuration - dwellDuration) / openDuration
      return 1 - pow(u, 1.0 / 2.4)
    }

    static let normal = BlinkState(closeDuration: 0.050, dwellDuration: 0.025, openDuration: 0.080)
    static let quick = BlinkState(closeDuration: 0.040, dwellDuration: 0.020, openDuration: 0.060)
    static let reflex = BlinkState(closeDuration: 0.038, dwellDuration: 0.020, openDuration: 0.057)
    static let sleepy = BlinkState(closeDuration: 0.072, dwellDuration: 0.040, openDuration: 0.108)
  }

  private struct DoubleTakeState: Sendable {
    var remaining: Float
    let secondRoll: Float
    let restorePitch: Float
    let blinkOnBeat2: Bool
  }

  private struct HopState: Sendable {
    var age: Float = 0
    let height: Float
    /// A flutter leaves the perch on spread wings and hovers before landing.
    var isFlutter = false
    let rollWiggleRad: Float

    var totalDuration: Float { isFlutter ? BirdMotionCore.flutterEnd : BirdMotionCore.hopEnd }
  }

  private struct ArrivalState: Sendable {
    var age: Float = 0
    var beat: Float = 0
    let distance: Float
  }

  private struct SquintState: Sendable {
    var age: Float = 0
    let entryDuration: Float
    let holdDuration: Float
    let exitDuration: Float
    var totalDuration: Float { entryDuration + holdDuration + exitDuration }

    var value: Float {
      if age <= 0 || age >= totalDuration { return 0 }
      if age < entryDuration {
        return BirdMotionCore.smoothstep(0, entryDuration, age)
      }
      if age < entryDuration + holdDuration {
        return 1
      }
      return 1 - BirdMotionCore.smoothstep(entryDuration + holdDuration, totalDuration, age)
    }

    static let happy = SquintState(entryDuration: 0.11, holdDuration: 0.71, exitDuration: 0.23)
    static let flutter = SquintState(entryDuration: 0.11, holdDuration: 0.34, exitDuration: 0.20)
  }

  private struct ChirpState: Sendable {
    let envelope: BirdChirpEnvelope
    var age: Float = 0
  }

  // MARK: Dynamic State

  private var rng: BirdRNG
  private(set) var clock: Float = 0
  private var yaw: Float = BirdPose.restYaw
  private var pitch: Float = 0
  private var roll: Float = 0
  private var yawRate: Float = 0
  private var pitchRate: Float = 0
  private var rollRate: Float = 0
  private var bodyTurn: Float = 0
  private var bodyTurnRate: Float = 0
  private var tailFlickAge: Float?
  private var targetYaw: Float = BirdPose.restYaw
  private var targetPitch: Float = 0
  private var targetRoll: Float = 0

  private var gazeYaw: Float = 0
  private var gazePitch: Float = 0
  private var gazeYawRate: Float = 0
  private var gazePitchRate: Float = 0

  private var holdRemaining: Float = 1.2
  private var nextBlinkIn: Float = 2.8
  private var pendingDoubleBlinkIn: Float?
  private var activeBlink: BlinkState?
  private var doubleTake: DoubleTakeState?
  private var lastDoubleTakeSign: Float = 1
  private var lastTapRollSign: Float = 1
  private var tapRollDecayIn: Float?

  private var activeHop: HopState?
  private var activeArrival: ArrivalState?
  /// Set while the bird waits off stage for `wake()` to fly him in.
  private var pendingArrival: Float?
  private var activeSquint: SquintState?
  private var activeChirp: ChirpState?
  private var smoothedBeakOpen: Float = 0

  private var greetingIn: Float?

  // Sleepy loaf & wake ruffle
  private var untouchedSeconds: Float = 0
  private(set) var sleepBlend: Float = 0        // 0 awake .. 1 full sleepy/loaf
  private(set) var isAutoSleepyLoaf: Bool = false
  private var wakeRuffleAge: Float?

  // Poke escalation ring buffer (last 3 tap timestamps)
  private var recentPokeTimes: [Float] = []
  private var flutterCooldownRemaining: Float = 0

  // Drag, petting & macOS hover
  private(set) var isDragging: Bool = false
  private var isHovering: Bool = false
  private var facing: Facing = .front
  private(set) var petClassifier = PetClassifier()
  private var petBlend: Float = 0
  private var petStrokeSquish: Float = 0
  private var petReleaseHoldRemaining: Float?
  private var pendingPetReleasePeep: Bool = false
  private var simulatedPetRemaining: Float?
  private var lastDragClock: Float = 0

  private(set) var lastPose: BirdPose = .rest

  init(role: BirdSpinner.Role = .loading, seed: UInt64 = UInt64.random(in: 1...UInt64.max)) {
    self.role = role
    self.rng = BirdRNG(seed: seed)
    self.nextBlinkIn = self.rng.range(2.6...4.6)
  }

  // MARK: Lifecycle & External Inputs

  mutating func wake() {
    isAwake = true
    if let distance = pendingArrival, !reduceMotion, pinnedPose == nil {
      activeArrival = ArrivalState(distance: distance)
      targetYaw = BirdPose.restYaw
      targetPitch = 0
      holdRemaining = Self.arrivalEnd
    }
    pendingArrival = nil
  }

  /// Holds the bird out of sight until `wake()`, which flies him in from
  /// `distance` bird heights to the viewer's left to land on his perch.
  mutating func awaitArrival(from distance: Float) {
    guard !isAwake, !reduceMotion, pinnedPose == nil, distance > 0 else { return }
    pendingArrival = distance
    lastPose = idlePose
  }

  /// The pose held before `wake()` and under Reduce Motion.
  var idlePose: BirdPose {
    guard let distance = pendingArrival, !reduceMotion else { return .rest }
    var pose = BirdPose.rest
    pose.body = Self.carried(by: Self.evaluateArrival(age: 0, beat: 0, distance: distance))
    return pose
  }

  /// True from `wake()` until the bird has landed and settled.
  var isArriving: Bool { activeArrival != nil }

  mutating func setMood(_ newMood: BirdMood) {
    guard newMood != mood else { return }
    let wasSleepy = mood == .sleepy || isAutoSleepyLoaf
    mood = newMood
    if newMood != .sleepy {
      untouchedSeconds = 0
      isAutoSleepyLoaf = false
      if wasSleepy && sleepBlend > 0.35 && isAwake && !reduceMotion {
        triggerWakeRuffle()
      }
    }
    if newMood == .curious && !isDragging && isAwake && !reduceMotion {
      targetRoll = lastDoubleTakeSign * (8.5 * .pi / 180)
      lastDoubleTakeSign = -lastDoubleTakeSign
      holdRemaining = min(holdRemaining, 0.9)
    } else if newMood == .neutral && !isDragging {
      targetRoll = 0
    }
  }

  mutating func setAttention(_ target: BirdAttentionTarget?) {
    guard target != attention else { return }
    attention = target
    if target != nil {
      noteActivity(triggerRuffleIfSleeping: true)
    }
  }

  /// Schedules the silent companion hello hop right after the stillness window.
  mutating func triggerGreet() {
    guard !reduceMotion, activeArrival == nil, pendingArrival == nil else { return }
    greetingIn = Self.stillness
  }

  /// Triggers a warm `◠ ◠` happy squint + gentle hop, optionally synced to a
  /// `BirdVoice.Sound` jaw curve (e.g. `.follow` for Support Catbird).
  mutating func triggerHappy(chirpSound: BirdVoice.Sound? = nil) {
    guard isAwake, !reduceMotion, pinnedPose == nil, activeArrival == nil else { return }
    noteActivity(triggerRuffleIfSleeping: true)
    activeSquint = .happy
    activeBlink = nil
    pendingDoubleBlinkIn = nil
    activeHop = HopState(height: 0.085, rollWiggleRad: 0)
    targetYaw = 0
    targetPitch = -0.04
    targetRoll = lastTapRollSign * (6 * .pi / 180)
    lastTapRollSign = -lastTapRollSign
    tapRollDecayIn = 1.05
    holdRemaining = 1.5
    if let chirpSound {
      startChirp(sound: chirpSound)
    }
  }

  /// Records a direct user tap. Returns `true` if this tap escalated into a
  /// playful 3-tap double-hop flutter (caller can prefer 2-syllable `.peep3`).
  @discardableResult
  mutating func registerPokeTap() -> Bool {
    guard isAwake, !reduceMotion, pinnedPose == nil, activeArrival == nil else { return false }
    noteActivity(triggerRuffleIfSleeping: true)
    recentPokeTimes.append(clock)
    recentPokeTimes.removeAll { clock - $0 > Self.pokeEscalationWindow }
    if recentPokeTimes.count >= 3 && flutterCooldownRemaining <= 0 {
      recentPokeTimes.removeAll()
      flutterCooldownRemaining = Self.pokeEscalationCooldown
      return true
    }
    return false
  }

  /// Executes the tap animation (normal bounce or escalated playful flutter)
  /// synchronized to the exact `BirdVoice.Sound` selected by `CatbirdFeedback`.
  mutating func triggerPoke(escalatedToFlutter: Bool, chirpSound: BirdVoice.Sound?) {
    guard isAwake, !reduceMotion, pinnedPose == nil, activeArrival == nil else { return }
    doubleTake = nil
    targetYaw = 0
    targetPitch = 0
    holdRemaining = 1.4

    if escalatedToFlutter {
      activeHop = HopState(height: 0.20, isFlutter: true, rollWiggleRad: 9 * .pi / 180)
      activeSquint = .flutter
      activeBlink = nil
      pendingDoubleBlinkIn = nil
      targetRoll = 0
    } else {
      activeHop = HopState(height: 0.11, rollWiggleRad: 0)
      if activeBlink == nil && activeSquint == nil {
        activeBlink = .reflex
      }
      targetRoll = lastTapRollSign * (7 * .pi / 180)
      lastTapRollSign = -lastTapRollSign
      tapRollDecayIn = 0.9
    }

    if let chirpSound {
      startChirp(sound: chirpSound)
    }
  }

  /// A tap near the tail earns a short double flick with a glance back.
  mutating func flickTail() {
    guard isAwake, !reduceMotion, pinnedPose == nil, activeArrival == nil else { return }
    tailFlickAge = 0
    targetYaw = -idleYaw
    targetRoll = -0.14
    targetPitch = 0.06
    holdRemaining = 0.92
  }

  mutating func startChirp(sound: BirdVoice.Sound) {
    guard isAwake, !reduceMotion, pinnedPose == nil else { return }
    activeChirp = ChirpState(envelope: .forSound(sound))
  }

  // MARK: Debug / Playground Explicit Triggers

  mutating func triggerBlink(double: Bool = false) {
    guard isAwake, !reduceMotion, pinnedPose == nil else { return }
    activeSquint = nil
    activeBlink = .normal
    pendingDoubleBlinkIn = double ? 0.13 : nil
  }

  mutating func triggerDoubleTake() {
    guard isAwake, !reduceMotion, pinnedPose == nil else { return }
    noteActivity(triggerRuffleIfSleeping: true)
    let sign = lastDoubleTakeSign
    lastDoubleTakeSign = -lastDoubleTakeSign
    targetYaw = sign * (8 * .pi / 180)
    targetPitch = -3 * .pi / 180
    targetRoll = sign * (10 * .pi / 180)
    doubleTake = DoubleTakeState(
      remaining: 0.35,
      secondRoll: -sign * (6 * .pi / 180),
      restorePitch: 0,
      blinkOnBeat2: true
    )
    holdRemaining = 2.0
  }

  mutating func triggerSleepyLoafNow() {
    guard isAwake, !reduceMotion, pinnedPose == nil else { return }
    isAutoSleepyLoaf = true
    untouchedSeconds = Self.sleepyAutoIdleDelay
    activeHop = nil
    activeSquint = nil
    doubleTake = nil
  }

  mutating func triggerWakeRuffle() {
    guard isAwake, !reduceMotion, pinnedPose == nil else { return }
    isAutoSleepyLoaf = false
    untouchedSeconds = 0
    wakeRuffleAge = 0
    activeBlink = .normal
    doubleTake = nil
  }

  mutating func triggerSimulatedPet(duration: Float = 1.8) {
    guard isAwake, !reduceMotion, pinnedPose == nil else { return }
    noteActivity(triggerRuffleIfSleeping: true)
    simulatedPetRemaining = duration
    pendingPetReleasePeep = true
  }

  // MARK: Pointer / Gesture Inputs

  /// Handles continuous drag movement (`DragGesture.onChanged`), disambiguating
  /// look-around from crown head-scritch petting with zero competing gestures.
  mutating func pointerDragged(
    locationX: Float,
    locationY: Float,
    viewSize: Float,
    allowPetting: Bool
  ) -> BirdMotionEffects {
    var effects = BirdMotionEffects()
    guard isAwake, !reduceMotion else { return effects }

    let half = max(viewSize, 1) / 2
    let nx = (locationX - half) / half
    let ny = (locationY - half) / half

    if !isDragging {
      isDragging = true
      lastDragClock = clock
      petClassifier.reset()
      petReleaseHoldRemaining = nil
      pendingPetReleasePeep = false
      doubleTake = nil
      noteActivity(triggerRuffleIfSleeping: true)
      effects.hapticLight = true
    }

    let dt = max(clock - lastDragClock, 1.0 / 120.0)
    lastDragClock = clock
    // The crown sits above and right of center in the three-quarter view.
    // Preserve the full field for look tracking and localize only petting.
    let petUpdate = petClassifier.feed(
      normalized: SIMD2((nx - 0.39) * 1.38, (ny + 0.26) * 1.45),
      deltaTime: min(dt, 0.1),
      allowPetting: allowPetting
    )

    if petUpdate.mode == .petting {
      // Affectionate lean toward the rubbing finger + cozy puff squish.
      targetYaw = min(max(nx, -1), 1) * (14 * .pi / 180)
      targetPitch = (-8 + min(max(ny, -1), 1) * 6) * .pi / 180
      targetRoll = -min(max(nx, -1), 1) * (11 * .pi / 180)
      petStrokeSquish = min(petUpdate.strokeSpeed * 0.004, 0.008)
      if petUpdate.purrPulse {
        effects.hapticPetPurr = true
      }
      return effects
    }

    // Normal drag-to-look with gentle bank roll.
    targetYaw = maxYaw * tanh(nx * 1.2)
    targetPitch = maxPitch * tanh(ny * 1.2)
    targetRoll = -(9 * .pi / 180) * tanh(nx * 1.1)
    if updateFacingAndDidChange() {
      effects.hapticSoft = true
    }
    return effects
  }

  /// Handles finger/pointer release (`DragGesture.onEnded`).
  mutating func releaseDrag() {
    guard isDragging else { return }
    let wasPetting = petClassifier.mode == .petting
    let sustainedPet = wasPetting && petClassifier.petDuration >= PetClassifier.releasePeepThreshold
    isDragging = false
    petClassifier.reset()
    petStrokeSquish = 0
    holdRemaining = 0.7

    if sustainedPet {
      petReleaseHoldRemaining = 0.35
      pendingPetReleasePeep = true
      targetRoll = 0
    } else if !wasPetting && activeBlink == nil && activeSquint == nil && rng.nextUnitFloat() < 0.50 {
      // Soft settling blink ~0.35 s after drag release.
      nextBlinkIn = min(nextBlinkIn, 0.35)
    }
  }

  /// Soft native macOS pointer hover bias (clamped calmer than drag).
  mutating func pointerHovered(locationX: Float, locationY: Float, viewSize: Float) {
    guard isAwake, !reduceMotion, !isDragging, pinnedPose == nil else { return }
    isHovering = true
    noteActivity(triggerRuffleIfSleeping: false)
    let half = max(viewSize, 1) / 2
    let nx = min(max((locationX - half) / half, -1), 1)
    let ny = min(max((locationY - half) / half, -1), 1)
    targetYaw = (18 * .pi / 180) * nx
    targetPitch = (12 * .pi / 180) * ny
    targetRoll = -(5 * .pi / 180) * nx
    holdRemaining = 0.8
  }

  mutating func hoverEnded() {
    guard isHovering else { return }
    isHovering = false
    holdRemaining = 0.7
  }

  // MARK: Frame Loop

  /// Advances the state machine by `rawDelta` seconds and returns the next
  /// `BirdPose` plus any deferred audio/haptic effects.
  mutating func step(delta rawDelta: Float) -> (pose: BirdPose, effects: BirdMotionEffects) {
    var effects = BirdMotionEffects()

    if isPaused {
      return (lastPose, effects)
    }

    // Strict rest-pose invariant for LaunchIcon handoff and Reduce Motion.
    if reduceMotion || !isAwake {
      resetVolatileTransientsForRest()
      lastPose = idlePose
      return (lastPose, effects)
    }

    if let manual = debugManualPose {
      lastPose = manual
      return (manual, effects)
    }

    if let pinned = pinnedPose, !isDragging {
      lastPose = pinned
      return (pinned, effects)
    }

    let delta = min(max(rawDelta, 0), 1.0 / 30.0) * max(timeScale, 0)
    clock += delta

    if flutterCooldownRemaining > 0 {
      flutterCooldownRemaining = max(0, flutterCooldownRemaining - delta)
    }

    // Scheduled companion hello hop (silent, closed beak).
    if let wait = greetingIn {
      if wait > delta {
        greetingIn = wait - delta
      } else {
        greetingIn = nil
        activeHop = HopState(height: 0.105, rollWiggleRad: 0)
        targetYaw = 0
        targetPitch = 0
        targetRoll = 0
        holdRemaining = 1.4
      }
    }

    // Simulated petting timer (Playground debug button).
    if var sim = simulatedPetRemaining {
      sim -= delta
      if sim <= 0 {
        simulatedPetRemaining = nil
        petReleaseHoldRemaining = 0.35
      } else {
        simulatedPetRemaining = sim
        targetYaw = 10 * .pi / 180 * sin(clock * 4)
        targetPitch = -8 * .pi / 180
        targetRoll = -10 * .pi / 180 * sin(clock * 4)
      }
    }

    // Petting blend + release bliss hold -> quiet peep.
    let pettingActive = petClassifier.mode == .petting || simulatedPetRemaining != nil
    if var releaseHold = petReleaseHoldRemaining {
      releaseHold -= delta
      if releaseHold <= 0 {
        petReleaseHoldRemaining = nil
        if pendingPetReleasePeep {
          pendingPetReleasePeep = false
          effects.deferredFeedback = .birdPoke
        }
      } else {
        petReleaseHoldRemaining = releaseHold
      }
    }
    let wantPetBliss = pettingActive || petReleaseHoldRemaining != nil
    let petBlendRate: Float = wantPetBliss ? (1.0 / 0.24) : (1.0 / 0.28)
    if wantPetBliss {
      petBlend = min(1, petBlend + delta * petBlendRate)
    } else {
      petBlend = max(0, petBlend - delta * petBlendRate)
    }

    // Companion auto-sleepy loaf (ONLY .companion, never .loading).
    let idleEligible = role == .companion
      && !isDragging
      && !isHovering
      && !wantPetBliss
      && activeHop == nil
      && activeSquint == nil
      && attention == nil
      && (mood == .neutral || mood == .sleepy)
    if idleEligible {
      untouchedSeconds += delta
      if untouchedSeconds >= Self.sleepyAutoIdleDelay {
        isAutoSleepyLoaf = true
      }
    } else if !isDragging && mood != .sleepy {
      untouchedSeconds = 0
    }

    let wantsSleep = mood == .sleepy || isAutoSleepyLoaf
    if wantsSleep && wakeRuffleAge == nil {
      sleepBlend = min(1, sleepBlend + delta / 1.6)
    } else {
      sleepBlend = max(0, sleepBlend - delta / 0.18)
    }

    // Double-take beat 2 trigger.
    if var dtState = doubleTake {
      dtState.remaining -= delta
      if dtState.remaining <= 0 {
        targetRoll = dtState.secondRoll
        targetPitch = dtState.restorePitch
        if dtState.blinkOnBeat2 && activeBlink == nil && activeSquint == nil {
          activeBlink = .quick
        }
        doubleTake = nil
      } else {
        doubleTake = dtState
      }
    }

    // Tap roll decay back to neutral.
    if let decay = tapRollDecayIn {
      if decay <= delta {
        tapRollDecayIn = nil
        if !isDragging && !isHovering && mood != .curious && doubleTake == nil {
          targetRoll = 0
        }
      } else {
        tapRollDecayIn = decay - delta
      }
    }

    // Idle gaze / attention scheduling.
    if !isDragging && !isHovering && !wantPetBliss {
      if let attn = attention {
        // Calm attentive gaze toward coarse target (e.g. LoginView focused field).
        targetYaw = (14 * .pi / 180) * attn.x
        targetPitch = (14 * .pi / 180) * attn.y
        if doubleTake == nil && tapRollDecayIn == nil {
          targetRoll = mood == .curious ? (5.5 * .pi / 180) : 0
        }
      } else {
        holdRemaining -= delta
        if holdRemaining <= 0 {
          pickIdleGlance()
        }
      }
    }

    // Advance yaw, pitch, roll springs with mood-dependent tempo.
    let headSpring: Spring
    if isDragging || isHovering {
      headSpring = followSpring
    } else if wantsSleep {
      headSpring = sleepySpring
    } else if mood == .thinking {
      headSpring = thinkingSpring
    } else {
      headSpring = saccadeSpring
    }
    Self.stepSpring(&yaw, rate: &yawRate, toward: targetYaw, spring: headSpring, delta: delta)
    Self.stepSpring(&pitch, rate: &pitchRate, toward: targetPitch, spring: headSpring, delta: delta)
    Self.stepSpring(&roll, rate: &rollRate, toward: targetRoll, spring: rollSpring, delta: delta)

    // Eye glint lead + whisper-subtle organic catch-light shimmer.
    let rawLeadYaw = min(max((targetYaw - yaw) * 0.35, -Self.maxGazeLeadRad), Self.maxGazeLeadRad)
    let rawLeadPitch = min(max((targetPitch - pitch) * 0.35, -Self.maxGazeLeadRad), Self.maxGazeLeadRad)
    Self.stepSpring(&gazeYaw, rate: &gazeYawRate, toward: rawLeadYaw, spring: gazeSpring, delta: delta)
    Self.stepSpring(&gazePitch, rate: &gazePitchRate, toward: rawLeadPitch, spring: gazeSpring, delta: delta)

    let shimmerWeight = (mood == .neutral || mood == .curious) ? (1 - sleepBlend) * (1 - petBlend) : 0
    let shimmerAmp: Float = 0.6 * .pi / 180 * shimmerWeight
    let shimmerYaw = shimmerAmp * sin(clock * 2 * .pi / 4.7)
    let shimmerPitch = shimmerAmp * cos(clock * 2 * .pi / 6.1)
    let gazeLead = SIMD2<Float>(
      min(max(gazeYaw + shimmerYaw, -Self.maxGazeLeadRad), Self.maxGazeLeadRad),
      min(max(gazePitch + shimmerPitch, -Self.maxGazeLeadRad), Self.maxGazeLeadRad)
    )

    // Happy squint timeline + petting bliss.
    var squintAmount: Float = petBlend
    if var squint = activeSquint {
      squint.age += delta
      if squint.age >= squint.totalDuration {
        activeSquint = nil
        nextBlinkIn = max(nextBlinkIn, rng.range(1.6...3.0))
      } else {
        squintAmount = max(squintAmount, squint.value)
        activeSquint = squint
      }
    }

    // Organic blink scheduler (suppressed while happySquint is active).
    var blinkValue: Float = 0
    if squintAmount > 0.05 {
      activeBlink = nil
      pendingDoubleBlinkIn = nil
    } else {
      if var blink = activeBlink {
        blink.age += delta
        if blink.age >= blink.totalDuration {
          activeBlink = nil
          if pendingDoubleBlinkIn == nil && !wantsSleep && rng.nextUnitFloat() < 0.14 {
            pendingDoubleBlinkIn = rng.range(0.11...0.16)
          }
          nextBlinkIn = sampleBlinkInterval(wantsSleep: wantsSleep)
        } else {
          blinkValue = blink.value
          activeBlink = blink
        }
      } else if let dblWait = pendingDoubleBlinkIn {
        if dblWait <= delta {
          pendingDoubleBlinkIn = nil
          activeBlink = .quick
          blinkValue = activeBlink?.value ?? 0
        } else {
          pendingDoubleBlinkIn = dblWait - delta
        }
      } else {
        nextBlinkIn -= delta
        if nextBlinkIn <= 0 {
          activeBlink = wantsSleep ? .sleepy : .normal
          blinkValue = activeBlink?.value ?? 0
        }
      }
    }

    // Beak chirp envelope + asymmetric 1-pole legibility smoother.
    var rawBeak: Float = 0
    if var chirp = activeChirp {
      rawBeak = chirp.envelope.rawAmplitude(at: chirp.age)
      chirp.age += delta
      let tau = rawBeak > smoothedBeakOpen ? Float(0.012) : chirp.envelope.closeTau
      let alpha = 1 - exp(-delta / max(tau, 1e-4))
      smoothedBeakOpen += (rawBeak - smoothedBeakOpen) * alpha
      if chirp.age >= chirp.envelope.totalDuration && smoothedBeakOpen < 0.005 {
        activeChirp = nil
        smoothedBeakOpen = 0
      } else {
        activeChirp = chirp
      }
    } else if smoothedBeakOpen > 0 {
      let alpha = 1 - exp(-delta / 0.032)
      smoothedBeakOpen += (0 - smoothedBeakOpen) * alpha
      if smoothedBeakOpen < 0.004 { smoothedBeakOpen = 0 }
    }

    // The flight in to the perch, then crouch, spring, tuck and landing hops.
    var flight = BirdHopFrame()
    var hopRoll: Float = 0
    if var arrival = activeArrival {
      let before = arrival.age
      arrival.age += delta
      if arrival.age >= Self.arrivalEnd {
        activeArrival = nil
      } else {
        arrival.beat += 2 * .pi * Self.arrivalBeatRate(age: arrival.age) * delta
        flight = Self.evaluateArrival(
          age: arrival.age, beat: arrival.beat, distance: arrival.distance)
        // Once the wings are folded he looks up at whoever is there.
        let settled = Self.arrivalFlight + 0.5
        if before < settled && arrival.age >= settled {
          targetYaw = 0
          targetPitch = -0.05
          targetRoll = 0
          holdRemaining = 1.6
        }
        activeArrival = arrival
      }
    } else if var hop = activeHop {
      hop.age += delta
      if hop.age >= hop.totalDuration {
        activeHop = nil
      } else {
        flight = Self.evaluateHop(hop)
        if hop.rollWiggleRad != 0 {
          hopRoll = hop.rollWiggleRad * exp(-4.8 * hop.age) * sin(2 * .pi * 4.2 * hop.age)
        }
        activeHop = hop
      }
    }
    var wingLift = flight.wing
    let hopRise = flight.rise
    let hopScaleY = flight.scaleY
    let hopPitch = flight.pitchRad

    // Wake ruffle (230 ms silent feather-shake + brief puff).
    var ruffleYaw: Float = 0
    var ruffleRoll: Float = 0
    var rufflePuff: Float = 1
    if var ruffle = wakeRuffleAge {
      ruffle += delta
      if ruffle >= 0.23 {
        wakeRuffleAge = nil
      } else {
        let decay = exp(-9.5 * ruffle)
        wingLift += 0.30 * sin(.pi * ruffle / 0.23) * abs(cos(ruffle * 22))
        ruffleYaw = (8.5 * .pi / 180) * decay * sin(2 * .pi * 9.5 * ruffle)
        ruffleRoll = (7.5 * .pi / 180) * decay * sin(2 * .pi * 9.5 * ruffle + 0.5)
        rufflePuff = 1 + 0.045 * sin(.pi * ruffle / 0.23)
        wakeRuffleAge = ruffle
      }
    }

    // Breathing + bob (starts smoothly after stillness window).
    let activeTime = max(0, clock - Self.stillness)
    let effectiveBobAmp = bobAmplitude + (0.010 - bobAmplitude) * sleepBlend
    let bob = effectiveBobAmp * sin(activeTime * 2 * .pi / bobPeriod)

    let breathPeriod: Float = 3.4 + (4.6 - 3.4) * sleepBlend
    let breathAmp: Float = 0.008 + (0.012 - 0.008) * sleepBlend
    let breathY = 1 + breathAmp * sin(activeTime * 2 * .pi / breathPeriod)

    // Compose cozy puff-squish scales (sleepy loaf [1.03, 0.96, 1.03] & petting [1.04, 0.96, 1.04]).
    let loafWeight = isAutoSleepyLoaf ? sleepBlend : sleepBlend * 0.45
    let loafScale = SIMD3<Float>(
      1 + 0.03 * loafWeight,
      1 - 0.04 * loafWeight,
      1 + 0.03 * loafWeight
    )
    let petExtra = petStrokeSquish * petBlend
    let petScale = SIMD3<Float>(
      1 + (0.04 + petExtra) * petBlend,
      1 - (0.04 + petExtra) * petBlend,
      1 + (0.04 + petExtra) * petBlend
    )

    let combinedY = hopScaleY * breathY
    let combinedXZ = 1 / max(combinedY, 0.5).squareRoot()
    let dynamicScale = SIMD3<Float>(combinedXZ, combinedY, combinedXZ)
      * loafScale
      * petScale
      * SIMD3<Float>(repeating: rufflePuff)

    let sleepOffsetY: Float = -0.015 * loafWeight
    let sleepChinTuck: Float = (4.5 * .pi / 180) * loafWeight
    let chirpHeadLift: Float = -0.06 * smoothedBeakOpen

    // Lid droop: explicit .sleepy settles at 46°; auto-idle companion loaf deepens to 53°.
    let targetDroopMax: Float = isAutoSleepyLoaf ? 53.0 : 46.0
    let lidDroopDeg = targetDroopMax * sleepBlend

    let plumage = bodyPose(delta: delta, time: activeTime, flight: flight, lift: wingLift)
    let pose = BirdPose(
      yaw: yaw + ruffleYaw,
      pitch: pitch + hopPitch + sleepChinTuck + chirpHeadLift,
      roll: roll + hopRoll + ruffleRoll,
      offsetY: bob + hopRise + sleepOffsetY,
      scale: dynamicScale,
      blinkL: blinkValue,
      blinkR: blinkValue,
      lidDroopDeg: lidDroopDeg,
      happySquint: squintAmount,
      beakOpen: smoothedBeakOpen,
      gazeLead: gazeLead,
      body: plumage
    )
    lastPose = pose
    return (pose, effects)
  }

  // MARK: Kinematics & Helpers

  private mutating func bodyPose(
    delta: Float, time: Float, flight: BirdHopFrame, lift: Float
  ) -> BirdBodyPose {
    // The head leads a change of direction. The breast follows only partway.
    let turn = min(0.10, max(-0.34, (yaw - BirdPose.restYaw) * 0.23))
    Self.stepSpring(
      &bodyTurn, rate: &bodyTurnRate, toward: turn,
      spring: Spring(stiffness: 70, dampingRatio: 0.9), delta: delta
    )
    let alert = 1 - sleepBlend
    var tail = 0.033 * sin(time * 2.1) * alert
    // A short upstroke and slower return, interrupted by sleep.
    let beat = (time + 2.1).truncatingRemainder(dividingBy: 7.7)
    tail += 0.14 * Self.flick(at: beat) * alert
    if let age = tailFlickAge {
      tail += 0.34 * Self.flick(at: age) + 0.23 * Self.flick(at: age - 0.32)
      tailFlickAge = age < 0.90 ? age + delta : nil
    }
    tail += 0.11 * petBlend + 0.08 * smoothedBeakOpen + flight.tail - 0.09 * sleepBlend
    var body = Self.carried(by: flight)
    body.wingLift = min(1, lift + 0.085 * petBlend)
    body.tailPitch = min(0.43, max(-0.30, tail))
    body.tailSwing = min(0.09, max(-0.09, bodyTurnRate * 0.075))
    body.turn = bodyTurn
    return body
  }

  /// The part of the body pose that a hop or flight frame sets outright.
  private static func carried(by frame: BirdHopFrame) -> BirdBodyPose {
    var body = BirdBodyPose()
    body.rise = frame.rise
    body.travel = frame.travel
    body.depth = frame.depth
    body.heading = frame.heading
    body.crouch = frame.crouch
    body.pitch = frame.lean
    body.airborne = frame.airborne
    body.legTuck = frame.tuck
    body.legReach = frame.reach
    body.spread = frame.spread
    body.stroke = frame.stroke
    body.wingBend = frame.wingBend
    body.wingLift = frame.wing
    body.tailPitch = frame.tail
    return body
  }

  private static func flick(at time: Float) -> Float {
    smoothstep(0, 0.11, time) * (1 - smoothstep(0.11, 0.52, time))
  }

  // MARK: Hops

  /// The breast has sunk over the feet by here and the legs start to drive.
  static let hopCrouchEnd: Float = 0.14
  /// The legs are straight and the toes leave the perch.
  static let hopLiftOff: Float = 0.20
  /// The toes meet the perch again. The top of the arc is halfway there.
  static let hopLand: Float = 0.48
  static let hopEnd: Float = 0.74
  /// A flutter stays up on its wings for longer before it lands.
  static let flutterLand: Float = 0.94
  static let flutterEnd: Float = 1.20
  /// How far the straightened legs lift the breast above standing height.
  static let hopStretch: Float = 0.020

  // The hop, flutter and arrival curves keep the short names of their equations (t, u, dt).
  // swiftlint:disable identifier_name large_tuple
  /// Sinking over the feet and driving off them, up to `hopLiftOff`. The
  /// tail cocks as he sinks and snaps down as the legs straighten.
  private static func launch(at t: Float) -> BirdHopFrame {
    var frame = BirdHopFrame()
    if t < hopCrouchEnd {
      let u = smoothstep(0, hopCrouchEnd, t)
      frame.crouch = 0.052 * u
      frame.lean = -0.10 * u
      frame.tail = 0.20 * u
      frame.wing = 0.10 * u
      frame.scaleY = 1 - 0.05 * u
      frame.pitchRad = -0.03 * u
    } else {
      let u = (t - hopCrouchEnd) / (hopLiftOff - hopCrouchEnd)
      // The legs straighten faster than they folded, and faster as they go.
      frame.crouch = 0.052 - (0.052 + hopStretch) * pow(u, 1.6)
      frame.lean = -0.10 + 0.18 * u
      frame.tail = 0.20 - 0.35 * u
      frame.wing = 0.10 + 0.20 * u
      frame.scaleY = 0.95 + 0.09 * u
      frame.pitchRad = -0.03
    }
    return frame
  }

  /// The breast sinks onto the legs after the toes land, rebounds once and
  /// is still by `duration`. `wave` is the same motion without its size.
  private static func landing(
    at dt: Float, duration: Float, stretch: Float, depth: Float
  ) -> (crouch: Float, wave: Float, fade: Float) {
    let u = min(1, max(0, dt / duration))
    let wave = exp(-7 * dt) * sin(dt * .pi / 0.12) * (1 - smoothstep(0.55, 1, u))
    return (depth * wave - stretch * exp(-26 * dt) * (1 - u), wave, 1 - u)
  }

  /// A hop in place: he sinks and cocks his tail, drives off both legs,
  /// tucks them at the top, reaches for the perch and lands into bent legs
  /// with a flick of the tail. `height` is the top of the arc.
  static func evaluateSingleHop(
    age t: Float,
    height: Float
  ) -> BirdHopFrame {
    if t <= 0 || t >= hopEnd { return BirdHopFrame() }
    if t < hopLiftOff { return launch(at: t) }
    var frame = BirdHopFrame()
    if t < hopLand {
      let u = (t - hopLiftOff) / (hopLand - hopLiftOff)
      frame.rise = height * 4 * u * (1 - u)
      frame.crouch = -hopStretch
      frame.airborne = min(1, frame.rise / 0.03)
      frame.tuck = 0.85 * sin(.pi * u)
      frame.lean = 0.08 - 0.14 * smoothstep(0.2, 0.9, u)
      frame.tail = -0.15 + 0.40 * smoothstep(0.15, 0.85, u)
      frame.wing = 0.30 + 0.25 * sin(.pi * u) - 0.10 * u
      frame.scaleY = 1.04 - 0.02 * u
      frame.pitchRad = -0.03 * (1 - u)
    } else {
      let dt = t - hopLand
      let spring = landing(
        at: dt, duration: hopEnd - hopLand, stretch: hopStretch, depth: 0.06 + 0.12 * height)
      frame.crouch = spring.crouch
      frame.lean = -0.06 * exp(-14 * dt) * spring.fade + 0.05 * spring.wave
      frame.tail = (0.25 * exp(-16 * dt) + 0.26 * flick(at: dt - 0.06)) * spring.fade
      frame.wing = 0.20 * exp(-15 * dt) * spring.fade
      frame.scaleY = 1 + 0.02 * exp(-22 * dt) * spring.fade - 0.06 * spring.wave
      frame.pitchRad = 0.03 * spring.wave
    }
    return frame
  }

  /// Three quick taps: he springs up, opens his wings, hangs on a few fast
  /// beats and drops back onto the perch.
  static func evaluateFlutter(
    age t: Float,
    height: Float
  ) -> BirdHopFrame {
    if t <= 0 || t >= flutterEnd { return BirdHopFrame() }
    var frame = t < hopLiftOff ? launch(at: t) : BirdHopFrame()
    let opened = smoothstep(hopLiftOff - 0.03, hopLiftOff + 0.07, t)
    let folded = smoothstep(flutterLand - 0.02, flutterLand + 0.12, t)
    let beat = 2 * Float.pi * 11 * (t - (hopLiftOff - 0.03))
    let beating = 1 - smoothstep(flutterLand, flutterLand + 0.10, t)
    frame.spread = opened * (1 - folded)
    frame.stroke = cos(beat) * beating
    frame.wingBend = sin(beat) * beating
    frame.wing *= 1 - frame.spread
    if t >= hopLiftOff && t < flutterLand {
      let a = t - hopLiftOff
      let span = flutterLand - hopLiftOff
      // Up fast off the legs, then let down slowly on the wings.
      let climb = 1 - pow(1 - min(1, a / 0.26), 2)
      let hang = climb * (1 - smoothstep(span - 0.28, span, a))
      frame.rise = (height + 0.012 * sin(beat)) * hang
      frame.crouch = -hopStretch
      frame.airborne = min(1, frame.rise / 0.03)
      frame.tuck = 0.9 * hang
      frame.reach = 0.5 * smoothstep(span - 0.2, span - 0.05, a) * (1 - smoothstep(span - 0.05, span, a))
      frame.lean = 0.08 + 0.16 * hang
      frame.tail = -0.15 - 0.10 * hang
      frame.scaleY = 1.04
    } else if t >= flutterLand {
      let dt = t - flutterLand
      let spring = landing(
        at: dt, duration: flutterEnd - flutterLand, stretch: hopStretch, depth: 0.08)
      frame.crouch = spring.crouch
      frame.lean = 0.08 * exp(-12 * dt) * spring.fade + 0.05 * spring.wave
      frame.tail = (-0.15 * exp(-14 * dt) + 0.30 * flick(at: dt - 0.05)) * spring.fade
      frame.scaleY = 1 + 0.04 * exp(-22 * dt) * spring.fade - 0.06 * spring.wave
      frame.pitchRad = 0.03 * spring.wave
    }
    return frame
  }

  private static func evaluateHop(
    _ hop: HopState
  ) -> BirdHopFrame {
    hop.isFlutter
      ? evaluateFlutter(age: hop.age, height: hop.height)
      : evaluateSingleHop(age: hop.age, height: hop.height)
  }

  // MARK: Arrival

  /// Seconds from the edge of the stage to the toes meeting the perch.
  static let arrivalFlight: Float = 1.45
  /// The wings are folded, the tail has flicked twice and he is still.
  static let arrivalEnd: Float = 2.45

  /// Wingbeats a second: steady on the way in, hurried in the flare.
  static func arrivalBeatRate(age: Float) -> Float {
    let flare = smoothstep(0.58, 0.9, age / arrivalFlight)
    let landed = smoothstep(arrivalFlight, arrivalFlight + 0.3, age)
    return 8.5 + 3 * flare - 5 * landed
  }

  /// He comes in low from the viewer's left with his legs tucked, swoops up
  /// and flares over the perch with his tail down and feet thrown forward,
  /// drops onto it, folds his wings and flicks his tail twice.
  static func evaluateArrival(age t: Float, beat: Float, distance: Float) -> BirdHopFrame {
    if t >= arrivalEnd { return BirdHopFrame() }
    var frame = BirdHopFrame()
    guard t >= arrivalFlight else {
      let p = max(0, t) / arrivalFlight
      let flare = smoothstep(0.58, 0.9, p)
      // Most of the ground is covered early. He is braking by the perch.
      frame.travel = -distance * pow(1 - p, 2.4)
      let glide = 0.30 - 0.23 * smoothstep(0, 0.62, p)
      let swoop = 0.09 * sin(.pi * min(1, max(0, (p - 0.55) / 0.45)))
      frame.rise = (glide + swoop) * (1 - smoothstep(0.84, 1, p))
      // He passes in front of the leaves that grow beside his perch.
      frame.depth = 0.34 * (1 - smoothstep(0.45, 0.94, p))
      frame.heading = 0.42 * (1 - smoothstep(0.5, 0.97, p))
      frame.spread = 1
      frame.stroke = cos(beat)
      frame.wingBend = sin(beat)
      frame.lean = -0.30 + 0.60 * flare
      frame.tail = -0.10 - 0.17 * flare
      frame.crouch = -0.012 * flare
      frame.airborne = 1 - smoothstep(0.93, 1, p)
      frame.tuck = 1 - smoothstep(0.55, 0.85, p)
      frame.reach = smoothstep(0.6, 0.88, p)
      return frame
    }
    let dt = t - arrivalFlight
    let spring = landing(at: dt, duration: 0.5, stretch: 0.012, depth: 0.085)
    let stilled = 1 - smoothstep(0.75, arrivalEnd - arrivalFlight, dt)
    frame.crouch = spring.crouch
    // He tips forward over his feet and the tail swings up to hold him.
    frame.lean = 0.30 * exp(-10 * dt) * spring.fade - 0.10 * spring.wave
    frame.tail =
      -0.27 * exp(-12 * dt)
      + (0.20 * flick(at: dt - 0.03) + 0.30 * flick(at: dt - 0.46) + 0.22 * flick(at: dt - 0.72))
      * stilled
    // Two smaller beats for balance, then the wings close and shuffle home.
    let closing = smoothstep(0.10, 0.34, dt)
    frame.spread = 1 - closing
    frame.stroke = cos(beat) * exp(-5 * dt) * (1 - closing)
    frame.wingBend = sin(beat) * exp(-5 * dt) * (1 - closing)
    frame.wing = 0.20 * sin(.pi * min(1, max(0, (dt - 0.40) / 0.24)))
    frame.scaleY = 1 - 0.06 * spring.wave
    frame.pitchRad = 0.03 * spring.wave
    return frame
  }
  // swiftlint:enable identifier_name large_tuple

  static func smoothstep(_ edge0: Float, _ edge1: Float, _ value: Float) -> Float {
    let t = min(max((value - edge0) / (edge1 - edge0), 0), 1)
    return t * t * (3 - 2 * t)
  }

  private static func stepSpring(
    _ value: inout Float,
    rate: inout Float,
    toward target: Float,
    spring: Spring,
    delta: Float
  ) {
    rate += (spring.stiffness * (target - value) - spring.damping * rate) * delta
    value += rate * delta
  }

  private mutating func noteActivity(triggerRuffleIfSleeping: Bool) {
    untouchedSeconds = 0
    let wasLoaf = isAutoSleepyLoaf
    if isAutoSleepyLoaf {
      isAutoSleepyLoaf = false
    }
    if triggerRuffleIfSleeping && (wasLoaf || sleepBlend > 0.35) && wakeRuffleAge == nil {
      wakeRuffleAge = 0
      activeBlink = .normal
    }
  }

  private mutating func resetVolatileTransientsForRest() {
    activeBlink = nil
    pendingDoubleBlinkIn = nil
    activeHop = nil
    activeArrival = nil
    activeSquint = nil
    activeChirp = nil
    smoothedBeakOpen = 0
    doubleTake = nil
    wakeRuffleAge = nil
    sleepBlend = 0
    petBlend = 0
    petReleaseHoldRemaining = nil
    pendingPetReleasePeep = false
    simulatedPetRemaining = nil
    isDragging = false
    isHovering = false
    yaw = BirdPose.restYaw
    pitch = 0
    roll = 0
    greetingIn = nil
    recentPokeTimes.removeAll(keepingCapacity: true)
    tapRollDecayIn = nil
    bodyTurn = 0
    bodyTurnRate = 0
    tailFlickAge = nil
    yawRate = 0
    pitchRate = 0
    rollRate = 0
    targetYaw = BirdPose.restYaw
    targetPitch = 0
    targetRoll = 0
    gazeYaw = 0
    gazePitch = 0
    gazeYawRate = 0
    gazePitchRate = 0
  }

  private mutating func sampleBlinkInterval(wantsSleep: Bool) -> Float {
    if wantsSleep { return rng.range(1.9...3.8) }
    switch mood {
    case .thinking: return rng.range(3.4...6.8)
    case .sleepy: return rng.range(1.9...3.8)
    case .neutral, .curious: return rng.range(2.6...6.2)
    }
  }

  private mutating func pickIdleGlance() {
    let prevYaw = targetYaw
    let prevPitch = targetPitch
    let wantsSleep = mood == .sleepy || isAutoSleepyLoaf

    if wantsSleep {
      holdRemaining = rng.range(2.2...4.2)
      targetYaw = rng.range((-12 * .pi / 180)...(12 * .pi / 180))
      targetPitch = rng.range((-4 * .pi / 180)...(4 * .pi / 180))
      targetRoll = rng.range((-3 * .pi / 180)...(3 * .pi / 180))
      return
    }

    if mood == .thinking {
      holdRemaining = rng.range(1.8...3.4)
      targetYaw = rng.range((-20 * .pi / 180)...(24 * .pi / 180))
      targetPitch = rng.range((-15 * .pi / 180)...(-4 * .pi / 180)) // subtle upward contemplation
      targetRoll = rng.range((-7 * .pi / 180)...(7 * .pi / 180))
      return
    }

    holdRemaining = mood == .curious ? rng.range(1.0...2.2) : rng.range(idleHold)
    let lookingFront = abs(targetYaw) + abs(targetPitch) > 0.05 && rng.nextUnitFloat() < 0.35
    if lookingFront {
      targetYaw = 0
      targetPitch = 0
    } else {
      var nextYaw: Float
      repeat {
        nextYaw = rng.range(-idleYaw...idleYaw)
      } while abs(nextYaw - targetYaw) < idleYaw * 0.5
      targetYaw = nextYaw
      targetPitch = rng.range(-idlePitch...idlePitch)
    }

    // Saccade-coupled blink on larger head snaps (> 22°).
    let deltaAngle = abs(targetYaw - prevYaw) + abs(targetPitch - prevPitch)
    if deltaAngle > 22 * .pi / 180 && activeBlink == nil && activeSquint == nil && rng.nextUnitFloat() < 0.65 {
      activeBlink = .normal
      nextBlinkIn = sampleBlinkInterval(wantsSleep: false)
    }

    // Curious two-beat double-take (~20% on .curious, ~12% on .neutral front glance).
    let doubleTakeChance: Float = mood == .curious ? 0.20 : (abs(targetYaw) < 10 * .pi / 180 ? 0.12 : 0)
    if rng.nextUnitFloat() < doubleTakeChance {
      let sign = lastDoubleTakeSign
      lastDoubleTakeSign = -lastDoubleTakeSign
      let basePitch = targetPitch
      targetRoll = sign * (10 * .pi / 180)
      targetPitch = basePitch - (3 * .pi / 180)
      doubleTake = DoubleTakeState(
        remaining: 0.35,
        secondRoll: -sign * (6 * .pi / 180),
        restorePitch: basePitch,
        blinkOnBeat2: rng.nextUnitFloat() < 0.50
      )
      holdRemaining = max(holdRemaining, 1.8)
    } else if rng.nextUnitFloat() < (mood == .curious ? 0.65 : 0.45) {
      let maxRoll: Float = mood == .curious ? 11 * .pi / 180 : 10 * .pi / 180
      targetRoll = rng.range(-maxRoll...maxRoll)
    } else {
      targetRoll = 0
    }
  }

  private mutating func updateFacingAndDidChange() -> Bool {
    let horizontal = targetYaw / maxYaw
    let vertical = targetPitch / maxPitch
    let next: Facing
    if max(abs(horizontal), abs(vertical)) <= 0.5 {
      next = .front
    } else if abs(horizontal) >= abs(vertical) {
      next = horizontal > 0 ? .right : .left
    } else {
      next = vertical > 0 ? .downward : .upward
    }
    guard next != facing else { return false }
    facing = next
    return true
  }
}

// MARK: - Render Stage Budget & Lifecycle Policy

/// Deterministic decisions emitted by `BirdSpinnerRenderBudgetPolicy` so the
/// host registry can activate, evict, or purge RealityKit resources without
/// coupling policy tests to a live GPU or `ARView`.
struct BirdSpinnerStageDecision: Equatable, Sendable {
  /// Stage IDs that now hold a live 3D rendering lease.
  var activated: [UUID] = []
  /// Stage IDs evicted back to static `LaunchIcon` to honor concurrency or
  /// memory budgets.
  var evicted: [UUID] = []
  /// Whether `BirdSpinnerAssets` should purge its cached template/IBL tasks
  /// (when memory pressure arrives with no active stage, or to drop idle
  /// template retention under pressure).
  var shouldPurgeAssetCache: Bool = false
}

/// Pure, deterministic lifecycle and memory budget controller for `BirdSpinner`.
///
/// Guarantees:
/// - At most `effectiveCapacity` live 3D stages exist simultaneously (1 on
///   compact iPhone so modal sheets like `LoginView` never contend with a
///   covered tab's `ARView`, 2 on iPad/macOS, clamped to 1 under memory
///   pressure).
/// - Newest foreground stage wins via LRU eviction: covered stages seamlessly
///   fall back to `LaunchIcon`, tear down their `ARView`, and automatically
///   promote back to live 3D once the covering stage releases its lease.
/// - Exponential retry backoff is bounded per appearance and resets on fresh
///   appearance or foreground return so a transient Metal/GPU failure never
///   permanently hides the 3D bird.
/// - `LaunchIcon` never fades out until at least `requiredSettledFrames` active
///   frames have rendered into a valid non-zero viewport.
struct BirdSpinnerRenderBudgetPolicy: Equatable, Sendable {
  static let requiredSettledFrames: Int = 2
  static let maxRetriesPerAppearance: Int = 3
  private static let retryDelaysMilliseconds: [Int] = [250, 500, 1_000]

  /// Baseline concurrent stage limit for this device class.
  let baseCapacity: Int
  /// Optional DEBUG override (e.g. `BirdSpinnerPlayground` showing 4 sizes).
  var debugMinimumCapacity: Int?
  /// Active when the OS reports memory pressure or `.serious`/`.critical` thermal state.
  private(set) var isMemoryConstrained: Bool = false
  /// Currently leased stage IDs ordered lowest -> highest priority (`order`).
  private(set) var activeStageIDs: [UUID] = []
  /// Visible stages waiting on `LaunchIcon` after eviction or deferral.
  private(set) var waitingStageIDs: [UUID] = []
  /// Monotonic presentation order per registered stage ID so background -> foreground
  /// restoration always favors the topmost view regardless of `scenePhase` callback order.
  private var stageOrders: [UUID: UInt64] = [:]
  private var nextAutoOrder: UInt64 = 0

  init(baseCapacity: Int) {
    self.baseCapacity = max(1, baseCapacity)
  }

  var effectiveCapacity: Int {
    if isMemoryConstrained {
      return 1
    }
    if let debugMinimumCapacity {
      return max(baseCapacity, debugMinimumCapacity)
    }
    return baseCapacity
  }

  /// Requests a live 3D rendering lease for a visible `BirdSpinner`.
  /// Pass an explicit `order` (captured on `onAppear`) to preserve foreground
  /// priority across `.background -> .active` transitions regardless of delivery order.
  mutating func requestStage(id: UUID, order: UInt64? = nil) -> BirdSpinnerStageDecision {
    var decision = BirdSpinnerStageDecision()
    let resolvedOrder: UInt64
    if let order {
      resolvedOrder = order
      nextAutoOrder = max(nextAutoOrder, order)
    } else {
      nextAutoOrder &+= 1
      resolvedOrder = nextAutoOrder
    }
    stageOrders[id] = resolvedOrder

    if activeStageIDs.contains(id) {
      sortByOrder(&activeStageIDs)
      return decision
    }

    waitingStageIDs.removeAll { $0 == id }

    let cap = effectiveCapacity
    if activeStageIDs.count < cap {
      activeStageIDs.append(id)
      sortByOrder(&activeStageIDs)
      decision.activated.append(id)
      return decision
    }

    sortByOrder(&activeStageIDs)
    // Only evict an active stage if this requester is newer (or equal) in presentation order.
    if let lowestActive = activeStageIDs.first,
       (stageOrders[lowestActive] ?? 0) <= resolvedOrder {
      while activeStageIDs.count >= cap, !activeStageIDs.isEmpty {
        let evicted = activeStageIDs.removeFirst()
        waitingStageIDs.removeAll { $0 == evicted }
        waitingStageIDs.append(evicted)
        decision.evicted.append(evicted)
      }
      sortByOrder(&waitingStageIDs)
      activeStageIDs.append(id)
      sortByOrder(&activeStageIDs)
      decision.activated.append(id)
    } else {
      waitingStageIDs.append(id)
      sortByOrder(&waitingStageIDs)
    }
    return decision
  }

  /// Releases a stage when its view disappears or the app enters `.background`.
  /// Automatically promotes the highest-priority waiting visible stage into the freed slot.
  mutating func releaseStage(id: UUID) -> BirdSpinnerStageDecision {
    var decision = BirdSpinnerStageDecision()
    let wasActive = activeStageIDs.contains(id)
    activeStageIDs.removeAll { $0 == id }
    waitingStageIDs.removeAll { $0 == id }
    stageOrders[id] = nil

    if wasActive {
      promoteWaitingStages(into: &decision)
    }
    if isMemoryConstrained && activeStageIDs.isEmpty {
      decision.shouldPurgeAssetCache = true
    }
    return decision
  }

  /// Responds to a system memory warning or severe thermal pressure:
  /// clamps active stages to 1, evicts lower-priority stages, and requests asset cache purge.
  mutating func handleMemoryWarning() -> BirdSpinnerStageDecision {
    isMemoryConstrained = true
    var decision = BirdSpinnerStageDecision()
    decision.shouldPurgeAssetCache = true

    sortByOrder(&activeStageIDs)
    let cap = effectiveCapacity
    while activeStageIDs.count > cap {
      let oldest = activeStageIDs.removeFirst()
      waitingStageIDs.removeAll { $0 == oldest }
      waitingStageIDs.append(oldest)
      decision.evicted.append(oldest)
    }
    sortByOrder(&waitingStageIDs)
    return decision
  }

  /// Clears transient memory-pressure clamping on foreground return and promotes
  /// any waiting visible stage if capacity permits.
  mutating func handleForegroundActive() -> BirdSpinnerStageDecision {
    isMemoryConstrained = false
    var decision = BirdSpinnerStageDecision()
    promoteWaitingStages(into: &decision)
    return decision
  }

  /// Updates an optional DEBUG minimum capacity (used by `BirdSpinnerPlayground`).
  mutating func setDebugMinimumCapacity(_ minimum: Int?) -> BirdSpinnerStageDecision {
    debugMinimumCapacity = minimum.map { max(1, $0) }
    var decision = BirdSpinnerStageDecision()
    sortByOrder(&activeStageIDs)
    let cap = effectiveCapacity
    while activeStageIDs.count > cap {
      let oldest = activeStageIDs.removeFirst()
      waitingStageIDs.removeAll { $0 == oldest }
      waitingStageIDs.append(oldest)
      decision.evicted.append(oldest)
    }
    sortByOrder(&waitingStageIDs)
    promoteWaitingStages(into: &decision)
    return decision
  }

  private mutating func promoteWaitingStages(into decision: inout BirdSpinnerStageDecision) {
    sortByOrder(&waitingStageIDs)
    let cap = effectiveCapacity
    while activeStageIDs.count < cap, let next = waitingStageIDs.popLast() {
      activeStageIDs.append(next)
      decision.activated.append(next)
    }
    sortByOrder(&activeStageIDs)
  }

  private func sortByOrder(_ ids: inout [UUID]) {
    ids.sort { (stageOrders[$0] ?? 0) < (stageOrders[$1] ?? 0) }
  }

  /// Bounded exponential retry backoff per appearance (`250ms`, `500ms`, `1000ms`),
  /// returning `nil` once `maxRetriesPerAppearance` has been exhausted.
  static func retryDelayMilliseconds(forAttempt attempt: Int) -> Int? {
    guard attempt >= 0, attempt < maxRetriesPerAppearance else { return nil }
    return retryDelaysMilliseconds[min(attempt, retryDelaysMilliseconds.count - 1)]
  }

  /// Pure reveal gate preventing `LaunchIcon` from fading out over an unpresented,
  /// zero-sized, or paused frame.
  static func shouldRevealLiveBird(
    renderedFrames: Int,
    hasValidViewport: Bool,
    isPaused: Bool
  ) -> Bool {
    !isPaused && hasValidViewport && renderedFrames >= requiredSettledFrames
  }
}
