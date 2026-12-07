import Foundation

/// The model each account uses for Ask Catbird.
///
/// Unset accounts default to Private Cloud Compute whenever it is selectable on
/// the current device, and fall back to On Device otherwise. Explicit choices
/// persist per account so an On Device opt-out is never overwritten.
struct CopilotRoutePreference {
  private let defaults: UserDefaults
  private static let keyPrefix = "askCatbird.modelRoute."

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// Nil means automatic (no explicit override). Explicit On Device persists
  /// `"onDevice"` rather than removing the key so opt-outs are preserved.
  func storedRoute(for accountDID: String) -> CopilotModelRoute? {
    guard !accountDID.isEmpty,
          let raw = defaults.string(forKey: Self.keyPrefix + accountDID) else { return nil }
    return CopilotModelRoute(rawValue: raw)
  }

  /// Resolves the active route for a new turn:
  /// - Explicit `.onDevice` is always honored.
  /// - Unset (`nil`) defaults to `.privateCloudCompute` whenever `cloudStatus?.isSelectable == true`.
  /// - Explicit `.privateCloudCompute` uses PCC when selectable, else `.onDevice`.
  func resolvedRoute(for accountDID: String, cloudStatus: CopilotCloudStatus?) -> CopilotModelRoute {
    guard !accountDID.isEmpty else { return .onDevice }
    switch storedRoute(for: accountDID) {
    case .onDevice:
      return .onDevice
    case .privateCloudCompute, nil:
      if let cloudStatus {
        return cloudStatus.isSelectable ? .privateCloudCompute : .onDevice
      }
      // Pre-probe default on OS 27+ provisioned builds; send() awaits refreshCloudStatus() (<=1.5s) if nil.
      return CopilotCloudAvailability.unavailableReason == nil ? .privateCloudCompute : .onDevice
    }
  }

  /// Compatibility helper resolving the route before live cloud availability is fetched.
  func route(for accountDID: String) -> CopilotModelRoute {
    resolvedRoute(for: accountDID, cloudStatus: nil)
  }

  func setRoute(_ route: CopilotModelRoute, for accountDID: String) {
    guard !accountDID.isEmpty else { return }
    defaults.set(route.rawValue, forKey: Self.keyPrefix + accountDID)
  }

  func clearOverride(for accountDID: String) {
    guard !accountDID.isEmpty else { return }
    defaults.removeObject(forKey: Self.keyPrefix + accountDID)
  }
}
