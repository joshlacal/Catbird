import CatbirdMLSCore
import Foundation
import Observation
import OSLog
import Petrel
import PetrelCatbird

/// Copy constants for Circle management disclosures and confirmations.
enum CircleManagementCopy {
  static var addMemberDisclosure: String {
    String(localized: "Newly added members will receive the entire Circle history.", comment: "Disclosure explaining that newly added Circle members can view earlier posts.")
  }
  static var removeMemberDisclosure: String {
    String(localized: "Removed members cannot access future posts, but prior downloads cannot be recalled.", comment: "Disclosure shown before removing a member from a Circle.")
  }

  // Encrypted Circles (spec §6, §7, §9)
  static var historyToggleLabel: String {
    String(localized: "New members can see earlier posts", comment: "Toggle label controlling whether newly added encrypted Circle members receive past keys.")
  }
  static var historyOffAddConfirmation: String {
    String(localized: "They will only see new posts.", comment: "Confirmation detail when adding members to an encrypted Circle with history sharing turned off.")
  }
  static var rotateKeyNow: String {
    String(localized: "Rotate key now", comment: "Button and alert title to manually rotate an encrypted Circle's content key.")
  }
  static var rotateKeyConfirmation: String {
    String(localized: "Members will need to refresh. Posts you make from now on use a new key.", comment: "Confirmation message explaining manual Circle key rotation.")
  }
  static var retryNow: String {
    String(localized: "Retry now", comment: "Button to retry pending Circle key re-wraps or membership changes.")
  }
  static var upgradeToEncrypted: String {
    String(localized: "Upgrade to encrypted", comment: "Button and sheet title to upgrade a plaintext Circle to end-to-end encryption.")
  }
  static var upgradeIncomplete: String {
    String(localized: "Upgrade incomplete — tap to retry", comment: "Button and status message when upgrading a Circle to encrypted stopped partway through.")
  }
  static var removalPending: String {
    String(localized: "Removal pending", comment: "Badge on a Circle member row whose removal is waiting to complete.")
  }
  static var accessPending: String {
    String(localized: "Access pending", comment: "Badge on a Circle member row whose access grant is waiting to complete.")
  }
  static var keyRefreshPending: String {
    String(localized: "Key refresh pending", comment: "Badge on a Circle member row whose history key re-wrap is pending.")
  }
  static var waitingToRefreshAccess: String {
    String(localized: "Waiting to refresh access", comment: "Badge on a Circle member row waiting for encryption key access refresh.")
  }
  static var encryptionUnavailableHint: String {
    String(localized: "Encrypted Circles need encrypted features turned on.", comment: "Hint explaining why encrypted Circles cannot be created or upgraded yet.")
  }
  static var archiveNotEnrolledHint: String {
    String(
      localized: "Set up Encrypted Chat Backups to create encrypted Circles. Until then, new Circles are created as standard private Circles.",
      comment: "Hint explaining how to enable encrypted Circles when the account's encrypted backup archive is not established yet."
    )
  }
  static var archiveNotEnrolledUpgradeHint: String {
    String(
      localized: "Set up Encrypted Chat Backups to upgrade this Circle to end-to-end encryption.",
      comment: "Hint explaining how to enable encrypted Circle upgrades when the account's encrypted backup archive is not established yet."
    )
  }
  static var setupEncryptedBackupsCTA: String {
    String(localized: "Set Up Encrypted Backups", comment: "Button title opening Encrypted Chat Backups setup from the Circle create or settings screen.")
  }
  static var reviewExcludedMembers: String {
    String(
      localized:
        "Some people you selected can’t join yet. Review the member list, then tap Create again to continue without them.",
      comment: "The encrypted Circle member check found additional exclusions during Create."
    )
  }
  static var archiveUnreadable: String {
    String(
      localized:
        "Catbird couldn’t read your encrypted backup on this device. Check Encrypted Chat Backups before trying again. Keep your existing backup and queued messages.",
      comment: "Encrypted Circle key checks cannot open the owner's existing backup state."
    )
  }
  static var mailboxMissing: String {
    String(
      localized:
        "Catbird couldn’t find the matching encryption keys on the server. Check Encrypted Chat Backups before creating this Circle. Keep your existing backup and queued messages."
    )
  }
  static var directoryIncompleteHint: String {
    String(
      localized: "Your encryption directory is still syncing across services. Try again in a moment, or open Encrypted Chat Backups to verify setup.",
      comment: "Guidance shown when encrypted Circle member verification hits a DirectoryIncomplete error."
    )
  }

