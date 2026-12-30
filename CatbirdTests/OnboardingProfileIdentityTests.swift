import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Onboarding Profile Identity")
struct OnboardingProfileIdentityTests {

  // MARK: - Routing Policy

  @Test("Cold-start accounts see the Profile Identity step regardless of existing fields")
  func coldStartAccountsSeeProfileIdentityStep() {
    let coldNoPack = OnboardingCohortBranch.coldStart(cameFromStarterPack: false)
    let coldFromPack = OnboardingCohortBranch.coldStart(cameFromStarterPack: true)

    #expect(
      OnboardingProfileIdentityPolicy.shouldPresent(
        cohort: coldNoPack,
        displayName: nil,
        description: nil
      )
    )
    #expect(
      OnboardingProfileIdentityPolicy.shouldPresent(
        cohort: coldFromPack,
        displayName: "Maya Lin",
        description: "Illustrator"
      )
    )
  }

  @Test("Warm-start accounts with a display name or bio skip the Profile Identity step")
  func warmStartAccountsWithIdentitySkipStep() {
    let warm = OnboardingCohortBranch.warmStart(existingFollowsCount: 25)

    #expect(
      !OnboardingProfileIdentityPolicy.shouldPresent(
        cohort: warm,
        displayName: "Maya Lin",
        description: nil
      )
    )
    #expect(
      !OnboardingProfileIdentityPolicy.shouldPresent(
        cohort: warm,
        displayName: nil,
        description: "Botanical illustrator"
      )
    )
    #expect(
      !OnboardingProfileIdentityPolicy.shouldPresent(
        cohort: warm,
        displayName: "Maya Lin",
        description: "Botanical illustrator"
      )
    )
  }

  @Test("Warm-start accounts lacking both display name and bio see the Profile Identity step")
  func warmStartAccountsWithoutIdentitySeeStep() {
    let warm = OnboardingCohortBranch.warmStart(existingFollowsCount: 15)

    #expect(
      OnboardingProfileIdentityPolicy.shouldPresent(
        cohort: warm,
        displayName: nil,
        description: nil
      )
    )
    #expect(
      OnboardingProfileIdentityPolicy.shouldPresent(
        cohort: warm,
        displayName: "   ",
        description: "\n\t"
      )
    )
  }

  // MARK: - Patch Normalization & Validation

  @Test("Patch trims whitespace, treats blanks as nil, and enforces Bluesky character limits")
  func patchTrimsAndCapsInputs() {
    let blankPatch = OnboardingProfileIdentityPatch(
      displayName: "   \n ",
      description: "\t  ",
      avatar: nil
    )
    #expect(blankPatch.isEmpty)
    #expect(blankPatch.displayName == nil)
    #expect(blankPatch.description == nil)

    let longName = String(repeating: "a", count: 80)
    let longBio = String(repeating: "b", count: 300)
    let cappedPatch = OnboardingProfileIdentityPatch(
      displayName: "  \(longName)  ",
      description: "  \(longBio)  "
    )
    #expect(!cappedPatch.isEmpty)
    #expect(cappedPatch.displayName?.count == OnboardingProfileRecordWriter.displayNameMaxLength)
    #expect(cappedPatch.description?.count == OnboardingProfileRecordWriter.bioMaxLength)
  }

  @Test("validateDraft rejects inputs exceeding 64 display name or 256 bio characters")
  func validateDraftEnforcesLimits() throws {
    try OnboardingProfileRecordWriter.validateDraft(
      displayName: String(repeating: "a", count: 64),
      bio: String(repeating: "b", count: 256)
    )

    #expect(throws: OnboardingProfileWriteError.displayNameTooLong(limit: 64)) {
      try OnboardingProfileRecordWriter.validateDraft(
        displayName: String(repeating: "a", count: 65),
        bio: ""
      )
    }

    #expect(throws: OnboardingProfileWriteError.bioTooLong(limit: 256)) {
      try OnboardingProfileRecordWriter.validateDraft(
        displayName: "Maya",
        bio: String(repeating: "b", count: 257)
      )
    }
  }

  // MARK: - Atomic Profile Merging

  @Test("mergedProfile preserves existing fields and never overwrites them with nil")
  func mergedProfilePreservesExistingFields() throws {
    let starterPackURI = try ATProtocolURI(
      uriString: "at://did:plc:creator123/app.bsky.graph.starterpack/3kpack"
    )
    let starterPackRef = ComAtprotoRepoStrongRef(
      uri: starterPackURI,
      cid: CIDString(try CID.parse("bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku"))
    )
    let website = URI(uriString: "https://mayalin.example")
    let createdAt = ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))

    let existing = AppBskyActorProfile(
      displayName: "Existing Name",
      description: "Existing Bio",
      pronouns: "she/her",
      website: website,
      avatar: nil,
      banner: nil,
      labels: nil,
      joinedViaStarterPack: starterPackRef,
      pinnedPost: nil,
      createdAt: createdAt
    )

    let bioOnlyPatch = OnboardingProfileIdentityPatch(
      displayName: "   ",
      description: "Updated Bio"
    )
    let merged = OnboardingProfileRecordWriter.mergedProfile(existing: existing, patch: bioOnlyPatch)

    #expect(merged.displayName == "Existing Name")
    #expect(merged.description == "Updated Bio")
    #expect(merged.pronouns == "she/her")
    #expect(merged.website == website)
    #expect(merged.joinedViaStarterPack == starterPackRef)
    #expect(merged.createdAt == createdAt)
  }

  @Test("mergedProfile creates a new profile record with normalized displayName and description")
  func mergedProfileCreatesNewRecordWhenExistingIsNil() {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let patch = OnboardingProfileIdentityPatch(
      displayName: "  Maya Lin ",
      description: " Botanical illustrator "
    )

    let created = OnboardingProfileRecordWriter.mergedProfile(
      existing: nil,
      patch: patch,
      createdAt: now
    )

    #expect(created.displayName == "Maya Lin")
    #expect(created.description == "Botanical illustrator")
    #expect(created.pronouns == nil)
    #expect(created.website == nil)
    #expect(created.joinedViaStarterPack == nil)
    #expect(created.createdAt != nil)
  }

  // MARK: - Error Mapping & Resume State

  @Test("Failure mapping marks network errors retryable and local validation errors non-retryable")
  func errorMappingDistinguishesRetryability() {
    let networkFailure = OnboardingProfileIdentityFailure(error: URLError(.notConnectedToInternet))
    let writeFailure = OnboardingProfileIdentityFailure(
      error: OnboardingProfileWriteError.profileWriteFailed(500)
    )
    let nameTooLong = OnboardingProfileIdentityFailure(
      error: OnboardingProfileWriteError.displayNameTooLong(limit: 64)
    )
    let unreadablePhoto = OnboardingProfileIdentityFailure(
      error: ProfileImagePreparation.PreparationError.unreadableImage
    )

    #expect(networkFailure.canRetry)
    #expect(writeFailure.canRetry)
    #expect(!nameTooLong.canRetry)
    #expect(!unreadablePhoto.canRetry)
    #expect(!networkFailure.message.isEmpty)
    #expect(!nameTooLong.message.isEmpty)
  }

  @Test("OnboardingManager persists and restores the Profile Identity resume step per account")
  @MainActor
  func onboardingManagerPersistsProfileIdentityResumeStep() throws {
    let suiteName = "test.onboarding.profileIdentity.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let userDID = "did:plc:synthidentityresume"
    let manager = OnboardingManager(accountDID: userDID, userDefaults: defaults)
    manager.saveStep(OnboardingResumeStep.profileIdentity.rawValue, for: userDID)

    let relaunched = OnboardingManager(accountDID: userDID, userDefaults: defaults)
    #expect(relaunched.savedStep(for: userDID) == OnboardingResumeStep.profileIdentity.rawValue)

    relaunched.completeWelcomeOnboarding(for: userDID)
    #expect(relaunched.savedStep(for: userDID) == OnboardingResumeStep.spatialPrimer.rawValue)
  }
}

