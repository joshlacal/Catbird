import Foundation
import Testing

/// Conditions for tests that an ordinary test run cannot satisfy. A test that lacks its condition is
/// reported as skipped with the reason.
extension Trait where Self == ConditionTrait {
  /// The Rust client reads DID documents and other accounts' records over its own HTTPS connection,
  /// which `NativeArchiveMockNetwork` cannot answer: a released CatbirdMLSFFI asks the real
  /// plc.directory about the test's made-up accounts and gets a 404. Build the FFI with
  /// CatbirdMLSCore's `Scripts/nightly-fixture-public-reads.patch` and its `fixture-public-reads`
  /// feature, then run with `TEST_RUNNER_CATBIRD_MLS_FIXTURE_PUBLIC_READS=1`.
  static var requiresFixturePublicReads: Self {
    .enabled(
      if: ProcessInfo.processInfo.environment["CATBIRD_MLS_FIXTURE_PUBLIC_READS"] == "1",
      "Needs a CatbirdMLSFFI built with the fixture-public-reads feature")
  }

  /// The test replaces the app's account state, so the host app must start as the settings fixture.
  static var requiresSettingsFixtureHost: Self {
    .enabled(
      if: ProcessInfo.processInfo.arguments.contains("--settings-ui-fixture"),
      "Needs the host app launched with --settings-ui-fixture")
  }
}
