import CatbirdMLSCore
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Circle Upgrade Confirmation State", .serialized)
@MainActor
struct CircleUpgradeConfirmationTests {
  @Test func allEligibleMembersExposeFullCoverageAndAllowConfirmation() async throws {
    let harness = EncryptedManagementHarness()
    let roster = [EncryptedManagementHarness.bob, EncryptedManagementHarness.carol]
    await harness.transport.setRoster(EncryptedManagementHarness.plaintextCircle.uri, roster)
    await harness.transport.setMetadata(
      EncryptedManagementHarness.plaintextCircle.uri,
      harness.metadata(history: nil, circle: EncryptedManagementHarness.plaintextCircle)
    )
    let model = harness.model(EncryptedManagementHarness.plaintextCircle)
    await model.loadMembers()

    await model.prepareUpgrade()

    #expect(model.upgradeEligible == roster)
    #expect(model.upgradeIneligible.isEmpty)
    #expect(model.upgradeBlockedReason == nil)
    #expect(model.canConfirmUpgrade == true)
    #expect(model.canRetryUpgradeEligibilityCheck == false)
    #expect(
      model.upgradeCoverage == CircleUpgradeCoverage(eligibleCount: 2, excludedCount: 0, totalCount: 2)
    )
    #expect(model.upgradeCoverage?.allEligible == true)
    #expect(model.upgradeCoverage?.isEmptyRoster == false)
    #expect(model.upgradeCoverage?.hasExclusions == false)
  }

  @Test func emptyCircleExposesEmptyRosterReadinessAndAllowsConfirmation() async throws {
    let harness = EncryptedManagementHarness()
    await harness.transport.setRoster(EncryptedManagementHarness.plaintextCircle.uri, [])
    await harness.transport.setMetadata(
      EncryptedManagementHarness.plaintextCircle.uri,
      harness.metadata(history: nil, circle: EncryptedManagementHarness.plaintextCircle)
    )
    let model = harness.model(EncryptedManagementHarness.plaintextCircle)
    await model.loadMembers()

    await model.prepareUpgrade()

    #expect(model.upgradeEligible.isEmpty)
    #expect(model.upgradeIneligible.isEmpty)
    #expect(model.upgradeBlockedReason == nil)
    #expect(model.canConfirmUpgrade == true)
    #expect(model.canRetryUpgradeEligibilityCheck == false)
    #expect(
      model.upgradeCoverage == CircleUpgradeCoverage(eligibleCount: 0, excludedCount: 0, totalCount: 0)
    )
    #expect(model.upgradeCoverage?.isEmptyRoster == true)
    #expect(model.upgradeCoverage?.allEligible == false)
    #expect(model.upgradeCoverage?.hasExclusions == false)
  }

  @Test func partialExclusionsExposeEligibleAndExcludedCountsAndAllowConfirmation() async throws {
    let harness = EncryptedManagementHarness()
    let bob = EncryptedManagementHarness.bob
    let carol = EncryptedManagementHarness.carol
    let dave = EncryptedManagementHarness.dave
    await harness.transport.setRoster(EncryptedManagementHarness.plaintextCircle.uri, [bob, carol, dave])
    await harness.transport.setMetadata(
      EncryptedManagementHarness.plaintextCircle.uri,
      harness.metadata(history: nil, circle: EncryptedManagementHarness.plaintextCircle)
    )
    await harness.crypto.setExclusions([dave.didString(): "no mailbox keys"])
    let model = harness.model(EncryptedManagementHarness.plaintextCircle)
    await model.loadMembers()

    await model.prepareUpgrade()

    #expect(model.upgradeEligible == [bob, carol])
    #expect(model.upgradeIneligible.map(\.did) == [dave])
    #expect(model.upgradeBlockedReason == nil)
    #expect(model.canConfirmUpgrade == true)
    #expect(model.canRetryUpgradeEligibilityCheck == false)
    #expect(
      model.upgradeCoverage == CircleUpgradeCoverage(eligibleCount: 2, excludedCount: 1, totalCount: 3)
    )
    #expect(model.upgradeCoverage?.hasExclusions == true)
    #expect(model.upgradeCoverage?.allEligible == false)
    #expect(model.upgradeCoverage?.isEmptyRoster == false)
  }

  @Test func allIneligibleMembersBlockUpgradeWithoutTransientRetry() async throws {
    let harness = EncryptedManagementHarness()
    let roster = [EncryptedManagementHarness.bob, EncryptedManagementHarness.carol]
    await harness.transport.setRoster(EncryptedManagementHarness.plaintextCircle.uri, roster)
    await harness.transport.setMetadata(
      EncryptedManagementHarness.plaintextCircle.uri,
      harness.metadata(history: nil, circle: EncryptedManagementHarness.plaintextCircle)
    )
    await harness.crypto.setExclusions([
      EncryptedManagementHarness.bob.didString(): "no mailbox keys",
      EncryptedManagementHarness.carol.didString(): "no mailbox keys"
    ])
    let model = harness.model(EncryptedManagementHarness.plaintextCircle)
    await model.loadMembers()

    await model.prepareUpgrade()

    #expect(model.upgradeEligible.isEmpty)
    #expect(model.upgradeIneligible.map(\.did) == roster)
    #expect(model.upgradeBlockedReason == CircleManagementCopy.noMembersCanBeCarriedOver)
    #expect(model.canConfirmUpgrade == false)
    #expect(model.canRetryUpgradeEligibilityCheck == false)
    #expect(
      model.upgradeCoverage == CircleUpgradeCoverage(eligibleCount: 0, excludedCount: 2, totalCount: 2)
    )
  }

  @Test func transientEligibilityFailureBlocksUpgradeAndAllowsRetryRecovery() async throws {
    let harness = EncryptedManagementHarness()
    let roster = [EncryptedManagementHarness.bob, EncryptedManagementHarness.carol]
    await harness.transport.setRoster(EncryptedManagementHarness.plaintextCircle.uri, roster)
    await harness.transport.setMetadata(
      EncryptedManagementHarness.plaintextCircle.uri,
      harness.metadata(history: nil, circle: EncryptedManagementHarness.plaintextCircle)
    )
    await harness.crypto.setWrapError(CircleError.upstreamUnavailable)
    let model = harness.model(EncryptedManagementHarness.plaintextCircle)
    await model.loadMembers()

    await model.prepareUpgrade()

    #expect(model.upgradeEligible.isEmpty)
    #expect(model.upgradeIneligible.isEmpty)
    #expect(model.upgradeBlockedReason == CircleManagementCopy.eligibilityCheckFailed)
    #expect(model.canConfirmUpgrade == false)
    #expect(model.canRetryUpgradeEligibilityCheck == true)
    #expect(model.upgradeCoverage == nil)

    await harness.crypto.setWrapError(nil)
    await model.prepareUpgrade()

    #expect(model.upgradeEligible == roster)
    #expect(model.upgradeIneligible.isEmpty)
    #expect(model.upgradeBlockedReason == nil)
    #expect(model.canConfirmUpgrade == true)
    #expect(model.canRetryUpgradeEligibilityCheck == false)
    #expect(
      model.upgradeCoverage == CircleUpgradeCoverage(eligibleCount: 2, excludedCount: 0, totalCount: 2)
    )
  }

  @Test func ownerSideEligibilityFailureBlocksUpgradeWithoutTransientRetry() async throws {
    let harness = EncryptedManagementHarness()
    await harness.transport.setRoster(
      EncryptedManagementHarness.plaintextCircle.uri,
      [EncryptedManagementHarness.bob]
    )
    await harness.transport.setMetadata(
      EncryptedManagementHarness.plaintextCircle.uri,
      harness.metadata(history: nil, circle: EncryptedManagementHarness.plaintextCircle)
    )
    await harness.crypto.setWrapError(CircleCryptoError.untrusted("own epoch chain invalid"))
    let model = harness.model(EncryptedManagementHarness.plaintextCircle)
    await model.loadMembers()

    await model.prepareUpgrade()

    #expect(model.upgradeEligible.isEmpty)
    #expect(model.upgradeIneligible.isEmpty)
    #expect(model.upgradeBlockedReason == CircleManagementCopy.eligibilityNeedsAttention)
    #expect(model.canConfirmUpgrade == false)
    #expect(model.canRetryUpgradeEligibilityCheck == false)
    #expect(model.upgradeCoverage == nil)
  }

  @Test func upgradeConfirmationCopyCoversTransitionAndCoverageStates() {
    #expect(CircleManagementCopy.upgradeNewSpaceSummary.contains("new Space"))
    #expect(CircleManagementCopy.upgradePlaintextRetentionSummary.contains("original Space"))
    #expect(CircleManagementCopy.upgradeAllMembersCarryOver(count: 1) == "1 member can carry over")
    #expect(CircleManagementCopy.upgradeAllMembersCarryOver(count: 6) == "All 6 members can carry over")
    #expect(
      CircleManagementCopy.upgradePartialCarryOver(eligibleCount: 4, totalCount: 6)
        == "4 of 6 members can carry over"
    )
    #expect(CircleManagementCopy.upgradeExcludedMembersDetail(excludedCount: 1).contains("1 member"))
    #expect(CircleManagementCopy.upgradeExcludedMembersDetail(excludedCount: 2).contains("2 members"))
    #expect(CircleManagementCopy.upgradeEmptyCircleDetail.contains("no members yet"))
    #expect(CircleManagementCopy.upgradeReviewMembers(count: 1) == "Review 1 member")
    #expect(CircleManagementCopy.upgradeReviewMembers(count: 6) == "Review 6 members")
  }
}