  /// User-facing guidance explaining why encrypted Circles are unavailable for `availability`.
  static func availabilityHint(for availability: CircleEncryptionAvailability, flow: CircleEligibilityFlow) -> String {
    switch availability {
    case .notEnrolled:
      return flow == .upgrade ? archiveNotEnrolledUpgradeHint : archiveNotEnrolledHint
    case .checkFailed:
      return encryptionCheckFailed
    case .noEncryptionContext, .serviceUnsupported, .available:
      return encryptionUnavailableHint
    }
  }
  static var consentNotAccepted: String {
    String(
      localized: "The Circles service didn’t accept the permission you just gave. Your Circle is saved. Try activating it again in a few minutes.",
      comment: "Error when the Circle service still refuses to activate a Circle right after the user approved its permission request."
    )
  }
  static var feedConsentNotAccepted: String {
    String(
      localized: "The Circles service didn’t accept the permission you just gave. Try loading again in a few minutes.",
      comment: "Error when the Circle service still refuses to load Circles right after the user approved its permission request."
    )
  }
  static var encryptionCheckFailed: String {
    String(localized: "Couldn't check whether this Circle can be encrypted. Try again.", comment: "Error when checking encrypted Circle capability fails.")
  }
  static var eligibilityCheckFailed: String {
    String(localized: "Couldn't check who can be carried over. Try again.", comment: "Error when checking which Circle members support encryption fails.")
  }
  static var joinCheckFailed: String {
    String(
      localized: "Couldn't check which members can join this encrypted Circle. Try again.",
      comment: "Error when checking which people can be added to a new or existing encrypted Circle fails for a temporary reason."
    )
  }
  static var eligibilityNeedsAttention: String {
    String(
      localized: "Encrypted features on this device couldn't be verified, so members can't be added to an encrypted Circle right now.",
      comment: "Error when this device's own encryption state fails verification while checking which members can join an encrypted Circle."
    )
  }

  /// What the owner is told when a member check fails in `flow`.
  static func eligibilityFailure(_ failure: CircleEligibilityFailure, flow: CircleEligibilityFlow) -> String {
    switch (failure, flow) {
    case (.needsAttention, _):
      return eligibilityNeedsAttention
    case (.temporary, .upgrade):
      return eligibilityCheckFailed
    case (.temporary, .create), (.temporary, .addMember):
      return joinCheckFailed
    }
  }
  static var noMembersCanBeCarriedOver: String {
    String(localized: "No members can be carried over yet", comment: "Warning when none of a Circle's current members have enabled encrypted features.")
  }

  static func ineligibleMember(handle: String) -> String {
    String(
      localized: "Can't add: \(handle) hasn't enabled encrypted features.",
      comment: "Message when a person cannot be added to an encrypted Circle — %1$@ is their handle or DID."
    )
  }

  /// Badge copy for a member an earlier wrap had to leave out. `reason` may be
  /// transient: always retryable.
  static func pendingBadge(reason: String) -> String {
    reason.hasPrefix(CircleKeyManager.historyPendingPrefix) ? keyRefreshPending : waitingToRefreshAccess
  }
}

/// Result of checking a set of members. A failed check is not
/// "everyone ineligible": nothing may be created or migrated on it.
enum CircleUpgradeEligibility: Sendable {
  case checked(eligible: [DID], ineligible: [(did: DID, reason: String)])
  case checkFailed(CircleEligibilityFailure)
}

/// Which owner action ran a member check; it picks the copy shown on failure.
enum CircleEligibilityFlow: String, Sendable {
  case create
  case addMember
  case upgrade
}

/// Why a member check failed as a whole. A member that cannot be resolved is
/// never a failure (it comes back excluded); only the owner's own side or the
/// wrap itself fails the check. Classified by error type only, never by text.
enum CircleEligibilityFailure: String, Equatable, Sendable {
  /// I/O, directory, session, lock or Keychain state: may succeed on retry.
  case temporary
  /// This account's own encryption state was rejected or failed verification
  /// on this device: retrying alone does not help.
  case needsAttention

  init(_ error: any Error) {
    self = CircleOpenFailure(error) == .transient ? .temporary : .needsAttention
  }
}

/// Observable lifecycle state for Circle management operations.
enum CircleManagementState: Equatable, Sendable {
  case idle
  case submitting
  case complete
  case failed(message: String)
  case activationFailed(message: String)
  /// A D17 upgrade stopped after its new Space was created; retrying resumes it.
  case upgradeIncomplete(message: String)

  /// Whether AppView activation can be retried.
  var canRetryActivation: Bool {
    if case .activationFailed = self {
      return true
    }
    return false
  }
}

/// View model for creating Circles and managing members/settings of an existing Circle.
@MainActor
@Observable
final class CircleManagementViewModel {
  var circle: CircleSummary
  var state: CircleManagementState = .idle
  var name: String = ""
  var members: [DID] = []
  private(set) var memberPermissions: [CircleMember] = []
  /// Whether the members were asked for at least once, also when that failed.
  private(set) var hasLoadedMembers = false
  var validationError: String?

  // Encrypted Circles
  /// The owner's verified member list; nil until it was read.
  private(set) var memberList: CircleMemberListState?
  /// §7, part of the owner's member list. Off: adds rotate and the newcomer
  /// gets only the new version (§6 rule 3).
  private(set) var historyForNewMembers: Bool = true
  /// Members an earlier wrap had to leave out (markers dropped), with the reason.
  private(set) var pendingRewraps: [(did: String, reason: String)] = []
  /// Handles for DIDs the view knows (picker selections, hydrated roster), used
  /// in ineligible-member copy; the DID is shown otherwise.
  var knownHandles: [String: String] = [:]
  /// Messages for members skipped as ineligible during the most recent `addMembers`
  /// call, preserved even when the subsequent service call fails.
  private(set) var lastIneligibleAddMessages: [String] = []
  /// The dry run shown before an upgrade is confirmed.
  private(set) var upgradeEligibility: CircleUpgradeEligibility?
  private var upgradeEligibilityDetail: String?
  @ObservationIgnored private var createPreviewGeneration = 0
  /// Spec §9 gate (create default and upgrade row); nil until checked.
  private(set) var encryptionAvailability: CircleEncryptionAvailability?
  /// Create flow: whether the Circle will be encrypted, and the picked members
  /// a dry run excluded (they are left out of an encrypted create).
  private(set) var createEncrypted = false
  private(set) var createIneligible: [(did: DID, reason: String)] = []
  /// Failure from the pre-create eligibility check, if any (cleared on success
  /// or when member selection changes).
  private(set) var createEligibilityFailure: CircleEligibilityFailure?
  private(set) var createEligibilityDetail: String?
  var createEligibilityMessage: String? {
    guard let failure = createEligibilityFailure else { return nil }
    return createEligibilityDetail ?? CircleManagementCopy.eligibilityFailure(failure, flow: .create)
  }
  private(set) var needsCreatePermission = false
  /// True while a history-toggle write is in flight (writes are serialized).
  private(set) var isWritingHistorySetting = false
  /// New Space of an unfinished upgrade (resumed by `upgradeToEncrypted`).
  private(set) var upgradeTarget: CircleSummary?
  private var didReconcile = false

