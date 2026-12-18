//
//  FirstInstallSetupSheet.swift
//  Catbird
//
//  Single, concise post-login setup sheet covering Push Notifications, optional
//  Encrypted Chat, and optional Circles (only when the account's PDS supports Spaces).
//

import OSLog
import SwiftUI
import UserNotifications

// MARK: - Policy & Domain Models

/// Availability state of the Circles option in `FirstInstallSetupSheet`.
enum FirstInstallCirclesOptionMode: Equatable, Sendable {
  /// Account's PDS does not offer Circles/Spaces (e.g. standard `bsky.social`). Row is hidden.
  case hidden
  /// Circles are already confirmed supported for this account.
  case alreadyEnabled
  /// Account may use Circles after granting the Spaces OAuth permission. Continue asks for it
  /// on the same consent page as encrypted chat when both need permission.
  case needsAuthorization

  var isVisible: Bool {
    self != .hidden
  }
}

/// Which rows are actionable in `FirstInstallSetupSheet` for a given account.
struct FirstInstallSetupOptions: Equatable, Sendable {
  let showPushNotifications: Bool
  let showEncryptedChat: Bool
  let circlesMode: FirstInstallCirclesOptionMode

  var showCircles: Bool {
    circlesMode.isVisible
  }

  var hasAnyOption: Bool {
    showPushNotifications || showEncryptedChat || showCircles
  }

  /// Default toggle selections when the sheet opens: everything offered is on, so one tap on
  /// Continue sets the account up. Nothing happens until the user taps Continue.
  var defaultSelection: FirstInstallSetupSelection {
    FirstInstallSetupSelection(
      enablePushNotifications: showPushNotifications,
      enableEncryptedChat: showEncryptedChat,
      enableCircles: showCircles
    )
  }
}

/// Mutable user selections inside `FirstInstallSetupSheet`.
struct FirstInstallSetupSelection: Equatable, Sendable {
  var enablePushNotifications: Bool
  var enableEncryptedChat: Bool
  var enableCircles: Bool
}

/// Pure inputs used by `FirstInstallSetupPolicy` to decide whether to present, defer, or skip.
struct FirstInstallSetupEligibilityInput: Equatable, Sendable {
  let accountDID: String
  let alreadyCompleted: Bool
  let hasCompletedOnDevice: Bool
  let isWelcomeOnboardingShowing: Bool
  let hasCompletedWelcomeOnboarding: Bool
  let hasAcceptedCommunityStandards: Bool
  let isAutomatedTest: Bool
  let isTransitioningAccounts: Bool
  let allowsGeneralContent: Bool
  let hasActiveNuxAnnouncement: Bool
  let isCircleProbeFinished: Bool
  let notificationAuthorizationStatus: UNAuthorizationStatus
  let isMLSRuntimeAllowed: Bool
  let shouldPresentMLSIntro: Bool
  let circlesEnabled: Bool
  let circleSetupOffered: Bool

  init(
    accountDID: String,
    alreadyCompleted: Bool = false,
    hasCompletedOnDevice: Bool = false,
    isWelcomeOnboardingShowing: Bool = false,
    hasCompletedWelcomeOnboarding: Bool = true,
    hasAcceptedCommunityStandards: Bool = true,
    isAutomatedTest: Bool = false,
    isTransitioningAccounts: Bool = false,
    allowsGeneralContent: Bool = true,
    hasActiveNuxAnnouncement: Bool = false,
    isCircleProbeFinished: Bool = true,
    notificationAuthorizationStatus: UNAuthorizationStatus = .notDetermined,
    isMLSRuntimeAllowed: Bool = false,
    shouldPresentMLSIntro: Bool = true,
    circlesEnabled: Bool = false,
    circleSetupOffered: Bool = false
  ) {
    self.accountDID = accountDID
    self.alreadyCompleted = alreadyCompleted
    self.hasCompletedOnDevice = hasCompletedOnDevice
    self.isWelcomeOnboardingShowing = isWelcomeOnboardingShowing
    self.hasCompletedWelcomeOnboarding = hasCompletedWelcomeOnboarding
    self.hasAcceptedCommunityStandards = hasAcceptedCommunityStandards
    self.isAutomatedTest = isAutomatedTest
    self.isTransitioningAccounts = isTransitioningAccounts
    self.allowsGeneralContent = allowsGeneralContent
    self.hasActiveNuxAnnouncement = hasActiveNuxAnnouncement
    self.isCircleProbeFinished = isCircleProbeFinished
    self.notificationAuthorizationStatus = notificationAuthorizationStatus
    self.isMLSRuntimeAllowed = isMLSRuntimeAllowed
    self.shouldPresentMLSIntro = shouldPresentMLSIntro
    self.circlesEnabled = circlesEnabled
    self.circleSetupOffered = circleSetupOffered
  }
}

