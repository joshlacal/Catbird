import Foundation
import Testing
@testable import Catbird

@Suite("Account deletion provider handoff")
struct AccountDeletionFlowTests {
  private let did = "did:plc:local-deletion-fixture"
  private let revision: UInt64 = 42
  private let providerPage = URL(string: "https://provider.example")!

  private func makeFlow(handle: String? = "fixture.example") -> AccountDeletionFlow {
    var flow = AccountDeletionFlow(target: AccountDeletionTarget(did: did, handle: handle, accountRevision: revision))
    flow.resolveDestination(.init(url: providerPage, kind: .providerWebsite), currentDID: did, currentRevision: revision)
    return flow
  }

  private func openingAttempt(for flow: inout AccountDeletionFlow) throws -> AccountDeletionFlow.OpeningAttempt {
    let pending = flow.prepareToOpen(currentDID: did, currentRevision: revision)
    return try #require(pending)
  }

  private struct FakeURLOpener {
    private(set) var urls: [URL] = []

    mutating func open(_ attempt: AccountDeletionFlow.OpeningAttempt?) {
      if let attempt { urls.append(attempt.url) }
    }
  }

  @Test("Review and cancellation do not dispatch a URL")
  func reviewAndCancellation() {
    var flow = makeFlow()
    var opener = FakeURLOpener()
    #expect(flow.phase == .ready)
    #expect(opener.urls.isEmpty)
    flow.cancel()
    opener.open(flow.prepareToOpen(currentDID: did, currentRevision: revision))
    #expect(opener.urls.isEmpty)
    #expect(flow.phase == .cancelled)
  }

  @Test("Opens only the resolved provider page, without account data",
        arguments: ["fixture.bsky.social", "fixture.custom.example", "bsky.social.evil.example", "https://evil.example/?token=fixture"])
  func resolvedDestination(handle: String) throws {
    var flow = makeFlow(handle: handle)
    var opener = FakeURLOpener()
    let attempt = try openingAttempt(for: &flow)
    opener.open(attempt)
    #expect(opener.urls == [providerPage])
    #expect(attempt.url.query == nil)
    #expect(attempt.url.fragment == nil)
    #expect(attempt.url.user == nil)
    #expect(attempt.url.password == nil)
    #expect(!attempt.url.absoluteString.contains(did))
  }

  @Test("Destination with valid login_hint is accepted and scoped")
  func destinationWithLoginHint() throws {
    var flow = AccountDeletionFlow(target: AccountDeletionTarget(did: did, handle: "fixture.handle", accountRevision: revision))
    let destinationURL = URL(string: "https://bsky.social/account?login_hint=fixture.handle")!
    flow.resolveDestination(.init(url: destinationURL, kind: .accountSettings), currentDID: did, currentRevision: revision)
    #expect(flow.canOpen)
    #expect(flow.destination?.url == destinationURL)
  }

  @Test("Nothing opens until the provider page is known")
  func waitsForDestination() {
    var flow = AccountDeletionFlow(target: AccountDeletionTarget(did: did, handle: "fixture.example", accountRevision: revision))
    #expect(flow.isResolvingDestination)
    #expect(!flow.canOpen)
    #expect(flow.prepareToOpen(currentDID: did, currentRevision: revision) == nil)
    #expect(flow.phase == .ready)
  }

