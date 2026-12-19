//
//  BirdMotionCoreTests.swift
//  CatbirdTests
//
//  Fake-clock unit tests pinning every Review Focus invariant of the 3D Catbird
//  rig and procedural motion engine without requiring a live RealityKit view.
//

import Foundation
import Testing
import simd

@testable import Catbird

@Suite("BirdMotionCore & full-body BirdRig invariants")
struct BirdMotionCoreTests {

  // MARK: - Review Focus #1: Staged happySquint seam & sleepy continuity

  @Test("SquintArc stays disabled until LidUpper reaches >= 120° on entry and exit")
  func stagedHappySquintNeverCrossesOpenEye() {
    let steps = (0...100).map { Float($0) / 100.0 }
    // Sweep entry (0 -> 1) and exit (1 -> 0)
    for s in steps + steps.reversed() {
      var pose = BirdPose.rest
      pose.happySquint = s
      let eyes = BirdRig.resolvedEyeState(for: pose)
      if eyes.squintArcEnabled {
        #expect(
          eyes.lidUpperLDeg >= 120.0 && eyes.lidUpperRDeg >= 120.0,
          "SquintArc enabled at s=\(s) while LidUpper was only \(eyes.lidUpperLDeg)°"
        )
      }
      if s == 0 {
        #expect(!eyes.squintArcEnabled)
        #expect(!eyes.blinkArcL && !eyes.blinkArcR)
        #expect(eyes.lidUpperLDeg == 0)
      }
      if s == 1 {
        #expect(eyes.squintArcEnabled)
        #expect(abs(eyes.lidUpperLDeg - 126.0) < 0.01)
        #expect(!eyes.blinkArcL && !eyes.blinkArcR)
      }
    }
  }

  @Test("Transitioning from sleepy loaf (+53°) into blink (+82°) or happySquint (+126°) has zero snap")
  func sleepyToBlinkAndSquintAreContinuous() {
    var prevBlinkUpper: Float = 53.0
    for i in 0...50 {
      var pose = BirdPose.rest
      pose.lidDroopDeg = 53.0
      pose.blinkL = Float(i) / 50.0
      pose.blinkR = pose.blinkL
      let eyes = BirdRig.resolvedEyeState(for: pose)
      #expect(eyes.lidUpperLDeg >= 53.0 - 1e-4)
      #expect(eyes.lidUpperLDeg >= prevBlinkUpper - 1e-4)
      #expect(!eyes.squintArcEnabled)
      prevBlinkUpper = eyes.lidUpperLDeg
    }
    #expect(abs(prevBlinkUpper - 82.0) < 0.01)

    var prevSquintUpper: Float = 53.0
    for i in 0...100 {
      var pose = BirdPose.rest
      pose.lidDroopDeg = 53.0
      pose.happySquint = Float(i) / 100.0
      let eyes = BirdRig.resolvedEyeState(for: pose)
      #expect(eyes.lidUpperLDeg >= 53.0 - 1e-4)
      #expect(eyes.lidUpperLDeg >= prevSquintUpper - 1e-4)
      if eyes.squintArcEnabled {
        #expect(eyes.lidUpperLDeg >= 120.0)
      }
      prevSquintUpper = eyes.lidUpperLDeg
    }
    #expect(abs(prevSquintUpper - 126.0) < 0.01)
  }

  @Test("Full .happy timeline keeps SquintArc gated on entry and exit and returns cleanly to open")
  func happyTimelineStagedAndClosesCleanly() {
    var core = BirdMotionCore(role: .companion, seed: 42)
    core.wake()
    _ = core.step(delta: 0.15)
    core.triggerHappy(chirpSound: nil)

    var sawSquintEnabled = false
    var peakClosure: Float = 0
    for _ in 0..<90 { // 1.5 s at 60 Hz
      let (pose, _) = core.step(delta: 1.0 / 60.0)
      let eyes = BirdRig.resolvedEyeState(for: pose)
      if eyes.squintArcEnabled {
        sawSquintEnabled = true
        #expect(eyes.lidUpperLDeg >= 120.0)
        peakClosure = max(peakClosure, eyes.lidUpperLDeg)
      }
      // Silent .happy(chirpSound: nil) must keep beak strictly closed.
      #expect(pose.beakOpen == 0)
    }

    #expect(sawSquintEnabled)
    #expect(peakClosure > 125)
    let finalEyes = BirdRig.resolvedEyeState(for: core.lastPose)
    #expect(!finalEyes.squintArcEnabled)
    #expect(core.lastPose.happySquint == 0)
  }

  // MARK: - Review Focus #2: capture.sh / Reduce Motion / !isAwake rest lock

  @Test("Rest pose stays pixel-locked for 60 s under !isAwake, reduceMotion, and capture.sh pin")
  func restPoseLockNeverDriftsOrBlinks() {
    enum LockMode { case preWake, reduceMotion, capturePinned }

    for mode in [LockMode.preWake, .reduceMotion, .capturePinned] {
      var core = BirdMotionCore(role: .companion, seed: 101)
      switch mode {
      case .preWake:
        core.isAwake = false
      case .reduceMotion:
        core.wake()
        core.reduceMotion = true
      case .capturePinned:
        core.wake()
        core.pinnedPose = .rest
      }

      // Attempt to perturb via emotes, pokes, moods, and petting across 60 simulated seconds.
      core.setMood(.sleepy)
      core.triggerGreet()
      core.triggerHappy(chirpSound: .follow)
      let escalated = core.registerPokeTap()
      core.triggerPoke(escalatedToFlutter: escalated, chirpSound: .peep3)
      core.triggerSimulatedPet()

      for step in 0..<3600 {
        if step == 600 {
          core.triggerPoke(escalatedToFlutter: false, chirpSound: .peep1)
        }
        let (pose, effects) = core.step(delta: 1.0 / 60.0)
        #expect(pose == .rest, "Drift in mode \(mode) at frame \(step): \(pose)")
        #expect(effects.deferredFeedback == nil)
        let eyes = BirdRig.resolvedEyeState(for: pose)
        #expect(!eyes.squintArcEnabled)
        #expect(eyes.lidUpperLDeg == 0 && eyes.lidLowerLDeg == 0)
        #expect(pose.beakOpen == 0)
        #expect(pose.scale == .one)
      }
    }
  }

  // MARK: - Review Focus #3: PetClassifier true/false-positive trajectories

  @Test("PetClassifier rejects normal drag-to-look, chin drags, holds, and small (<64pt) spinners")
  func petClassifierNoFalsePositives() {
    func simulate(
      allowPetting: Bool = true,
      steps: Int,
      dt: Float = 1.0 / 60.0,
      trajectory: (Float) -> SIMD2<Float>
    ) -> PetClassifier.Mode {
      var classifier = PetClassifier()
      for i in 0..<steps {
        let t = Float(i) * dt
        let update = classifier.feed(normalized: trajectory(t), deltaTime: dt, allowPetting: allowPetting)
        if update.mode == .petting { return .petting }
      }
      return classifier.mode
    }

    // Linear drag left-to-right
    #expect(simulate(steps: 45) { t in SIMD2(-0.8 + t * 2.2, 0.0) } == .looking)
    // Wide look left then back right
    #expect(simulate(steps: 60) { t in
      SIMD2(t < 0.5 ? -0.9 + t * 3.6 : 0.9 - (t - 0.5) * 3.6, 0.1)
    } == .looking)
    // Slow drag downward to chin
    #expect(simulate(steps: 45) { t in SIMD2(0.0, -0.3 + t * 1.4) } == .looking)
    // Motionless hold on crown
    #expect(simulate(steps: 60) { _ in SIMD2(0.0, -0.4) } == .looking)
    // Valid crown scritch on <64pt spinner (allowPetting == false) stays .looking
    #expect(simulate(allowPetting: false, steps: 60) { t in
      SIMD2(0.28 * sin(2 * .pi * 2.4 * t), -0.35)
    } == .looking)
  }

  @Test("PetClassifier detects compact crown scritches and circular rubs, exits cleanly on pull-out")
  func petClassifierDetectsRubAndExitsCleanly() {
    var backAndForth = PetClassifier()
    var entered = false
    var purrCount = 0
    for i in 0..<60 {
      let t = Float(i) / 60.0
      let p = SIMD2<Float>(0.28 * sin(2 * .pi * 2.4 * t), -0.35)
      let update = backAndForth.feed(normalized: p, deltaTime: 1.0 / 60.0, allowPetting: true)
      if update.enteredPetting { entered = true }
      if update.purrPulse { purrCount += 1 }
    }
    #expect(entered)
    #expect(backAndForth.mode == .petting)
    #expect(purrCount >= 2 && purrCount <= 8) // rate-limited >= 140ms

    // Pulling finger outside hypot > 1.15 exits cleanly back to .looking
    let exitUpdate = backAndForth.feed(normalized: SIMD2(1.25, 0.0), deltaTime: 1.0 / 60.0, allowPetting: true)
    #expect(exitUpdate.exitedPetting)
    #expect(backAndForth.mode == .looking)

    // Small circular rub on upper crown
    var circle = PetClassifier()
    var enteredCircle = false
    for i in 0..<60 {
      let t = Float(i) / 60.0
      let p = SIMD2<Float>(0.25 * cos(2 * .pi * 2.0 * t), -0.35 + 0.20 * sin(2 * .pi * 2.0 * t))
      let update = circle.feed(normalized: p, deltaTime: 1.0 / 60.0, allowPetting: true)
      if update.enteredPetting { enteredCircle = true }
    }
    #expect(enteredCircle)
    #expect(circle.mode == .petting)
  }

  @Test("Sustained petting holds warm bliss then requests a quiet release peep")
  func sustainedPettingEmitsReleasePeep() {
    var core = BirdMotionCore(role: .companion, seed: 7)
    core.wake()
    _ = core.step(delta: 0.15)

    // Rub crown for 1.0 s (viewSize = 120, center = 60, crown centered at (84, 41))
    for i in 0..<60 {
      let t = Float(i) / 60.0
      let touchX: Float = 84 + 13 * sin(2 * .pi * 2.5 * t)
      let touchY: Float = 41
      _ = core.pointerDragged(locationX: touchX, locationY: touchY, viewSize: 120, allowPetting: true)
      _ = core.step(delta: 1.0 / 60.0)
    }
    #expect(core.petClassifier.mode == .petting)
    #expect(core.lastPose.happySquint > 0.8)

    core.releaseDrag()
    var firedPeep = false
    for _ in 0..<30 { // 0.5 s covers 0.35 s bliss hold
      let (_, effects) = core.step(delta: 1.0 / 60.0)
      if effects.deferredFeedback == .birdPoke { firedPeep = true }
    }
    #expect(firedPeep)
  }

  // MARK: - Hop continuity, sleepy loaf, wake ruffle, flutter & audio jaw sync

  @Test("The hop is continuous across every phase boundary and settles at rest")
  func hopCurveContinuityAndAnticipation() {
    let crouch = BirdMotionCore.evaluateSingleHop(
      age: BirdMotionCore.hopCrouchEnd - 0.005, height: 0.11)
    #expect(crouch.crouch > 0.045)
    #expect(crouch.scaleY < 0.96)
    #expect(crouch.rise == 0)

    let apex = BirdMotionCore.evaluateSingleHop(
      age: (BirdMotionCore.hopLiftOff + BirdMotionCore.hopLand) / 2, height: 0.11)
    #expect(abs(apex.rise - 0.11) < 0.002)

    let end = BirdMotionCore.evaluateSingleHop(age: BirdMotionCore.hopEnd, height: 0.11)
    #expect(end.rise == 0 && end.crouch == 0 && end.scaleY == 1 && end.pitchRad == 0)

    let boundaries = [
      BirdMotionCore.hopCrouchEnd, BirdMotionCore.hopLiftOff, BirdMotionCore.hopLand,
      BirdMotionCore.hopEnd,
    ]
    for boundary in boundaries {
      let left = BirdMotionCore.evaluateSingleHop(age: boundary - 0.0005, height: 0.11)
      let right = BirdMotionCore.evaluateSingleHop(age: boundary + 0.0005, height: 0.11)
      #expect(abs(right.rise - left.rise) < 0.003)
      #expect(abs(right.crouch - left.crouch) < 0.003)
      #expect(abs(right.scaleY - left.scaleY) < 0.006)
      #expect(abs(right.pitchRad - left.pitchRad) < 0.006)
    }
  }

  @Test("Auto-sleepy loaf activates after 28 s ONLY for .companion and wakes with a ruffle")
  func sleepyLoafCompanionOnlyAndWakeRuffle() {
    // .loading must NEVER fall asleep
    var loader = BirdMotionCore(role: .loading, seed: 11)
    loader.wake()
    for _ in 0..<2400 { // 40 s
      _ = loader.step(delta: 1.0 / 60.0)
    }
    #expect(!loader.isAutoSleepyLoaf)
    #expect(loader.lastPose.lidDroopDeg == 0)

    // .companion settles into cozy loaf (+53° droop, puffed scale) after 28 s
    var companion = BirdMotionCore(role: .companion, seed: 11)
    companion.wake()
    for _ in 0..<1920 { // 32 s
      _ = companion.step(delta: 1.0 / 60.0)
    }
    #expect(companion.isAutoSleepyLoaf)
    #expect(companion.lastPose.lidDroopDeg > 50.0)
    #expect(companion.lastPose.scale.x > 1.02)
    #expect(companion.lastPose.scale.y < 0.98)

    // Waking triggers a crisp feather ruffle and rapidly clears sleepBlend
    _ = companion.registerPokeTap()
    var maxAbsRoll: Float = 0
    for _ in 0..<18 { // 300 ms
      let (pose, _) = companion.step(delta: 1.0 / 60.0)
      maxAbsRoll = max(maxAbsRoll, abs(pose.roll))
    }
    #expect(!companion.isAutoSleepyLoaf)
    #expect(companion.sleepBlend < 0.05)
    #expect(maxAbsRoll > 0.03)
  }

  @Test("Rapid 3-tap escalation triggers playful flutter with 4 s cooldown")
  func threeTapFlutterEscalationAndCooldown() {
    var core = BirdMotionCore(role: .companion, seed: 19)
    core.wake()
    _ = core.step(delta: 0.2)

    let tap1 = core.registerPokeTap()
    #expect(!tap1)
    _ = core.step(delta: 0.25)
    let tap2 = core.registerPokeTap()
    #expect(!tap2)
    _ = core.step(delta: 0.25)
    let tap3 = core.registerPokeTap()
    #expect(tap3) // 3rd tap within 1.4 s escalates!

    // Immediate next 3 rapid taps are suppressed by the 4 s cooldown
    _ = core.step(delta: 0.2)
    let tap4 = core.registerPokeTap()
    #expect(!tap4)
    _ = core.step(delta: 0.2)
    let tap5 = core.registerPokeTap()
    #expect(!tap5)
    _ = core.step(delta: 0.2)
    let tap6 = core.registerPokeTap()
    #expect(!tap6)
  }

  @Test("Beak jaw curve syncs to 2-syllable peep3 and follow, while .greet stays closed-beak")
  func beakChirpSyllableSyncAndSilentGreet() {
    // 2-syllable peep3: two distinct peaks separated by a mid-gap dip
    var core = BirdMotionCore(role: .companion, seed: 3)
    core.wake()
    _ = core.step(delta: 0.2)
    core.startChirp(sound: .peep3)

    var s1Peak: Float = 0
    var gapMin: Float = 1
    var s2Peak: Float = 0
    for i in 0..<20 { // 333 ms
      let (pose, _) = core.step(delta: 1.0 / 60.0)
      let ms = Float(i + 1) * (1000.0 / 60.0)
      if ms <= 55 { s1Peak = max(s1Peak, pose.beakOpen) }
      else if ms >= 65 && ms <= 90 { gapMin = min(gapMin, pose.beakOpen) }
      else if ms >= 95 && ms <= 170 { s2Peak = max(s2Peak, pose.beakOpen) }
    }
    #expect(s1Peak > 0.45)
    #expect(gapMin < s1Peak * 0.65)
    #expect(s2Peak > 0.60)
    #expect(core.lastPose.beakOpen < 0.05)

    // Silent .greet keeps beak strictly closed
    var greeter = BirdMotionCore(role: .companion, seed: 5)
    greeter.wake()
    greeter.triggerGreet()
    for _ in 0..<60 {
      let (pose, _) = greeter.step(delta: 1.0 / 60.0)
      #expect(pose.beakOpen == 0)
    }
  }

  @Test("Awake neutral bird blinks organically and returns to open eyes")
  func organicBlinksFireAndRecover() {
    var core = BirdMotionCore(role: .companion, seed: 99)
    core.wake()
    var blinkCount = 0
    var wasClosed = false
    for _ in 0..<1200 { // 20 s
      let (pose, _) = core.step(delta: 1.0 / 60.0)
      let isClosed = pose.blinkL > 0.90
      if isClosed && !wasClosed { blinkCount += 1 }
      wasClosed = isClosed
    }
    #expect(blinkCount >= 2)
  }

  @Test("Locked Swift 6 vocabulary matches 4 moods and 3 emotes")
  func lockedVocabularyCounts() {
    #expect(BirdMood.allCases == [.neutral, .curious, .thinking, .sleepy])
    #expect(BirdEmote.allCases == [.greet, .happy(), .poke()])
  }

  @Test("Pausing freezes clock and preserves BirdPose.rest before wake without backlog on resume")
  func pauseFreezesClockAndPreservesInitialRest() {
    var core = BirdMotionCore(role: .companion, seed: 55)
    #expect(core.lastPose == .rest)

    // Paused while backgrounded/off-screen before wake keeps exact rest pose and clock == 0
    core.isPaused = true
    for _ in 0..<600 {
      let (pose, effects) = core.step(delta: 1.0 / 60.0)
      #expect(pose == .rest)
      #expect(effects.deferredFeedback == nil)
    }
    #expect(core.clock == 0)

    // Resume and wake, advance briefly, then pause mid-animation: pose & clock stay frozen
    core.isPaused = false
    core.wake()
    for _ in 0..<90 {
      _ = core.step(delta: 1.0 / 60.0)
    }
    let frozenClock = core.clock
    let frozenPose = core.lastPose
    #expect(frozenClock > 1.0)

    core.isPaused = true
    for _ in 0..<1800 { // 30 s paused must NOT advance into auto-sleepy loaf or move clock
      let (pose, effects) = core.step(delta: 1.0 / 60.0)
      #expect(pose == frozenPose)
      #expect(effects.deferredFeedback == nil)
    }
    #expect(core.clock == frozenClock)
    #expect(!core.isAutoSleepyLoaf)
  }

  // MARK: - Render Stage Budget & Lifecycle Policy (#6)

  @Test("iPhone single-stage budget evicts covered empty state for LoginView and promotes back on dismiss")
  func singleStageBudgetEvictsAndPromotesCleanly() {
    var policy = BirdSpinnerRenderBudgetPolicy(baseCapacity: 1)
    let emptyStateID = UUID()
    let loginSheetID = UUID()

    let first = policy.requestStage(id: emptyStateID, order: 1)
    #expect(first.activated == [emptyStateID])
    #expect(first.evicted.isEmpty)
    #expect(policy.activeStageIDs == [emptyStateID])

    // Presenting LoginView sheet over an empty state evicts the covered stage so
    // only one CoreRE/ARView engine exists on iPhone.
    let second = policy.requestStage(id: loginSheetID, order: 2)
    #expect(second.activated == [loginSheetID])
    #expect(second.evicted == [emptyStateID])
    #expect(policy.activeStageIDs == [loginSheetID])
    #expect(policy.waitingStageIDs == [emptyStateID])

    // Dismissing LoginView releases its lease and automatically promotes the
    // still-visible empty state back to live 3D.
    let dismiss = policy.releaseStage(id: loginSheetID)
    #expect(dismiss.activated == [emptyStateID])
    #expect(policy.activeStageIDs == [emptyStateID])
    #expect(policy.waitingStageIDs.isEmpty)
  }

  @Test("Background to foreground restoration preserves topmost presentation order regardless of callback sequence")
  func foregroundRestorePreservesTopmostOrder() {
    var policy = BirdSpinnerRenderBudgetPolicy(baseCapacity: 1)
    let backgroundTabID = UUID()
    let foregroundSheetID = UUID()

    _ = policy.requestStage(id: backgroundTabID, order: 1)
    _ = policy.requestStage(id: foregroundSheetID, order: 2)

    // Both release on .background
    _ = policy.releaseStage(id: backgroundTabID)
    _ = policy.releaseStage(id: foregroundSheetID)
    #expect(policy.activeStageIDs.isEmpty)

    // Even if foreground sheet restores first and covered tab restores second,
    // the older covered tab must NOT evict the newer foreground sheet.
    let sheetRestore = policy.requestStage(id: foregroundSheetID, order: 2)
    #expect(sheetRestore.activated == [foregroundSheetID])

    let tabRestore = policy.requestStage(id: backgroundTabID, order: 1)
    #expect(tabRestore.activated.isEmpty)
    #expect(tabRestore.evicted.isEmpty)
    #expect(policy.activeStageIDs == [foregroundSheetID])
    #expect(policy.waitingStageIDs == [backgroundTabID])
  }

  @Test("Memory warning clamps multi-stage capacity to 1, purges asset cache, and recovers on foreground active")
  func memoryWarningClampsAndRecovers() {
    var policy = BirdSpinnerRenderBudgetPolicy(baseCapacity: 2)
    let sidebarID = UUID()
    let detailID = UUID()

    _ = policy.requestStage(id: sidebarID, order: 1)
    _ = policy.requestStage(id: detailID, order: 2)
    #expect(policy.activeStageIDs == [sidebarID, detailID])

    let warning = policy.handleMemoryWarning()
    #expect(policy.isMemoryConstrained)
    #expect(policy.effectiveCapacity == 1)
    #expect(warning.shouldPurgeAssetCache)
    #expect(warning.evicted == [sidebarID])
    #expect(policy.activeStageIDs == [detailID])
    #expect(policy.waitingStageIDs == [sidebarID])

    // Returning to active foreground clears transient clamp and promotes the waiting pane.
    let recovery = policy.handleForegroundActive()
    #expect(!policy.isMemoryConstrained)
    #expect(policy.effectiveCapacity == 2)
    #expect(recovery.activated == [sidebarID])
    #expect(policy.activeStageIDs == [sidebarID, detailID])
  }

  @Test("Debug minimum capacity expands for playground and trims back on exit")
  func debugMinimumCapacityExpandsAndTrims() {
    var policy = BirdSpinnerRenderBudgetPolicy(baseCapacity: 1)
    _ = policy.setDebugMinimumCapacity(4)
    #expect(policy.effectiveCapacity == 4)

    let ids = (1...4).map { _ in UUID() }
    for (idx, id) in ids.enumerated() {
      let decision = policy.requestStage(id: id, order: UInt64(idx + 1))
      #expect(decision.activated == [id])
      #expect(decision.evicted.isEmpty)
    }
    #expect(policy.activeStageIDs.count == 4)

    let exit = policy.setDebugMinimumCapacity(nil)
    #expect(policy.effectiveCapacity == 1)
    #expect(exit.evicted.count == 3)
    #expect(policy.activeStageIDs == [ids[3]])
  }

  @Test("Reveal gate requires settled frames in a valid viewport and retry backoff is bounded")
  func revealGateAndRetryBackoffPolicy() {
    #expect(!BirdSpinnerRenderBudgetPolicy.shouldRevealLiveBird(renderedFrames: 0, hasValidViewport: true, isPaused: false))
    #expect(!BirdSpinnerRenderBudgetPolicy.shouldRevealLiveBird(renderedFrames: 1, hasValidViewport: true, isPaused: false))
    #expect(!BirdSpinnerRenderBudgetPolicy.shouldRevealLiveBird(renderedFrames: 3, hasValidViewport: false, isPaused: false))
    #expect(!BirdSpinnerRenderBudgetPolicy.shouldRevealLiveBird(renderedFrames: 3, hasValidViewport: true, isPaused: true))
    #expect(BirdSpinnerRenderBudgetPolicy.shouldRevealLiveBird(renderedFrames: 2, hasValidViewport: true, isPaused: false))

    #expect(BirdSpinnerRenderBudgetPolicy.retryDelayMilliseconds(forAttempt: 0) == 250)
    #expect(BirdSpinnerRenderBudgetPolicy.retryDelayMilliseconds(forAttempt: 1) == 500)
    #expect(BirdSpinnerRenderBudgetPolicy.retryDelayMilliseconds(forAttempt: 2) == 1_000)
    #expect(BirdSpinnerRenderBudgetPolicy.retryDelayMilliseconds(forAttempt: 3) == nil)
    #expect(BirdSpinnerRenderBudgetPolicy.retryDelayMilliseconds(forAttempt: -1) == nil)
  }
}
