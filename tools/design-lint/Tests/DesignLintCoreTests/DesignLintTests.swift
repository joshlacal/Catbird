import DesignLintCore
import Foundation
import Testing

@Suite("DesignLintCore AST Rules & Monotonic Ratchet")
struct DesignLintTests {
  private let linter = DesignLinter()

  // MARK: - a) raw_corner_radius

  @Test(
    "Catches multiline RoundedRectangle, variable cornerRadius, .rect(cornerRadius:), UnevenRoundedRectangle, and UIKit layer.cornerRadius"
  )
  func rawCornerRadiusCatchesAllVariants() {
    let src = """
      import SwiftUI
      import UIKit
      struct S: View {
        let r: CGFloat = 10
        var body: some View {
          VStack {
            RoundedRectangle(
              cornerRadius: 12
            )
            RoundedRectangle(cornerRadius: r, style: .continuous)
            RoundedRectangle(cornerRadius: Radius.md.value)
            UnevenRoundedRectangle(topLeadingRadius: 8, bottomTrailingRadius: 8)
            Text("hi")
              .clipShape(.rect(cornerRadius: 12))
              .cornerRadius(8)
              .cornerRadiusMD()
          }
        }
        func styleUIKit(_ v: UIView) {
          v.layer.cornerRadius = 8
          layer.cornerRadius = 6
          v.layer.cornerRadius = 0
          v.layer.cornerRadius = Radius.md.value
          v.layer.cornerRadius = v.bounds.height / 2
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let radiusViolations = violations.filter { $0.rule == LintRuleID.rawCornerRadius.rawValue }
    #expect(radiusViolations.count == 9)
  }

  @Test("Allows Radius.md.shape, .catbirdClip(.md), and continuous Radius token RoundedRectangle")
  func allowsCompliantRadii() {
    let src = """
      import SwiftUI
      struct S: View {
        var body: some View {
          Text("ok")
            .catbirdClip(.md)
            .overlay(Radius.md.shape.strokeBorder(Color.accentColor, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: Radius.lg.value, style: .continuous))
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    #expect(violations.filter { $0.rule == LintRuleID.rawCornerRadius.rawValue }.isEmpty)
  }

  // MARK: - b) raw_spacing vs off_grid_spacing

  @Test("Splits on-4pt-grid raw_spacing from strictly off_grid_spacing across padding, stacks, and EdgeInsets")
  func spacingGridClassification() {
    let src = """
      import SwiftUI
      struct S: View {
        var body: some View {
          VStack(spacing: 10) {
            HStack(spacing: 8) {
              LazyVStack(spacing: 0) {
                Text("a")
                  .padding(12)
                  .padding(.horizontal, 6)
                  .padding()
                  .padding(Space.md)
                  .padding(EdgeInsets(top: 4, leading: 14, bottom: 0, trailing: 2))
              }
            }
          }
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let offGrid = violations.filter { $0.rule == LintRuleID.offGridSpacing.rawValue }
    let onGridRaw = violations.filter { $0.rule == LintRuleID.rawSpacing.rawValue }
    // Off-grid: 10, 6, 14 (3)
    #expect(offGrid.count == 3)
    // On-grid raw literals (non-zero): 8, 12, 4, 2 (4)
    #expect(onGridRaw.count == 4)
  }

  // MARK: - c) raw_font

  @Test("Catches raw .font, multiline .font, .font(.system(.style)), .fontWeight/.bold without .appFont, and UIFont.*")
  func rawFontCatchesBypasses() {
    let src = """
      import SwiftUI
      import UIKit
      struct S: View {
        var body: some View {
          VStack {
            Text("a").font(.headline)
            Text("b").font(.system(.caption, design: .monospaced))
            Text("c")
              .font(
                Font.customSystemFont(size: 24, weight: .bold)
              )
            Text("d").fontWeight(.semibold)
            Text("e").bold()
            Text("ok1").appFont(AppTextRole.body).fontWeight(.semibold)
            Text("ok2").appFont(AppTextRole.caption).bold()
            Text("ok3").font(nil)
          }
        }
        func ui() -> UIFont {
          UIFont.systemFont(ofSize: 15, weight: .medium)
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let fontViolations = violations.filter { $0.rule == LintRuleID.rawFont.rawValue }
    // .font(.headline), .font(.system(.caption...)), multiline .font(Font.customSystemFont), .fontWeight (no appFont), .bold (no appFont), UIFont.systemFont
    #expect(fontViolations.count == 6)
  }

  // MARK: - d) raw_color

  @Test(
    "Catches Color(red:/hex:), Color.blue/red, shorthand .foregroundStyle(.blue), UIColor.systemBlue, and magic .opacity while allowing 0/1 opacity & non-color enums"
  )
  func rawColorRules() {
    let src = """
      import SwiftUI
      import UIKit
      enum Status { case green, red }
      struct S: View {
        let status: Status = .green
        var body: some View {
          VStack {
            Text("a")
              .foregroundStyle(.blue)
              .background(Color.white)
              .tint(Color(red: 0.1, green: 0.2, blue: 0.3))
              .opacity(0.35)
              .opacity(0)
              .opacity(1)
          }
        }
        let u = UIColor.systemBlue
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let colorViolations = violations.filter { $0.rule == LintRuleID.rawColor.rawValue }
    // .foregroundStyle(.blue), Color.white, Color(red:...), .opacity(0.35), UIColor.systemBlue
    #expect(colorViolations.count == 5)
  }

  // MARK: - e) legacy_material

  @Test("Catches legacy SwiftUI materials, .bar in background, and UIBlurEffect")
  func legacyMaterialRules() {
    let src = """
      import SwiftUI
      import UIKit
      enum ChartKind { case bar }
      struct S: View {
        let kind: ChartKind = .bar
        var body: some View {
          Text("a")
            .background(.ultraThinMaterial)
            .background(.bar)
        }
        let blur = UIBlurEffect(style: .systemMaterial)
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let matViolations = violations.filter { $0.rule == LintRuleID.legacyMaterial.rawValue }
    #expect(matViolations.count == 3)
  }

  // MARK: - e2) raw_glass_effect

  @Test("Catches raw .glassEffect(...) in feature files while exempting AdaptiveGlassEffect.swift")
  func rawGlassEffectRules() {
    let src = """
      import SwiftUI
      struct S: View {
        var body: some View {
          VStack {
            Text("a")
              .glassEffect(.regular.interactive())
            Text("b")
              .glassEffect(.regular, in: Circle())
            Text("c")
              .catbirdGlass(.regular, in: Circle(), interactive: true)
          }
        }
      }
      """
    let featureViolations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let rawGlassInFeature = featureViolations.filter { $0.rule == LintRuleID.rawGlassEffect.rawValue }
    #expect(rawGlassInFeature.count == 2)

    let coreViolations = linter.lint(source: src, relativePath: "Catbird/Core/UI/AdaptiveGlassEffect.swift")
    let rawGlassInCore = coreViolations.filter { $0.rule == LintRuleID.rawGlassEffect.rawValue }
    #expect(rawGlassInCore.isEmpty)
  }

  // MARK: - f) raw_animation

  @Test("Catches raw .animation, withAnimation, and UIView.animate while allowing Motion.* and nil")
  func rawAnimationRules() {
    let src = """
      import SwiftUI
      import UIKit
      struct S: View {
        @State var flag = false
        var body: some View {
          Text("a")
            .animation(.spring(response: 0.3), value: flag)
            .animation(Motion.enter, value: flag)
            .animation(nil, value: flag)
            .onTapGesture {
              withAnimation(.easeInOut(duration: 0.2)) { flag.toggle() }
              withAnimation { flag.toggle() }
              Motion.withAnimation(Motion.enter, reduceMotion: false) { flag.toggle() }
            }
        }
        func ui() {
          UIView.animate(withDuration: 0.25) {}
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let animViolations = violations.filter { $0.rule == LintRuleID.rawAnimation.rawValue }
    // .animation(.spring), withAnimation(.easeInOut), bare withAnimation, UIView.animate
    #expect(animViolations.count == 4)
  }

  // MARK: - g) legacy_design_tokens

  @Test("Catches DesignTokens.*, legacy spacing/design helpers, and .buttonStyle(.bordered/.borderedProminent)")
  func legacyDesignTokensRules() {
    let src = """
      import SwiftUI
      struct S: View {
        var body: some View {
          VStack {
            Button("Go") {}
              .buttonStyle(.borderedProminent)
              .padding(DesignTokens.Spacing.md)
              .spacingBase()
              .designBody()
            Button("Alt") {}
              .buttonStyle(.bordered)
          }
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let legacyViolations = violations.filter { $0.rule == LintRuleID.legacyDesignTokens.rawValue }
    #expect(legacyViolations.count == 5)
  }

  // MARK: - g2) bespoke_button_chrome

  @Test(
    "Catches hand-rolled Button Circle/Capsule overlays & fills (incl. old ProfileHeader messageButton) while allowing CatbirdIconButton, .catbird, FollowButton, and non-button pills"
  )
  func bespokeButtonChromeRules() {
    let src = """
      import SwiftUI
      struct S: View {
        let isOpeningChat = false
        var body: some View {
          VStack {
            // Bad 1: Old ProfileHeader messageButton pattern
            Button(action: {}) {
              Group {
                Image(systemName: "message")
              }
              .frame(width: 18, height: 18)
              .padding(11)
              .overlay(
                Circle()
                  .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
              )
              .contentShape(Circle())
            }
            .buttonStyle(.plain)

            // Bad 2: Hand-rolled Circle().fill inside Button label
            Button {} label: {
              Image(systemName: "bell")
                .background(Circle().fill(Color.secondary))
            }

            // Bad 3: Hand-rolled Capsule().fill chained on outer Button
            Button("Follow") {}
              .padding(.horizontal, Space.md)
              .background(Capsule().fill(Color.accentColor))

            // Bad 4: Trailing-closure Capsule().strokeBorder inside Button
            Button {} label: {
              Text("Chip")
                .overlay {
                  Capsule(style: .continuous).strokeBorder(Color.secondary, lineWidth: 1)
                }
            }

            // Bad 5: .background(..., in: Circle()) inside Button
            Button {} label: {
              Image(systemName: "heart")
                .background(Color.secondary.opacity(0.1), in: Circle())
            }

            // Good 1: CatbirdIconButton & CatbirdIconCircleLabel & .catbirdIcon ButtonStyle
            CatbirdIconButton(systemImage: "message", label: "Message", size: .md, style: .muted) {}
            Menu {
              Button("Posts") {}
            } label: {
              CatbirdIconCircleLabel(systemImage: "bell", size: .md, style: .muted)
            }
            Button {} label: {
              Image(systemName: "star")
            }
            .buttonStyle(.catbirdIcon(.muted, size: .md))

            // Good 2: .buttonStyle(.catbird(...))
            Button("Follow") {}
              .buttonStyle(.catbird(.primary, size: .md))

            // Good 3: FollowButton Kit component
            FollowButton(state: .following, size: .regular) {}

            // Good 4: Static non-Button badge pill
            Text("Badge")
              .background(Capsule().fill(Color.accentColor))

            // Good 5: Decorative unread dot inside a Button row (not .background/.overlay chrome)
            Button {} label: {
              HStack {
                Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                Text("Unread")
              }
            }
          }
        }
      }
      """
    let violations = linter.lint(
      source: src, relativePath: "Catbird/Features/Profile/Views/Unified/ProfileHeader.swift")
    let bespokeViolations = violations.filter { $0.rule == LintRuleID.bespokeButtonChrome.rawValue }
    #expect(bespokeViolations.count == 5)
  }

  // MARK: - h) small_tap_target

  @Test("Flags <44pt interactive buttons while allowing inner glyphs inside >=44pt buttons and .buttonStyle(.catbird)")
  func smallTapTargetRules() {
    let src = """
      import SwiftUI
      struct S: View {
        var body: some View {
          VStack {
            // Bad: 32x32 interactive Button
            Button(action: {}) { Image(systemName: "play") }
              .frame(width: 32, height: 32)

            // Bad: 40x40 Button label with no outer hit-target expansion (FeedProductPageView pattern)
            Button {} label: {
              Image(systemName: "heart")
                .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)

            // Good: small inner glyph inside 62x62 Button (ChatFAB pattern)
            Button(action: {}) {
              Image(systemName: "plus")
                .frame(width: 30, height: 30)
            }
            .frame(width: circleSize, height: circleSize)

            // Good: compensated with minHitTarget
            Button(action: {}) { Image(systemName: "xmark") }
              .frame(width: 24, height: 24)
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)

            // Good: CatbirdButtonStyle enforces 44pt hit target
            Button("Follow") {}
              .frame(height: 32)
              .buttonStyle(.catbird(.primary, size: .sm))
          }
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let tapViolations = violations.filter { $0.rule == LintRuleID.smallTapTarget.rawValue }
    #expect(tapViolations.count == 2)
  }

  // MARK: - i) unreasoned_lint_disable & reasoned suppression

  @Test("Rejects unreasoned swiftlint:disable / design-lint:ignore and honors reasoned suppression with ref")
  func ignoreDirectiveEnforcement() {
    let src = """
      import SwiftUI
      struct S: View {
        var body: some View {
          VStack {
            // swiftlint:disable no_hardcoded_blue
            Text("a").foregroundStyle(Color.blue) // design-lint:ignore raw_color
            // design-lint:ignore:next raw_color -- reason: Brand swatch preview (#123)
            Text("b").foregroundStyle(Color.red)
          }
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let unreasoned = violations.filter { $0.rule == LintRuleID.unreasonedLintDisable.rawValue }
    let rawColor = violations.filter { $0.rule == LintRuleID.rawColor.rawValue }
    #expect(unreasoned.count == 2)
    // Line with Color.blue was NOT suppressed (unreasoned); line with Color.red WAS suppressed!
    #expect(rawColor.count == 1)
  }

  // MARK: - Exclusions

  @Test("Excludes Core/UI/Kit and _trash files cleanly")
  func exclusionsWork() {
    let src = "import SwiftUI\nlet c = Color.blue"
    #expect(linter.lint(source: src, relativePath: "Catbird/Core/UI/Kit/CatbirdCard.swift").isEmpty)
    #expect(linter.lint(source: src, relativePath: "_trash/Old.swift").isEmpty)
    #expect(!linter.lint(source: src, relativePath: "CatbirdFeedWidget/Widget.swift").isEmpty)
  }

  // MARK: - Monotonic Budget Ratchet

  @Test(
    "Ratchet passes on exact match, fails on regression, fails on new-file violation, and fails on unratcheted drop")
  func monotonicRatchetBehavior() {
    let baseline = DesignLintBudget(files: [
      "Catbird/Features/Feed/A.swift": ["raw_font": 3, "raw_color": 1],
      "Catbird/Features/Feed/B.swift": ["raw_spacing": 2]
    ])

    // 1. Exact match -> PASS
    let exactViolations = [
      Violation(file: "Catbird/Features/Feed/A.swift", line: 1, column: 1, rule: .rawFont, message: ""),
      Violation(file: "Catbird/Features/Feed/A.swift", line: 2, column: 1, rule: .rawFont, message: ""),
      Violation(file: "Catbird/Features/Feed/A.swift", line: 3, column: 1, rule: .rawFont, message: ""),
      Violation(file: "Catbird/Features/Feed/A.swift", line: 4, column: 1, rule: .rawColor, message: ""),
      Violation(file: "Catbird/Features/Feed/B.swift", line: 1, column: 1, rule: .rawSpacing, message: ""),
      Violation(file: "Catbird/Features/Feed/B.swift", line: 2, column: 1, rule: .rawSpacing, message: "")
    ]
    let exactEval = BudgetRatchet.evaluate(budget: baseline, violations: exactViolations, enforceShrink: true)
    #expect(exactEval.passed)
    #expect(exactEval.issues.isEmpty)

    // 2. Regression (+1 in existing file) -> FAIL
    let regressed =
      exactViolations + [
        Violation(file: "Catbird/Features/Feed/A.swift", line: 5, column: 1, rule: .rawFont, message: "")
      ]
    let regEval = BudgetRatchet.evaluate(budget: baseline, violations: regressed, enforceShrink: true)
    #expect(!regEval.passed)
    #expect(
      regEval.issues.contains {
        $0.kind == .regression && $0.file == "Catbird/Features/Feed/A.swift" && $0.rule == "raw_font"
      })

    // 3. New file with >0 violations -> FAIL
    let newFile =
      exactViolations + [
        Violation(file: "Catbird/Features/Feed/BrandNew.swift", line: 10, column: 1, rule: .offGridSpacing, message: "")
      ]
    let newEval = BudgetRatchet.evaluate(budget: baseline, violations: newFile, enforceShrink: true)
    #expect(!newEval.passed)
    #expect(
      newEval.issues.contains { $0.kind == .newFileViolation && $0.file == "Catbird/Features/Feed/BrandNew.swift" })

    // 4. Unratcheted drop (fixed 1 violation in A.swift without updating budget) -> FAIL under enforceShrink
    let dropped = Array(exactViolations.dropFirst())
    let dropEval = BudgetRatchet.evaluate(budget: baseline, violations: dropped, enforceShrink: true)
    #expect(!dropEval.passed)
    #expect(dropEval.issues.contains { $0.kind == .unratchetedDrop && $0.file == "Catbird/Features/Feed/A.swift" })

    // 5. Scoped single-file check does not fail on untouched B.swift
    let scopedEval = BudgetRatchet.evaluate(
      budget: baseline,
      violations: exactViolations.filter { $0.file.hasSuffix("A.swift") },
      scopedFiles: ["Catbird/Features/Feed/A.swift"],
      enforceShrink: false
    )
    #expect(scopedEval.passed)

    // 6. Budget diff detects ceiling increases
    let bumpedBudget = DesignLintBudget(files: [
      "Catbird/Features/Feed/A.swift": ["raw_font": 4, "raw_color": 1],
      "Catbird/Features/Feed/B.swift": ["raw_spacing": 2]
    ])
    let increases = BudgetRatchet.budgetIncreases(from: baseline, to: bumpedBudget)
    #expect(increases.count == 1)
    #expect(increases.first?.file == "Catbird/Features/Feed/A.swift")
  }

  @Test("Ingests SwiftLint JSON violations with swiftlint. prefix")
  func swiftLintJSONIngestion() throws {
    let root = URL(fileURLWithPath: "/tmp/repo", isDirectory: true)
    let json = """
      [
        {
          "file": "/tmp/repo/Catbird/Features/Feed/Post.swift",
          "line": 42,
          "character": 9,
          "rule_id": "no_hardcoded_blue",
          "reason": "Use Color.accentColor"
        },
        {
          "file": "/tmp/repo/Catbird/Core/UI/Kit/CatbirdCard.swift",
          "line": 10,
          "character": 1,
          "rule_id": "no_hardcoded_blue",
          "reason": "Excluded"
        }
      ]
      """
    let parsed = try linter.parseSwiftLintJSON(Data(json.utf8), root: root)
    #expect(parsed.count == 1)
    #expect(parsed[0].file == "Catbird/Features/Feed/Post.swift")
    #expect(parsed[0].rule == "swiftlint.no_hardcoded_blue")
    #expect(parsed[0].line == 42)
  }

  // MARK: - j) obsolete_availability

  @Test(
    "Rejects obsolete #available and @available below iOS 18.0 / macOS 15.6 while accepting future-OS and non-OS attributes"
  )
  func obsoleteAvailabilityRules() {
    let src = """
      import Foundation

      @available(iOS 18.0, *)
      struct ObsoleteIOS18 {}

      @available(macOS 15.0, *)
      struct ObsoleteMacOS15 {}

      @available(iOS 18.0, macOS 15.0, macCatalyst 26.0, *)
      struct ObsoleteNonCatalystTarget {}

      @available(iOS 26.0, macOS 26.0, *)
      struct FutureOS26 {}

      @available(*, deprecated, message: "Use replacement")
      struct DeprecatedAPI {}

      @available(*, unavailable)
      struct UnavailableAPI {}

      func checkAvailability() {
          if #available(iOS 18.0, *) {
              _ = 1
          }
          if #available(iOS 17.4, macOS 14.4, *) {
              _ = 2
          }
          guard #available(iOS 18.0, macOS 15.6, *) else {
              return
          }
          if #available(iOS 26.0, *) {
              _ = 3
          }
          if #available(iOS 18.1, *) {
              _ = 4
          }
          if #available(anyAppleOS 26.0, *) {
              _ = 5
          }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/AvailabilitySample.swift")
    let availViolations = violations.filter { $0.rule == LintRuleID.obsoleteAvailability.rawValue }
    // Obsolete: @available(iOS 18.0, *), @available(macOS 15.0, *), @available(iOS 18.0, macOS 15.0, macCatalyst 26.0, *),
    // #available(iOS 18.0, *), #available(iOS 17.4, macOS 14.4, *), guard #available(iOS 18.0, macOS 15.6, *)
    #expect(availViolations.count == 6)

    // On Catalyst-enabled widget targets, macCatalyst 26.0 is a valid future-OS guard.
    let catalystSrc = """
      @available(iOS 18.0, macOS 15.0, macCatalyst 26.0, *)
      struct WidgetCatalystFuture {}
      """
    let widgetViolations = linter.lint(source: catalystSrc, relativePath: "CatbirdFeedWidget/Sample.swift")
    #expect(widgetViolations.filter { $0.rule == LintRuleID.obsoleteAvailability.rawValue }.isEmpty)
  }

  // MARK: - j) raw_error_copy

  @Test("Flags UI-facing localizedDescription leaks in state assignments, SwiftUI views, and String(localized:)")
  func rawErrorCopyFlagsUILeaks() {
    let src = """
      import SwiftUI
      struct S: View {
        @State var errorMessage: String?
        @State var draftSyncIssue: String?
        @State var loadState: LoadState = .idle
        enum LoadState { case idle, failed(String) }

        var body: some View {
          VStack {
            Text(error.localizedDescription)
            Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
            CatbirdNotice(tone: .error, message: Text(error.localizedDescription))
          }
        }

        func handle(_ error: Error) {
          errorMessage = error.localizedDescription
          draftSyncIssue = error.localizedDescription
          loadState = .failed(error.localizedDescription)
          _ = ToastItem(message: error.localizedDescription, icon: "exclamationmark.triangle.fill")
          errorMessage = String(localized: "Failed to save: \\(error.localizedDescription)", comment: "test")
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Feed/Views/Sample.swift")
    let errorCopyViolations = violations.filter { $0.rule == LintRuleID.rawErrorCopy.rawValue }
    #expect(errorCopyViolations.count == 8)
    #expect(errorCopyViolations.allSatisfy { $0.message.contains("UserFacingError") })
  }

  @Test(
    "Allows os.Logger calls, #Preview blocks, unit tests, control-flow checks, UserFacingError, and approved UserFacingLocalizedError domain errors"
  )
  func rawErrorCopyAllowsSafePatterns() {
    let src = """
      import OSLog
      import SwiftUI

      enum ApprovedDomainError: Error, UserFacingLocalizedError {
        case invalid
        var errorDescription: String? { "Invalid input." }
      }

      struct S: View {
        private let logger = Logger(subsystem: "blue.catbird", category: "Test")
        @State var errorMessage: String?

        var body: some View {
          Text(errorMessage ?? "")
        }

        func handle(_ error: Error, chatError: ChatManager.ChatError?, domainError: ApprovedDomainError) {
          logger.error("Request failed: \\(error.localizedDescription, privacy: .public)")
          Self.logger.warning("Retry failed: \\(error.localizedDescription)")
          print("Debug: \\(error.localizedDescription)")

          if error.localizedDescription.contains("cancelled") {
            return
          }

          errorMessage = UserFacingError.message(for: error, action: "load items")
          errorMessage = domainError.localizedDescription
          errorMessage = ApprovedDomainError.invalid.localizedDescription
          if let chatErr = chatError {
            errorMessage = chatErr.localizedDescription
          }
          if let domain = error as? ApprovedDomainError {
            errorMessage = domain.localizedDescription
          }
        }
      }

      #Preview {
        Text(NSError(domain: "test", code: 1).localizedDescription)
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Feed/Views/SafeSample.swift")
    let errorCopyViolations = violations.filter { $0.rule == LintRuleID.rawErrorCopy.rawValue }
    #expect(errorCopyViolations.isEmpty)

    // Unit test files are exempt
    let testSrc = """
      let errorMessage = error.localizedDescription
      """
    let testViolations = linter.lint(source: testSrc, relativePath: "CatbirdTests/SampleTests.swift")
    #expect(testViolations.filter { $0.rule == LintRuleID.rawErrorCopy.rawValue }.isEmpty)

    // #if DEBUG fixture and catalog files are exempt
    let fixtureViolations = linter.lint(source: testSrc, relativePath: "Catbird/App/SceneRuntimeFixture.swift")
    #expect(fixtureViolations.filter { $0.rule == LintRuleID.rawErrorCopy.rawValue }.isEmpty)

    let catalogViolations = linter.lint(
      source: testSrc, relativePath: "Catbird/Core/UI/Catalog/CatbirdCatalogHost.swift")
    #expect(catalogViolations.filter { $0.rule == LintRuleID.rawErrorCopy.rawValue }.isEmpty)
  }

  @Test("Flags custom inline-issue and load-state sinks with raw localizedDescription")
  func rawErrorCopyFlagsCustomInlineIssueAndLoadStateSinks() {
    let src = """
      import Foundation

      struct SampleInlineIssue {
          let title: String
          let message: String
      }

      struct SinkHost {
          var onLoadStateChange: ((LoadState) -> Void)?
          enum LoadState { case failed(String) }
          enum EmbedState { case error(String) }
          enum Trigger { case enter }

          func showComposerIssue(_ message: String) {}
          func transition(_ state: EmbedState, _ trigger: Trigger) {}

          func handle(_ error: Error) {
              _ = FirstInstallSetupInlineIssue(title: "Error", message: error.localizedDescription)
              _ = SampleInlineIssue(title: "Error", message: error.localizedDescription)
              showComposerIssue(error.localizedDescription)
              onLoadStateChange?(.failed(error.localizedDescription))
              transition(.error(error.localizedDescription), .enter)
          }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Tiles/Views/SinkSample.swift")
    let errorCopyViolations = violations.filter { $0.rule == LintRuleID.rawErrorCopy.rawValue }
    #expect(errorCopyViolations.count == 5)
    #expect(errorCopyViolations.allSatisfy { $0.message.contains("UserFacingError") })
  }

  // MARK: - k) unguarded_preview_provider

  @Test("Flags PreviewProvider declarations lacking an enclosing #if DEBUG directive")
  func unguardedPreviewProviderFlagsUnwrappedDeclarations() {
    let src = """
      import SwiftUI

      struct SampleView: View {
        var body: some View { Text("Hello") }
      }

      struct SampleView_Previews: PreviewProvider {
        static var previews: some View { SampleView() }
      }

      struct Qualified_Previews: SwiftUI.PreviewProvider {
        static var previews: some View { SampleView() }
      }

      struct ExtensionBackedPreview {}
      extension ExtensionBackedPreview: PreviewProvider {
        static var previews: some View { SampleView() }
      }

      #if os(iOS)
      struct PlatformOnly_Previews: PreviewProvider {
        static var previews: some View { SampleView() }
      }
      #endif

      #if !DEBUG
      struct ReleaseOnly_Previews: PreviewProvider {
        static var previews: some View { SampleView() }
      }
      #endif

      #if DEBUG || os(iOS)
      struct Disjunction_Previews: PreviewProvider {
        static var previews: some View { SampleView() }
      }
      #endif

      #if DEBUG
      struct GuardedInIf_Previews: PreviewProvider {
        static var previews: some View { SampleView() }
      }
      #else
      struct ElseBranch_Previews: PreviewProvider {
        static var previews: some View { SampleView() }
      }
      #endif
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Media/Views/Sample.swift")
    let previewViolations = violations.filter { $0.rule == LintRuleID.unguardedPreviewProvider.rawValue }
    // Unguarded: SampleView_Previews, Qualified_Previews, ExtensionBackedPreview,
    // PlatformOnly_Previews, ReleaseOnly_Previews, Disjunction_Previews, ElseBranch_Previews (7)
    #expect(previewViolations.count == 7)
    #expect(previewViolations.allSatisfy { $0.message.contains("#if DEBUG") })
  }

  @Test("Allows PreviewProvider declarations enclosed in #if DEBUG and ignores unrelated provider types")
  func unguardedPreviewProviderAllowsDebugGuardedDeclarations() {
    let src = """
      import SwiftUI

      struct SampleView: View {
        var body: some View { Text("Hello") }
      }

      #if DEBUG
      struct DirectDebug_Previews: PreviewProvider {
        static var previews: some View { SampleView() }
      }

      #if os(iOS)
      struct NestedDebug_Previews: SwiftUI.PreviewProvider {
        static var previews: some View { SampleView() }
      }
      #endif
      #endif

      #if DEBUG && os(iOS)
      struct CompoundDebugLeading_Previews: PreviewProvider {
        static var previews: some View { SampleView() }
      }
      #endif

      #if os(macOS) && DEBUG
      struct CompoundDebugTrailing_Previews: PreviewProvider {
        static var previews: some View { SampleView() }
      }
      #endif

      #if (DEBUG && os(iOS)) || (DEBUG && os(macOS))
      struct BothBranchesDebug_Previews: PreviewProvider {
        static var previews: some View { SampleView() }
      }
      #endif

      struct NonPreviewHelper {
        let handler: (() -> Void)? = nil
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Media/Views/SafeSample.swift")
    let previewViolations = violations.filter { $0.rule == LintRuleID.unguardedPreviewProvider.rawValue }
    #expect(previewViolations.isEmpty)
  }

  // MARK: - l) deprecated_foreground_color

  @Test(
    "Flags .foregroundColor(_:) calls including Text interpolation and ternaries while keeping raw_color active"
  )
  func deprecatedForegroundColorFlagsModifierCalls() {
    let src = """
      import SwiftUI
      struct S: View {
        let isHighlighted = true
        var body: some View {
          VStack {
            Text("single").foregroundColor(.secondary)
            Text("multiline")
              .foregroundColor(.primary)
            Text("prefix \\(Text("inner").foregroundColor(.secondary))")
            Text("ternary")
              .foregroundColor(isHighlighted ? .accentColor : .secondary)
            Text("raw-and-deprecated")
              .foregroundColor(.blue)
          }
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let deprecatedViolations = violations.filter {
      $0.rule == LintRuleID.deprecatedForegroundColor.rawValue
    }
    let rawColorViolations = violations.filter { $0.rule == LintRuleID.rawColor.rawValue }
    #expect(deprecatedViolations.count == 5)
    #expect(deprecatedViolations.allSatisfy { $0.message.contains(".foregroundStyle(_:)") })
    // Keep foregroundColor in colorBearingModifiers so raw_color still flags `.blue`
    #expect(rawColorViolations.count == 1)
  }

  @Test(
    "Allows .foregroundStyle(_:), NSAttributedString.Key.foregroundColor, comments, and reasoned suppression"
  )
  func deprecatedForegroundColorAllowsSafePatternsAndSuppression() {
    let src = """
      import SwiftUI
      import UIKit
      struct S: View {
        let attrs: [NSAttributedString.Key: Any] = [
          .foregroundColor: UIColor.label,
          NSAttributedString.Key.foregroundColor: UIColor.secondaryLabel,
        ]
        var body: some View {
          VStack {
            // .foregroundColor(.secondary)
            /*
             Text("commented").foregroundColor(.primary)
             */
            Text("ok").foregroundStyle(.secondary)
            Text("suppressed inline")
              .foregroundColor(.secondary) // design-lint:ignore deprecated_foreground_color -- reason: legacy edge case (DECISIONS.md)
            // design-lint:ignore:next deprecated_foreground_color -- reason: ShapeStyle inference issue (#123)
            Text("suppressed next")
              .foregroundColor(.primary)
            Text("suppressed next on modifier")
              // design-lint:ignore:next deprecated_foreground_color -- reason: ShapeStyle inference issue (#124)
              .foregroundColor(.primary)
          }
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/SafeSample.swift")
    let deprecatedViolations = violations.filter {
      $0.rule == LintRuleID.deprecatedForegroundColor.rawValue
    }
    // Line 18 has `design-lint:ignore:next` above `Text("suppressed next")`, while
    // `.foregroundColor(.primary)` is on line 19, so that one is NOT suppressed (1 violation),
    // whereas inline on modifier and `:next` directly above modifier ARE suppressed.
    #expect(deprecatedViolations.count == 1)
    #expect(deprecatedViolations[0].line == 19)
  }

  // MARK: - m) legacy_uiscreen_main & legacy_preview_provider & AdaptiveGlassEffect exemption

  @Test("Catches UIScreen.main while allowing windowScene?.screen and PlatformScreenInfo")
  func legacyUIScreenMainRule() {
    let src = """
      import UIKit
      final class Sample {
        func bad() -> CGFloat {
          let s = UIScreen.main.scale
          let h = UIKit.UIScreen.main.bounds.height
          return s + h
        }
        func good(view: UIView) -> Int {
          guard let screen = view.window?.windowScene?.screen else { return 60 }
          return PlatformScreenInfo.maximumFramesPerSecond(of: screen)
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Feed/Sample.swift")
    let screenViolations = violations.filter { $0.rule == LintRuleID.legacyUIScreenMain.rawValue }
    #expect(screenViolations.count == 2)
  }

  @Test("Catches PreviewProvider conformances while allowing #Preview and UIContextMenuContentPreviewProvider")
  func legacyPreviewProviderRule() {
    let src = """
      import SwiftUI
      import UIKit
      struct Legacy_Previews: PreviewProvider {
        static var previews: some View { Text("old") }
      }
      struct Qualified_Previews: SwiftUI.PreviewProvider {
        static var previews: some View { Text("old") }
      }
      final class MenuHelper {
        let previewProvider: UIContextMenuContentPreviewProvider = { nil }
      }
      #Preview("Modern") {
        Text("ok")
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Media/Sample.swift")
    let previewViolations = violations.filter { $0.rule == LintRuleID.legacyPreviewProvider.rawValue }
    #expect(previewViolations.count == 2)
  }

  @Test("Exempts Core/UI/AdaptiveGlassEffect.swift from legacy_material")
  func adaptiveGlassEffectExemption() {
    let src = """
      import SwiftUI
      private enum Fallback {
        static func mat() -> Material { .ultraThinMaterial }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Core/UI/AdaptiveGlassEffect.swift")
    #expect(violations.filter { $0.rule == LintRuleID.legacyMaterial.rawValue }.isEmpty)
  }

  // MARK: - n) raw_symbol_effect & raw_transition

  @Test(
    "Catches unguarded .symbolEffect and .contentTransition(.symbolEffect) outside Kit while allowing Kit modifiers and reduceMotion guards"
  )
  func rawSymbolEffectRules() {
    let src = """
      import SwiftUI
      struct S: View {
        @Environment(\\.accessibilityReduceMotion) var reduceMotion
        @State var count = 0
        var body: some View {
          VStack {
            Image(systemName: "star")
              .symbolEffect(.pulse)
            Image(systemName: "heart")
              .symbolEffect(.bounce, options: .speed(1.5), value: count)
            Image(systemName: "bookmark")
              .contentTransition(.symbolEffect(.replace))
            Image(systemName: "bell")
              .symbolEffect(.pulse, isActive: !reduceMotion)
            Image(systemName: "checkmark")
              .catbirdSymbolPulse()
              .catbirdSymbolBounce(value: count)
              .catbirdSymbolReplace()
          }
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let symbolViolations = violations.filter { $0.rule == LintRuleID.rawSymbolEffect.rawValue }
    #expect(symbolViolations.count == 3)

    // Catbird/Core/UI/Kit/ and Packages/CatbirdDesignSystem/ are exempt
    let kitViolations = linter.lint(source: src, relativePath: "Catbird/Core/UI/Kit/CatbirdTokens.swift")
    #expect(kitViolations.filter { $0.rule == LintRuleID.rawSymbolEffect.rawValue }.isEmpty)

    let pkgViolations = linter.lint(source: src, relativePath: "Packages/CatbirdDesignSystem/Sources/Tokens.swift")
    #expect(pkgViolations.filter { $0.rule == LintRuleID.rawSymbolEffect.rawValue }.isEmpty)
  }

  @Test(
    "Catches raw .transition calls outside Kit while allowing .catbirdTransition, .identity, .opacity, and reduceMotion guards"
  )
  func rawTransitionRules() {
    let src = """
      import SwiftUI
      import UIKit
      struct S: View {
        @Environment(\\.accessibilityReduceMotion) var reduceMotion
        var body: some View {
          VStack {
            Text("slide")
              .transition(.move(edge: .top).combined(with: .opacity))
            Text("asymmetric")
              .transition(.asymmetric(insertion: .move(edge: .top), removal: .opacity))
            Text("safeOpacity")
              .transition(.opacity)
            Text("safeIdentity")
              .transition(.identity)
            Text("safeGuard")
              .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
            Text("safeKit")
              .catbirdTransition(.move(edge: .top))
          }
        }
        func ui(_ view: UIView) {
          UIView.transition(with: view, duration: 0.2, options: .transitionCrossDissolve) {}
        }
      }
      """
    let violations = linter.lint(source: src, relativePath: "Catbird/Features/Test/Sample.swift")
    let transitionViolations = violations.filter { $0.rule == LintRuleID.rawTransition.rawValue }
    #expect(transitionViolations.count == 2)

    // Catbird/Core/UI/Kit/ and Packages/CatbirdDesignSystem/ are exempt
    let kitViolations = linter.lint(source: src, relativePath: "Catbird/Core/UI/Kit/CatbirdTokens.swift")
    #expect(kitViolations.filter { $0.rule == LintRuleID.rawTransition.rawValue }.isEmpty)

    let pkgViolations = linter.lint(source: src, relativePath: "Packages/CatbirdDesignSystem/Sources/Tokens.swift")
    #expect(pkgViolations.filter { $0.rule == LintRuleID.rawTransition.rawValue }.isEmpty)
  }

  @Test("Scopes widget primitive raw_corner_radius and raw_font exemptions to CatbirdSharedUI")
  func catbirdSharedUIPrimitiveExemptions() {
    let sharedUI = FileRuleExemptions.forPath(
      "Packages/CatbirdShared/Sources/CatbirdSharedUI/WidgetDesignPrimitives.swift"
    )
    #expect(sharedUI.exemptRules.contains(.rawCornerRadius))
    #expect(sharedUI.exemptRules.contains(.rawFont))
    #expect(!sharedUI.exemptRules.contains(.rawColor))

    let feedWidget = FileRuleExemptions.forPath("CatbirdFeedWidget/Shared/WidgetDesignSystem.swift")
    #expect(!feedWidget.exemptRules.contains(.rawCornerRadius))
    #expect(!feedWidget.exemptRules.contains(.rawFont))
    #expect(feedWidget.exemptRules.contains(.rawColor))

    let notifWidget = FileRuleExemptions.forPath(
      "CatbirdNotificationWidget/NotificationWidgetDesignSystem.swift"
    )
    #expect(!notifWidget.exemptRules.contains(.rawCornerRadius))
    #expect(!notifWidget.exemptRules.contains(.rawFont))
    #expect(notifWidget.exemptRules.contains(.rawColor))
  }
}
