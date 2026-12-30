import Foundation
import Petrel
import Testing

@testable import Catbird

private actor AsyncGate {
  private var continuation: CheckedContinuation<Void, Never>?
  private var isOpen = false

  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { continuation in
      self.continuation = continuation
    }
  }

  func open() {
    isOpen = true
    continuation?.resume()
    continuation = nil
  }
}

private actor LockedCounter {
  private(set) var value = 0
  func increment() { value += 1 }
}

private actor LockedList<T: Sendable> {
  private(set) var items: [T] = []
  func append(_ item: T) { items.append(item) }
}

@MainActor
private final class MainActorBox<T> {
  var value: T
  init(_ value: T) { self.value = value }
}

private func makeTestBlob(tag: String) -> Blob {
  let payload = Data(tag.utf8)
  return Blob(
    type: "blob",
    ref: ATProtoLink(cid: CID.fromBlob(payload)),
    mimeType: "image/jpeg",
    size: payload.count
  )
}

@Suite("Onboarding Profile Identity Controller")
struct OnboardingProfileIdentityControllerTests {
  @Test("Unchanged prefilled form is a no-op and does not invoke upload or write")
  @MainActor
  func unchangedPrefilledFormIsNoOp() async {
    let controller = OnboardingProfileIdentityController(
      accountDID: "did:plc:alice",
      initialDisplayName: "Old Name",
      initialBio: "Old Bio"
    )
    var continued = false

    await controller.saveAndContinue(
      currentAccountDID: { "did:plc:alice" },
      resolveDependencies: {
        Issue.record("Unchanged form should not resolve network dependencies")
        throw OnboardingProfileWriteError.clientUnavailable
      },
      onContinue: { patch in
        #expect(patch == nil)
        continued = true
      }
    )

    #expect(continued)
  }

  @Test("Avatar-only edit with stale prefill preserves newer remote name and bio")
  @MainActor
  func avatarOnlyEditPreservesFreshRemoteProfileFields() async throws {
    let controller = OnboardingProfileIdentityController(
      accountDID: "did:plc:alice",
      initialDisplayName: "Stale Name",
      initialBio: "Stale Bio"
    )
    let uploadedBlob = makeTestBlob(tag: "avatar-v1")
    await controller.prepareAvatar(currentAccountDID: { "did:plc:alice" }, loadAndPrepare: { Data("avatar-v1".utf8) })

    let freshRemote = AppBskyActorProfile(displayName: "Fresh Name", description: "Fresh Bio")
    let recordURI = try ATProtocolURI(uriString: "at://did:plc:alice/app.bsky.actor.profile/self")
    let recordCID = CIDString(CID.fromBlob(Data("fresh-record".utf8)))
    let putProfiles = LockedList<AppBskyActorProfile>()
    let transport = OnboardingProfileRecordTransport(
      getRecord: { _ in
        (200, ComAtprotoRepoGetRecord.Output(uri: recordURI, cid: recordCID, value: .record(freshRemote)))
      },
      putRecord: { input in
        if let decoded = input.record.decoded(AppBskyActorProfile.self) { await putProfiles.append(decoded) }
        return 200
      },
      createRecord: { _ in 200 }
    )

    await controller.saveAndContinue(
      currentAccountDID: { "did:plc:alice" },
      resolveDependencies: {
        OnboardingProfileSaveDependencies(
          accountDID: "did:plc:alice",
          uploadBlob: { _ in uploadedBlob },
          writeProfile: { patch, did in
            try await OnboardingProfileRecordWriter.writeProfile(patch, transport: transport, userDID: did)
          },
          refreshProfile: {}
        )
      },
      onContinue: { patch in
        #expect(patch?.displayName == nil)
        #expect(patch?.description == nil)
        #expect(patch?.avatar == uploadedBlob)
      }
    )

    let written = try #require(await putProfiles.items.first)
    #expect(written.displayName == "Fresh Name")
    #expect(written.description == "Fresh Bio")
    #expect(written.avatar == uploadedBlob)
  }

  @Test("Two photos finishing in reverse order keep the newer selection and ignore the stale one")
  @MainActor
  func reverseOrderPhotoPreparationsIgnoreStaleCompletion() async {
    let controller = OnboardingProfileIdentityController(accountDID: "did:plc:alice")
    let firstGate = AsyncGate()
    let secondGate = AsyncGate()
    let secondData = Data("second-photo".utf8)

    let firstTask = Task { @MainActor in
      await controller.prepareAvatar(
        currentAccountDID: { "did:plc:alice" },
        loadAndPrepare: {
          await firstGate.wait()
          return Data("first-photo".utf8)
        }
      )
    }
    await Task.yield()

    let secondTask = Task { @MainActor in
      await controller.prepareAvatar(
        currentAccountDID: { "did:plc:alice" },
        loadAndPrepare: {
          await secondGate.wait()
          return secondData
        }
      )
    }
    await Task.yield()

    await secondGate.open()
    await secondTask.value
    #expect(controller.preparedAvatar?.data == secondData)
    #expect(!controller.isPreparingAvatar)

    await firstGate.open()
    await firstTask.value
    #expect(controller.preparedAvatar?.data == secondData)
    #expect(!controller.isPreparingAvatar)
    #expect(controller.saveFailure == nil)
  }

