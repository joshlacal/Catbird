#if DEBUG
import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird

/// DEBUG-only encrypted-Circle machinery for `--e2e-fixture-account` runs
/// launched with `--e2e-encrypted-circles` (E2EE Circles Task 18 A).
///
/// It drives the real `CircleService`, `CircleKeyManager` and
/// `CirclePostOpener` over fakes so the encrypted-Circle UI states can be
/// reached without the FFI, a network or a Labyrinth enrollment:
/// - Close Friends (Alice owns it): Alice holds key v1; Bob has a pending
///   history re-wrap ("Key refresh pending" badge). One envelope opens, one
///   fails to open ("Couldn't verify this post's author").
/// - Book Club (Bob owns it): Alice holds no key, so its envelope waits for
///   Bob ("Waiting for @bob.test …") and the composer shows "Encryption keys
///   not available yet".
  ///
  /// `--e2e-circle-members <state>` puts Close Friends' member list in one of
  /// the states of `E2ECircleMemberState`.
enum E2EEncryptedCircleFixture {
  static var isEnabled: Bool {
    ProcessInfo.processInfo.arguments.contains("--e2e-encrypted-circles")
  }

  struct Machinery {
    let service: CircleService
    let opener: CirclePostOpener
    let seeded: Task<Void, Never>
  }

  static func make(accountDID: DID, transport: E2ECircleTransport) -> Machinery {
      let crypto = E2EFakeCircleCrypto(state: .launched)
    let store = CircleKeyStore(accountDID: accountDID.didString(), keychain: E2EInMemoryCircleKeychain())
    let keys = CircleKeyManager(crypto: crypto, store: store, transport: transport, ownerDID: accountDID)
    let service = CircleService(
      transport: transport, keyManager: keys, crypto: crypto, accountDID: accountDID, mailboxEnrolled: { true }
    )
    let opener = CirclePostOpener(
      crypto: crypto, keys: keys, epochs: E2EFakeAuthorEpochResolver(), accountDID: accountDID.didString()
    )
    let seeded = Task {
      guard accountDID.didString() == E2EConstants.aliceDIDString else { return }
        await transport.applyMemberState(.launched)
      let space = E2EConstants.closeFriendsURI.uriString()
      try? await store.store(
        spaceURI: space, keyVersion: 1, circleKey: Data(repeating: 0x41, count: 32),
        createdAt: Date(), reason: "created"
      )
      try? await store.setPendingRewrap(spaceURI: space, did: E2EConstants.bobDIDString, reason: "history rewrap")
    }
    return Machinery(service: service, opener: opener, seeded: seeded)
  }
}

