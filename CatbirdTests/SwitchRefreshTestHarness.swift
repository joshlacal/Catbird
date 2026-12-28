import Foundation
import SwiftData

@testable import Catbird
@testable import Petrel

#if canImport(UIKit)
  import UIKit
#endif

struct SwitchRefreshNoAgePrompt: AgeRegulatoryChecking {
  func preflight() async -> PlatformAgeSignal {
    PlatformAgeSignal(requirement: .none, ageBand: nil, significantChangeConsentRequired: false)
  }

  #if canImport(UIKit)
    @MainActor
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  #endif
}

@MainActor
struct SwitchRefreshAccount {
  let did: String
  let server: SwitchRefreshServer
  let client: ATProtoClient
  let appState: AppState
}

@MainActor
final class SwitchRefreshHarness {
  let container: ModelContainer
  private var accounts: [SwitchRefreshAccount] = []

  init() throws {
    container = try ModelContainer(
      for: AppSettingsModel.self, Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    TestSettingsStores.retain(container)
  }

  static func uniqueDID(_ name: String) -> String {
    "did:plc:\(name)\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))"
  }

  func tearDown() {
    for account in accounts {
      account.server.releaseAllHeldRequests()
      account.appState.cleanup()
      SwitchRefreshProtocol.release(account.server)
    }
    accounts = []
  }

  func makeAccount(did: String) async throws -> SwitchRefreshAccount {
    let server = SwitchRefreshProtocol.makeServer()
    let client = try await ModerationStateNetworkHook.withProtocol(SwitchRefreshProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }
    container.mainContext.insert(AppSettingsModel(accountDID: did))
    try container.mainContext.save()
    let appState = AppState(userDID: did, client: client, regulatoryChecker: SwitchRefreshNoAgePrompt())
    appState.initializePreferencesManager(with: container.mainContext)
    appState.preferencesManager.updateClient(client)
    let account = SwitchRefreshAccount(did: did, server: server, client: client, appState: appState)
    accounts.append(account)
    await appState.ageAccess.refreshRequirements()
    return account
  }
}