  let service: CircleService
  let userDID: String
  let isCreating: Bool
  private let authCoordinator: CircleAppViewAuthCoordinator

  init(
    circle: CircleSummary,
    service: CircleService,
    userDID: String = "",
    authCoordinator: CircleAppViewAuthCoordinator? = nil
  ) {
    self.circle = circle
    self.service = service
    self.userDID = userDID
    self.authCoordinator = authCoordinator ?? .shared
    self.name = circle.name
    self.isCreating = false
    self.members = []
  }

  static let placeholderURIString = "at:space/did:plc:placeholder/blue.catbird.circle/new"

  init(
    service: CircleService,
    userDID: String = "",
    authCoordinator: CircleAppViewAuthCoordinator? = nil
  ) {
    let placeholderURI = #spaceRef("at:space/did:plc:placeholder/blue.catbird.circle/new")
    let ownerDID = (try? DID(didString: userDID.isEmpty ? "did:plc:placeholder" : userDID))
      ?? #did("did:plc:placeholder")
    let placeholderTID = #tid("3zzzzzzzzzzzz")
    self.circle = CircleSummary(
      uri: placeholderURI,
      circleId: placeholderTID,
      name: "",
      owner: ownerDID,
      memberCount: nil,
      muted: false
    )
    self.service = service
    self.userDID = userDID
    self.authCoordinator = authCoordinator ?? .shared
    self.isCreating = true
  }

  /// Only the Circle owner may manage members or delete the Circle.
  var canManageMembers: Bool {
    guard !isCreating else { return true }
    guard !userDID.isEmpty else { return false }
    return circle.owner.didString() == userDID
  }

  /// Whether AppView activation can be retried.
  var canRetryActivation: Bool {
    state.canRetryActivation
  }

  /// Whether a real Circle Space has been created on the owner's PDS (preventing recreation).
  var hasCreatedSpace: Bool {
    circle.uri.uriString() != Self.placeholderURIString
  }

  /// Authoritatively loads the member roster for owners directly from the owner's PDS.
  func loadMembers() async {
    guard canManageMembers else { return }
    do {
      let listed = try await service.listMembers(space: circle.uri)
      self.memberPermissions = listed
      if !circle.isEncrypted { self.members = listed.map(\.did) }
    } catch {
      // Preserve existing in-memory members on network failure
    }
    // Encrypted: the rows come from the owner's own list, never the server's.
    await loadMemberList()
    hasLoadedMembers = true
  }

  /// Shows a freshly read list. Someone whose removal has not reached the
  /// server yet keeps a row, with a badge.
  func apply(memberList loaded: CircleMemberListState) {
    memberList = loaded
    let entries: [CircleRosterMember]
    switch loaded {
    case .verified(let roster), .needsConfirmation(let roster):
      entries = roster.members
      historyForNewMembers = roster.newMembersSeeHistory
    case .unverifiable(let lastKnown):
      entries = lastKnown
    }
    members = entries.filter { $0.approved || !$0.settled }.compactMap { try? DID(didString: $0.did) }
  }

  /// Whether this Circle is muted by the active member.
  var isMuted: Bool {
    circle.muted ?? false
  }

  // MARK: - Validation

  /// Validates a Circle name (1...64 trimmed characters).
  static func validateName(_ name: String) -> Result<String, CircleError> {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, (1...64).contains(trimmed.count) else {
      return .failure(.invalidParameter(String(
        localized: "Circle name must be between 1 and 64 characters",
        comment: "Validation error when a Circle name is empty or exceeds 64 characters."
      )))
    }
    return .success(trimmed)
  }

  /// Validates a member DID list (at most 150 unique valid DIDs).
  static func validateMemberDIDs(_ dids: [DID]) -> Result<[DID], CircleError> {
    var uniqueDIDs: [DID] = []
    var seen = Set<String>()
    for did in dids {
      let str = did.didString()
      if !seen.contains(str) {
        seen.insert(str)
        uniqueDIDs.append(did)
      }
    }
    guard uniqueDIDs.count <= 150 else {
      return .failure(.invalidParameter(String(
        localized: "Circle cannot exceed 150 unique members",
        comment: "Validation error when more than 150 members are added to a Circle."
      )))
    }
    return .success(uniqueDIDs)
  }

  // MARK: - Operations

