import Foundation
import Petrel
import Testing

@testable import Catbird

private actor RaceLockedList<T: Sendable> {
  private(set) var items: [T] = []
  func append(_ item: T) { items.append(item) }
}

private func makeRaceTestBlob(tag: String) -> Blob {
  let payload = Data(tag.utf8)
  return Blob(
    type: "blob",
    ref: ATProtoLink(cid: CID.fromBlob(payload)),
    mimeType: "image/jpeg",
    size: payload.count
  )
}

@Suite("Onboarding Profile Identity Account-Switch Races")
struct OnboardingProfileIdentityRaceTests {
  @Test("Save called after active account switches to B before notification rejects stale write without rebinding")
  @MainActor
  func saveAfterAccountSwitchBeforeNotificationRejectsWithoutRebinding() async {
    let controller = OnboardingProfileIdentityController(accountDID: "did:plc:alice")
    controller.displayName = "Alice Draft"
    let writeDIDs = RaceLockedList<String>()
    var continued = false

    await controller.saveAndContinue(
      currentAccountDID: { "did:plc:bob" },
      resolveDependencies: {
        OnboardingProfileSaveDependencies(
          accountDID: "did:plc:bob",
          uploadBlob: { _ in makeRaceTestBlob(tag: "bob") },
          writeProfile: { _, did in await writeDIDs.append(did) },
          refreshProfile: {}
        )
      },
      onContinue: { _ in continued = true }
    )

    #expect(await writeDIDs.items.isEmpty)
    #expect(!continued)
    #expect(controller.boundAccountDID == "did:plc:alice")
    #expect(!controller.isSaving)

    controller.handleAccountChange(newAccountDID: "did:plc:bob", initialDisplayName: nil, initialBio: nil)
    #expect(controller.boundAccountDID == "did:plc:bob")
    #expect(controller.displayName.isEmpty)
  }

  @Test("Queued save captured on A rejects stale work when active account becomes B before task start")
  @MainActor
  func queuedSaveTaskStartBeforeNotificationRejectsWithoutRebinding() async throws {
    var activeAccountDID = "did:plc:alice"
    let controller = OnboardingProfileIdentityController(accountDID: activeAccountDID)
    controller.displayName = "Alice Draft"
    let writeDIDs = RaceLockedList<String>()
    var savingEvents: [Bool] = []
    var continued = false

    let context = try #require(
      controller.beginSave(
        currentAccountDID: activeAccountDID,
        onSavingStateChanged: { savingEvents.append($0) }
      )
    )
    activeAccountDID = "did:plc:bob"

    await controller.saveAndContinue(
      context: context,
      currentAccountDID: { activeAccountDID },
      resolveDependencies: {
        OnboardingProfileSaveDependencies(
          accountDID: activeAccountDID,
          uploadBlob: { _ in makeRaceTestBlob(tag: "bob") },
          writeProfile: { _, did in await writeDIDs.append(did) },
          refreshProfile: {}
        )
      },
      onSavingStateChanged: { savingEvents.append($0) },
      onContinue: { _ in continued = true }
    )

    #expect(await writeDIDs.items.isEmpty)
    #expect(!continued)
    #expect(controller.boundAccountDID == "did:plc:alice")
    #expect(!controller.isSaving)
    #expect(savingEvents == [true, false])