@Suite("Onboarding Profile Record Writer Guards")
struct OnboardingProfileRecordWriterGuardTests {
  private actor CreateCallCounter {
    private(set) var count = 0
    func increment() { count += 1 }
  }

  @Test("isRecordNotFoundError matches only explicit RecordNotFound errors")
  func explicitRecordNotFoundClassification() {
    let typedNotFound = ATProtoError<ComAtprotoRepoGetRecord.Error>(
      error: .recordNotFound,
      message: "Could not locate record",
      statusCode: 400
    )
    let directNotFound = ComAtprotoRepoGetRecord.Error.recordNotFound
    let xrpcNotFound = ATProtoXRPCError(error: "RecordNotFound", message: "Not found", statusCode: 400)
    let invalidRequest400 = ATProtoXRPCError(error: "InvalidRequest", message: "Bad request", statusCode: 400)
    let expiredToken400 = ATProtoXRPCError(error: "ExpiredToken", message: "Token expired", statusCode: 400)

    #expect(OnboardingProfileRecordWriter.isRecordNotFoundError(typedNotFound))
    #expect(OnboardingProfileRecordWriter.isRecordNotFoundError(directNotFound))
    #expect(OnboardingProfileRecordWriter.isRecordNotFoundError(xrpcNotFound))
    #expect(!OnboardingProfileRecordWriter.isRecordNotFoundError(invalidRequest400))
    #expect(!OnboardingProfileRecordWriter.isRecordNotFoundError(expiredToken400))
  }