/// Outcome of evaluating `FirstInstallSetupEligibilityInput`.
enum FirstInstallSetupDecision: Equatable, Sendable {
  /// Setup has already been completed for this account.
  case alreadyCompleted
  /// A precondition is not yet satisfied (another startup sheet is active, test launch, etc.).
  case deferPresentation
  /// All preconditions pass, but no options are actionable; mark completed and skip silently.
  case skipAndMarkCompleted
  /// Present the setup sheet with these actionable options.
  case present(FirstInstallSetupOptions)
}

/// Presentation gating, persistence keys, and launch-environment detection for `FirstInstallSetupSheet`.
enum FirstInstallSetupPolicy {
  static let completionKeyPrefix = "blue.catbird.firstInstallSetup.completed."
  static let deviceCompletionKey = "blue.catbird.firstInstallSetup.completedOnDevice"

  /// Per-account completion key using `accountHash` when available, falling back to trimmed DID.
  static func completionKey(for accountDID: String, accountHash: String?) -> String? {
    if let accountHash {
      let trimmedHash = accountHash.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmedHash.isEmpty {
        return completionKeyPrefix + trimmedHash
      }
    }
    let trimmedDID = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDID.isEmpty else { return nil }
    return completionKeyPrefix + trimmedDID
  }

  static func hasCompleted(
    for accountDID: String,
    accountHash: String?,
    defaults: UserDefaults = .standard
  ) -> Bool {
    guard let key = completionKey(for: accountDID, accountHash: accountHash) else { return true }
    return defaults.bool(forKey: key)
  }

  /// Whether first-install setup has already been completed for any account on this device.
  static func hasCompletedOnDevice(defaults: UserDefaults = .standard) -> Bool {
    if defaults.bool(forKey: deviceCompletionKey) {
      return true
    }
    return defaults.dictionaryRepresentation().contains { key, value in
      key.hasPrefix(completionKeyPrefix) && (value as? Bool) == true
    }
  }

  static func markCompleted(
    for accountDID: String,
    accountHash: String?,
    defaults: UserDefaults = .standard
  ) {
    guard let key = completionKey(for: accountDID, accountHash: accountHash) else { return }
    defaults.set(true, forKey: key)
    defaults.set(true, forKey: deviceCompletionKey)
  }

  /// Detects XCUITests, unit tests, E2E harnesses, and Visual QA / fixture launch modes so
  /// automated suites are never blocked by the first-install setup sheet.
  static func isAutomatedLaunch(
    arguments: [String] = ProcessInfo.processInfo.arguments,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    defaults: UserDefaults = .standard
  ) -> Bool {
    if environment["XCTestConfigurationFilePath"] != nil
      || environment["XCTestSessionIdentifier"] != nil
      || environment["XCInjectBundleInto"] != nil
      || environment["CATBIRD_DISABLE_FIRST_INSTALL_SETUP"] == "1"
    {
      return true
    }

    if defaults.bool(forKey: "CatbirdKitGallery")
      || defaults.bool(forKey: "CatbirdWebTilesQA")
      || defaults.string(forKey: "CatbirdCatalog") != nil
    {
      return true
    }

    let suppressedArguments: Set<String> = [
      "--e2e-mode",
      "-UITestMode",
      "--ui-testing",
      "-SkipOnboarding",
      "-CatbirdKitGallery",
      "-CatbirdCatalog",
      "--catbird-catalog",
      "--web-tiles-qa",
      "--fixture-gallery",
    ]

    for argument in arguments {
      if suppressedArguments.contains(argument)
        || argument.hasSuffix("-ui-fixture")
        || argument.hasSuffix("-fixture")
      {
        return true
      }
    }

    return false
  }

