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
/// Exposed as a value type so unit tests can verify eyelid staging
/// without needing a live RealityKit scene.
struct BirdRigEyeState: Equatable, Sendable {
  let lidUpperLDeg: Float
  let lidUpperRDeg: Float
  let lidLowerLDeg: Float
  let lidLowerRDeg: Float
  let squintArcEnabled: Bool
  let blinkArcL: Bool
  let blinkArcR: Bool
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
      entity.orientation =
        rest
        * simd_quatf(angle: yawRad, axis: [0, 1, 0])
        * simd_quatf(angle: pitchRad, axis: [1, 0, 0])
    }
  }

  /// The closed lines follow the surface of the cheek. Their USD rest scale
  /// keeps them inside the face until the rig takes ownership of visibility.
  @MainActor
  private final class Eye {
    let globe: Joint?
    let gaze: Joint?
    let upper: Joint?
    let lower: Joint?
    let happy: Joint?
    let blink: Joint?

    init(_ side: String, bind: (String) -> Joint?) {
      globe = bind("Eye" + side)
      gaze = bind("Eye" + side + "Gaze")
      upper = bind("LidUpper" + side)
      lower = bind("LidLower" + side)
      happy = bind("SquintArc" + side)
      blink = bind("BlinkArc" + side)
      for line in [happy, blink] {
        line?.entity.isEnabled = false
        line?.entity.scale = .one
      }
      upper?.entity.isEnabled = false
      lower?.entity.isEnabled = false
    }

    func apply(top: Float, bottom: Float, smiling: Bool, closed: Bool) {
      func show(_ joint: Joint?, _ visible: Bool) {
        guard let entity = joint?.entity, entity.isEnabled != visible else { return }
        entity.isEnabled = visible
      }
      let open = !smiling && !closed
      show(globe, open)
      show(gaze, open)
      show(upper, open && top > 0.3)
      show(lower, open && bottom < -0.3)
      show(happy, smiling)
      show(blink, closed)
      if open {
        upper?.setLocalRotation(xDeg: top)
        lower?.setLocalRotation(xDeg: bottom)
      }
    }
  }

  private let left: Eye
  private let right: Eye
  private var lastEyes: BirdRigEyeState?
  let beakUpper: Joint?
  let beakLower: Joint?
  let body: BirdBodyRig?
  let diagnostics: BirdRigDiagnostics

  init(bird: Entity) {
    var allPairs: [(String, Joint?)] = []
    func bind(_ name: String) -> Joint? {
      let joint = bird.findEntity(named: name).map { Joint(name: name, entity: $0) }
      allPairs.append((name, joint))
      return joint
    }

    body = BirdBodyRig(bird: bird)
    left = Eye("L", bind: bind)
    right = Eye("R", bind: bind)
    beakUpper = bind("BeakUpper")
    beakLower = bind("BeakLower")
    let bodyNames = [
      "Breast", "HeadTurn", "Spine/Neck", "WingL", "WingR", "FlightL", "FlightR", "Tail",
      "LegL", "LegR"
    ]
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

  /// The happy arc takes precedence over an overlapping blink. Until the
  /// switch, rotate the lids together so the globe is always covered.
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

    return BirdRigEyeState(
      lidUpperLDeg: lidUpperL,
      lidUpperRDeg: lidUpperR,
      lidLowerLDeg: lidLowerL,
      lidLowerRDeg: lidLowerR,
      squintArcEnabled: arcEnabled,
      blinkArcL: !arcEnabled && blinkL >= 0.84,
      blinkArcR: !arcEnabled && blinkR >= 0.84
    )
  }

  /// Applies the matching body, face and gaze for this frame.
  func apply(_ pose: BirdPose) {
    body?.apply(pose)
    let eyes = Self.resolvedEyeState(for: pose)
    if eyes != lastEyes {
      left.apply(
        top: eyes.lidUpperLDeg, bottom: eyes.lidLowerLDeg,
        smiling: eyes.squintArcEnabled, closed: eyes.blinkArcL)
      right.apply(
        top: eyes.lidUpperRDeg, bottom: eyes.lidLowerRDeg,
        smiling: eyes.squintArcEnabled, closed: eyes.blinkArcR)
      lastEyes = eyes
    }

    let open = min(max(pose.beakOpen, 0), 1)
    beakUpper?.setLocalRotation(xDeg: open * -6)
    beakLower?.setLocalRotation(xDeg: open * 22)

    let maxGaze = BirdMotionCore.maxGazeLeadRad
    let gx = min(max(pose.gazeLead.x, -maxGaze), maxGaze)
    let gy = min(max(pose.gazeLead.y, -maxGaze), maxGaze)
    left.gaze?.setLocalGaze(yawRad: gx, pitchRad: gy)
    right.gaze?.setLocalGaze(yawRad: gx, pitchRad: gy)
  }
}
