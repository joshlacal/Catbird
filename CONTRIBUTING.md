# Contributing to Catbird

Thank you for your interest in contributing to Catbird! We welcome contributions from the community.

## Getting Started

1. Fork the repository
2. Clone your fork: `git clone https://github.com/your-username/Catbird.git`
3. Create a new branch: `git checkout -b feature/your-feature-name`
4. Make your changes
5. Commit your changes: `git commit -m "Add your feature"`
6. Push to your fork: `git push origin feature/your-feature-name`
7. Create a Pull Request

## Development Setup

1. Ensure you have Xcode 26+ installed
2. Install local lint/hook tooling:
   ```bash
   brew install lefthook swiftlint
   ```
3. Clone the repository and install git hooks:
   ```bash
   lefthook install
   ```
   > **Jujutsu (`jj`) users:** `jj` does not invoke git hooks automatically. Run `lefthook run pre-commit` manually before pushing or opening a pull request.
4. Open `Catbird.xcodeproj` in Xcode
5. Build and run the project

## Code Style

- Follow Swift API Design Guidelines
- Use 2 spaces for indentation, enforced via Apple's built-in `swift format` (`.swift-format`):
  ```bash
  # Check formatting on specific files
  xcrun swift format lint --strict --configuration .swift-format <file.swift>

  # Auto-format files in place
  xcrun swift format --in-place --configuration .swift-format <file.swift>
  ```
- Pass general SwiftLint against the baseline (`.swiftlint.yml` + `.swiftlint-baseline.json`):
  ```bash
  swiftlint lint --strict --baseline .swiftlint-baseline.json
  ```
- Pass design-system lint checks (`./scripts/design_lint.sh` or `./scripts/design_lint.sh --diff`)
- Add MARK comments to organize code sections
- Write clear, self-documenting code with minimal comments

## Pull Request Guidelines

- Ensure your code compiles without warnings
- Add tests for new functionality
- Update documentation as needed
- Keep commits focused and atomic
- Write clear commit messages

## Reporting Issues

- Use the GitHub issue tracker
- Check if the issue already exists
- Provide clear reproduction steps
- Include system information (iOS version, device type)
- Add screenshots if applicable

## Code of Conduct

Please be respectful and constructive in all interactions. We aim to maintain a welcoming and inclusive community.

## Questions?

Feel free to open an issue for any questions about contributing.