  @Test("writeProfile refuses to create a record on generic HTTP 400 responses")
  func writeProfileRejectsGeneric400WithoutCreatingRecord() async {
    let counter = CreateCallCounter()
    let transport = OnboardingProfileRecordTransport(
      getRecord: { _ in (400, nil) },
      putRecord: { _ in 200 },
      createRecord: { _ in
        await counter.increment()
        return 200
      }
    )

    let patch = OnboardingProfileIdentityPatch(displayName: "Maya Lin")
    await #expect(throws: OnboardingProfileWriteError.profileWriteFailed(400)) {
      try await OnboardingProfileRecordWriter.writeProfile(
        patch,
        transport: transport,
        userDID: "did:plc:generic400user"
      )
    }
    #expect(await counter.count == 0)
  }

  @Test("writeProfile rethrows non-missing 400 XRPC errors without creating a record")
  func writeProfileRethrowsNonMissing400XRPCError() async {
    let counter = CreateCallCounter()
    let invalidRequest = ATProtoXRPCError(error: "InvalidRequest", message: "Bad request", statusCode: 400)
    let transport = OnboardingProfileRecordTransport(
      getRecord: { _ in throw invalidRequest },
      putRecord: { _ in 200 },
      createRecord: { _ in
        await counter.increment()
        return 200
      }
    )

    let patch = OnboardingProfileIdentityPatch(displayName: "Maya Lin")
    await #expect(throws: ATProtoXRPCError.self) {
      try await OnboardingProfileRecordWriter.writeProfile(
        patch,
        transport: transport,
        userDID: "did:plc:invalidreq400"
      )
    }
    #expect(await counter.count == 0)
  }

  @Test("writeProfile creates a record only on explicit RecordNotFound")
  func writeProfileCreatesOnlyOnExplicitRecordNotFound() async throws {
    let counter = CreateCallCounter()
    let transport = OnboardingProfileRecordTransport(
      getRecord: { _ in
        throw ATProtoError<ComAtprotoRepoGetRecord.Error>(
          error: .recordNotFound,
          message: "Could not locate record",
          statusCode: 400
        )
      },
      putRecord: { _ in 200 },
      createRecord: { _ in
        await counter.increment()
        return 200
      }
    )

    let patch = OnboardingProfileIdentityPatch(displayName: "Maya Lin")
    try await OnboardingProfileRecordWriter.writeProfile(
      patch,
      transport: transport,
      userDID: "did:plc:missingprofile"
    )
    #expect(await counter.count == 1)
  }
}