  /// Evaluates whether the first-install setup sheet should present, defer, or mark completed.
  static func evaluate(_ input: FirstInstallSetupEligibilityInput) -> FirstInstallSetupDecision {
    guard !input.accountDID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return .deferPresentation
    }

    guard !input.alreadyCompleted else {
      return .alreadyCompleted
    }

    guard !input.isAutomatedTest,
          !input.isTransitioningAccounts,
          input.hasAcceptedCommunityStandards,
          input.hasCompletedWelcomeOnboarding,
          !input.isWelcomeOnboardingShowing,
          input.allowsGeneralContent,
          !input.hasActiveNuxAnnouncement
    else {
      return .deferPresentation
    }

    if input.hasCompletedOnDevice {
      return .skipAndMarkCompleted
    }

    let pushNotDetermined = input.notificationAuthorizationStatus == .notDetermined
    let shouldOfferMLS = !input.isMLSRuntimeAllowed && input.shouldPresentMLSIntro
    let circlesMode: FirstInstallCirclesOptionMode
    if input.circlesEnabled {
      circlesMode = .alreadyEnabled
    } else if input.circleSetupOffered {
      circlesMode = .needsAuthorization
    } else {
      circlesMode = .hidden
    }

    let options = FirstInstallSetupOptions(
      showPushNotifications: pushNotDetermined,
      showEncryptedChat: shouldOfferMLS,
      circlesMode: circlesMode
    )

    if options.hasAnyOption {
      return .present(options)
    }

    if !input.isCircleProbeFinished {
      return .deferPresentation
    }

    return .skipAndMarkCompleted
  }
}

// MARK: - Action Execution (Testable)

/// Injectable side-effect callbacks for `FirstInstallSetupExecutor`.
@MainActor
struct FirstInstallSetupActions {
  let enablePushNotifications: @MainActor () async -> Void
  let optInToMLSChat: @MainActor () async throws -> Void
  let optOutOfMLSChat: @MainActor () async throws -> Void
  let persistShowCirclesEntry: @MainActor (Bool) -> Void
  let enableCircles: @MainActor () async throws -> CircleEnablement.Outcome
  let markSetupCompleted: @MainActor () -> Void
  let isCurrentAccountStillActive: @MainActor () -> Bool

  init(
    enablePushNotifications: @escaping @MainActor () async -> Void,
    optInToMLSChat: @escaping @MainActor () async throws -> Void,
    optOutOfMLSChat: @escaping @MainActor () async throws -> Void,
    persistShowCirclesEntry: @escaping @MainActor (Bool) -> Void,
    enableCircles: @escaping @MainActor () async throws -> CircleEnablement.Outcome,
    markSetupCompleted: @escaping @MainActor () -> Void,
    isCurrentAccountStillActive: @escaping @MainActor () -> Bool = { true }
  ) {
    self.enablePushNotifications = enablePushNotifications
    self.optInToMLSChat = optInToMLSChat
    self.optOutOfMLSChat = optOutOfMLSChat
    self.persistShowCirclesEntry = persistShowCirclesEntry
    self.enableCircles = enableCircles
    self.markSetupCompleted = markSetupCompleted
    self.isCurrentAccountStillActive = isCurrentAccountStillActive
  }
}

/// Inline status message produced when a `Continue` action needs attention without losing state.
struct FirstInstallSetupInlineIssue: Equatable, Sendable {
  let tone: CatbirdTone
  let message: String
}

/// Result of running `Continue` or `Not Now` on `FirstInstallSetupSheet`.
enum FirstInstallSetupExecutionResult: Equatable, Sendable {
  /// Setup completed (or was superseded by an account switch); dismiss the sheet.
  case finished
  /// Setup completed and encrypted chat was just turned on: keep the sheet open on the backup
  /// page so the new backup gets protected (or an older one restored) before the sheet closes.
  case continueToBackup
  /// A non-cancellation error or inconclusive result occurred; keep the sheet open with an inline notice.
  case needsAttention(FirstInstallSetupInlineIssue)
}

