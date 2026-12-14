//
//  BirdRig.swift
//  Catbird
//
//  Binds the full-body songbird and its facial pivots to BirdPose.
//  Snapshots each facial joint’s rest orientation to keep rotations axis-exact under
//  `Root`'s `-90°` Z-up→Y-up transform, dirty-gates RealityKit writes, and
//  degrades gracefully if any optional joint is absent.
//

import Foundation
import RealityKit
import simd

/// Pure computed eye-lid and squint angles produced by `BirdRig.resolvedEyeState(for:)`.
/// Exposed as a value type so unit tests can verify exact `v5` staging invariants
/// without needing a live RealityKit scene.
struct BirdRigEyeState: Equatable, Sendable {
  let lidUpperLDeg: Float
  let lidUpperRDeg: Float
  let lidLowerLDeg: Float
  let lidLowerRDeg: Float
  let squintArcEnabled: Bool
  let squintArcDeg: Float
}

/// Snapshot of which rig prims and materials were found on the loaded model
/// (displayed in `BirdSpinnerPlayground`'s debug Rig Inspector).
struct BirdRigDiagnostics: Equatable, Sendable {
  let boundJointNames: [String]
  let missingJointNames: [String]
  let materialNames: [String]
}

@MainActor
final class BirdRig {
  @MainActor
  final class Joint {
    let name: String
    let entity: Entity
    let rest: simd_quatf
    private var lastAppliedXDeg: Float?
    private var lastAppliedGaze: SIMD2<Float>?

    init(name: String, entity: Entity) {
      self.name = name
      self.entity = entity
      self.rest = entity.orientation
    }

    func setLocalRotation(xDeg: Float) {
      if let last = lastAppliedXDeg, abs(last - xDeg) < 1e-3 { return }
      lastAppliedXDeg = xDeg
      entity.orientation = rest * simd_quatf(angle: xDeg * .pi / 180, axis: [1, 0, 0])
    }

    func setLocalGaze(yawRad: Float, pitchRad: Float) {
      let next = SIMD2<Float>(yawRad, pitchRad)
      if let last = lastAppliedGaze, simd_length(last - next) < 1e-4 { return }
      lastAppliedGaze = next
      entity.orientation = rest
        * simd_quatf(angle: yawRad, axis: [0, 1, 0])
        * simd_quatf(angle: pitchRad, axis: [1, 0, 0])
    }
  }

  let lidUpperL: Joint?
  let lidUpperR: Joint?
  let lidLowerL: Joint?
  let lidLowerR: Joint?
  let squintArcL: Joint?
  let squintArcR: Joint?
  let beakUpper: Joint?
  let beakLower: Joint?
  let eyeGazeL: Joint?
  let eyeGazeR: Joint?
  let body: BirdBodyRig?
  let diagnostics: BirdRigDiagnostics

  init(bird: Entity) {
    func bind(_ name: String) -> Joint? {
      bird.findEntity(named: name).map { Joint(name: name, entity: $0) }
    }

    body = BirdBodyRig(bird: bird)
    lidUpperL = bind("LidUpperL")
    lidUpperR = bind("LidUpperR")
    lidLowerL = bind("LidLowerL")
    lidLowerR = bind("LidLowerR")
    squintArcL = bind("SquintArcL")
    squintArcR = bind("SquintArcR")
    beakUpper = bind("BeakUpper")
    beakLower = bind("BeakLower")
    eyeGazeL = bind("EyeLGaze")
    eyeGazeR = bind("EyeRGaze")

    // SquintArc starts disabled at rest so zero stray pixels or GPU draw work occur.
    squintArcL?.entity.isEnabled = false
    squintArcR?.entity.isEnabled = false

    let allPairs: [(String, Joint?)] = [
      ("LidUpperL", lidUpperL), ("LidUpperR", lidUpperR),
      ("LidLowerL", lidLowerL), ("LidLowerR", lidLowerR),
      ("SquintArcL", squintArcL), ("SquintArcR", squintArcR),
      ("BeakUpper", beakUpper), ("BeakLower", beakLower),
      ("EyeLGaze", eyeGazeL), ("EyeRGaze", eyeGazeR),
    ]
    let bodyNames = ["Breast", "HeadTurn", "Spine/Neck", "WingL", "WingR", "Tail", "FootL", "FootR"]
    let bound = (body == nil ? [] : bodyNames) + allPairs.compactMap { $0.1 != nil ? $0.0 : nil }
    let missing = (body == nil ? bodyNames : []) + allPairs.compactMap { $0.1 == nil ? $0.0 : nil }

    var materials = Set<String>()
    func collectMaterials(in entity: Entity) {
      if let model = entity.components[ModelComponent.self] {
        for mat in model.materials {
          if let name = mat.name { materials.insert(name) }
        }
      }
      for child in entity.children { collectMaterials(in: child) }
    }
    collectMaterials(in: bird)
    self.diagnostics = BirdRigDiagnostics(
      boundJointNames: bound,
      missingJointNames: missing,
      materialNames: materials.sorted()
    )
  }