  @Test("Account switch during upload ignores stale completion and does not advance new account")
  @MainActor
  func accountSwitchDuringUploadIgnoresStaleCompletion() async {
    let activeAccountDID = MainActorBox("did:plc:alice")
    let controller = OnboardingProfileIdentityController(accountDID: activeAccountDID.value)
    let uploadStarted = AsyncGate()
    let uploadFinish = AsyncGate()
    let writeDIDs = LockedList<String>()
    let refreshCalls = LockedCounter()
    let continued = MainActorBox(false)

    await controller.prepareAvatar(
      currentAccountDID: { activeAccountDID.value },
      loadAndPrepare: { Data("alice".utf8) }
    )

    let saveTask = Task { @MainActor in
      await controller.saveAndContinue(
        currentAccountDID: { activeAccountDID.value },
        resolveDependencies: {
          OnboardingProfileSaveDependencies(
            accountDID: activeAccountDID.value,
            uploadBlob: { _ in
              await uploadStarted.open()
              await uploadFinish.wait()
              return makeTestBlob(tag: "alice-blob")
            },
            writeProfile: { _, did in await writeDIDs.append(did) },
            refreshProfile: { await refreshCalls.increment() }
          )
        },
        onContinue: { _ in continued.value = true }
      )
    }

    await uploadStarted.wait()
    activeAccountDID.value = "did:plc:bob"
    controller.handleAccountChange(newAccountDID: activeAccountDID.value, initialDisplayName: nil, initialBio: nil)

    await uploadFinish.open()
    await saveTask.value

    #expect(await writeDIDs.items.isEmpty)
    #expect(await refreshCalls.value == 0)
    #expect(!continued.value)
    #expect(controller.preparedAvatar == nil)
    #expect(!controller.isSaving)
  }
}

extension OnboardingProfileIdentityControllerTests {
  @Test("Selecting a new photo invalidates any previously cached blob from a failed save")
  @MainActor
  func newPhotoSelectionInvalidatesPreviouslyCachedBlob() async {
    let controller = OnboardingProfileIdentityController(accountDID: "did:plc:alice")
    let blob1 = makeTestBlob(tag: "photo-1")
    let blob2 = makeTestBlob(tag: "photo-2")
    let uploadedPayloads = LockedList<Data>()
    var savedBlobs: [Blob] = []

    await controller.prepareAvatar(currentAccountDID: { "did:plc:alice" }, loadAndPrepare: { Data("photo-1".utf8) })
    await controller.saveAndContinue(
      currentAccountDID: { "did:plc:alice" },
      resolveDependencies: {
        OnboardingProfileSaveDependencies(
          accountDID: "did:plc:alice",
          uploadBlob: { data in
            await uploadedPayloads.append(data)
            return blob1
          },
          writeProfile: { _, _ in throw OnboardingProfileWriteError.profileWriteFailed(503) },
          refreshProfile: {}
        )
      },
      onContinue: { _ in Issue.record("Expected failed write not to continue") }
    )
    #expect(controller.preparedAvatar?.uploadedBlob == blob1)

    await controller.prepareAvatar(currentAccountDID: { "did:plc:alice" }, loadAndPrepare: { Data("photo-2".utf8) })
    #expect(controller.preparedAvatar?.uploadedBlob == nil)

    await controller.saveAndContinue(
      currentAccountDID: { "did:plc:alice" },
      resolveDependencies: {
        OnboardingProfileSaveDependencies(
          accountDID: "did:plc:alice",
          uploadBlob: { data in
            await uploadedPayloads.append(data)
            return blob2
          },
          writeProfile: { _, _ in },
          refreshProfile: {}
        )
      },
      onContinue: { patch in
        if let avatar = patch?.avatar { savedBlobs.append(avatar) }
      }
    )

    #expect(await uploadedPayloads.items == [Data("photo-1".utf8), Data("photo-2".utf8)])
    #expect(savedBlobs == [blob2])
  }

  @Test("Delayed successful save propagates isSaving=false to parent before onContinue navigation")
  @MainActor
  func delayedSuccessfulSaveClearsParentSavingStateBeforeNavigation() async {
    let controller = OnboardingProfileIdentityController(accountDID: "did:plc:alice")
    controller.displayName = "Maya Lin"

    let writeGate = AsyncGate()
    let writeStarted = AsyncGate()
    let parentIsSaving = MainActorBox(false)
    let childMounted = MainActorBox(true)
    let events = MainActorBox<[String]>([])

    let saveTask = Task { @MainActor in
      await controller.saveAndContinue(
        currentAccountDID: { "did:plc:alice" },
        resolveDependencies: {
          OnboardingProfileSaveDependencies(
            accountDID: "did:plc:alice",
            uploadBlob: { _ in makeTestBlob(tag: "unused") },
            writeProfile: { _, _ in
              await writeStarted.open()
              await writeGate.wait()
            },
            refreshProfile: {}
          )
        },
        onSavingStateChanged: { saving in
          guard childMounted.value else { return }
          parentIsSaving.value = saving
          events.value.append("saving:\(saving)")
        },
        onContinue: { _ in
          events.value.append("continue")
          childMounted.value = false
        }
      )
    }

    await writeStarted.wait()
    #expect(parentIsSaving.value)

    await writeGate.open()
    await saveTask.value

    #expect(!childMounted.value)
    #expect(!parentIsSaving.value)
    #expect(!controller.isSaving)
    #expect(events.value == ["saving:true", "saving:false", "continue"])
  }
}