  @Test("Only plain HTTPS provider pages are accepted",
        arguments: ["http://provider.example/account", "https://user:pass@provider.example/account",
                    "https://provider.example?did=fixture", "https://provider.example#x", "catbird://account",
                    "https://provider.example?token=secret", "https://provider.example?login_hint=alice&token=secret"])
  func rejectsUnsafeDestination(address: String) throws {
    var flow = AccountDeletionFlow(target: AccountDeletionTarget(did: did, handle: nil, accountRevision: revision))
    flow.resolveDestination(.init(url: try #require(URL(string: address)), kind: .providerWebsite), currentDID: did, currentRevision: revision)
    #expect(flow.destination == nil)
    #expect(!flow.canOpen)
  }

  @Test("Repeated taps dispatch only one opening attempt")
  func repeatedTaps() throws {
    var flow = makeFlow()
    var opener = FakeURLOpener()
    opener.open(try openingAttempt(for: &flow))
    opener.open(flow.prepareToOpen(currentDID: did, currentRevision: revision))
    #expect(opener.urls.count == 1)
    #expect(!flow.canOpen)
  }

  @Test("OS URL acceptance records only that the link opened")
  func acceptedLink() throws {
    var flow = makeFlow()
    let attempt = try openingAttempt(for: &flow)
    flow.finishOpening(attempt.id, accepted: true, currentDID: did, currentRevision: revision)
    #expect(flow.phase == .opened)
    #expect(flow.target.did == did)
    #expect(flow.canOpen)
  }

  @Test("Failed opening permits retry and ignores a stale completion")
  func retryAfterFailure() throws {
    var flow = makeFlow()
    let first = try openingAttempt(for: &flow)
    flow.finishOpening(first.id, accepted: false, currentDID: did, currentRevision: revision)
    #expect(flow.phase == .failed)
    let retry = try openingAttempt(for: &flow)
    flow.finishOpening(first.id, accepted: true, currentDID: did, currentRevision: revision)
    #expect(flow.phase == .opening(retry.id))
    flow.finishOpening(retry.id, accepted: true, currentDID: did, currentRevision: revision)
    #expect(flow.phase == .opened)
  }

  @Test("Cancel ignores an in-flight opening completion")
  func cancelDuringOpening() throws {
    var flow = makeFlow()
    let attempt = try openingAttempt(for: &flow)
    flow.cancel()
    flow.finishOpening(attempt.id, accepted: true, currentDID: did, currentRevision: revision)
    #expect(flow.phase == .cancelled)
    #expect(!flow.canOpen)
  }

  @Test("An account switch before opening prevents dispatch, even after switching back")
  func switchBeforeOpening() {
    var flow = makeFlow()
    var opener = FakeURLOpener()
    opener.open(flow.prepareToOpen(currentDID: "did:plc:other-local-fixture", currentRevision: revision))
    opener.open(flow.prepareToOpen(currentDID: did, currentRevision: revision))
    #expect(opener.urls.isEmpty)
    #expect(flow.phase == .accountChanged)
  }

  @Test("A sign-out during opening cannot record successful handoff")
  func signOutDuringOpening() throws {
    var flow = makeFlow()
    let attempt = try openingAttempt(for: &flow)
    flow.finishOpening(attempt.id, accepted: true, currentDID: "", currentRevision: revision)
    #expect(flow.phase == .accountChanged)
    #expect(!flow.canOpen)
  }

  @Test("Account change invalidates the sheet before any callback")
  func observedAccountChange() throws {
    var flow = makeFlow()
    let attempt = try openingAttempt(for: &flow)
    flow.accountDidChange(to: "did:plc:other-local-fixture", revision: revision)
    flow.finishOpening(attempt.id, accepted: true, currentDID: did, currentRevision: revision)
    #expect(flow.phase == .accountChanged)
  }

  @Test("A missing account cannot start a handoff")
  func missingAccount() {
    var flow = AccountDeletionFlow(target: AccountDeletionTarget(did: "", handle: nil, accountRevision: revision))
    let pending = flow.prepareToOpen(currentDID: "", currentRevision: revision)
    #expect(pending == nil)
    #expect(!flow.canOpen)
  }

  @Test("Unavailable discovery ends loading without a fallback URL")
  func unavailableDestination() {
    var flow = AccountDeletionFlow(target: .init(did: did, handle: nil, accountRevision: revision))
    flow.resolveDestination(nil, currentDID: did, currentRevision: revision)
    #expect(flow.phase == .unavailable)
    #expect(!flow.isResolvingDestination)
    #expect(!flow.canOpen)
  }

  @Test("Cancelled discovery cannot attach a provider URL")
  func lateResolutionAfterCancel() {
    var flow = AccountDeletionFlow(target: .init(did: did, handle: nil, accountRevision: revision))
    flow.cancel()
    flow.resolveDestination(.init(url: providerPage, kind: .providerWebsite), currentDID: did, currentRevision: revision)
    #expect(flow.destination == nil)
    #expect(flow.phase == .cancelled)
  }

  @Test("A same-DID return in a newer account context invalidates discovery")
  func staleResolutionAfterReturningToAccount() {
    var flow = AccountDeletionFlow(target: .init(did: did, handle: nil, accountRevision: revision))
    flow.resolveDestination(.init(url: providerPage, kind: .providerWebsite), currentDID: did, currentRevision: revision + 2)
    #expect(flow.destination == nil)
    #expect(flow.phase == .accountChanged)
    #expect(!flow.isResolvingDestination)
    #expect(flow.prepareToOpen(currentDID: did, currentRevision: revision + 2) == nil)
  }

  @Test("Changed account discovery stays invalid after returning to the original DID")
  func lateResolutionAfterSwitch() {
    var flow = AccountDeletionFlow(target: .init(did: did, handle: nil, accountRevision: revision))
    flow.accountDidChange(to: "did:plc:other-fixture", revision: revision + 1)
    flow.resolveDestination(.init(url: providerPage, kind: .providerWebsite), currentDID: did, currentRevision: revision + 2)
    #expect(flow.destination == nil)
    #expect(flow.phase == .accountChanged)
  }

  @Test("A newer account revision cannot accept an opening callback")
  func staleOpeningRevision() throws {
    var flow = makeFlow()
    let attempt = try openingAttempt(for: &flow)
    flow.finishOpening(attempt.id, accepted: true, currentDID: did, currentRevision: revision + 2)
    #expect(flow.phase == .accountChanged)
    #expect(flow.destination == nil)
  }
}

@Suite("Account management page discovery")
struct AccountManagementPageResolverTests {
  private struct FetchFailure: Error {}

  private func resolver(
    _ body: String?,
    issuerBody: String? = #"{"issuer":"https://bsky.social"}"#,
    probeResponse: Bool? = nil,
    recordInto log: FetchLog? = nil,
    recordProbeInto probeLog: ProbeLog? = nil
  ) -> AccountManagementPageResolver {
    AccountManagementPageResolver(
      fetch: { url in
        await log?.record(url)
        let response = url.path == "/.well-known/oauth-authorization-server" ? issuerBody : body
        guard let response else { throw FetchFailure() }
        return Data(response.utf8)
      },
      probe: { request in
        await probeLog?.record(request)
        if let probeResponse {
          return probeResponse
        }
        guard request.value(forHTTPHeaderField: "Sec-Fetch-Mode") == "navigate",
              request.value(forHTTPHeaderField: "Sec-Fetch-Dest") == "document" else {
          return false
        }
        if let url = request.url {
          if AccountManagementPageResolver.isKnownBlueskyOrigin(url) || AccountManagementPageResolver.isKnownSwanOrigin(url) {
            return true
          }
        }
        return false
      }
    )
  }

  private actor FetchLog {
    private(set) var urls: [URL] = []
    func record(_ url: URL) { urls.append(url) }
  }

  private actor ProbeLog {
    private(set) var requests: [URLRequest] = []
    func record(_ request: URLRequest) { requests.append(request) }
  }

  @Test("A separate known issuer is bound to the PDS and identifies itself")
  func discoversSeparateIssuer() async throws {
    let log = FetchLog()
    let result = await resolver(#"{"resource":"https://morel.us-east.host.bsky.network","authorization_servers":["https://bsky.social"]}"#, recordInto: log)
      .destination(forPDS: URL(string: "https://morel.us-east.host.bsky.network"), accountHandle: "alice.bsky.social")
    let destination = try #require(result)
    #expect(destination.url.absoluteString == "https://bsky.social/account?login_hint=alice.bsky.social")
    #expect(destination.kind == .accountSettings)
    #expect(await log.urls.map(\.absoluteString) == [
      "https://morel.us-east.host.bsky.network/.well-known/oauth-protected-resource",
      "https://bsky.social/.well-known/oauth-authorization-server"
    ])
  }

  @Test("The known Bluesky PDS has an explicit account-page convention with login_hint")
  func knownProvider() async throws {
    let log = FetchLog()
    let result = await resolver(nil, recordInto: log)
      .destination(forPDS: URL(string: "https://bsky.social:443/"), userDID: "did:plc:fixture-user")
    let destination = try #require(result)
    #expect(destination.url.absoluteString == "https://bsky.social/account?login_hint=did%3Aplc%3Afixture-user")
    #expect(destination.kind == .accountSettings)
    #expect(await log.urls.isEmpty)
  }

  @Test("A self-hosted reference PDS with /account support resolves with login_hint and navigation headers")
  func selfHostedProviderWithAccount() async throws {
    let probeLog = ProbeLog()
    let result = await resolver(
      #"{"resource":"https://pds.example:8443","authorization_servers":["https://pds.example:8443/"]}"#,
      probeResponse: true,
      recordProbeInto: probeLog
    ).destination(
      forPDS: URL(string: "https://pds.example:8443"),
      accountHandle: "bob.example"
    )
    let destination = try #require(result)
    #expect(destination.url.absoluteString == "https://pds.example:8443/account?login_hint=bob.example")
    #expect(destination.kind == .accountSettings)
    let probedRequests = await probeLog.requests
    #expect(probedRequests.count == 1)
    let request = try #require(probedRequests.first)
    #expect(request.value(forHTTPHeaderField: "Sec-Fetch-Mode") == "navigate")
    #expect(request.value(forHTTPHeaderField: "Sec-Fetch-Dest") == "document")
  }

  @Test("A self-hosted provider without /account support falls back to website root")
  func selfHostedProviderFallback() async throws {
    let result = await resolver(
      #"{"resource":"https://pds.example:8443","authorization_servers":["https://pds.example:8443/"]}"#,
      probeResponse: false
    ).destination(forPDS: URL(string: "https://pds.example:8443"))
    let destination = try #require(result)
    #expect(destination.url.absoluteString == "https://pds.example:8443")
    #expect(destination.kind == .providerWebsite)
  }

  @Test("Swan provider resolves /account with login_hint when probed")
  func swanProvider() async throws {
    let probeLog = ProbeLog()
    let result = await resolver(
      #"{"resource":"https://pds.swan.place","authorization_servers":["https://swan.place"]}"#,
      issuerBody: #"{"issuer":"https://swan.place"}"#,
      probeResponse: true,
      recordProbeInto: probeLog
    ).destination(
      forPDS: URL(string: "https://pds.swan.place"),
      userDID: "did:plc:swan-user"
    )
    let destination = try #require(result)
    #expect(destination.url.absoluteString == "https://swan.place/account?login_hint=did%3Aplc%3Aswan-user")
    #expect(destination.kind == .accountSettings)
  }

  @Test("An unknown separate issuer does not become an invented management page")
  func unknownIssuer() async throws {
    let log = FetchLog()
    let result = await resolver(#"{"resource":"https://pds.example","authorization_servers":["https://entryway.example"]}"#, recordInto: log)
      .destination(forPDS: URL(string: "https://pds.example"))
    let destination = try #require(result)
    #expect(destination.url.absoluteString == "https://pds.example")
    #expect(destination.kind == .providerWebsite)
    #expect(await log.urls.map(\.host) == ["pds.example"])
  }

  @Test("Unusable or mismatched resource metadata preserves only the PDS website",
        arguments: [nil, "not json", #"{}"#,
                    #"{"resource":"https://other.example","authorization_servers":["https://bsky.social"]}"#,
                    #"{"resource":"https://pds.example","authorization_servers":[]}"#,
                    #"{"resource":"https://pds.example","authorization_servers":["https://bsky.social","https://other.example"]}"#,
                    #"{"resource":"https://pds.example","authorization_servers":["http://bsky.social"]}"#,
                    #"{"resource":"https://pds.example","authorization_servers":["https://bsky.social/oauth"]}"#,
                    #"{"resource":"https://pds.example","authorization_servers":["https://bsky.social?x=1"]}"#,
                    #"{"resource":"https://pds.example","authorization_servers":["https://user@bsky.social"]}"#,
                    #"{"resource":"https://pds.example","authorization_servers":["https://bsky.social.evil.example"]}"#,
                    #"{"resource":"https://pds.example","authorization_servers":["https://bsky.social:8443"]}"#] as [String?])
  func fallsBackToWebsite(body: String?) async throws {
    let result = await resolver(body).destination(forPDS: URL(string: "https://pds.example"))
    let destination = try #require(result)
    #expect(destination.url.absoluteString == "https://pds.example")
    #expect(destination.kind == .providerWebsite)
  }

  @Test("A separate known issuer must match its own metadata",
        arguments: [nil, "not json", #"{}"#, #"{"issuer":"https://other.example"}"#,
                    #"{"issuer":"https://bsky.social/account"}"#, #"{"issuer":"https://bsky.social?x=1"}"#] as [String?])
  func rejectsMismatchedIssuer(issuerBody: String?) async throws {
    let result = await resolver(#"{"resource":"https://pds.example","authorization_servers":["https://bsky.social"]}"#, issuerBody: issuerBody)
      .destination(forPDS: URL(string: "https://pds.example"))
    let destination = try #require(result)
    #expect(destination.url.absoluteString == "https://pds.example")
    #expect(destination.kind == .providerWebsite)
  }

  @Test("Missing or unsafe PDS information is unavailable with no network or Bluesky fallback",
        arguments: [nil, "http://pds.example", "https://user:pass@pds.example",
                    "https://pds.example?token=fixture", "https://pds.example#fixture",
                    "https://pds.example/xrpc/x", "https://pds.example:70000"] as [String?])
  func unavailablePDS(pds: String?) async {
    let log = FetchLog()
    let destination = await resolver(nil, recordInto: log)
      .destination(forPDS: pds.flatMap(URL.init(string:)))
    #expect(destination == nil)
    #expect(await log.urls.isEmpty)
  }

  @Test("The confirmed Bluesky issuer hands app passwords and reset to their own pages without identifiers")
  func blueskyCredentialActions() async throws {
    let provider = resolver(
      #"{"resource":"https://pds.example","authorization_servers":["https://bsky.social"]}"#
    )
    let pds = URL(string: "https://pds.example")
    let appPasswords = await provider.destination(
      forPDS: pds, accountHandle: "alice.example", userDID: "did:plc:alice", action: .appPasswords
    )
    #expect(appPasswords?.kind == .blueskyAppPasswords)
    #expect(appPasswords?.url.absoluteString == "https://bsky.app/settings/app-passwords")
    let reset = await provider.destination(
      forPDS: pds, accountHandle: "alice.example", userDID: "did:plc:alice", action: .recovery
    )
    #expect(reset?.kind == .passwordReset)
    #expect(reset?.url.absoluteString == "https://bsky.social/account/reset-password")
    let email = await provider.destination(forPDS: pds, accountHandle: "alice.example", action: .email)
    #expect(email?.kind == .accountSettings)
    #expect(email?.url.absoluteString == "https://bsky.social/account?login_hint=alice.example")
  }

  @Test("Self-hosted sign-in controls stay on that provider")
  func selfHostedAccountManagement() async {
    let provider = resolver(
      #"{"resource":"https://pds.example","authorization_servers":["https://pds.example"]}"#,
      probeResponse: true
    )
    let actions: [AccountManagementPageResolver.Action] = [.appPasswords, .email, .recovery]
    for action in actions {
      let destination = await provider.destination(
        forPDS: URL(string: "https://pds.example"), accountHandle: "alice.example", action: action
      )
      #expect(destination?.kind == .accountSettings)
      #expect(destination?.url.absoluteString == "https://pds.example/account?login_hint=alice.example")
    }
  }

  @Test("Mismatched issuer metadata never redirects to another site's password manager")
  func refusedBlueskyIssuer() async {
    let provider = resolver(
      #"{"resource":"https://pds.example","authorization_servers":["https://bsky.social"]}"#,
      issuerBody: #"{"issuer":"https://other.example"}"#
    )
    let destination = await provider.destination(
      forPDS: URL(string: "https://pds.example"), accountHandle: "alice.example", action: .appPasswords
    )
    #expect(destination?.kind == .providerWebsite)
    #expect(destination?.url.absoluteString == "https://pds.example")
  }

  @Test("Changing the active account invalidates the pending app-password handoff")
  func appPasswordHandoffRequiresCurrentAccount() async {
    let target = AccountDeletionTarget(
      did: "did:plc:alice", handle: "alice.example", accountRevision: 1,
      purpose: .manageAccount, managementAction: .appPasswords
    )
    var flow = AccountDeletionFlow(target: target)
    let destination = await resolver(nil).destination(
      forPDS: URL(string: "https://bsky.social"), action: target.managementAction
    )
    flow.resolveDestination(destination, currentDID: target.did, currentRevision: target.accountRevision)
    #expect(flow.canOpen)
    let attempt = flow.prepareToOpen(currentDID: target.did, currentRevision: 2)
    #expect(attempt == nil)
    #expect(flow.phase == .accountChanged)
  }

  @Test("Display host omits the default port")
  func displayHost() {
    #expect(AccountManagementPageResolver.displayHost(of: URL(string: "https://bsky.social/account")!) == "bsky.social")
    #expect(AccountManagementPageResolver.displayHost(of: URL(string: "https://pds.example:8443")!) == "pds.example:8443")
  }
}

@Suite("Account deletion confirmation code validation")
struct AccountDeletionConfirmationCodeTests {
  @Test("Normalization removes internal and outer spaces and dashes and canonicalizes valid Bluesky codes")
  func normalizesSpacesAndDashes() throws {
    let inputs = [
      "AB123-CD456",
      "  AB123-CD456  ",
      "AB123 - CD456",
      "AB123 CD456",
      "AB123\t\nCD456",
      "AB123CD456",
      "--AB123--CD456--",
      "AB123\u{2013}CD456",
      "AB123\u{2014}CD456",
    ]
    for raw in inputs {
      #expect(AccountDeletionConfirmationCode.isValid(raw), "Expected '\(raw)' to be valid")
      #expect(AccountDeletionConfirmationCode.strippedAlphanumerics(raw) == "AB123CD456")
      #expect(AccountDeletionConfirmationCode.normalize(raw) == "AB123-CD456")
      #expect(try AccountDeletionConfirmationCode.validated(raw) == "AB123-CD456")
    }
  }

  @Test("Malformed confirmation codes are rejected before submission",
        arguments: ["", "   ", "\n\t", "---", "12345", "AB123-CD45", "AB123-CD4567", "AB123-CD45!", "not a valid code", "AB123_CD456"])
  func rejectsMalformedCodes(raw: String) {
    #expect(!AccountDeletionConfirmationCode.isValid(raw))
    #expect(throws: PDSDirectDeletionError.self) {
      _ = try AccountDeletionConfirmationCode.validated(raw)
    }
  }
}

@Suite("Hosted account deletion sequence")
@MainActor
struct HostedAccountDeletionSequenceTests {
  @Test("Authentication failure cannot mint capabilities or erase encrypted or local data")
  func authenticationFailureStopsErasure() async {
    var events: [String] = []
    let expected = PDSDirectDeletionError.invalidCredentials(
      statusCode: 401,
      errorCode: "AuthenticationRequired",
      message: nil
    )

    do {
      try await HostedAccountDeletionSequence.run(
        password: "wrong-password",
        confirmationToken: "AB123-CD456",
        authenticateHostedAccount: {
          events.append("authenticate")
          throw expected
        },
        prepareRemoteErasure: {
          events.append("prepare-remote")
          return "cap-1"
        },
        deleteHostedAccount: { (_: String, _: String) in
          events.append("delete-account")
        },
        eraseRemoteEncryptedData: { _ in
          events.append("erase-remote")
        },
        eraseRemainingLocalData: {
          events.append("erase-local")
        }
      )
      Issue.record("Expected authentication to fail")
    } catch {
      #expect(error as? PDSDirectDeletionError == expected)
    }

    #expect(events == ["authenticate"])
  }

  @Test("Rejected email code revokes unused capability, preserves remote backups and local state, and replacement-code retry completes")
  func replacementCodeRetry() async throws {
    var events: [String] = []

    do {
      try await HostedAccountDeletionSequence.run(
        password: "password",
        confirmationToken: " BAD12 - CD345 ",
        authenticateHostedAccount: {
          events.append("authenticate")
          return "jwt"
        },
        prepareRemoteErasure: {
          events.append("prepare-remote")
          return "cap-1"
        },
        revokeRemoteErasure: { cap in
          events.append("revoke-\(cap)")
        },
        deleteHostedAccount: { _, token in
          events.append("delete-\(token)")
          throw PDSDirectDeletionError.invalidToken(message: "invalid")
        },
        persistPendingErasure: { cap in
          events.append("persist-\(cap)")
        },
        eraseRemoteEncryptedData: { cap in
          events.append("erase-remote-\(cap)")
        },
        clearPendingErasure: { cap in
          events.append("clear-\(cap)")
        },
        eraseRemainingLocalData: {
          events.append("erase-local")
        }
      )
      Issue.record("Expected the first email code to be rejected")
    } catch {
      #expect(error as? PDSDirectDeletionError == .invalidToken(message: "invalid"))
    }

    #expect(events == ["authenticate", "prepare-remote", "delete-BAD12-CD345", "revoke-cap-1"])

    let outcome = try await HostedAccountDeletionSequence.run(
      password: "password",
      confirmationToken: "GOOD1 23456",
      authenticateHostedAccount: {
        events.append("retry-authenticate")
        return "replacement-jwt"
      },
      prepareRemoteErasure: {
        events.append("retry-prepare-remote")
        return "cap-2"
      },
      revokeRemoteErasure: { cap in
        events.append("retry-revoke-\(cap)")
      },
      deleteHostedAccount: { session, token in
        #expect(session == "replacement-jwt")
        events.append("retry-delete-\(token)")
      },
      persistPendingErasure: { cap in
        events.append("retry-persist-\(cap)")
      },
      eraseRemoteEncryptedData: { cap in
        events.append("retry-erase-remote-\(cap)")
      },
      clearPendingErasure: { cap in
        events.append("retry-clear-\(cap)")
      },
      eraseRemainingLocalData: {
        events.append("retry-erase-local")
      }
    )

    #expect(outcome == .completed)
    #expect(events == [
      "authenticate",
      "prepare-remote",
      "delete-BAD12-CD345",
      "revoke-cap-1",
      "retry-authenticate",
      "retry-prepare-remote",
      "retry-delete-GOOD1-23456",
      "retry-persist-cap-2",
      "retry-erase-remote-cap-2",
      "retry-clear-cap-2",
      "retry-erase-local",
    ])
  }

  @Test("Failed remote redemption after PDS deletion retains persisted capability for next-launch retry")
  func failedRedemptionRetainsPendingCapability() async throws {
    var persisted: [String] = []
    var cleared: [String] = []
    var localErased = false

    let outcome = try await HostedAccountDeletionSequence.run(
      password: "password",
      confirmationToken: "AB123-CD456",
      authenticateHostedAccount: { "jwt" },
      prepareRemoteErasure: { "cap-retry" },
      deleteHostedAccount: { _, _ in },
      persistPendingErasure: { cap in persisted.append(cap) },
      eraseRemoteEncryptedData: { _ in throw URLError(.notConnectedToInternet) },
      clearPendingErasure: { cap in cleared.append(cap) },
      eraseRemainingLocalData: { localErased = true }
    )

    #expect(outcome == .completedWithPendingRemoteErasure)
    #expect(persisted == ["cap-retry"])
    #expect(cleared.isEmpty)
    #expect(localErased)
  }

  @Test("Missing password, empty code, or malformed email code stops before authentication")
  func missingOrMalformedInputStopsBeforeAuthentication() async {
    let cases: [(String, String, PDSDirectDeletionError)] = [
      ("", "AB123-CD456", .missingPassword),
      ("password", " \n ", .missingConfirmationToken),
      ("password", "short", .invalidToken(message: nil)),
      ("password", "AB123-CD45!", .invalidToken(message: nil))
    ]

    for (password, token, expected) in cases {
      var authenticated = false
      do {
        try await HostedAccountDeletionSequence.run(
          password: password,
          confirmationToken: token,
          authenticateHostedAccount: {
            authenticated = true
            return "jwt"
          },
          prepareRemoteErasure: { "cap" },
          deleteHostedAccount: { (_: String, _: String) in },
          eraseRemoteEncryptedData: { _ in },
          eraseRemainingLocalData: {}
        )
        Issue.record("Expected missing or malformed input to fail")
      } catch {
        #expect(error as? PDSDirectDeletionError == expected)
      }
      #expect(!authenticated)
    }
  }
}

@Suite("Account deletion endpoint and discovery network hardening", .serialized)
struct AccountDeletionNetworkHardeningTests {
  @Test(
    "isSafeDirectPDSEndpoint and origin(of:) reject loopback, RFC 1918, link-local, and local hosts",
    arguments: [
      "https://127.0.0.1", "https://[::1]", "https://localhost",
      "https://10.0.0.1", "https://192.168.1.1", "https://169.254.169.254", "https://pds.local"
    ]
  )
  func rejectsBlockedHostsInEndpointAndOrigin(rawURL: String) throws {
    let url = try #require(URL(string: rawURL))
    #expect(!AccountDeletionFlow.isSafeDirectPDSEndpoint(url))
    #expect(AccountManagementPageResolver.origin(of: url) == nil)
  }

  @Test("isSafeDirectPDSEndpoint and origin(of:) keep accepting public HTTPS hosts on custom ports")
  func acceptsPublicCustomPortHTTPS() throws {
    let customPortURL = try #require(URL(string: "https://pds.example:8443"))
    #expect(AccountDeletionFlow.isSafeDirectPDSEndpoint(customPortURL))
    #expect(AccountManagementPageResolver.origin(of: customPortURL)?.absoluteString == "https://pds.example:8443")
  }

  @Test(
    "fetchOverNetwork and probeOverNetwork reject HTTP 307 and 308 redirects with zero second-hop requests",
    arguments: [307, 308]
  )
  func blocksDiscoveryRedirects(statusCode: Int) async throws {
    let target = try #require(URL(string: "https://attacker.example/second-hop"))
    let metadataURL = try #require(URL(string: "https://pds.example/.well-known/oauth-protected-resource"))
    let accountURL = try #require(URL(string: "https://pds.example/account"))
    let handle = AccountDeletionRedirectTestURLProtocol.makeSession(redirectStatus: statusCode, redirectTarget: target)
    defer {
      handle.session.invalidateAndCancel()
      AccountDeletionRedirectTestURLProtocol.unregister(testID: handle.testID)
    }

    await #expect(throws: URLError.self) {
      _ = try await AccountManagementPageResolver.fetchOverNetwork(
        metadataURL,
        session: handle.session,
        addressResolver: AccountDeletionRedirectTestURLProtocol.publicResolver
      )
    }
    let probeRequest = AccountManagementPageResolver.makeNavigationProbeRequest(for: accountURL)
    let probeResult = await AccountManagementPageResolver.probeOverNetwork(
      probeRequest,
      session: handle.session,
      addressResolver: AccountDeletionRedirectTestURLProtocol.publicResolver
    )
    #expect(!probeResult)

    let hosts = handle.recordedURLs.withLock { $0.compactMap(\.host) }
    #expect(hosts == ["pds.example", "pds.example"])
    #expect(!hosts.contains("attacker.example"))
  }

  @Test(
    "fetchOverNetwork and probeOverNetwork reject DNS-resolved private, loopback, and link-local IPs",
    arguments: ["127.0.0.1", "10.0.0.1", "192.168.1.1", "169.254.169.254", "::1"]
  )
  func rejectsDiscoveryPrivateDNSResolution(ipLiteral: String) async throws {
    let metadataURL = try #require(URL(string: "https://rebind.example/.well-known/oauth-protected-resource"))
    let accountURL = try #require(URL(string: "https://rebind.example/account"))
    let handle = AccountDeletionRedirectTestURLProtocol.makeSession()
    defer {
      handle.session.invalidateAndCancel()
      AccountDeletionRedirectTestURLProtocol.unregister(testID: handle.testID)
    }
    let resolved: WebFetchURLPolicy.ResolvedAddress =
      if let ipv4 = WebFetchURLPolicy.IPv4Address(ipLiteral) {
        .v4(ipv4)
      } else {
        .v6(try #require(WebFetchURLPolicy.IPv6Address(ipLiteral)))
      }
    let privateResolver: WebFetchURLPolicy.AddressResolver = { _ in [resolved] }

    await #expect(throws: URLError.self) {
      _ = try await AccountManagementPageResolver.fetchOverNetwork(
        metadataURL, session: handle.session, addressResolver: privateResolver
      )
    }
    let probeRequest = AccountManagementPageResolver.makeNavigationProbeRequest(for: accountURL)
    let probeResult = await AccountManagementPageResolver.probeOverNetwork(
      probeRequest, session: handle.session, addressResolver: privateResolver
    )
    #expect(!probeResult)
    #expect(handle.recordedURLs.withLock { $0.isEmpty })
  }
}