  /// Creates a new named Circle following the 5-step sequence:
  /// 1. Mint TID skey and circleId
  /// 2. createSpace on PDS with a memberspace policy whose allowedApps is the AppView
  /// 3. putRecord metadata with circleId
  /// 4. addMember per initial member on PDS
  /// 5. activateCircle against AppView (failure preserves the Space for activation retry)
  @discardableResult
  func createCircle(
    name: String? = nil,
    memberDIDs: [DID]? = nil,
    authorize: @MainActor (_ encrypted: Bool) async throws -> Void = { _ in },
    authorizeActivation: @MainActor () async throws -> Void = {}
  ) async throws -> CircleSummary {
    guard state != .submitting else {
      return circle
    }

    if hasCreatedSpace || canRetryActivation {
      try await retryActivation()
      return circle
    }

    let rawName = name ?? self.name
    let validName: String
    switch Self.validateName(rawName) {
    case .success(let n):
      validName = n
      self.validationError = nil
    case .failure(let error):
      let message = error.userFacingMessage()
      self.validationError = message
      self.state = .failed(message: message)
      throw error
    }

    let finalDIDs: [DID]
    if let memberDIDs {
      switch Self.validateMemberDIDs(memberDIDs) {
      case .success(let d):
        finalDIDs = d
        self.validationError = nil
      case .failure(let error):
        let message = error.userFacingMessage()
        self.validationError = message
        self.state = .failed(message: message)
        throw error
      }
    } else {
      finalDIDs = members
    }

    // Marked before the first await so a concurrent second submit is refused.
    state = .submitting
    createPreviewGeneration += 1
    defer { if state == .submitting { state = .idle } }
    // Spec §9: encrypted by default when this device can, plaintext otherwise.
    let availability = await service.encryptionAvailability()
    encryptionAvailability = availability
    // A failed probe or a change since the encrypted preview must never
    // silently downgrade the Circle while the owner is submitting it.
    if availability == .checkFailed || (createEncrypted && !availability.isAvailable) {
      encryptionAvailability = .checkFailed
      state = .failed(message: CircleManagementCopy.encryptionCheckFailed)
      throw CircleError.invalidParameter(CircleManagementCopy.encryptionCheckFailed)
    }
    createEncrypted = availability.isAvailable
    try await authorize(createEncrypted)
    try Task.checkCancellation()
    needsCreatePermission = false
    var createMembers = finalDIDs
    if availability.isAvailable {
      let outcome = await checkEligibleMembers(finalDIDs, flow: .create)
      switch outcome.eligibility {
      case .checkFailed(let failure):
        createEligibilityFailure = failure
        createIneligible = []
        createEligibilityDetail = outcome.detail
        let message = outcome.detail ?? CircleManagementCopy.eligibilityFailure(failure, flow: .create)
        state = .failed(message: message)
        throw CircleError.invalidParameter(message)
      case .checked(let eligible, let ineligible):
        createEligibilityFailure = nil
        createEligibilityDetail = nil
        createMembers = eligible
        let reviewed = Set(createIneligible.map { $0.did.didString() })
        createIneligible = ineligible
        // A preview can be deferred until consent, or the roster can change
        // after a preview. Don't silently drop people the owner just selected.
        if ineligible.contains(where: { !reviewed.contains($0.did.didString()) }) {
          let message = CircleManagementCopy.reviewExcludedMembers
          state = .failed(message: message)
          throw CircleError.invalidParameter(message)
        }
      }
    }

    // Don't prompt for standalone AppView consent if no Space can be created.
    try Task.checkCancellation()
    let skey = await TIDGenerator.shared.nextStr()
    let circleId = await TIDGenerator.shared.nextStr()
    try await authorizeActivation()
    try Task.checkCancellation()

    let createdSummary: CircleSummary
    do {
      createdSummary = try await service.createSpace(
        skey: skey,
        circleId: circleId,
        name: validName,
        memberDIDs: createMembers,
        encrypted: availability.isAvailable
      )
      self.circle = createdSummary
    } catch {
      Self.activationLogger.error("Failed to create Circle space: \(error.localizedDescription, privacy: .public)")
      let cError = circleError(from: error)
      state = .failed(message: cError.userFacingMessage(
        action: String(localized: "create this Circle", comment: "Action phrase when creating a Circle space fails")
      ))
      throw cError
    }

    // Step 5: activate with AppView
    do {
      let activated = try await service.activateCircle(space: createdSummary.uri)
      authCoordinator.confirmGrant(for: userDID)
      self.circle = activated
      self.state = .complete
      return activated
    } catch {
      let cError = circleError(from: error)
      self.state = .activationFailed(message: activationFailureMessage(for: cError, underlying: error))
      return createdSummary
    }
  }

  /// Retries AppView activation for an already created Circle Space.
  func retryActivation() async throws {
    guard canRetryActivation || hasCreatedSpace else { return }
    guard state != .submitting else { return }
    state = .submitting
    do {
      let activated = try await service.activateCircle(space: circle.uri)
      authCoordinator.confirmGrant(for: userDID)
      self.circle = activated
      self.state = .complete
    } catch {
      let cError = circleError(from: error)
      self.state = .activationFailed(message: activationFailureMessage(for: cError, underlying: error))
      throw cError
    }
  }