  /// Eye movements in the face’s local coordinates.
  /// - `blink`: `LidUpper` `0° → +82°`, `LidLower` `0° → -64°`, `SquintArc` disabled at `0°`
  /// - `sleepy` / `sleepyLoaf`: `LidUpper` `0° → +46°` / `+53°`, `LidLower` `0°`
  /// - `happySquint` (`s ∈ 0...1`):
  ///   - Close to the blink rim, then tuck it below the cheek.
  ///   - As soon as the eye is covered, reveal the smile near its final
  ///     angle so the face has no blank frame while the arc moves into place.
  nonisolated static func resolvedEyeState(for pose: BirdPose) -> BirdRigEyeState {
    let s = min(max(pose.happySquint, 0), 1)
    let droopDeg = min(max(pose.lidDroopDeg, 0), 53)
    let blinkL = min(max(pose.blinkL, 0), 1)
    let blinkR = min(max(pose.blinkR, 0), 1)

    let squintCloseDeg =
      BirdMotionCore.smoothstep(0, 0.45, s) * 82 + BirdMotionCore.smoothstep(0.45, 0.49, s) * 44
    let lowerClose = BirdMotionCore.smoothstep(0.10, 0.45, s)
    let lowerVisible = 1 - BirdMotionCore.smoothstep(0.45, 0.49, s)

    let lidUpperL = max(droopDeg, max(blinkL * 82, squintCloseDeg))
    let lidUpperR = max(droopDeg, max(blinkR * 82, squintCloseDeg))
    let lidLowerL = lowerVisible * max(blinkL, lowerClose) * -64
    let lidLowerR = lowerVisible * max(blinkR, lowerClose) * -64

    let arcEnabled = squintCloseDeg >= 120
    let arcDeg = arcEnabled ? -76 - 10 * BirdMotionCore.smoothstep(0.49, 1, s) : 0

    return BirdRigEyeState(
      lidUpperLDeg: lidUpperL,
      lidUpperRDeg: lidUpperR,
      lidLowerLDeg: lidLowerL,
      lidLowerRDeg: lidLowerR,
      squintArcEnabled: arcEnabled,
      squintArcDeg: arcDeg
    )
  }

  /// Applies the matching body, face and gaze for this frame.
  func apply(_ pose: BirdPose) {
    body?.apply(pose)
    let eyes = Self.resolvedEyeState(for: pose)
    lidUpperL?.setLocalRotation(xDeg: eyes.lidUpperLDeg)
    lidUpperR?.setLocalRotation(xDeg: eyes.lidUpperRDeg)
    lidLowerL?.setLocalRotation(xDeg: eyes.lidLowerLDeg)
    lidLowerR?.setLocalRotation(xDeg: eyes.lidLowerRDeg)

    if let sqL = squintArcL {
      if sqL.entity.isEnabled != eyes.squintArcEnabled {
        sqL.entity.isEnabled = eyes.squintArcEnabled
      }
      sqL.setLocalRotation(xDeg: eyes.squintArcDeg)
    }
    if let sqR = squintArcR {
      if sqR.entity.isEnabled != eyes.squintArcEnabled {
        sqR.entity.isEnabled = eyes.squintArcEnabled
      }
      sqR.setLocalRotation(xDeg: eyes.squintArcDeg)
    }

    let open = min(max(pose.beakOpen, 0), 1)
    beakUpper?.setLocalRotation(xDeg: open * -6)
    beakLower?.setLocalRotation(xDeg: open * 22)

    let maxGaze = BirdMotionCore.maxGazeLeadRad
    let gx = min(max(pose.gazeLead.x, -maxGaze), maxGaze)
    let gy = min(max(pose.gazeLead.y, -maxGaze), maxGaze)
    eyeGazeL?.setLocalGaze(yawRad: gx, pitchRad: gy)
    eyeGazeR?.setLocalGaze(yawRad: gx, pitchRad: gy)
  }
}