/// Applies user choices from `FirstInstallSetupSheet` without triggering duplicate prompts on retry.
@MainActor
final class FirstInstallSetupExecutor {
  private let logger = Logger(subsystem: "blue.catbird", category: "FirstInstallSetup")
  private var didApplyPush = false
  private var appliedMLSChoice: Bool?
  private var didEnableEncryptedChat = false

  /// Dismisses immediately with zero OS prompts, zero MLS network calls, and zero Spaces OAuth calls.
  /// Encrypted chat stays undecided rather than turned off, so Messages offers it again the first
  /// time the person opens a chat.
  func performNotNow(actions: FirstInstallSetupActions) -> FirstInstallSetupExecutionResult {
    if actions.isCurrentAccountStillActive() {
      actions.markSetupCompleted()
    }
    return .finished
  }

  /// Applies the user's selected toggles in sequence and marks setup completed once done.
  func performContinue(
    options: FirstInstallSetupOptions,
    selection: FirstInstallSetupSelection,
    actions: FirstInstallSetupActions
  ) async -> FirstInstallSetupExecutionResult {
    guard actions.isCurrentAccountStillActive() else { return .finished }

    if options.showPushNotifications && selection.enablePushNotifications && !didApplyPush {
      await actions.enablePushNotifications()
      didApplyPush = true
      guard actions.isCurrentAccountStillActive() else { return .finished }
    }

    if options.showEncryptedChat && appliedMLSChoice != selection.enableEncryptedChat {
      do {
        if selection.enableEncryptedChat {
          try await actions.optInToMLSChat()
          didEnableEncryptedChat = true
        } else {
          try await actions.optOutOfMLSChat()
        }
        appliedMLSChoice = selection.enableEncryptedChat
      } catch is CancellationError {
        logger.debug("Encrypted chat setup cancelled during first-install setup")
        return .finished
      } catch {
        logger.error("Encrypted chat setup failed during first-install setup: \(error.localizedDescription)")
        let message =
          UserFacingError.message(
            for: error,
            action: String(
              localized: "set up encrypted chat",
              comment: "Action phrase when encrypted chat setup fails during onboarding")
          )
          ?? String(
            localized: "Couldn’t set up encrypted chat. Try again.",
            comment: "Fallback error when encrypted chat setup fails during onboarding")
        return .needsAttention(
          FirstInstallSetupInlineIssue(
            tone: .danger,
            message: message
          )
        )
      }
      guard actions.isCurrentAccountStillActive() else { return .finished }
    }

    if options.showCircles {
      actions.persistShowCirclesEntry(selection.enableCircles)

      if selection.enableCircles && options.circlesMode == .needsAuthorization {
        do {
          let outcome = try await actions.enableCircles()
          switch outcome {
          case .enabled:
            break
          case .cancelled:
            logger.info("User cancelled Spaces access prompt during first-install setup")
          case .superseded:
            return .finished
          case .unavailable, .unconfirmed:
            if let message = CircleEnablement.message(for: outcome) {
              return .needsAttention(
                FirstInstallSetupInlineIssue(
                  tone: .warning,
                  message: message
                )
              )
            }
          }
        } catch is CancellationError {
          logger.info("Spaces authorization cancelled during first-install setup")
        } catch {
          logger.error("Enabling Circles failed during first-install setup: \(error.localizedDescription)")
          let message =
            UserFacingError.message(
              for: error,
              action: String(
                localized: "enable Spaces", comment: "Action phrase when enabling Spaces fails during onboarding")
            )
            ?? String(
              localized: "Couldn’t enable Spaces. Try again.",
              comment: "Fallback error when enabling Spaces fails during onboarding")
          return .needsAttention(
            FirstInstallSetupInlineIssue(
              tone: .danger,
              message: message
            )
          )
        }
      }
    }

    guard actions.isCurrentAccountStillActive() else { return .finished }
    actions.markSetupCompleted()
    return didEnableEncryptedChat ? .continueToBackup : .finished
  }
}

