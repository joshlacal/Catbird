import SwiftUI

extension EnvironmentValues {
  @Entry var communityServiceOverride: (any CatbirdIntelligenceServicing)?
}

@MainActor
extension AppState {
  func communityService(
    injected: (any CatbirdIntelligenceServicing)? = nil
  ) -> any CatbirdIntelligenceServicing {
    if let injected { return injected }
    guard let client = atProtoClient, !userDID.isEmpty, !isAccountSwitchSuspended, !isTransitioningAccounts,
      ageAccess.allows(.generalContent)
    else { return UnavailableCatbirdIntelligenceService() }
    return LiveCatbirdIntelligenceService(appState: self, client: client)
  }

  /// A reauthentication may replace the client while keeping the same account.
  func communityAccessCheck(for viewerDID: String) -> @MainActor () -> Bool {
    let client = atProtoClient
    return { [weak self] in
      guard let self else { return false }
      return !viewerDID.isEmpty && self.userDID == viewerDID && self.atProtoClient === client
        && !self.isAccountSwitchSuspended && !self.isTransitioningAccounts && self.ageAccess.allows(.generalContent)
    }
  }
}
