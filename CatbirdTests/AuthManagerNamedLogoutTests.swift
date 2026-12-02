import Foundation
import OSLog
import Petrel
import Testing
@testable import Catbird

@Suite("AuthenticationManager Named Logout", .serialized)
@MainActor
struct AuthManagerNamedLogoutTests {
  private let accountA = "did:plc:alice000000000000000000"
  private let accountB = "did:plc:bob00000000000000000000"

  private struct SilentLog: AuthLogHandler {
    func log(level: OSLogType, event: AuthLogEvent) {}
  }

  private final class LogoutRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _namedDIDs: [String] = []
    private var _plainCount = 0
    private var _currentDID: String?

    var currentDID: String? {
      get { lock.withLock { _currentDID } }
      set { lock.withLock { _currentDID = newValue } }
    }

    var namedDIDs: [String] { lock.withLock { _namedDIDs } }
    var plainCount: Int { lock.withLock { _plainCount } }

    func recordNamed(_ did: String) {
      lock.withLock { _namedDIDs.append(did) }
    }

    func recordPlain() {
      lock.withLock { _plainCount += 1 }
    }
  }

  @Test("Logout revokes the account that was signed in even if client current account moved")
  func logoutRevokesTheAccountThatWasSignedInEvenIfCurrentMoved() async {
    let suite = "AuthManagerNamedLogoutTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let recorder = LogoutRecorder()
    let overrides = AuthenticationDependencyOverrides(
      logoutAccount: { _, did in
        recorder.recordNamed(did)
      },
      logoutCurrentAccount: { _ in
        recorder.recordPlain()
      }
    )

    let manager = AuthenticationManager(
      userDefaults: defaults,
      logHandler: SilentLog(),
      dependencyOverrides: overrides,
      configureBiometrics: false
    )
    let client = await ATProtoClient(baseURL: URL(string: "https://fixture.invalid")!)
    manager.setAuthenticatedForTesting(did: accountA, client: client)

    // Simulate a concurrent switch moving the client's current account to B before logout runs.
    recorder.currentDID = accountB

    await manager.logout(isManual: true)

    #expect(recorder.namedDIDs == [accountA])
    #expect(recorder.plainCount == 0)
    #expect(manager.state == .unauthenticated)
    #expect(manager.client == nil)
  }

  @Test("Logout falls back to plain client.logout() when no departing DID is known")
  func logoutFallsBackToPlainLogoutWhenDepartingDIDIsUnknown() async {
    let suite = "AuthManagerNamedLogoutTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let recorder = LogoutRecorder()
    let overrides = AuthenticationDependencyOverrides(
      logoutAccount: { _, did in
        recorder.recordNamed(did)
      },
      logoutCurrentAccount: { _ in
        recorder.recordPlain()
      }
    )

    let manager = AuthenticationManager(
      userDefaults: defaults,
      logHandler: SilentLog(),
      dependencyOverrides: overrides,
      configureBiometrics: false
    )
    let client = await ATProtoClient(baseURL: URL(string: "https://fixture.invalid")!)
    manager.setClientForTesting(client)
    manager.updateState(.unauthenticated)

    await manager.logout(isManual: true)

    #expect(recorder.namedDIDs.isEmpty)
    #expect(recorder.plainCount == 1)
    #expect(manager.state == .unauthenticated)
    #expect(manager.client == nil)
  }
}
