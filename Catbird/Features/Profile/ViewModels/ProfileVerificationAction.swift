import Foundation
import Petrel

/// A snapshot of exactly what the verifier is asked to approve. A fresh
/// AppView response must still yield the same action at confirmation.
struct ProfileVerificationAction: Identifiable, Equatable, Sendable {
  let issuer: DID
  let subject: DID
  let handle: Handle
  let displayName: String
  let removals: [ATProtocolURI]

  var id: String { subject.didString() }
  var isRemoval: Bool { !removals.isEmpty }
  var canSubmit: Bool { isRemoval || !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  var title: String {
    isRemoval ? String(localized: "Remove Verification") : String(localized: "Verify Account")
  }
  var symbol: String { isRemoval ? "xmark.circle" : "checkmark.seal" }

  enum Failure: Error {
    case changed
    case invalidRecord
    case unconfirmed
  }

  @MainActor
  static func available(
    for profile: AppBskyActorDefs.ProfileViewDetailed,
    in appState: AppState
  ) -> Self? {
    guard SettingsAccountBoundary.isCurrent(appState.userDID),
          !appState.isTransitioningAccounts, appState.ageAccess.allows(.generalContent),
          appState.atProtoClient != nil, let viewer = appState.currentUserProfile else { return nil }
    return Self(
      account: appState.userDID, viewer: viewer.did, verification: viewer.verification,
      labels: viewer.labels, profile: profile
    )
  }

  init?(
    account: String,
    viewer: DID,
    verification: AppBskyActorDefs.VerificationState?,
    labels: [ComAtprotoLabelDefs.Label]?,
    profile: AppBskyActorDefs.ProfileViewDetailed
  ) {
    // A regular checkmark, a local badge or a hidden-badge preference does
    // not confer authority. An invalid trusted status can mean impersonation.
    guard account == viewer.didString(), viewer != profile.did,
          verification?.trustedVerifierStatus == "valid",
          Self.usable(labels), Self.usable(profile.labels),
          profile.verification?.trustedVerifierStatus != "invalid" else { return nil }
    let existing = profile.verification?.verifications ?? []
    if profile.verification?.verifiedStatus == "invalid", existing.contains(where: \.isValid) {
      return nil
    }

    // Include stale verifications after a handle or display-name change. Only
    // the issuer can remove them, and a second grant must not duplicate them.
    let mine = existing.filter { $0.issuer == viewer }
    guard mine.allSatisfy({ Self.ownedKey($0.uri, issuer: viewer) != nil }) else { return nil }
    self.issuer = viewer
    self.subject = profile.did
    self.handle = profile.handle
    self.displayName = profile.displayName ?? ""
    self.removals = Array(Set(mine.map(\.uri))).sorted { $0.uriString() < $1.uriString() }
  }

  private static func usable(_ labels: [ComAtprotoLabelDefs.Label]?) -> Bool {
    !(labels ?? []).contains { label in
      guard label.neg != true, label.exp.map({ $0.date > Date() }) ?? true else { return false }
      return ["impersonation", "!takedown", "suspended"].contains(label.val)
    }
  }

  private static func ownedKey(_ uri: ATProtocolURI, issuer: DID) -> RecordKey? {
    guard !uri.isSpace, uri.authority == issuer.didString(),
          uri.collectionNSID == AppBskyGraphVerification.typeNSID,
          let key = uri.recordKey, (try? TID(tidString: key)) != nil else { return nil }
    return uri.rkey
  }

  func validateFreshProfiles(_ profiles: [AppBskyActorDefs.ProfileViewDetailed]) throws {
    guard canSubmit, let viewer = profiles.first(where: { $0.did == issuer }),
          let target = profiles.first(where: { $0.did == subject }),
          let current = Self(
            account: issuer.didString(), viewer: viewer.did, verification: viewer.verification,
            labels: viewer.labels, profile: target
          ),
          current == self,
          current.displayName.utf8.elementsEqual(displayName.utf8) else { throw Failure.changed }
  }

  func grantRecord(at date: Date) throws -> AppBskyGraphVerification {
    guard !isRemoval, canSubmit else { throw Failure.changed }
    return AppBskyGraphVerification(
      subject: subject, handle: handle, displayName: displayName, createdAt: ATProtocolDate(date: date)
    )
  }

  func deletion(for uri: ATProtocolURI, record: ComAtprotoRepoGetRecord.Output) throws
    -> ComAtprotoRepoApplyWrites.Delete
  {
    guard removals.contains(uri), let key = Self.ownedKey(uri, issuer: issuer),
          record.uri == uri, record.cid != nil,
          record.value.decoded(AppBskyGraphVerification.self)?.subject == subject
    else { throw Failure.invalidRecord }
    return .init(collection: AppBskyGraphVerification.typeNSID, rkey: key)
  }

  /// Read the issuer's repository head before checking all records. The
  /// compare-and-swap prevents deleting a record replaced during the check.
  @MainActor
  func perform(in appState: AppState, revision: UInt64) async throws -> Bool {
    guard canSubmit, let client = appState.atProtoClient else { throw Failure.changed }
    try await checkSession(appState, client, revision)
    let (headStatus, head) = try await client.com.atproto.sync.getLatestCommit(input: .init(did: issuer))
    guard headStatus == 200, let head else { throw Failure.changed }

    let repo = ATIdentifier.did(issuer)
    let collection = AppBskyGraphVerification.typeNSID
    let deletes = try await checkedDeletions(client: client)
    let (profileStatus, result) = try await client.app.bsky.actor.getProfiles(
      input: .init(actors: [.did(issuer), .did(subject)])
    )
    guard profileStatus == 200, let result else { throw Failure.changed }
    try validateFreshProfiles(result.profiles)
    try await checkSession(appState, client, revision)
    let created: ATProtocolURI?
    if isRemoval {
      let (status, _) = try await client.com.atproto.repo.applyWrites(
        input: .init(repo: repo, validate: true, writes: deletes, swapCommit: head.cid)
      )
      guard status == 200 else { throw Failure.unconfirmed }
      created = nil
    } else {
      let grant = try grantRecord(at: Date())
      let (status, result) = try await client.com.atproto.repo.createRecord(
        input: .init(repo: repo, collection: collection, validate: true, record: .record(grant), swapCommit: head.cid)
      )
      guard status == 200, let result, Self.ownedKey(result.uri, issuer: issuer) != nil else {
        throw Failure.unconfirmed
      }
      created = result.uri
    }

    // A committed write can take a few seconds to reach the AppView. Never
    // repeat it when that read lags or fails.
    defer { appState.notifyProfileUpdated(subject.didString()) }
    return await waitForAppView(created: created, client: client, revision: revision)
  }

  private func checkedDeletions(client: ATProtoClient) async throws -> [ComAtprotoRepoApplyWrites.InputWritesUnion] {
    let repo = ATIdentifier.did(issuer)
    let collection = AppBskyGraphVerification.typeNSID
    var deletes: [ComAtprotoRepoApplyWrites.InputWritesUnion] = []
    for uri in removals {
      guard let key = Self.ownedKey(uri, issuer: issuer) else { throw Failure.invalidRecord }
      let (status, output) = try await client.com.atproto.repo.getRecord(
        input: .init(repo: repo, collection: collection, rkey: key)
      )
      guard status == 200, let output else { throw Failure.invalidRecord }
      deletes.append(.init(try deletion(for: uri, record: output)))
    }

    return deletes
  }

  @MainActor
  private func waitForAppView(created: ATProtocolURI?, client: ATProtoClient, revision: UInt64) async -> Bool {
    for attempt in 0..<5 {
      if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
      guard !Task.isCancelled, SettingsAccountBoundary.isCurrent(issuer.didString(), revision: revision) else {
        return false
      }
      guard let (status, profile) = try? await client.app.bsky.actor.getProfile(input: .init(actor: .did(subject))),
            status == 200, let profile, profile.did == subject else { continue }
      let records = profile.verification?.verifications ?? []
      if let created {
        if records.contains(where: { $0.issuer == issuer && $0.uri == created }) { return true }
      } else if !records.contains(where: { removals.contains($0.uri) }) {
        return true
      }
    }
    return false
  }

  @MainActor
  private func checkSession(_ appState: AppState, _ client: ATProtoClient, _ revision: UInt64) async throws {
    try Task.checkCancellation()
    guard try await client.getDid() == issuer.didString(),
          appState.userDID == issuer.didString(), appState.atProtoClient === client,
          !appState.isTransitioningAccounts, appState.ageAccess.allows(.generalContent),
          SettingsAccountBoundary.isCurrent(appState.userDID, revision: revision) else { throw Failure.changed }
    try Task.checkCancellation()
  }
}