/// In-memory `CircleKeychain`: nothing reaches the simulator's Keychain.
final class E2EInMemoryCircleKeychain: CircleKeychain, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String: [String: Data]] = [:]

  func read(service: String, account: String) throws -> Data? {
    lock.withLock { items[service]?[account] }
  }

  func write(service: String, account: String, data: Data, accessibility: String) throws {
    lock.withLock { items[service, default: [:]][account] = data }
  }

  func delete(service: String, account: String) throws {
    lock.withLock { _ = items[service]?.removeValue(forKey: account) }
  }

  func accounts(service: String) throws -> [String] {
    lock.withLock { items[service].map { Array($0.keys) } ?? [] }
  }
}

  /// What the fixture's member list of Close Friends looks like.
  enum E2ECircleMemberState: String {
    case settled
    /// The server also lists an account Alice never added.
    case notAdded = "not-added"
    /// The server lists someone Alice removed.
    case relisted
    /// The server no longer lists Bob.
    case missing
    /// A key version no device recorded.
    case rekey
    case unverifiable
    /// Confirmation after a restore, and with only the server's list left.
    case confirmRestored = "confirm-restored"
    case confirmNoList = "confirm-no-list"

    static var launched: E2ECircleMemberState {
      let arguments = ProcessInfo.processInfo.arguments
      guard let flag = arguments.firstIndex(of: "--e2e-circle-members"), arguments.indices.contains(flag + 1) else {
        return .settled
      }
      return E2ECircleMemberState(rawValue: arguments[flag + 1]) ?? .settled
    }

    /// Members besides Bob the server lists.
    var extraServerMembers: [DID] {
      switch self {
      case .notAdded, .relisted, .confirmRestored, .confirmNoList: return [E2EConstants.carolDID]
      case .settled, .missing, .rekey, .unverifiable: return []
      }
    }
  }

  /// Opens every envelope to a fixed payload except the "unverifiable" one,
  /// which fails as an author-signature mismatch would. Member changes work on an
  /// in-memory list; sealing and key opening are refused.
  actor E2EFakeCircleCrypto: CircleOwnerCrypto {
  struct Refused: Error {}

    private var lists: [String: CircleRosterModel]
    private let isUnreadable: Bool

    init(state: E2ECircleMemberState) {
      let circleID = E2EConstants.closeFriendsCircleId.description
      var list = CircleRosterModel(circleID: circleID, members: [E2EConstants.bobDIDString], currentKeyVersion: 1)
      switch state {
      case .settled, .notAdded, .missing, .unverifiable: break
      case .relisted: list.decide(E2EConstants.carolDIDString, approved: false, historyFrom: 1, settled: true)
      case .rekey: list.asksToReplaceUnrecordedKey = true
      case .confirmRestored: list.confirmation = .restored
      case .confirmNoList: list = CircleRosterModel(circleID: circleID)
      }
      lists = [circleID: list]
      isUnreadable = state == .unverifiable
    }

    private func changing<T>(_ circleID: String, _ change: (inout CircleRosterModel) throws -> T) throws -> T {
      if isUnreadable { throw CircleCryptoError.unavailable("fixture") }
      var list = lists[circleID] ?? CircleRosterModel(circleID: circleID)
      let result = try change(&list)
      lists[circleID] = list
      return result
    }

    func circleRoster(
      circleID: String, serverMemberDIDs: [String], serverHighestKeyVersion: UInt64
    ) async throws -> CircleRoster {
      try changing(circleID) { $0.roster(serverMembers: serverMemberDIDs, serverHighest: serverHighestKeyVersion) }
    }

    func cachedCircleMembers(circleID: String) async throws -> [CircleRosterMember]? { lists[circleID]?.members }

    func circleIDsWithRoster() async throws -> [String] { lists.keys.sorted() }

    func confirmCircleRoster(_ request: CircleRosterConfirmRequest) async throws -> [CircleRosterMember] {
      try changing(request.circleId) {
        $0.confirm(request)
        return $0.members
      }
    }

    func approveCircleMember(circleID: String, did: String, includeMissedPosts: Bool) async throws -> CircleApproval {
      try changing(circleID) { try $0.approve(did, includeMissedPosts: includeMissedPosts) }
    }

    func removeCircleMember(circleID: String, did: String) async throws -> [CircleRosterMember] {
      try changing(circleID) {
        try $0.remove(did)
        return $0.members
      }
    }

    func settleCircleMember(circleID: String, did: String, seq: UInt64) async throws {
      try changing(circleID) { $0.settle(did, seq: seq) }
    }

    func setCircleHistoryPolicy(circleID: String, newMembersSeeHistory: Bool) async throws {
      try changing(circleID) { $0.newMembersSeeHistory = newMembersSeeHistory }
    }

    func replaceCircleKey(circleID: String, serverHighestKeyVersion: UInt64) async throws {
      try changing(circleID) { try $0.replaceKey(serverHighest: serverHighestKeyVersion) }
    }

    func recordCircleKeyVersion(circleID: String, recordJSON: String) async throws {
      try changing(circleID) { try $0.record(recordJSON: recordJSON) }
    }

    func checkCircleKeyRecipient(did: String) async throws -> CircleRecipientCheck {
      CircleRecipientCheck(canReceiveKey: true, reason: nil)
    }

    func generateCircleKey() async throws -> Data { Data(repeating: 0x41, count: 32) }

  func wrapCircleKey(
      circleID: String, keyVersion: UInt64?, spaceURI: String, reason: String,
      serverMemberDIDs: [String], serverHighestKeyVersion: UInt64, circleKey: Data, createdAt: Date
    ) async throws -> CircleKeyWrapOutcome {
      let plan = try changing(circleID) {
        try $0.wrap(version: keyVersion, serverMembers: serverMemberDIDs, serverHighest: serverHighestKeyVersion)
      }
      return CircleKeyWrapOutcome(
        recordJSON: "{\"$type\":\"blue.catbird.circle.key\",\"keyVersion\":\(plan.version)}",
        rkey: CircleKeyManager.rkey(for: plan.version), keyVersion: plan.version, createsVersion: plan.creates,
        recipients: plan.recipients, excluded: [])
    }

  func openCircleKey(recordJSON: String, spaceURI: String, ownerDID: String) async throws -> OpenedCircleKey? { nil }

  func sealPost(
    circleID: String, keyVersion: UInt64, circleKey: Data, postURI: String, authorDID: String,
    createdAt: Date, payloadJSON: String, replyJSON: String?, attachmentsJSON: [String]
  ) async throws -> String { throw Refused() }

  func openPost(
    recordJSON: String, postURI: String, authorDID: String, circleKey: Data, authorEpochJSON: String
  ) async throws -> String {
    guard postURI != E2EConstants.encryptedUnverifiablePostURI.uriString() else {
      throw CircleCryptoError.notOpenable("fixture signature mismatch")
    }
    let createdAt = ATProtocolDate(date: Date().addingTimeInterval(-180)).iso8601String
    return "{\"created_at\":\"\(createdAt)\",\"media\":[],\"post\":{\"$type\":\"app.bsky.feed.post\","
      + "\"createdAt\":\"\(createdAt)\",\"langs\":[\"en\"],\"text\":\"\(E2EConstants.encryptedReadableText)\"}}"
  }

  nonisolated func postKey(circleKey: Data, circleID: String, postURI: String) throws -> Data {
    Data(repeating: 0, count: 32)
  }
}

/// Answers any author-epoch lookup with an epoch-0 mailboxKeys record.
struct E2EFakeAuthorEpochResolver: AuthorEpochResolver {
  func epochJSON(did: DID, epochHead: Data) async throws -> String {
    "{\"current\":{\"epochNumber\":0,\"epochHead\":{\"$bytes\":\"\(epochHead.base64EncodedString())\"}}}"
  }
}
#endif
