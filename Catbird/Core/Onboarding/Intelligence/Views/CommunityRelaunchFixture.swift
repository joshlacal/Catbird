#if DEBUG
  import Foundation

  /// A relaunch may reuse only a synthetic viewer. Never accept a DID from the test runner.
  @MainActor
  enum CommunityRelaunchFixture {
    static let reviewPrefix = "--intel-review-relaunch="

    static func viewer(arguments: [String], screen: String, injected: Bool) throws -> String {
      let prefix = "--intel-offline-relaunch="
      let tokens = arguments.filter { $0.hasPrefix(prefix) }
      if arguments.contains("--intel-own-example") {
        // Only the bundled author, on the intercepted native example screen.
        guard tokens.isEmpty, !injected, screen == CommunityNativeExampleFixture.screen,
          arguments.contains(OnboardingIntelligenceUIFixture.launchArgument),
          arguments.contains("--intel-offline"),
          !arguments.contains(where: {
            $0.hasPrefix("--intel-origin=") || $0.hasPrefix("--intel-debug-viewer-did=") || $0.hasPrefix(reviewPrefix)
          })
        else { throw URLError(.unsupportedURL) }
        return "did:plc:showcasehome1"
      }
      guard let argument = tokens.first else {
        guard !arguments.contains(where: { $0.hasPrefix(reviewPrefix) }) else { throw URLError(.unsupportedURL) }
        return "did:plc:intelfixture"
          + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)
      }
      guard tokens.count == 1, !injected, screen == "directory",
        arguments.contains(OnboardingIntelligenceUIFixture.launchArgument),
        arguments.contains("--intel-offline"),
        !arguments.contains(where: { $0.hasPrefix("--intel-origin=") || $0.hasPrefix("--intel-debug-viewer-did=") }),
        let token = UUID(uuidString: String(argument.dropFirst(prefix.count)))
      else { throw URLError(.unsupportedURL) }
      return "did:web:\(token.uuidString.lowercased()).intel-fixture.invalid"
    }
  }
#endif
