//
//  BirdBodyRig.swift
//  Catbird
//

import RealityKit
import simd

/// The USD root maps the sculpt's +Z up and −Y forward into RealityKit.
/// Everything below it stays in the sculpt's local coordinates, where +X is
/// the bird's left.
@MainActor
final class BirdBodyRig {
  /// One leg: a thigh hidden in the belly feathers, the bare shank below the
  /// ankle and the toes. The rest pose is the standing sculpt.
  @MainActor
  private struct Leg {
    let hip: Entity
    let shank: Entity
    let foot: Entity
    let hipRest: SIMD3<Float>
    let ankleRest: SIMD3<Float>
    let padRest: SIMD3<Float>
    let thigh: Float
    let shin: Float
    let bendAxis: SIMD3<Float>
    let restBend: Float

    init?(bird: Entity, side: String) {
      guard let hip = bird.findEntity(named: "Leg" + side),
        let shank = hip.findEntity(named: "Shank"),
        let foot = shank.findEntity(named: "Foot")
      else { return nil }
      self.hip = hip
      self.shank = shank
      self.foot = foot
      hipRest = hip.position
      ankleRest = shank.position
      padRest = foot.position
      thigh = simd_length(ankleRest)
      shin = simd_length(padRest)
      let axis = simd_cross(ankleRest, padRest)
      guard thigh > 0, shin > 0, simd_length(axis) > 0 else { return nil }
      bendAxis = simd_normalize(axis)
      restBend = BirdBodyRig.angle(from: ankleRest, to: padRest)
    }

    /// Where the standing toes sit, in the same space as the hip.
    var plant: SIMD3<Float> { hipRest + ankleRest + padRest }

