import RealityKit
import Testing
import simd

@testable import Catbird

// These scenario tests drive the rig frame by frame, so each one reads top to bottom.
// swiftlint:disable type_body_length function_body_length
@Suite("Full-body Catbird")
struct BirdBodyRigTests {
  @Test("A flutter leaves the perch once on spread wings and folds them at rest")
  func flutter() {
    var core = BirdMotionCore(role: .companion, seed: 5)
    core.wake()
    core.triggerPoke(escalatedToFlutter: true, chirpSound: .peep3)
    var liftOffs = 0
    var airborne = false
    var open: Float = 0
    var beats = 0
    var rising = false
    for _ in 0..<160 {
      let frame = core.step(delta: 1.0 / 120).pose.body
      if frame.rise > 0 && !airborne { liftOffs += 1 }
      airborne = frame.rise > 0
      open = max(open, frame.spread)
      if frame.stroke > 0.5 && !rising { beats += 1 }
      rising = frame.stroke > 0.5
      #expect((0...1).contains(frame.wingLift))
      #expect((0...1).contains(frame.spread))
      // The legs only fold once the toes are clear of the perch.
      if frame.rise == 0 { #expect(frame.legTuck == 0 && frame.airborne == 0) }
    }
    #expect(open > 0.95)
    #expect(beats >= 6)
    #expect(liftOffs == 1)
    let rest = core.lastPose.body
    #expect(rest.rise == 0 && rest.crouch == 0 && rest.airborne == 0)
    #expect(rest.spread == 0 && rest.wingLift == 0 && rest.stroke == 0)
  }

  @Test("A hop sinks, springs off straight legs, tucks them and lands into a bend")
  func hop() {
    var deepest: Float = 0
    var tallest: Float = 0
    var tucked: Float = 0
    var landed: Float = 0
    var previous = BirdHopFrame()
    for step in 0...740 {
      let age = Float(step) / 1000
      let frame = BirdMotionCore.evaluateSingleHop(age: age, height: 0.11)
      if age < BirdMotionCore.hopLiftOff {
        deepest = max(deepest, frame.crouch)
        #expect(frame.rise == 0 && frame.airborne == 0)
      } else if age < BirdMotionCore.hopLand {
        tallest = max(tallest, frame.rise)
        tucked = max(tucked, frame.tuck)
      } else {
        landed = max(landed, frame.crouch)
        #expect(frame.rise == 0 && frame.airborne == 0)
      }
      // No frame jumps, so the legs never snap.
      #expect(abs(frame.crouch - previous.crouch) < 0.004)
      #expect(abs(frame.rise - previous.rise) < 0.004)
      #expect(abs(frame.lean - previous.lean) < 0.012)
      #expect(abs(frame.tail - previous.tail) < 0.02)
      previous = frame
    }
    #expect(deepest > 0.045)
    #expect(abs(tallest - 0.11) < 0.001)
    #expect(tucked > 0.8)
    #expect(landed > 0.03)
    // The tail cocks up while he sinks.
    #expect(BirdMotionCore.evaluateSingleHop(age: 0.13, height: 0.11).tail > 0.15)
  }

  @Test("He flies in from off stage, lands on his own perch and settles to rest")
  func arrival() {
    var core = BirdMotionCore(role: .companion, seed: 11)
    core.awaitArrival(from: 2.2)
    let waiting = core.step(delta: 1.0 / 60).pose.body
    #expect(waiting.travel == -2.2 && waiting.spread == 1 && waiting.rise > 0.2)
    core.wake()
    #expect(core.isArriving)
    var last = waiting
    var beats = 0
    var rising = false
    var touchdown: Float?
    for step in 0..<Int(BirdMotionCore.arrivalEnd * 120 + 2) {
      let body = core.step(delta: 1.0 / 120).pose.body
      // He only ever closes on the perch, and never sinks below it.
      #expect(body.travel >= last.travel && body.travel <= 0)
      #expect(body.rise >= 0)
      if body.stroke > 0.5 && !rising { beats += 1 }
      rising = body.stroke > 0.5
      if touchdown == nil, body.rise == 0, body.travel == 0 { touchdown = Float(step) / 120 }
      if body.rise > 0 { #expect(body.spread == 1) }
      // A tap before he has settled changes nothing.
      if core.isArriving { core.triggerPoke(escalatedToFlutter: false, chirpSound: nil) }
      if touchdown != nil { #expect(body.rise == 0) }
      last = body
    }
    #expect(beats >= 10)
    #expect(abs((touchdown ?? 0) - BirdMotionCore.arrivalFlight) < 0.02)
    #expect(!core.isArriving)
    #expect(core.lastPose.body.spread == 0 && core.lastPose.body.airborne == 0)
    #expect(core.lastPose.body.travel == 0 && core.lastPose.body.crouch == 0)

    // Reduce Motion and a second wake never fly him in.
    var still = BirdMotionCore(role: .companion, seed: 11)
    still.reduceMotion = true
    still.awaitArrival(from: 2.2)
    #expect(still.idlePose == .rest)
    core.awaitArrival(from: 2.2)
    #expect(core.idlePose == .rest)
  }

  @Test("Tail taps, pause and Reduce Motion have independent lifetimes")
  func tailTap() {
    var core = BirdMotionCore(role: .companion, seed: 29)
    core.wake()
    core.flickTail()
    var peaks = 0
    var above = false
    for _ in 0..<60 {
      let frame = core.step(delta: 1.0 / 60).pose.body
      if frame.tailPitch > 0.25 && !above { peaks += 1 }
      above = frame.tailPitch > 0.25
      #expect(frame.rise == 0)
    }
    #expect(peaks == 2)
    core.triggerPoke(escalatedToFlutter: false, chirpSound: nil)
    for _ in 0..<20 { _ = core.step(delta: 1.0 / 60) }
    let paused = core.lastPose
    #expect(paused.body.rise > 0)
    core.isPaused = true
    #expect(core.step(delta: 1).pose == paused)
    core.isPaused = false
    core.reduceMotion = true
    #expect(core.lastPose == .rest)
    core.flickTail()
    #expect(core.step(delta: 1.0 / 60).pose == .rest)
    core.reduceMotion = false
    #expect(core.step(delta: 1.0 / 60).pose.body.wingLift == 0)
  }

  @Test("The blink rim hands off to a visible smile when petting or fluttering")
  func squint() {
    for frame in 0...120 {
      var pose = BirdPose.rest
      pose.happySquint = Float(frame) / 120
      let eyes = BirdRig.resolvedEyeState(for: pose)
      if eyes.lidUpperLDeg >= 120 {
        #expect(eyes.squintArcEnabled)
        #expect(!eyes.blinkArcL && !eyes.blinkArcR)
      } else {
        #expect(!eyes.squintArcEnabled)
      }
    }
  }

  @Test("The shipped skin, expression pivots and feathers animate per clone")
  @MainActor
  func asset() async throws {
    let bird = try await BirdSpinnerAssets.makeBird()
    let sibling = try await BirdSpinnerAssets.makeBird()
    let rig = BirdRig(bird: bird)
    #expect(rig.diagnostics.missingJointNames.isEmpty)
    let skin = try #require(bird.findEntity(named: "Skin") as? ModelEntity)
    let neck = try #require(skin.jointNames.firstIndex(of: "Spine/Neck"))
    let face = try #require(bird.findEntity(named: "HeadTurn"))
    let leg = try #require(bird.findEntity(named: "LegR"))
    let shank = try #require(leg.findEntity(named: "Shank"))
    let foot = try #require(shank.findEntity(named: "Foot"))
    let breast = try #require(bird.findEntity(named: "Breast"))
    let flightWing = try #require(bird.findEntity(named: "FlightR"))
    // The sculpt's own axes: +Z is up.
    let sculpt = try #require(leg.parent)
    let standing = foot.position(relativeTo: sculpt)
    let standingBreast = breast.position
    let wing = try #require(bird.findEntity(named: "WingR"))
    let otherWing = try #require(sibling.findEntity(named: "WingR"))
    let tail = try #require(bird.findEntity(named: "Tail"))
    let neutralWing = wing.orientation
    let neutralShank = shank.orientation
    let neutralTail = tail.orientation
    var pose = BirdPose.rest
    let globe = try #require(bird.findEntity(named: "EyeL"))
    let gaze = try #require(bird.findEntity(named: "EyeLGaze"))
    let closed = try #require(bird.findEntity(named: "BlinkArcL"))
    let happy = try #require(bird.findEntity(named: "SquintArcL"))
    pose.blinkL = 1
    rig.apply(pose)
    #expect(closed.isEnabled && closed.scale.x > 0.99)
    #expect(!globe.isEnabled && !gaze.isEnabled && !happy.isEnabled)
    #expect(bird.findEntity(named: "EyeR")?.isEnabled == true)
    #expect(sibling.findEntity(named: "EyeL")?.isEnabled == true)
    pose.happySquint = 1
    rig.apply(pose)
    #expect(!closed.isEnabled && happy.isEnabled && happy.scale.x > 0.99)
    rig.apply(.rest)
    #expect(globe.isEnabled && gaze.isEnabled && !happy.isEnabled && !closed.isEnabled)
    pose = .rest
    pose.yaw = -0.25
    pose.pitch = 0.25
    pose.body.tailPitch = 0.25
    rig.apply(pose)
    #expect(face.orientation.angle > 0.2)
    #expect(simd_length(face.orientation.vector - skin.jointTransforms[neck].rotation.vector) < 0.0001)
    #expect(abs(foot.orientation(relativeTo: sculpt).angle) < 0.002)
    #expect(simd_distance(foot.position(relativeTo: sculpt), standing) < 0.0005)
    #expect(tail.orientation.vector != neutralTail.vector)

    // Crouching bends the legs under the breast and leaves the toes where they were.
    pose = .rest
    pose.body.crouch = 0.05
    rig.apply(pose)
    #expect(standingBreast.z - breast.position.z > 0.049)
    #expect(simd_distance(foot.position(relativeTo: sculpt), standing) < 0.0005)
    #expect(shank.orientation.angle > 0.3)
    #expect(abs(foot.orientation(relativeTo: sculpt).angle) < 0.002)

    // Off the perch the toes come up under the belly and the bird moves as one.
    pose.body.crouch = 0
    pose.body.wingLift = 0.82
    pose.body.rise = 0.10
    pose.body.airborne = 1
    pose.body.legTuck = 1
    rig.apply(pose)
    #expect(bird.position.y == 0.10)
    #expect(wing.orientation.angle > 0.4)
    #expect(foot.position(relativeTo: sculpt).z - standing.z > 0.04)
    #expect(otherWing.orientation.vector == neutralWing.vector)

    // Spread wings replace the folded ones and beat about the shoulder.
    #expect(flightWing.scale.x < 0.01 && wing.scale.x == 1)
    pose.body.spread = 1
    pose.body.stroke = 1
    rig.apply(pose)
    #expect(flightWing.scale.x == 1 && wing.scale.x < 0.01)
    #expect(flightWing.orientation.angle > 0.8)

    rig.apply(.rest)
    #expect(bird.position.y == 0)
    #expect(flightWing.scale.x < 0.01 && wing.scale.x == 1)
    #expect(wing.orientation.vector == neutralWing.vector)
    #expect(abs(foot.orientation.angle) < 0.002)
    #expect(simd_length(shank.orientation.vector - neutralShank.vector) < 0.002)
    #expect(simd_distance(foot.position(relativeTo: sculpt), standing) < 0.0005)
    #expect(tail.orientation.vector == neutralTail.vector)
    #expect(abs(skin.jointTransforms[neck].rotation.angle) < 0.0001)
  }

  @Test("Compact perches keep both feet supported and animate independently")
  @MainActor
  func compactPerch() async throws {
    let first = try await BirdPerch.load(.compact)
    let second = try await BirdPerch.load(.compact)
    let wood = try #require(first.root.findEntity(named: "Driftwood"))
    let shoot = try #require(first.root.findEntity(named: "Sprig"))
    let other = try #require(second.root.findEntity(named: "Sprig"))
    #expect(first.root.isEnabled)
    let bounds = wood.visualBounds(relativeTo: first.root)
    #expect(bounds.min.x < -0.18 && bounds.max.x > 0.06)
    #expect(bounds.extents.x < 1.3)
    let rest = wood.transformMatrix(relativeTo: nil)
    for _ in 0..<100 {
      first.update(delta: 1 / 60, reduceMotion: false)
    }
    #expect(shoot.orientation.angle > 0.001)
    #expect(other.orientation.angle < 0.001)
    #expect(wood.transformMatrix(relativeTo: nil) == rest)
    first.update(delta: 0, reduceMotion: true)
    #expect(shoot.orientation.angle < 0.001)
  }

  @Test("The sign-in perch keeps the grip fixed while only the foliage moves")
  @MainActor
  func signInPerch() async throws {
    let perch = try await BirdPerch.load(.wide)
    let wood = try #require(perch.root.findEntity(named: "Driftwood"))
    let shoot = try #require(perch.root.findEntity(named: "Sprig"))
    let leaves = try ["Laurel", "Reed", "Willow"].map { name in
      try #require(shoot.findEntity(named: name))
    }
    let rest = wood.transformMatrix(relativeTo: nil)
    let stalks = leaves.map(\.position)
    #expect(perch.root.isEnabled)
    for _ in 0..<100 {
      perch.update(delta: 1 / 60, reduceMotion: false)
    }
    #expect(perch.root.isEnabled)
    #expect(wood.transformMatrix(relativeTo: nil) == rest)
    #expect(leaves.map(\.position) == stalks)
    #expect(leaves.allSatisfy { $0.orientation.angle > 0.001 })
    perch.update(delta: 0, reduceMotion: true)
    #expect(leaves.allSatisfy { $0.orientation.angle < 0.001 })
    #expect(shoot.orientation.angle < 0.001)
    #expect(wood.transformMatrix(relativeTo: nil) == rest)
  }
}
// swiftlint:enable type_body_length function_body_length