// MARK: - Sheet View

/// Single post-login setup sheet for Push Notifications, optional Encrypted Chat, and optional Circles.
struct FirstInstallSetupSheet: View {
  let options: FirstInstallSetupOptions
  let onContinue: @MainActor (FirstInstallSetupSelection, FirstInstallSetupExecutor) async -> FirstInstallSetupExecutionResult
  let onNotNow: @MainActor (FirstInstallSetupExecutor) -> Void
  /// Closes the sheet after the backup page. Setup is already marked completed by then.
  let onFinishBackup: @MainActor () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  @State private var selection: FirstInstallSetupSelection
  @State private var isApplying = false
  @State private var inlineIssue: FirstInstallSetupInlineIssue?
  @State private var executor = FirstInstallSetupExecutor()
  @State private var isShowingBackupStep = false

  init(
    options: FirstInstallSetupOptions,
    onContinue: @escaping @MainActor (FirstInstallSetupSelection, FirstInstallSetupExecutor) async -> FirstInstallSetupExecutionResult,
    onNotNow: @escaping @MainActor (FirstInstallSetupExecutor) -> Void,
    onFinishBackup: @escaping @MainActor () -> Void
  ) {
    self.options = options
    self.onContinue = onContinue
    self.onNotNow = onNotNow
    self.onFinishBackup = onFinishBackup
    _selection = State(initialValue: options.defaultSelection)
  }

  var body: some View {
    Group {
      if isShowingBackupStep {
        FirstInstallBackupStepView(onFinish: onFinishBackup)
          .transition(.opacity)
      } else {
        setupOptionsPage
      }
    }
    .catbirdAnimation(MotionIntent.enter, value: isShowingBackupStep)
    .catbirdSheetChrome(detents: [.large], dragIndicator: .visible, cornerRadius: .xl)
    .modifier(FirstInstallSetupSheetFrame())
    .interactiveDismissDisabled()
  }

  private var setupOptionsPage: some View {
    ScrollView {
      VStack(spacing: Space.xxl) {
        headerSection
        optionsCard

        if let inlineIssue {
          CatbirdNotice(
            tone: inlineIssue.tone,
            message: Text(inlineIssue.message)
          )
          .accessibilityIdentifier("firstInstallSetup.inlineNotice")
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.xxl)
      .padding(.bottom, Space.xxl)
    }
    .scrollIndicators(.hidden)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      footerSection
    }
    .catbirdAnimation(MotionIntent.enter, value: inlineIssue)
  }

  // MARK: - Subviews

