import RealityKit
import Testing
import simd

@testable import Catbird

@Suite("Full-body Catbird")
struct BirdBodyRigTests {
  @Test("A flutter has two lift-offs and the wings fold at rest")
  func flutter() {
    var core = BirdMotionCore(role: .companion, seed: 5)
    core.wake()
    core.triggerPoke(escalatedToFlutter: true, chirpSound: .peep3)
    var liftOffs = 0
    var airborne = false
    var peak: Float = 0
    for _ in 0..<120 {
      let frame = core.step(delta: 1.0 / 120).pose.body
      if frame.rise > 0 && !airborne { liftOffs += 1 }
      airborne = frame.rise > 0
      peak = max(peak, frame.wingLift)
      #expect((0...1).contains(frame.wingLift))
    }
    #expect(peak > 0.85)
    #expect(liftOffs == 2)
    #expect(core.lastPose.body.rise == 0)
    #expect(core.lastPose.body.wingLift == 0)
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
    for _ in 0..<10 { _ = core.step(delta: 1.0 / 60) }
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
    let foot = try #require(bird.findEntity(named: "FootR"))
    let wing = try #require(bird.findEntity(named: "WingR"))
    let otherWing = try #require(sibling.findEntity(named: "WingR"))
    let tail = try #require(bird.findEntity(named: "Tail"))
    let neutralWing = wing.orientation
    let neutralFoot = foot.orientation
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
    #expect(foot.orientation.vector == neutralFoot.vector)
    #expect(tail.orientation.vector != neutralTail.vector)
    pose.body.wingLift = 0.82
    pose.body.rise = 0.10
    rig.apply(pose)
    #expect(wing.orientation.angle > 0.4)
    #expect(foot.orientation.angle > 0.1)
    #expect(otherWing.orientation.vector == neutralWing.vector)
    rig.apply(.rest)
    #expect(wing.orientation.vector == neutralWing.vector)
    #expect(foot.orientation.vector == neutralFoot.vector)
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