  /// The message for a failed activation. A refusal for want of the AppView's grant is
  /// passed to the consent coordinator, which decides whether the next attempt presents
  /// consent; when consent was only just given, the message says so instead.
  private func activationFailureMessage(for error: CircleError, underlying: any Error) -> String {
    switch error {
    case .authRequired, .notAuthorized, .accessExpired:
      let outcome = authCoordinator.reportRefusal(for: userDID)
      Self.activationLogger.error(
        "Circle AppView refused activation: \(String(describing: underlying), privacy: .public); consent outcome: \(String(describing: outcome), privacy: .public)"
      )
      return outcome == .consentDidNotHelp
        ? CircleManagementCopy.consentNotAccepted
        : error.userFacingMessage(
          action: String(localized: "activate this Circle", comment: "Action phrase when activating a Circle fails")
        )
    default:
      Self.activationLogger.error(
        "Circle activation failed: \(String(describing: underlying), privacy: .public)"
      )
      return error.userFacingMessage(
        action: String(localized: "activate this Circle", comment: "Action phrase when activating a Circle fails")
      )
    }
  }

  private static let activationLogger = Logger(subsystem: "blue.catbird", category: "CircleActivation")

  /// Adds multiple members to an existing Circle in a single batch (owner only).
  /// On an encrypted Circle, runs eligibility once for the selection, skips and
  /// returns messages for ineligible accounts, approves and settles all eligible
  /// accounts together, and refreshes owner state once.
  @discardableResult
  func addMembers(dids: [DID], includeMissedPosts: Bool = false) async throws -> [String] {
    lastIneligibleAddMessages = []
    guard canManageMembers else {
      let error = CircleError.notAuthorized
      state = .failed(message: error.userFacingMessage())
      throw error
    }

    var seen: Set<String> = []
    let uniqueDIDs = dids.filter { seen.insert($0.didString()).inserted }
    guard !uniqueDIDs.isEmpty else { return [] }

    guard members.count < 150 else {
      state = .failed(message: memberCapError.userFacingMessage())
      throw memberCapError
    }

    let (toAdd, skippedMessages) = try await resolveEligibleMembersForAdd(uniqueDIDs)
    lastIneligibleAddMessages = skippedMessages
    guard !toAdd.isEmpty else { return skippedMessages }

    let existingDIDStrings = Set(members.map { $0.didString() })
    let newMemberCount = toAdd.filter { !existingDIDStrings.contains($0.didString()) }.count
    guard members.count + newMemberCount <= 150 else {
      state = .failed(message: memberCapError.userFacingMessage())
      throw memberCapError
    }

    state = .submitting
    do {
      try await service.addMembers(
        circle: circle,
        dids: toAdd,
        includeMissedPosts: includeMissedPosts,
        verifiedEligible: circle.isEncrypted
      )
      for did in toAdd where !members.contains(where: { $0.didString() == did.didString() }) {
        members.append(did)
      }
      state = .complete
      await refreshOwnerState()
      return skippedMessages
    } catch {
      Self.activationLogger.error("Failed to add Circle member: \(error.localizedDescription, privacy: .public)")
      let cError = circleError(from: error)
      state = .failed(
        message: cError.userFacingMessage(
          action: String(localized: "add this member", comment: "Action phrase when adding a member to a Circle fails")
        )
      )
      await refreshOwnerState()
      await refreshPlaintextMembersAfterFailure()
      throw cError
    }
  }

  private var memberCapError: CircleError {
    CircleError.invalidParameter(
      String(
        localized: "Circle cannot exceed 150 unique members",
        comment: "Validation error when more than 150 members are added to a Circle."
      )
    )
  }

  private func resolveEligibleMembersForAdd(
    _ uniqueDIDs: [DID]
  ) async throws -> (toAdd: [DID], skippedMessages: [String]) {
    guard circle.isEncrypted else { return (uniqueDIDs, []) }
    let outcome = await checkEligibleMembers(uniqueDIDs, flow: .addMember)
    switch outcome.eligibility {
    case .checkFailed(let failure):
      let message = outcome.detail ?? CircleManagementCopy.eligibilityFailure(failure, flow: .addMember)
      state = .failed(message: message)
      throw CircleError.invalidParameter(message)
    case .checked(let eligible, let ineligible):
      let skippedMessages = ineligible.map { ineligibleMessage(for: $0.did) }
      if eligible.isEmpty, let first = skippedMessages.first {
        state = .failed(message: first)
      }
      return (eligible, skippedMessages)
    }
  }

  /// Removes a member from an existing Circle directly via PDS (owner only).
  func removeMember(did: DID) async throws {
    guard canManageMembers else {
      let error = CircleError.notAuthorized
      state = .failed(message: error.userFacingMessage())
      throw error
    }

    state = .submitting
    do {
      try await service.removeMember(circle: circle, did: did)
      members.removeAll(where: { $0.didString() == did.didString() })
      memberPermissions.removeAll(where: { $0.did == did })
      state = .complete
      await refreshOwnerState()
    } catch {
      Self.activationLogger.error("Failed to remove Circle member: \(error.localizedDescription, privacy: .public)")
      let cError = circleError(from: error)
      state = .failed(message: cError.userFacingMessage(
        action: String(localized: "remove this member", comment: "Action phrase when removing a member from a Circle fails")
      ))
      // The decision is stored; the row keeps its badge until it is through.
      await refreshOwnerState()
      await refreshPlaintextMembersAfterFailure()
      throw cError
    }
  }