    /// Puts the hip at `origin` and the toes as near `target` as the leg
    /// reaches. `level` 1 keeps the toes square to the perch; 0 lets them
    /// trail from the shank.
    func solve(origin: SIMD3<Float>, target: SIMD3<Float>, level: Float) {
      let reach = target - origin
      let longest = (thigh + shin) * 0.999
      let shortest = abs(thigh - shin) + 0.012
      let distance = min(longest, max(shortest, simd_length(reach)))
      // The angle between thigh and shin, by the law of cosines.
      let cosine = (thigh * thigh + shin * shin - distance * distance) / (2 * thigh * shin)
      let bend = (Float.pi - acos(min(1, max(-1, cosine)))) - restBend
      let knee = simd_quatf(angle: bend, axis: bendAxis)
      let folded = ankleRest + knee.act(padRest)
      let aim =
        simd_length(reach) > 0.0001
        ? simd_quatf(from: simd_normalize(folded), to: simd_normalize(reach))
        : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
      hip.position = origin
      hip.orientation = aim
      shank.orientation = knee
      let carried = aim * knee
      let toes = simd_slerp(carried, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), level)
      foot.orientation = carried.inverse * toes
    }
  }

  /// A spread wing on the shoulder pivot, with a wrist.
  @MainActor
  private struct FlightWing {
    let arm: Entity
    let hand: Entity
    let side: Float

    init?(breast: Entity, side: String) {
      guard let arm = breast.findEntity(named: "Flight" + side),
        let hand = arm.findEntity(named: "Hand")
      else { return nil }
      self.arm = arm
      self.hand = hand
      self.side = side == "L" ? 1 : -1
    }
  }

  private let bird: Entity
  private let breast: Entity
  private let breastRest: Transform
  private let skin: ModelEntity
  private let neck: Int
  private let face: Entity
  private let tail: Entity
  private let wings: (left: Entity, right: Entity)
  private let flight: (left: FlightWing, right: FlightWing)
  private let legs: (left: Leg, right: Leg)
  private var stance: (position: SIMD3<Float>, orientation: simd_quatf)?
  private var previous: BirdPose?

  /// Scale that keeps an entity in the scene without drawing it.
  private static let hidden: Float = 0.001

  init?(bird: Entity) {
    guard let breast = bird.findEntity(named: "Breast"),
      let face = breast.findEntity(named: "HeadTurn"),
      let skin = breast.findEntity(named: "Skin") as? ModelEntity,
      let neck = skin.jointNames.firstIndex(of: "Spine/Neck"),
      skin.jointTransforms.indices.contains(neck),
      let tail = breast.findEntity(named: "Tail"),
      let wingL = breast.findEntity(named: "WingL"),
      let wingR = breast.findEntity(named: "WingR"),
      let flightL = FlightWing(breast: breast, side: "L"),
      let flightR = FlightWing(breast: breast, side: "R"),
      let legL = Leg(bird: bird, side: "L"),
      let legR = Leg(bird: bird, side: "R")
    else { return nil }
    self.bird = bird
    self.breast = breast
    breastRest = breast.transform
    self.skin = skin
    self.neck = neck
    self.face = face
    self.tail = tail
    wings = (wingL, wingR)
    flight = (flightL, flightR)
    legs = (legL, legR)
  }

  func apply(_ pose: BirdPose) {
    guard previous != pose else { return }
    let motion = pose.body
    let turn = motion.turn
    // The head holds its line while the body pitches under it.
    let nod = min(0.33, max(-0.34, pose.pitch * 0.64 + motion.pitch * 0.72))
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

    place(motion)

    // Move the breast over planted feet rather than scaling the entire bird.
    let settle = pose.offsetY - motion.rise
    var chest = breastRest
    chest.translation.z += 0.18 * settle + 0.066 * (pose.scale.y - 1) - motion.crouch
    chest.rotation =
      Self.z(turn) * Self.x(pose.pitch * 0.14 - motion.pitch) * Self.y(-tilt * 0.13)
    breast.transform = chest

    tail.orientation = Self.z(motion.tailSwing) * Self.x(motion.tailPitch)
    fold(motion)
    spread(motion)
    stand(motion, chest: chest)
    previous = pose
  }

  /// Carries the whole bird off its perch. The first pose applied is taken
  /// as the standing place, which the host sets before any motion.
  private func place(_ motion: BirdBodyPose) {
    let home = stance ?? (bird.position, bird.orientation)
    stance = home
    let moved = previous?.body
    guard
      moved?.rise != motion.rise || moved?.travel != motion.travel
        || moved?.depth != motion.depth || moved?.heading != motion.heading
    else { return }
    bird.position = home.position + [motion.travel, motion.rise, motion.depth]
    bird.orientation = Self.y(motion.heading) * home.orientation
  }

  private func fold(_ motion: BirdBodyPose) {
    guard previous?.body.wingLift != motion.wingLift || previous?.body.spread != motion.spread
    else { return }
    let lift = motion.wingLift
    // First clear the flank, then raise the trailing edge in the upstroke.
    let elevation = Self.x(lift * (0.36 + 0.34 * lift))
    wings.left.orientation = Self.z(-lift * 1.54) * elevation * Self.y(-lift * 0.64)
    wings.right.orientation = Self.z(lift * 1.54) * elevation * Self.y(lift * 0.64)
    // The folded wing gives way once the spread one has cleared the flank.
    let size: Float = motion.spread > 0.42 ? Self.hidden : 1
    if wings.left.scale.x != size {
      wings.left.scale = SIMD3(repeating: size)
      wings.right.scale = SIMD3(repeating: size)
    }
  }

  private func spread(_ motion: BirdBodyPose) {
    let before = previous?.body
    guard
      before?.spread != motion.spread || before?.stroke != motion.stroke
        || before?.wingBend != motion.wingBend
    else { return }
    let open = BirdMotionCore.smoothstep(0, 1, motion.spread)
    // Nearly shut, it would only show as a spike behind the folded wing.
    let size = motion.spread < 0.42 ? Self.hidden : 0.42 + 0.58 * open
    // Closed, the wing lies back along the flank and opens from the wrist.
    let sweep = (1 - open) * 1.22
    let raise = motion.stroke * (0.26 + 0.72 * open)
    let bend = motion.wingBend * open
    // On the upstroke the hand trails low and tucks in; it lags high on the way down.
    let tuck = max(0, -bend) * 0.62 + (1 - open) * 0.5
    for wing in [flight.left, flight.right] {
      let side = wing.side
      wing.arm.scale = SIMD3(repeating: size)
      wing.arm.orientation = Self.z(side * sweep) * Self.y(-side * raise)
      wing.hand.orientation = Self.z(side * tuck) * Self.y(-side * bend * 0.5)
    }
  }

  /// The hips ride the breast. Each foot stays on the perch until the bird
  /// is carried out of reach, and then follows the body.
  private func stand(_ motion: BirdBodyPose, chest: Transform) {
    // The perch does not move with the bird, so find it from where he is now.
    var away = SIMD3<Float>(motion.travel, motion.rise, motion.depth)
    if away != .zero, let parent = legs.left.hip.parent {
      away = parent.convert(direction: away, from: bird.parent)
    }
    let free = BirdMotionCore.smoothstep(0, 1, motion.airborne)
    for (leg, side) in [(legs.left, Float(1)), (legs.right, Float(-1))] {
      let origin =
        chest.translation + chest.rotation.act(leg.hipRest - breastRest.translation)
      let hang = leg.ankleRest + leg.padRest
      // Folded, the toes come up under the belly. Reaching, they lead.
      let tucked = chest.rotation.act([side * 0.006, -0.058, -0.070])
      let thrown = chest.rotation.act([side * 0.004, -0.050, -0.158])
      var loose = hang + (tucked - hang) * motion.legTuck
      loose += (thrown - loose) * motion.legReach
      let planted = leg.plant - away
      let target = planted + (origin + loose - planted) * free
      leg.solve(origin: origin, target: target, level: 1 - 0.7 * free)
    }
  }

  private static func angle(from start: SIMD3<Float>, to end: SIMD3<Float>) -> Float {
    let cosine = simd_dot(simd_normalize(start), simd_normalize(end))
    return acos(min(1, max(-1, cosine)))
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