  private var headerSection: some View {
    VStack(spacing: Space.md) {
      ZStack {
        Radius.lg.shape
          .fill(BrandGradient.current(theme: catbirdTheme))
          .frame(width: AvatarSize.xl, height: AvatarSize.xl)
          .catbirdElevation(.raised)

        Image(systemName: "sparkles")
          .catbirdSymbol(.prominent, weight: .semibold, renderingMode: .monochrome)
          .foregroundStyle(catbirdTheme.onAccent)
      }
      .accessibilityHidden(true)

      VStack(spacing: Space.sm) {
        Text("Set up Catbird")
          .appFont(AppTextRole.title2.weight(.bold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("firstInstallSetup.title")

        Text("Choose what you’d like to turn on. You can change these anytime in Settings.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity)
  }

  private var optionsCard: some View {
    VStack(spacing: 0) {
      if options.showPushNotifications {
        FirstInstallSetupOptionRow(
          systemImage: "bell.badge.fill",
          iconColor: catbirdTheme.accentChrome,
          title: "Push Notifications",
          subtitle: "Replies, mentions, and messages.",
          isOn: $selection.enablePushNotifications,
          isDisabled: isApplying,
          accessibilityIdentifier: "firstInstallSetup.toggle.push"
        )
      }

      if options.showPushNotifications && (options.showEncryptedChat || options.showCircles) {
        CatbirdHairline(extent: .contentInset(Space.lg))
      }

      if options.showEncryptedChat {
        FirstInstallSetupOptionRow(
          systemImage: "lock.shield.fill",
          iconColor: catbirdTheme.semantic(.encryptionShield),
          title: "Encrypted Chat",
          subtitle: "End-to-end encrypted conversations alongside Bluesky messages. Creates encryption keys for this device.",
          isOn: $selection.enableEncryptedChat,
          isDisabled: isApplying,
          accessibilityIdentifier: "firstInstallSetup.toggle.encryptedChat"
        )
      }

      if options.showEncryptedChat && options.showCircles {
        CatbirdHairline(extent: .contentInset(Space.lg))
      }

      if options.showCircles {
        FirstInstallSetupOptionRow(
          systemImage: "person.2.circle.fill",
          iconColor: catbirdTheme.accentChrome,
          title: "Circles",
          subtitle: circlesSubtitle,
          isOn: $selection.enableCircles,
          isDisabled: isApplying,
          accessibilityIdentifier: "firstInstallSetup.toggle.circles"
        )
      }
    }
    .catbirdCard(.embed, radius: .lg)
  }

  private var circlesSubtitle: LocalizedStringKey {
    switch options.circlesMode {
    case .needsAuthorization:
      return "Private feeds and shared spaces with close groups. Requires granting Spaces access."
    case .alreadyEnabled, .hidden:
      return "Private feeds and shared spaces with close groups."
    }
  }

  private var footerSection: some View {
    VStack(spacing: 0) {
      CatbirdHairline(extent: .fullWidth)

      VStack(spacing: Space.sm) {
        Button(action: handleContinue) {
          Text("Continue")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isApplying))
        .disabled(isApplying)
        .accessibilityIdentifier("firstInstallSetup.continue")

        Button(action: handleNotNow) {
          Text("Not Now")
        }
        .buttonStyle(.catbird(.quiet, size: .lg, fullWidth: true))
        .disabled(isApplying)
        .accessibilityIdentifier("firstInstallSetup.notNow")
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)
      .padding(.bottom, Space.lg)
    }
    .background(catbirdTheme.surface(.canvas))
  }

  // MARK: - Actions

  private func handleContinue() {
    guard !isApplying else { return }
    isApplying = true
    inlineIssue = nil
    let chosenSelection = selection
    let activeExecutor = executor

    Task { @MainActor in
      let result = await onContinue(chosenSelection, activeExecutor)
      switch result {
      case .finished:
        isApplying = false
      case .continueToBackup:
        isApplying = false
        isShowingBackupStep = true
      case .needsAttention(let issue):
        inlineIssue = issue
        isApplying = false
      }
    }
  }

  private func handleNotNow() {
    guard !isApplying else { return }
    onNotNow(executor)
  }
}

// MARK: - Option Row

private struct FirstInstallSetupOptionRow: View {
  let systemImage: String
  let iconColor: Color
  let title: LocalizedStringKey
  let subtitle: LocalizedStringKey
  @Binding var isOn: Bool
  let isDisabled: Bool
  let accessibilityIdentifier: String

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    Toggle(isOn: $isOn) {
      HStack(alignment: .top, spacing: Space.md) {
        ZStack {
          Radius.md.shape
            .fill(catbirdTheme.surface(.elevated))
            .frame(width: AvatarSize.md, height: AvatarSize.md)

          Image(systemName: systemImage)
            .catbirdSymbol(.row, weight: .semibold, renderingMode: .monochrome)
            .foregroundStyle(iconColor)
        }
        .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.xs) {
          Text(title)
            .appFont(AppTextRole.body.weight(.semibold))
            .foregroundStyle(catbirdTheme.text(.primary))

          Text(subtitle)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.trailing, Space.sm)
    }
    .toggleStyle(.switch)
    .tint(catbirdTheme.accentChrome)
    .disabled(isDisabled)
    .padding(Space.lg)
    .frame(minHeight: ControlHeight.minHitTarget)
    .accessibilityIdentifier(accessibilityIdentifier)
  }
}

// MARK: - Platform Sheet Sizing

private struct FirstInstallSetupSheetFrame: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
    content.frame(minWidth: 440, idealWidth: 480, minHeight: 460, idealHeight: 540)
    #else
    content
    #endif
  }
}
