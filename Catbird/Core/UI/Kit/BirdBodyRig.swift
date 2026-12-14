//
//  BirdBodyRig.swift
//  Catbird
//

import RealityKit
import simd

/// The USD root maps the sculpt's +Z up and −Y forward into RealityKit.
/// Everything below it stays in the sculpt's local coordinates.
@MainActor
final class BirdBodyRig {
  private let breast: Entity
  private let breastRest: Transform
  private let skin: ModelEntity
  private let neck: Int
  private let face: Entity
  private let tail: Entity
  private let wings: (left: Entity, right: Entity)
  private let feet: (left: Entity, right: Entity)
  private var previous: BirdPose?

  init?(bird: Entity) {
    guard let breast = bird.findEntity(named: "Breast"),
      let face = breast.findEntity(named: "HeadTurn"),
      let skin = breast.findEntity(named: "Skin") as? ModelEntity,
      let neck = skin.jointNames.firstIndex(of: "Spine/Neck"),
      skin.jointTransforms.indices.contains(neck),
      let tail = breast.findEntity(named: "Tail"),
      let wingL = breast.findEntity(named: "WingL"),
      let wingR = breast.findEntity(named: "WingR"),
      let footL = bird.findEntity(named: "FootL"),
      let footR = bird.findEntity(named: "FootR")
    else { return nil }
    self.breast = breast
    breastRest = breast.transform
    self.skin = skin
    self.neck = neck
    self.face = face
    self.tail = tail
    wings = (wingL, wingR)
    feet = (footL, footR)
  }

  func apply(_ pose: BirdPose) {
    guard previous != pose else { return }
    let motion = pose.body
    let turn = motion.turn
    let nod = min(0.33, max(-0.34, pose.pitch * 0.64))
    let tilt = min(0.25, max(-0.25, pose.roll))
    let direction = (pose.yaw - BirdPose.restYaw) * 0.81 - turn
    let yaw = min(0.36, max(-0.58, direction))

    // A single continuous mesh carries the cap, face, throat and body. Its
    // weighted neck and the rigid eye and beak pivots rotate in lockstep.
    let look = Self.z(yaw) * Self.x(nod) * Self.y(-tilt)
    if face.orientation.vector != look.vector {
      face.orientation = look
      skin.jointTransforms[neck].rotation = look
    }

    // Move the breast over planted feet rather than scaling the entire bird.
    let settle = pose.offsetY - motion.rise
    var chest = breastRest
    chest.translation.z += 0.18 * settle + 0.066 * (pose.scale.y - 1)
    chest.rotation = Self.z(turn) * Self.x(nod * 0.22) * Self.y(-tilt * 0.13)
    breast.transform = chest

    tail.orientation = Self.z(motion.tailSwing) * Self.x(motion.tailPitch)
    if previous?.body.wingLift != motion.wingLift {
      let lift = motion.wingLift
      // First clear the flank, then raise the trailing edge in the upstroke.
      let elevation = Self.x(lift * (0.36 + 0.34 * lift))
      wings.left.orientation = Self.z(-lift * 1.54) * elevation * Self.y(-lift * 0.64)
      wings.right.orientation = Self.z(lift * 1.54) * elevation * Self.y(lift * 0.64)
    }
    if previous?.body.rise != motion.rise {
      let fold = BirdMotionCore.smoothstep(0, 0.13, motion.rise)
      feet.left.orientation = Self.x(0.38 * fold)
      feet.right.orientation = Self.x(0.46 * fold)
    }
    previous = pose
  }

  private static func x(_ angle: Float) -> simd_quatf {
    simd_quatf(angle: angle, axis: [1, 0, 0])
  }

  private static func y(_ angle: Float) -> simd_quatf {
    simd_quatf(angle: angle, axis: [0, 1, 0])
  }

  private static func z(_ angle: Float) -> simd_quatf {
    simd_quatf(angle: angle, axis: [0, 0, 1])
  }
}