    controller.handleAccountChange(newAccountDID: "did:plc:bob", initialDisplayName: nil, initialBio: nil)
    #expect(controller.boundAccountDID == "did:plc:bob")
    #expect(controller.displayName.isEmpty)
  }

  @Test("Delayed photo picker task after switch to B does not rebind and allows handleAccountChange to clear draft")
  @MainActor
  func delayedPhotoTaskBeforeNotificationAllowsAccountReset() async {
    let controller = OnboardingProfileIdentityController(accountDID: "did:plc:alice")
    controller.bio = "Alice Bio"
    await controller.prepareAvatar(
      currentAccountDID: { "did:plc:alice" },
      loadAndPrepare: { Data("alice-photo".utf8) }
    )
    #expect(controller.preparedAvatar?.data == Data("alice-photo".utf8))

    await controller.prepareAvatar(
      currentAccountDID: { "did:plc:bob" },
      loadAndPrepare: { Data("late-photo".utf8) }
    )

    #expect(controller.boundAccountDID == "did:plc:alice")
    #expect(controller.preparedAvatar?.data == Data("alice-photo".utf8))

    controller.handleAccountChange(newAccountDID: "did:plc:bob", initialDisplayName: nil, initialBio: nil)
    #expect(controller.boundAccountDID == "did:plc:bob")
    #expect(controller.bio.isEmpty)
    #expect(controller.preparedAvatar == nil)
    #expect(!controller.isPreparingAvatar)
  }

  @Test("Notification before queued photo and save tasks start rejects stale work for B")
  @MainActor
  func notificationBeforeQueuedTasksStartRejectsStaleWork() async throws {
    let controller = OnboardingProfileIdentityController(accountDID: "did:plc:alice")
    controller.displayName = "Alice Draft"
    let writeDIDs = RaceLockedList<String>()
    var continued = false

    let photoContext = try #require(controller.beginAvatarPreparation(currentAccountDID: "did:plc:alice"))
    let saveContext = try #require(controller.beginSave(currentAccountDID: "did:plc:alice"))

    controller.handleAccountChange(newAccountDID: "did:plc:bob", initialDisplayName: "Bob", initialBio: "Bob Bio")

    await controller.prepareAvatar(
      context: photoContext,
      currentAccountDID: { "did:plc:bob" },
      loadAndPrepare: { Data("alice-late-photo".utf8) }
    )
    await controller.saveAndContinue(
      context: saveContext,
      currentAccountDID: { "did:plc:bob" },
      resolveDependencies: {
        OnboardingProfileSaveDependencies(
          accountDID: "did:plc:bob",
          uploadBlob: { _ in makeRaceTestBlob(tag: "bob") },
          writeProfile: { _, did in await writeDIDs.append(did) },
          refreshProfile: {}
        )
      },
      onContinue: { _ in continued = true }
    )

    #expect(controller.boundAccountDID == "did:plc:bob")
    #expect(controller.displayName == "Bob")
    #expect(controller.bio == "Bob Bio")
    #expect(controller.preparedAvatar == nil)
    #expect(await writeDIDs.items.isEmpty)
    #expect(!continued)
  }

  @Test("Switching A to B and back to A rejects queued photo and save tasks from the earlier A session")
  @MainActor
  func switchBackToOriginalAccountRejectsEarlierGenerationTasks() async throws {
    let controller = OnboardingProfileIdentityController(accountDID: "did:plc:alice")
    controller.displayName = "First Alice Draft"
    let writeDIDs = RaceLockedList<String>()
    var continued = false

    let stalePhotoContext = try #require(controller.beginAvatarPreparation(currentAccountDID: "did:plc:alice"))
    let staleSaveContext = try #require(controller.beginSave(currentAccountDID: "did:plc:alice"))

    controller.handleAccountChange(newAccountDID: "did:plc:bob", initialDisplayName: nil, initialBio: nil)
    controller.handleAccountChange(newAccountDID: "did:plc:alice", initialDisplayName: "Fresh Alice", initialBio: nil)

    await controller.prepareAvatar(
      context: stalePhotoContext,
      currentAccountDID: { "did:plc:alice" },
      loadAndPrepare: { Data("stale-alice-photo".utf8) }
    )
    await controller.saveAndContinue(
      context: staleSaveContext,
      currentAccountDID: { "did:plc:alice" },
      resolveDependencies: {
        OnboardingProfileSaveDependencies(
          accountDID: "did:plc:alice",
          uploadBlob: { _ in makeRaceTestBlob(tag: "stale") },
          writeProfile: { _, did in await writeDIDs.append(did) },
          refreshProfile: {}
        )
      },
      onContinue: { _ in continued = true }
    )

    #expect(controller.boundAccountDID == "did:plc:alice")
    #expect(controller.displayName == "Fresh Alice")
    #expect(controller.preparedAvatar == nil)
    #expect(!controller.isPreparingAvatar)
    #expect(!controller.isSaving)
    #expect(await writeDIDs.items.isEmpty)
    #expect(!continued)
  }
}
