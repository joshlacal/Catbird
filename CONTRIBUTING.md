# Contributing to Catbird

Start by building the Catbird scheme with its three sibling Swift packages. The app’s README lists the checkout layout, deployment targets and Xcode version used in CI. [Build the Apple app](README.md#build-the-apple-app)

## Local Lint & Hooks Setup

1. Install local lint and hook tooling:

   ```sh
   brew install lefthook swiftlint
   ```

2. Install git hooks (`jj` users: Jujutsu does not invoke git hooks automatically, so run `lefthook run pre-commit` before pushing):

   ```sh
   lefthook install
   ```

## Check a change

1. Choose an available simulator in Xcode. To find its device identifier from a terminal, run `xcrun simctl list devices available`.
2. From the Catbird directory, run the affected tests. Substitute the simulator identifier for `SIMULATOR_UDID`. You can append `-only-testing:CatbirdTests/SuiteName` to select a suite.

   ```sh
   CATBIRD_MLS_LOCAL_INTEGRATION=1 xcodebuild test \
     -project Catbird.xcodeproj -scheme Catbird \
     -destination 'platform=iOS Simulator,id=SIMULATOR_UDID'
   ```

3. For interface changes, run `./scripts/design_lint.sh`, open the affected screen and capture it for review. Use two-space Swift indentation (enforced via `.swift-format`) and the project's shared typography, color and control styles. [Design system contract](AGENTS.md#design-system-contract-mandatory-for-all-ui-work)

   ```sh
   # Check formatting on changed files
   xcrun swift format lint --strict --configuration .swift-format <file.swift>

   # Auto-format files in place
   xcrun swift format --in-place --configuration .swift-format <file.swift>

   # General SwiftLint against baseline
   swiftlint lint --strict --baseline .swiftlint-baseline.json
   ```

## Open a pull request

Use a feature branch or bookmark. Describe what readers or users will see, which tests you ran and any device or OS requirements. Include screenshots for visible changes and update the affected guide when behavior changes.

To report an issue, search existing issues, then share the app version, device, OS version and the shortest steps that reproduce it. Use the security reporting instructions for vulnerabilities. [Security policy](SECURITY.md)