  /// Deletes a Circle Space entirely on the owner's PDS (owner only).
  func deleteCircle() async throws {
    guard canManageMembers else {
      let error = CircleError.notAuthorized
      state = .failed(message: error.userFacingMessage())
      throw error
    }
    state = .submitting
    do {
      try await service.deleteSpace(space: circle.uri)
      state = .complete
      await CircleFeedCache.shared.purge(accountDID: userDID, space: circle.uri)
      await CircleMediaLoader.shared.purge(accountDID: userDID, space: circle.uri)
      await CircleNotificationCache.shared.purge(accountDID: userDID, space: circle.uri)
      NotificationCenter.default.post(
        name: .circleDeleted,
        object: nil,
        userInfo: [
          "accountDID": userDID,
          "spaceURI": circle.uri.uriString()
        ]
      )
    } catch {
      Self.activationLogger.error("Failed to delete Circle: \(error.localizedDescription, privacy: .public)")
      let cError = circleError(from: error)
      state = .failed(message: cError.userFacingMessage(
        action: String(localized: "delete this Circle", comment: "Action phrase when deleting a Circle fails")
      ))
      throw cError
    }
  }

  /// Updates private member mute preferences.
  func setMuted(_ muted: Bool) async throws {
    do {
      let updatedMuted = try await service.updatePreferences(space: circle.uri, muted: muted)
      self.circle = CircleSummary(
        uri: circle.uri,
        circleId: circle.circleId,
        name: circle.name,
        owner: circle.owner,
        memberCount: circle.memberCount,
        muted: updatedMuted
      )
      if updatedMuted {
        await CircleFeedCache.shared.purgeMutedSpaceFromUnified(accountDID: userDID, space: circle.uri)
        await CircleNotificationCache.shared.purgeMutedSpace(accountDID: userDID, space: circle.uri)
        NotificationCenter.default.post(
          name: .circleMuteStateChanged,
          object: nil,
          userInfo: [
            "accountDID": userDID,
            "spaceURI": circle.uri.uriString()
          ]
        )
      }
    } catch {
      Self.activationLogger.error("Failed to update Circle mute preference: \(error.localizedDescription, privacy: .public)")
      let cError = circleError(from: error)
      state = .failed(message: cError.userFacingMessage(
        action: String(localized: "update mute settings", comment: "Action phrase when updating Circle mute settings fails")
      ))
      throw cError
    }
  }
  // MARK: - Encrypted Circles

  /// Whether the active owner can rotate now: never while a removal is
  /// unresolved (its own rotation, then the ACL call, must finish first).
  var canRotateKeyNow: Bool {
    canManageMembers && !isCreating && circle.isEncrypted && verifiedRoster != nil
      && !hasPendingRemoval && state != .submitting
  }

  var hasPendingRemoval: Bool {
    verifiedRoster?.members.contains { !$0.approved && !$0.settled } ?? false
  }

  /// Whether a retry has something to do.
  var hasOpenChanges: Bool {
    !pendingRewraps.isEmpty || verifiedRoster?.members.contains { !$0.settled } ?? false
  }

  /// Whether an upgrade stopped midway and can be resumed.
  var hasIncompleteUpgrade: Bool { upgradeTarget != nil }

  var encryptionAvailable: Bool { encryptionAvailability?.isAvailable == true }

  /// Members the last upgrade dry run excluded.
  var upgradeIneligible: [(did: DID, reason: String)] {
    if case .checked(_, let ineligible) = upgradeEligibility { return ineligible }
    return []
  }

  /// Why the upgrade cannot be confirmed now, or nil when it can.
  var upgradeBlockedReason: String? {
    switch upgradeEligibility {
    case nil:
      return nil
    case .checkFailed(let failure):
      return upgradeEligibilityDetail ?? CircleManagementCopy.eligibilityFailure(failure, flow: .upgrade)
    case .checked(let eligible, _):
      return eligible.isEmpty && !members.isEmpty ? CircleManagementCopy.noMembersCanBeCarriedOver : nil
    }
  }

  var canConfirmUpgrade: Bool {
    encryptionAvailable && upgradeEligibility != nil && upgradeBlockedReason == nil
  }

  /// Badge copy for a member row, or nil when the member has nothing pending.
  func pendingBadge(for did: DID) -> String? {
    if let entry = verifiedRoster?.members.first(where: { $0.did == did.didString() }), !entry.settled {
      return entry.approved ? CircleManagementCopy.accessPending : CircleManagementCopy.removalPending
    }
    return pendingRewraps.first { $0.did == did.didString() }.map {
      CircleManagementCopy.pendingBadge(reason: $0.reason)
    }
  }

  func ineligibleMessage(for did: DID) -> String {
    CircleManagementCopy.ineligibleMember(handle: knownHandles[did.didString()] ?? did.didString())
  }

  /// Owner only: the member list with its history switch and the pending
  /// re-wrap list (encrypted), or an unfinished upgrade (plaintext).
  func loadEncryptionState() async {
    guard canManageMembers, !isCreating else { return }
    if circle.isEncrypted {
      if memberList == nil { await loadMemberList() }
      await refreshPendingRewraps()
      return
    }
    encryptionAvailability = await service.encryptionAvailability()
    if upgradeTarget == nil, encryptionAvailable, let target = try? await service.pendingUpgradeTarget(from: circle) {
      upgradeTarget = target
      state = .upgradeIncomplete(message: CircleManagementCopy.upgradeIncomplete)
    }
  }

