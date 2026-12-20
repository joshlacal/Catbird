import Foundation
import OSLog
import Petrel
import Testing
@testable import Catbird

@Suite("Account switcher Active mark", .serialized)
@MainActor
struct AccountSwitcherActiveAccountTests {
  private let accountA = "did:plc:alice000000000000000000"
  private let accountB = "did:plc:bob00000000000000000000"
  private let accountC = "did:plc:carol0000000000000000000"

  private struct SilentLog: AuthLogHandler {
    func log(level: OSLogType, event: AuthLogEvent) {}
  }

  private func info(_ did: String, handle: String, isActive: Bool = false) -> AuthenticationManager.AccountInfo {
    AuthenticationManager.AccountInfo(did: did, handle: handle, isActive: isActive)
  }

  @Test("No row is Active once no account is signed in, even if the saved list still marks one")
  func noRowIsActiveWhenSignedOut() {
    // The saved list can still mark the departing account while sign-out runs.
    let infos = [
      info(accountA, handle: "alice.test", isActive: true),
      info(accountB, handle: "bob.test"),
    ]

    let rows = AccountSwitcherView.AccountViewModel.rows(from: infos, activeDID: nil)

    #expect(rows.map(\.did) == [accountA, accountB])
    #expect(rows.allSatisfy { !$0.isActive })
  }

  @Test("Only the account loaded in the app is Active")
  func onlyTheLoadedAccountIsActive() {
    let infos = [
      info(accountA, handle: "alice.test", isActive: true),
      info(accountB, handle: "bob.test"),
    ]

    let rows = AccountSwitcherView.AccountViewModel.rows(from: infos, activeDID: accountB)

    #expect(rows.first { $0.did == accountA }?.isActive == false)
    #expect(rows.first { $0.did == accountB }?.isActive == true)
  }

  @Test("A rebuild drops accounts no longer saved and keeps the names already shown")
  func rebuildDropsRemovedAccountsAndKeepsShownDetails() {
    let avatar = URL(string: "https://cdn.example.invalid/avatar.jpg")!
    let firstRows = AccountSwitcherView.AccountViewModel.rows(
      from: [
        AuthenticationManager.AccountInfo(
          did: accountA,
          handle: "alice.test",
          cachedDisplayName: "Alice",
          cachedAvatarURL: avatar
        ),
        info(accountB, handle: "bob.test"),
        info(accountC, handle: "carol.test"),
      ],
      activeDID: accountA
    )

    // Carol was removed; Alice's saved entry has lost its cached profile.
    let rebuilt = AccountSwitcherView.AccountViewModel.rows(
      from: [info(accountA, handle: "alice.test"), info(accountB, handle: "bob.test")],
      activeDID: nil,
      previous: firstRows
    )

    #expect(rebuilt.map(\.did) == [accountA, accountB])
    #expect(rebuilt.first { $0.did == accountA }?.displayName == "Alice")
    #expect(rebuilt.first { $0.did == accountA }?.avatar == avatar)
    #expect(rebuilt.allSatisfy { !$0.isActive })
  }

  @Test("Signing out keeps every saved account and marks none of them active")
  func logoutPublishesSavedAccountsWithNoneActive() async {
    let suite = "AccountSwitcherActiveAccountTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let overrides = AuthenticationDependencyOverrides(
      logoutAccount: { _, _ in },
      logoutCurrentAccount: { _ in }
    )
    let manager = AuthenticationManager(
      userDefaults: defaults,
      logHandler: SilentLog(),
      dependencyOverrides: overrides,
      configureBiometrics: false
    )
    manager.storeHandle("alice.test", for: accountA)
    manager.storeHandle("bob.test", for: accountB)
    let client = await ATProtoClient(baseURL: URL(string: "https://fixture.invalid")!)
    manager.setAuthenticatedForTesting(did: accountA, client: client)

    await manager.logout(isManual: true)

    #expect(manager.state == .unauthenticated)
    #expect(Set(manager.availableAccounts.map(\.did)) == [accountA, accountB])
    #expect(manager.availableAccounts.allSatisfy { !$0.isActive })
  }

  @Test("AccountViewModel trims displayName and omits whitespace-only values")
  func displayNameNormalization() throws {
    let cachedRows = AccountSwitcherView.AccountViewModel.rows(
      from: [
        AuthenticationManager.AccountInfo(
          did: accountA,
          handle: "alice.test",
          cachedDisplayName: "  Alice  "
        ),
        AuthenticationManager.AccountInfo(
          did: accountB,
          handle: "bob.test",
          cachedDisplayName: "   \n\t  "
        ),
        AuthenticationManager.AccountInfo(
          did: accountC,
          handle: "carol.test",
          cachedDisplayName: nil
        ),
      ],
      activeDID: accountA
    )

    #expect(cachedRows.first { $0.did == accountA }?.displayName == "Alice")
    #expect(cachedRows.first { $0.did == accountB }?.displayName == nil)
    #expect(cachedRows.first { $0.did == accountC }?.displayName == nil)

    let freshProfile = try AppBskyActorDefs.ProfileViewDetailed(
      did: DID(didString: accountA),
      handle: Handle(handleString: "alice.test"),
      displayName: "   "
    )
    let trimmedProfile = try AppBskyActorDefs.ProfileViewDetailed(
      did: DID(didString: accountB),
      handle: Handle(handleString: "bob.test"),
      displayName: "  Bob  "
    )

    let profileRows = AccountSwitcherView.AccountViewModel.rows(
      from: [info(accountA, handle: "alice.test"), info(accountB, handle: "bob.test")],
      activeDID: accountA,
      profiles: [accountA: freshProfile, accountB: trimmedProfile],
      previous: cachedRows
    )

    #expect(profileRows.first { $0.did == accountA }?.displayName == nil)
    #expect(profileRows.first { $0.did == accountB }?.displayName == "Bob")
  }
}
