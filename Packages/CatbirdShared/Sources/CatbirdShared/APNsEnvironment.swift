import Foundation

/// Which of Apple's two push services issued this install's device token.
///
/// A token is only valid on the service that issued it, and the code signature decides which
/// one that is, not the build configuration: a Release build signed for development still gets
/// a development token.
public enum APNsEnvironment: String, Sendable, Equatable {
  case development
  case production

  /// The environment of the running app.
  ///
  /// - Parameter buildDefault: Used only when the bundle has a provisioning profile that
  ///   can't be read or that doesn't name a push environment.
  public static func current(
    bundle: Bundle = .main,
    buildDefault: APNsEnvironment
  ) -> APNsEnvironment {
    #if targetEnvironment(simulator)
      let isSimulator = true
    #else
      let isSimulator = false
    #endif
    let embeddedProfile = bundle.url(forResource: "embedded", withExtension: "mobileprovision")
      .flatMap { try? Data(contentsOf: $0) }
    return resolve(
      embeddedProfile: embeddedProfile,
      isSimulator: isSimulator,
      buildDefault: buildDefault
    )
  }

  /// - Parameters:
  ///   - embeddedProfile: The bundle's `embedded.mobileprovision`, or `nil` when it has none.
  ///     Builds from TestFlight and the App Store have none and use the production service.
  ///   - isSimulator: Simulators always receive development tokens.
  ///   - buildDefault: Used when a profile is present but doesn't settle the question.
  public static func resolve(
    embeddedProfile: Data?,
    isSimulator: Bool,
    buildDefault: APNsEnvironment
  ) -> APNsEnvironment {
    if isSimulator { return .development }
    guard let embeddedProfile else { return .production }
    switch pushEntitlement(inProfile: embeddedProfile) {
    case "development": return .development
    case "production": return .production
    default: return buildDefault
    }
  }

  /// A provisioning profile is a signed container that holds a property list as plain text.
  private static func pushEntitlement(inProfile profile: Data) -> String? {
    guard let start = profile.range(of: Data("<?xml".utf8)),
      let end = profile.range(of: Data("</plist>".utf8), in: start.upperBound..<profile.endIndex),
      let plist = try? PropertyListSerialization.propertyList(
        from: profile[start.lowerBound..<end.upperBound],
        format: nil
      ) as? [String: Any],
      let entitlements = plist["Entitlements"] as? [String: Any]
    else { return nil }
    return entitlements["aps-environment"] as? String
  }
}