  /// §7: stores the switch with the member list. Affects only future adds.
  func setHistoryForNewMembers(_ value: Bool) async {
    guard canManageMembers, !isCreating, !isWritingHistorySetting, verifiedRoster != nil else { return }
    isWritingHistorySetting = true
    defer { isWritingHistorySetting = false }
    let previous = historyForNewMembers
    historyForNewMembers = value
    do {
      try await service.setNewMembersSeeHistory(circle: circle, value)
    } catch {
      historyForNewMembers = previous
      Self.activationLogger.error("Failed to update Circle history setting: \(error.localizedDescription, privacy: .public)")
      state = .failed(message: circleError(from: error).userFacingMessage(
        action: String(localized: "update history settings", comment: "Action phrase when updating Circle history setting fails")
      ))
    }
  }

  /// §6 rule 7. A no-op while a removal is pending (the list is read again
  /// first).
  func rotateKeyNow() async {
    await refreshOwnerState()
    guard canRotateKeyNow else { return }
    state = .submitting
    do {
      try await service.rotateKey(circle: circle)
      state = .complete
    } catch {
      Self.activationLogger.error("Failed to rotate Circle key: \(error.localizedDescription, privacy: .public)")
      state = .failed(message: circleError(from: error).userFacingMessage(
        action: String(localized: "rotate this Circle's key", comment: "Action phrase when rotating a Circle encryption key fails")
      ))
    }
    await refreshOwnerState()
  }

  /// D15 "Retry now": completes pending removals/grants and re-wraps excluded members.
  func retryPendingNow() async {
    guard canManageMembers, circle.isEncrypted, state != .submitting else { return }
    state = .submitting
    do {
      try await service.retryPendingRewraps(circle: circle)
      state = .complete
    } catch {
      Self.activationLogger.error("Failed to retry pending Circle key rewraps: \(error.localizedDescription, privacy: .public)")
      state = .failed(message: circleError(from: error).userFacingMessage(
        action: String(localized: "complete pending key updates", comment: "Action phrase when retrying pending Circle key rewraps fails")
      ))
    }
    await refreshPendingRewraps()
    await loadMembers()
  }

  /// Rules 5–6 on management appear (owner, encrypted): once per view model,
  /// fire-and-forget; failures are logged by type name only.
  func reconcileOnAppear() {
    guard !didReconcile, canManageMembers, !isCreating, circle.isEncrypted else { return }
    didReconcile = true
    let service = service
    let circle = circle
    Task { [weak self] in
      // No encryption context yet (MLS client not up): skip silently.
      guard await service.encryptionContextAvailable() else { return }
      do {
        try await service.reconcileEpochs(circle: circle)
      } catch {
        Logger(subsystem: "blue.catbird", category: "CircleKeys")
          .info("Circles: reconcile on appear failed: \(String(describing: type(of: error)), privacy: .public)")
      }
      await self?.refreshOwnerState()
    }
  }

  private static let eligibilityLogger = Logger(subsystem: "blue.catbird", category: "CircleEligibility")

  /// Identifies a `DirectoryIncomplete` unavailability error surfaced from Rust
  /// FFI (`CircleCryptoError.unavailable`), used to show clearer sync guidance
  /// without altering `CircleEligibilityFailure`'s type-only classification.
  nonisolated static func isDirectoryIncompleteError(_ error: any Error) -> Bool {
    guard case CircleCryptoError.unavailable(let message) = error else { return false }
    let lower = message.lowercased()
    return lower.contains("directory") && lower.contains("incomplete")
  }

  /// Member check (nothing written). A failed check is `.checkFailed`, never
  /// "everyone ineligible". Every failure is logged: the UI copy is generic,
  /// so the log is the only place the underlying error survives.
  func eligibleMembers(_ dids: [DID], flow: CircleEligibilityFlow) async -> CircleUpgradeEligibility {
    await checkEligibleMembers(dids, flow: flow).eligibility
  }

  private func checkEligibleMembers(
    _ dids: [DID],
    flow: CircleEligibilityFlow
  ) async -> (eligibility: CircleUpgradeEligibility, detail: String?) {
    do {
      let result = try await service.eligibility(dids: dids)
      return (
        .checked(eligible: result.eligible, ineligible: result.ineligible.map { (did: $0.0, reason: $0.reason) }),
        nil
      )
    } catch {
      let failure = CircleEligibilityFailure(error)
      let directoryIncomplete = Self.isDirectoryIncompleteError(error)
      Self.eligibilityLogger.error(
        """
        Circles: member check failed flow=\(flow.rawValue, privacy: .public) \
        class=\(failure.rawValue, privacy: .public) \
        type=\(String(describing: type(of: error)), privacy: .public) \
        members=\(dids.count, privacy: .public) \
        directoryIncomplete=\(directoryIncomplete, privacy: .public) \
        error=\(String(describing: error), privacy: .private)
        """
      )
      let detail: String?
      if directoryIncomplete {
        detail = CircleManagementCopy.directoryIncompleteHint
      } else if let cryptoError = error as? CircleCryptoError,
        BackupDiagnosticErrorFormatter.unreadableSessionSummary(
          forLowercased: cryptoError.reason.lowercased()
        ) != nil
      {
        detail = CircleManagementCopy.archiveUnreadable
      } else if let cryptoError = error as? CircleCryptoError,
        ["labyrinth: not found: space", "labyrinth: not found: epoch"].contains(
          where: cryptoError.reason.lowercased().contains
        )
      {
        detail = CircleManagementCopy.mailboxMissing
      } else {
        detail = nil
      }
      return (.checkFailed(failure), detail)
    }
  }

