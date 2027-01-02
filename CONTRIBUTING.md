# Contributing to Catbird

Start by building the **Catbird** scheme with its three sibling Swift packages (`Petrel`, `PetrelCatbird` and `CatbirdMLSCore`). The repository README lists the sibling checkout layout, deployment targets and Xcode 27.1 toolchain used in CI. [Build the Apple app](README.md#build-the-apple-app)

## Local Lint & Hooks Setup

1. Install local lint and hook tooling:

   ```sh
   brew install lefthook swiftlint
   ```

2. Install git hooks (`pre-commit` runs diff-scoped `scripts/check_swift_format.sh --staged`, `scripts/design_lint.sh`, `swiftlint`, `scripts/check_swiftlint_baseline_hook.sh --staged`, and dependency guardrails; `pre-push` runs `./scripts/design_lint.sh --diff`):

   ```sh
   lefthook install
   ```

3. For Jujutsu (`jj`) users: `jj` does not invoke native git hooks automatically, so run the hooks manually before pushing:

   ```sh
   lefthook run pre-commit
   lefthook run pre-push
   ```

## Check a change

1. Verify your sibling checkouts match `.github/ci/ios-dependencies.json`:

   ```sh
   python3 scripts/verify_ios_ci_dependencies.py manifest
   ```

2. Choose an available simulator in Xcode. To find its device identifier from a terminal, run `xcrun simctl list devices available`.
3. From the `Catbird` directory, run the affected tests. Substitute the simulator identifier for `SIMULATOR_UDID`. Append `-only-testing:CatbirdTests/SuiteName` to target a specific suite.

   ```sh
   CATBIRD_MLS_LOCAL_INTEGRATION=1 xcodebuild test \
     -project Catbird.xcodeproj -scheme Catbird \
     -destination 'platform=iOS Simulator,id=SIMULATOR_UDID'
   ```

4. For interface changes, enforce the design-system linter and monotonic `.design-lint-budget.json` ratchet, format touched files with two-space Swift indentation (`.swift-format`), and run the visual QA catalog check when modifying shared components or screen layouts. [Design system contract](AGENTS.md#design-system-contract-mandatory-for-all-ui-work)

   ```sh
   # Design-system lint (full repo or diff-scoped against main)
   ./scripts/design_lint.sh --diff
   ./scripts/design_lint.sh

   # If your change lowers violation counts in an existing file, lock in the reduction
   ./scripts/design_lint.sh --write-budget

   # Visual QA screen wall (Tier-2 catalog + CatbirdDesignInspector + accessibility audit)
   ./scripts/visual-qa/screen-wall.sh

   # Check or apply Swift formatting
   xcrun swift format lint --strict --configuration .swift-format <file.swift>
   xcrun swift format --in-place --configuration .swift-format <file.swift>

   # General SwiftLint against the zero-growth count budget
   swiftlint lint --reporter json --quiet | python3 scripts/check_swiftlint_baseline.py --check --budget .swiftlint-budget.json --report -
   ./scripts/check_swiftlint_baseline_hook.sh --base-ref origin/main
   ```

5. When touching SwiftPM dependencies, entitlements, Xcode project targets or GitHub Actions workflows, run the matching guardrail checks locally. All Xcode targets enforce `ENABLE_USER_SCRIPT_SANDBOXING = YES`, so any Run Script build phase must declare explicit input and output paths.

   ```sh
   python3 scripts/check_branch_pins.py
   python3 scripts/generate_open_source_licenses.py --check-metadata
   ./scripts/audit_entitlements.sh
   python3 scripts/check_workflow_guardrails.py
   ```

## Open a pull request

Use a feature branch or bookmark. Describe what users will see, which tests and lint checks you ran, and any device or OS requirements. Include screenshots for visible changes and update the affected living guide when behavior changes. Any increase to `.design-lint-budget.json` ceilings will fail CI unless explicitly approved with `DESIGN_DEBT_APPROVED` and documented in `docs/DECISIONS.md`.

To report an issue, search existing issues, then share the app version, device, OS version and the shortest steps that reproduce it. Use the private vulnerability reporting channels for security issues. [Security policy](SECURITY.md)