  /// Computes the members an upgrade can carry over; the view shows
  /// `upgradeIneligible` / `upgradeBlockedReason` and asks the owner to confirm.
  func prepareUpgrade() async {
    if encryptionAvailability == nil { encryptionAvailability = await service.encryptionAvailability() }
    let outcome = await checkEligibleMembers(members, flow: .upgrade)
    upgradeEligibility = outcome.eligibility
    upgradeEligibilityDetail = outcome.detail
  }

  /// Create flow: whether the new Circle will be encrypted, and which picked
  /// members an encrypted create would leave out (shown before creating).
  func prepareCreate(
    memberDIDs: [DID],
    checkOwnerOnly: Bool = false,
    canCheckMembers: @MainActor () async -> Bool = { true }
  ) async {
    guard !Task.isCancelled, state != .submitting, !hasCreatedSpace else { return }
    createPreviewGeneration += 1
    let generation = createPreviewGeneration
    let availability = await service.encryptionAvailability()
    guard !Task.isCancelled, generation == createPreviewGeneration else { return }
    if case .failed(let message) = state,
      message == createEligibilityMessage || message == CircleManagementCopy.reviewExcludedMembers
        || message == CircleManagementCopy.encryptionCheckFailed
    {
      state = .idle
    }
    encryptionAvailability = availability
    createEncrypted = availability.isAvailable
    createEligibilityFailure = nil
    createEligibilityDetail = nil
    createIneligible = []
    needsCreatePermission = false
    guard availability.isAvailable, checkOwnerOnly || !memberDIDs.isEmpty else { return }
    let permitted = await canCheckMembers()
    guard !Task.isCancelled, generation == createPreviewGeneration else { return }
    guard permitted else {
      needsCreatePermission = true
      return
    }
    let outcome = await checkEligibleMembers(memberDIDs, flow: .create)
    guard !Task.isCancelled, generation == createPreviewGeneration else { return }
    switch outcome.eligibility {
    case .checked(_, let ineligible):
      createIneligible = ineligible
    case .checkFailed(let failure):
      createIneligible = []
      createEligibilityFailure = failure
      createEligibilityDetail = outcome.detail
    }
  }

  /// D17 upgrade (owner, plaintext Circle), resuming an unfinished one if any:
  /// `CircleService.upgradeToEncrypted` runs steps 1–4, then the new Space is
  /// activated (step 5; a failure there is the usual activation retry).
  func upgradeToEncrypted() async throws {
    guard canManageMembers, !isCreating else {
      let error = CircleError.notAuthorized
      state = .failed(message: error.userFacingMessage())
      throw error
    }
    guard state != .submitting else { return }
    if encryptionAvailability == nil { encryptionAvailability = await service.encryptionAvailability() }
    guard encryptionAvailable else {
      state = .failed(message: CircleManagementCopy.encryptionUnavailableHint)
      throw CircleError.invalidParameter(CircleManagementCopy.encryptionUnavailableHint)
    }
    // A resume grants the persisted v1 recipients; only a fresh upgrade needs
    // a (successful, non-empty) dry run.
    var eligible: [DID] = []
    if upgradeTarget == nil {
      if upgradeEligibility == nil { await prepareUpgrade() }
      if let blocked = upgradeBlockedReason {
        state = .failed(message: blocked)
        throw CircleError.invalidParameter(blocked)
      }
      if case .checked(let checked, _) = upgradeEligibility { eligible = checked }
    }

    state = .submitting
    let upgraded: CircleSummary
    do {
      upgraded = try await service.upgradeToEncrypted(from: circle, eligible: eligible, resuming: upgradeTarget)
    } catch let incomplete as CircleUpgradeIncompleteError {
      upgradeTarget = incomplete.target
      state = .upgradeIncomplete(message: CircleManagementCopy.upgradeIncomplete)
      throw incomplete.underlying
    } catch {
      Self.activationLogger.error("Failed to upgrade Circle to encrypted: \(error.localizedDescription, privacy: .public)")
      let cError = circleError(from: error)
      state = .failed(message: cError.userFacingMessage(
        action: String(localized: "upgrade this Circle", comment: "Action phrase when upgrading a Circle to encrypted fails")
      ))
      throw cError
    }
    upgradeTarget = nil
    upgradeEligibility = nil
    circle = upgraded
    members = []
    memberPermissions = []

    do {
      circle = try await service.activateCircle(space: upgraded.uri)
      authCoordinator.confirmGrant(for: userDID)
      state = .complete
    } catch {
      let cError = circleError(from: error)
      state = .activationFailed(message: activationFailureMessage(for: cError, underlying: error))
    }
    await loadMembers()
    await loadEncryptionState()
  }

  private func refreshOwnerState() async {
    guard circle.isEncrypted else { return }
    await loadMemberList()
    await refreshPendingRewraps()
  }

  private func refreshPlaintextMembersAfterFailure() async {
    guard !circle.isEncrypted, canManageMembers else { return }
    guard let listed = try? await service.listMembers(space: circle.uri) else { return }
    memberPermissions = listed
    members = listed.map(\.did)
  }

  private func refreshPendingRewraps() async {
    guard circle.isEncrypted, canManageMembers, !isCreating,
          let raw = try? await service.pendingRewraps(circle: circle)
    else { return }
    pendingRewraps = raw.filter { !$0.did.hasPrefix("__") }
  }
}
