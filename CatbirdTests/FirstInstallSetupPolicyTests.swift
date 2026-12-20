import CatbirdMLSCore
import Foundation
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
import UserNotifications
@testable import Catbird

@Suite("First-install setup policy and execution", .serialized)
@MainActor
struct FirstInstallSetupPolicyTests {
  private struct IsolatedDefaults {
    let appGroupName = "FirstInstallSetup-group-\(UUID().uuidString)"
    let standardName = "FirstInstallSetup-standard-\(UUID().uuidString)"
    let appGroup: UserDefaults
    let standard: UserDefaults

    init() {
      appGroup = UserDefaults(suiteName: appGroupName)!
      standard = UserDefaults(suiteName: standardName)!
    }

    func settings() -> ExperimentalSettings {
      ExperimentalSettings(appGroupDefaults: appGroup, standardDefaults: standard)
    }

    func cleanup() {
      appGroup.removePersistentDomain(forName: appGroupName)
      standard.removePersistentDomain(forName: standardName)
    }
  }

  private static func freshDID(_ label: String) -> String {
    let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
    return "did:plc:\(label)\(suffix)"
  }

  // MARK: - Completion Persistence Keys

  @Test("Per-account completion key prefers account hash and falls back to trimmed DID")
  func completionKeyUsesAccountHashOrDIDFallback() throws {
    let store = IsolatedDefaults()
    defer { store.cleanup() }
    let did = Self.freshDID("key")
    let hash = try MLSAppGroupStorage.accountDidHash(for: did)

    #expect(
      FirstInstallSetupPolicy.completionKey(for: did, accountHash: hash)
        == "blue.catbird.firstInstallSetup.completed.\(hash)"
    )
    #expect(
      FirstInstallSetupPolicy.completionKey(for: "  \(did)  ", accountHash: nil)
        == "blue.catbird.firstInstallSetup.completed.\(did)"
    )
    #expect(FirstInstallSetupPolicy.completionKey(for: "   ", accountHash: nil) == nil)
  }

  @Test("Completion state is isolated per signed-in account")
  func completionStateIsPerAccount() throws {
    let store = IsolatedDefaults()
    defer { store.cleanup() }
    let didA = Self.freshDID("accounta")
    let didB = Self.freshDID("accountb")
    let hashA = try MLSAppGroupStorage.accountDidHash(for: didA)
    let hashB = try MLSAppGroupStorage.accountDidHash(for: didB)

    #expect(!FirstInstallSetupPolicy.hasCompleted(for: didA, accountHash: hashA, defaults: store.standard))
    #expect(!FirstInstallSetupPolicy.hasCompleted(for: didB, accountHash: hashB, defaults: store.standard))

    FirstInstallSetupPolicy.markCompleted(for: didA, accountHash: hashA, defaults: store.standard)

    #expect(FirstInstallSetupPolicy.hasCompleted(for: didA, accountHash: hashA, defaults: store.standard))
    #expect(!FirstInstallSetupPolicy.hasCompleted(for: didB, accountHash: hashB, defaults: store.standard))
    #expect(FirstInstallSetupPolicy.hasCompletedOnDevice(defaults: store.standard))
  }

  @Test("Device-level completion skips FirstInstallSetupSheet for secondary accounts without mutating MLS intro state")
  func deviceCompletionSkipsSecondaryAccountWithoutMutatingMLS() throws {
    let store = IsolatedDefaults()
    defer { store.cleanup() }
    let settings = store.settings()
    let didA = Self.freshDID("primary")
    let didB = Self.freshDID("secondary")
    let hashA = try MLSAppGroupStorage.accountDidHash(for: didA)
    let hashB = try MLSAppGroupStorage.accountDidHash(for: didB)

    // Fresh device has not completed setup yet.
    #expect(!FirstInstallSetupPolicy.hasCompletedOnDevice(defaults: store.standard))

    let primaryDecision = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: didA,
        alreadyCompleted: false,
        hasCompletedOnDevice: FirstInstallSetupPolicy.hasCompletedOnDevice(defaults: store.standard),
        notificationAuthorizationStatus: .notDetermined,
        isMLSRuntimeAllowed: false,
        shouldPresentMLSIntro: settings.shouldPresentMLSIntro(for: didA)
      )
    )
    #expect(
      primaryDecision == .present(
        FirstInstallSetupOptions(
          showPushNotifications: true,
          showEncryptedChat: true,
          circlesMode: .hidden
        )
      )
    )

    // Primary account completes setup -> device completion is recorded.
    FirstInstallSetupPolicy.markCompleted(for: didA, accountHash: hashA, defaults: store.standard)
    #expect(FirstInstallSetupPolicy.hasCompletedOnDevice(defaults: store.standard))

    // Secondary account signs in on the configured device -> skips setup and marks per-account completed.
    let secondaryDecision = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: didB,
        alreadyCompleted: FirstInstallSetupPolicy.hasCompleted(for: didB, accountHash: hashB, defaults: store.standard),
        hasCompletedOnDevice: FirstInstallSetupPolicy.hasCompletedOnDevice(defaults: store.standard),
        notificationAuthorizationStatus: .notDetermined,
        isMLSRuntimeAllowed: settings.isMLSRuntimeAllowed(for: didB),
        shouldPresentMLSIntro: settings.shouldPresentMLSIntro(for: didB),
        circlesEnabled: true
      )
    )
    #expect(secondaryDecision == .skipAndMarkCompleted)

    // Deferral preconditions still take precedence over device completion.
    let deferredSecondary = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: didB,
        alreadyCompleted: false,
        hasCompletedOnDevice: true,
        hasAcceptedCommunityStandards: false
      )
    )
    #expect(deferredSecondary == .deferPresentation)

    // Marking the secondary account completed must leave its Encrypted Chat intro untouched.
    FirstInstallSetupPolicy.markCompleted(for: didB, accountHash: hashB, defaults: store.standard)
    #expect(FirstInstallSetupPolicy.hasCompleted(for: didB, accountHash: hashB, defaults: store.standard))
    #expect(settings.isMLSChatEnabled(for: didB))
    #expect(!settings.isMLSUserDisabled(for: didB))
    #expect(settings.shouldPresentMLSIntro(for: didB))
    #expect(!settings.isMLSRuntimeAllowed(for: didB))
  }

  @Test("Legacy per-account completion key backfills device-level completion on upgraded devices")
  func legacyPerAccountKeyBackfillsDeviceCompletion() throws {
    let store = IsolatedDefaults()
    defer { store.cleanup() }
    let didA = Self.freshDID("legacy")
    let hashA = try MLSAppGroupStorage.accountDidHash(for: didA)
    let legacyKey = try #require(FirstInstallSetupPolicy.completionKey(for: didA, accountHash: hashA))

    #expect(!FirstInstallSetupPolicy.hasCompletedOnDevice(defaults: store.standard))
    store.standard.set(true, forKey: legacyKey)
    #expect(FirstInstallSetupPolicy.hasCompletedOnDevice(defaults: store.standard))
  }

  // MARK: - Presentation Gating

  @Test("Already-completed accounts never present the setup sheet again")
  func alreadyCompletedDoesNotPresent() {
    let decision = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: Self.freshDID("done"),
        alreadyCompleted: true,
        notificationAuthorizationStatus: .notDetermined,
        isMLSRuntimeAllowed: false,
        shouldPresentMLSIntro: true,
        circlesEnabled: true
      )
    )

    #expect(decision == .alreadyCompleted)
  }

  @Test("Startup sheets, automated tests, and transition states defer presentation without marking completed")
  func blockingConditionsDeferPresentation() {
    let did = Self.freshDID("defer")

    #expect(
      FirstInstallSetupPolicy.evaluate(
        FirstInstallSetupEligibilityInput(accountDID: "", notificationAuthorizationStatus: .notDetermined)
      ) == .deferPresentation
    )
    #expect(
      FirstInstallSetupPolicy.evaluate(
        FirstInstallSetupEligibilityInput(accountDID: did, isWelcomeOnboardingShowing: true)
      ) == .deferPresentation
    )
    #expect(
      FirstInstallSetupPolicy.evaluate(
        FirstInstallSetupEligibilityInput(accountDID: did, hasCompletedWelcomeOnboarding: false)
      ) == .deferPresentation
    )
    #expect(
      FirstInstallSetupPolicy.evaluate(
        FirstInstallSetupEligibilityInput(accountDID: did, hasAcceptedCommunityStandards: false)
      ) == .deferPresentation
    )
    #expect(
      FirstInstallSetupPolicy.evaluate(
        FirstInstallSetupEligibilityInput(accountDID: did, isAutomatedTest: true)
      ) == .deferPresentation
    )
    #expect(
      FirstInstallSetupPolicy.evaluate(
        FirstInstallSetupEligibilityInput(accountDID: did, isTransitioningAccounts: true)
      ) == .deferPresentation
    )
    #expect(
      FirstInstallSetupPolicy.evaluate(
        FirstInstallSetupEligibilityInput(accountDID: did, allowsGeneralContent: false)
      ) == .deferPresentation
    )
    #expect(
      FirstInstallSetupPolicy.evaluate(
        FirstInstallSetupEligibilityInput(accountDID: did, hasActiveNuxAnnouncement: true)
      ) == .deferPresentation
    )
  }

  @Test("When no options are actionable, defers until circle probe finishes and then skips and marks completed")
  func noActionableOptionsSkipsSilentlyAfterProbeFinishes() {
    let did = Self.freshDID("nothing")

    let whileProbing = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: did,
        isCircleProbeFinished: false,
        notificationAuthorizationStatus: .authorized,
        isMLSRuntimeAllowed: true,
        shouldPresentMLSIntro: false,
        circlesEnabled: false,
        circleSetupOffered: false
      )
    )
    #expect(whileProbing == .deferPresentation)

    let afterProbe = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: did,
        isCircleProbeFinished: true,
        notificationAuthorizationStatus: .authorized,
        isMLSRuntimeAllowed: true,
        shouldPresentMLSIntro: false,
        circlesEnabled: false,
        circleSetupOffered: false
      )
    )
    #expect(afterProbe == .skipAndMarkCompleted)

    let deniedPushAlreadySeenIntro = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: did,
        isCircleProbeFinished: true,
        notificationAuthorizationStatus: .denied,
        isMLSRuntimeAllowed: false,
        shouldPresentMLSIntro: false,
        circlesEnabled: false,
        circleSetupOffered: false
      )
    )
    #expect(deniedPushAlreadySeenIntro == .skipAndMarkCompleted)
  }

  @Test("Presents 1, 2, or 3 actionable rows depending on push, encrypted chat, and Spaces availability")
  func presentsOneTwoOrThreeActionableRows() {
    let did = Self.freshDID("rows")

    // 1 row: Push only
    let pushOnly = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: did,
        notificationAuthorizationStatus: .notDetermined,
        isMLSRuntimeAllowed: true,
        shouldPresentMLSIntro: false,
        circlesEnabled: false,
        circleSetupOffered: false
      )
    )
    #expect(
      pushOnly == .present(
        FirstInstallSetupOptions(
          showPushNotifications: true,
          showEncryptedChat: false,
          circlesMode: .hidden
        )
      )
    )

    // 1 row: Encrypted Chat only
    let mlsOnly = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: did,
        notificationAuthorizationStatus: .authorized,
        isMLSRuntimeAllowed: false,
        shouldPresentMLSIntro: true,
        circlesEnabled: false,
        circleSetupOffered: false
      )
    )
    #expect(
      mlsOnly == .present(
        FirstInstallSetupOptions(
          showPushNotifications: false,
          showEncryptedChat: true,
          circlesMode: .hidden
        )
      )
    )

    // 1 row: Circles only
    let circlesOnly = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: did,
        notificationAuthorizationStatus: .authorized,
        isMLSRuntimeAllowed: true,
        shouldPresentMLSIntro: false,
        circlesEnabled: false,
        circleSetupOffered: true
      )
    )
    #expect(
      circlesOnly == .present(
        FirstInstallSetupOptions(
          showPushNotifications: false,
          showEncryptedChat: false,
          circlesMode: .needsAuthorization
        )
      )
    )

    // 2 rows: Standard Bluesky account (Push + Encrypted Chat; Circles hidden)
    let standardAccount = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: did,
        notificationAuthorizationStatus: .notDetermined,
        isMLSRuntimeAllowed: false,
        shouldPresentMLSIntro: true,
        circlesEnabled: false,
        circleSetupOffered: false
      )
    )
    #expect(
      standardAccount == .present(
        FirstInstallSetupOptions(
          showPushNotifications: true,
          showEncryptedChat: true,
          circlesMode: .hidden
        )
      )
    )

    // 3 rows: Spaces-capable account needing authorization
    let spacesSetupAccount = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: did,
        notificationAuthorizationStatus: .notDetermined,
        isMLSRuntimeAllowed: false,
        shouldPresentMLSIntro: true,
        circlesEnabled: false,
        circleSetupOffered: true
      )
    )
    #expect(
      spacesSetupAccount == .present(
        FirstInstallSetupOptions(
          showPushNotifications: true,
          showEncryptedChat: true,
          circlesMode: .needsAuthorization
        )
      )
    )

    // 3 rows: Spaces-capable account already enabled
    let spacesEnabledAccount = FirstInstallSetupPolicy.evaluate(
      FirstInstallSetupEligibilityInput(
        accountDID: did,
        notificationAuthorizationStatus: .notDetermined,
        isMLSRuntimeAllowed: false,
        shouldPresentMLSIntro: true,
        circlesEnabled: true,
        circleSetupOffered: false
      )
    )
    #expect(
      spacesEnabledAccount == .present(
        FirstInstallSetupOptions(
          showPushNotifications: true,
          showEncryptedChat: true,
          circlesMode: .alreadyEnabled
        )
      )
    )
  }

  // MARK: - Default Toggle States

  @Test("Default toggles: everything offered starts on, so one Continue sets the account up")
  func defaultToggleStatesMatchSpec() {
    let standard = FirstInstallSetupOptions(
      showPushNotifications: true,
      showEncryptedChat: true,
      circlesMode: .hidden
    )
    #expect(!standard.showCircles)
    #expect(
      standard.defaultSelection == FirstInstallSetupSelection(
        enablePushNotifications: true,
        enableEncryptedChat: true,
        enableCircles: false
      )
    )

    let spacesNeedsAuth = FirstInstallSetupOptions(
      showPushNotifications: true,
      showEncryptedChat: true,
      circlesMode: .needsAuthorization
    )
    #expect(spacesNeedsAuth.showCircles)
    #expect(
      spacesNeedsAuth.defaultSelection == FirstInstallSetupSelection(
        enablePushNotifications: true,
        enableEncryptedChat: true,
        enableCircles: true
      )
    )

    let spacesEnabled = FirstInstallSetupOptions(
      showPushNotifications: true,
      showEncryptedChat: true,
      circlesMode: .alreadyEnabled
    )
    #expect(spacesEnabled.showCircles)
    #expect(
      spacesEnabled.defaultSelection == FirstInstallSetupSelection(
        enablePushNotifications: true,
        enableEncryptedChat: true,
        enableCircles: true
      )
    )

    let pushAlreadyDetermined = FirstInstallSetupOptions(
      showPushNotifications: false,
      showEncryptedChat: true,
      circlesMode: .hidden
    )
    #expect(!pushAlreadyDetermined.defaultSelection.enablePushNotifications)
    #expect(pushAlreadyDetermined.defaultSelection.enableEncryptedChat)

    let chatAlreadyDecided = FirstInstallSetupOptions(
      showPushNotifications: true,
      showEncryptedChat: false,
      circlesMode: .hidden
    )
    #expect(!chatAlreadyDecided.defaultSelection.enableEncryptedChat)
  }

  // MARK: - Automated Launch Detection

  @Test("Automated test, E2E, and Visual QA fixture launches suppress presentation while normal launches allow it")
  func automatedLaunchDetection() {
    let store = IsolatedDefaults()
    defer { store.cleanup() }

    #expect(
      !FirstInstallSetupPolicy.isAutomatedLaunch(
        arguments: ["/Applications/Catbird.app/Catbird"],
        environment: [:],
        defaults: store.standard
      )
    )
    #expect(
      FirstInstallSetupPolicy.isAutomatedLaunch(
        arguments: [],
        environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"],
        defaults: store.standard
      )
    )
    #expect(
      FirstInstallSetupPolicy.isAutomatedLaunch(
        arguments: ["--e2e-mode"],
        environment: [:],
        defaults: store.standard
      )
    )
    #expect(
      FirstInstallSetupPolicy.isAutomatedLaunch(
        arguments: ["-UITestMode", "true"],
        environment: [:],
        defaults: store.standard
      )
    )
    #expect(
      FirstInstallSetupPolicy.isAutomatedLaunch(
        arguments: ["-CatbirdCatalog", "kit"],
        environment: [:],
        defaults: store.standard
      )
    )
    #expect(
      FirstInstallSetupPolicy.isAutomatedLaunch(
        arguments: ["--settings-ui-fixture"],
        environment: [:],
        defaults: store.standard
      )
    )

    store.standard.set(true, forKey: "CatbirdKitGallery")
    #expect(
      FirstInstallSetupPolicy.isAutomatedLaunch(
        arguments: [],
        environment: [:],
        defaults: store.standard
      )
    )
  }

  // MARK: - Continue vs Not Now Side Effects

  @Test("Not Now marks setup completed and triggers zero push, MLS, or Circles side effects")
  func notNowTriggersZeroSideEffectsAndDefersMLSIntro() throws {
    let store = IsolatedDefaults()
    defer { store.cleanup() }
    let settings = store.settings()
    let did = Self.freshDID("notnow")
    let hash = try MLSAppGroupStorage.accountDidHash(for: did)

    var pushCalls = 0
    var mlsOptInCalls = 0
    var mlsOptOutCalls = 0
    var circlesEntryWrites: [Bool] = []
    var circlesEnableCalls = 0

    let actions = FirstInstallSetupActions(
      enablePushNotifications: { pushCalls += 1 },
      optInToMLSChat: {
        mlsOptInCalls += 1
        settings.enableMLSChat(for: did)
      },
      optOutOfMLSChat: {
        mlsOptOutCalls += 1
        settings.disableMLSChat(for: did)
      },
      persistShowCirclesEntry: { value in
        circlesEntryWrites.append(value)
        store.standard.set(value, forKey: FeedsDrawerPreferences.showCirclesEntryKey)
      },
      enableCircles: {
        circlesEnableCalls += 1
        return .enabled
      },
      markSetupCompleted: {
        FirstInstallSetupPolicy.markCompleted(for: did, accountHash: hash, defaults: store.standard)
      }
    )

    let executor = FirstInstallSetupExecutor()
    let result = executor.performNotNow(actions: actions)

    #expect(result == .finished)
    #expect(pushCalls == 0)
    #expect(mlsOptInCalls == 0)
    #expect(mlsOptOutCalls == 0)
    #expect(circlesEntryWrites.isEmpty)
    #expect(circlesEnableCalls == 0)
    #expect(store.standard.object(forKey: FeedsDrawerPreferences.showCirclesEntryKey) == nil)
    #expect(FirstInstallSetupPolicy.hasCompleted(for: did, accountHash: hash, defaults: store.standard))
    // MLS intro remains deferred so Messages tab will still show MLSIntroSheet if opened later.
    #expect(settings.shouldPresentMLSIntro(for: did))
    #expect(!settings.isMLSRuntimeAllowed(for: did))
  }

  @Test("Continue with Push ON and Encrypted Chat ON opts into MLS and skips future MLSIntroSheet")
  func continueWithPushAndEncryptedChatOn() async throws {
    let store = IsolatedDefaults()
    defer { store.cleanup() }
    let settings = store.settings()
    let did = Self.freshDID("optin")
    let hash = try MLSAppGroupStorage.accountDidHash(for: did)

    var events: [String] = []
    let options = FirstInstallSetupOptions(
      showPushNotifications: true,
      showEncryptedChat: true,
      circlesMode: .hidden
    )
    let selection = FirstInstallSetupSelection(
      enablePushNotifications: true,
      enableEncryptedChat: true,
      enableCircles: false
    )

    let actions = FirstInstallSetupActions(
      enablePushNotifications: { events.append("push") },
      optInToMLSChat: {
        events.append("mlsOptIn")
        settings.enableMLSChat(for: did)
      },
      optOutOfMLSChat: {
        events.append("mlsOptOut")
        settings.disableMLSChat(for: did)
      },
      persistShowCirclesEntry: { events.append("circlesEntry:\($0)") },
      enableCircles: {
        events.append("circlesEnable")
        return .enabled
      },
      markSetupCompleted: {
        events.append("completed")
        FirstInstallSetupPolicy.markCompleted(for: did, accountHash: hash, defaults: store.standard)
      }
    )

    let executor = FirstInstallSetupExecutor()
    let result = await executor.performContinue(options: options, selection: selection, actions: actions)

    #expect(result == .continueToBackup)
    #expect(events == ["push", "mlsOptIn", "completed"])
    #expect(settings.isMLSRuntimeAllowed(for: did))
    #expect(!settings.shouldPresentMLSIntro(for: did))
    #expect(FirstInstallSetupPolicy.hasCompleted(for: did, accountHash: hash, defaults: store.standard))
  }

  @Test("Continue with Push OFF and Encrypted Chat OFF skips OS prompt and opts out of MLS")
  func continueWithPushOffAndEncryptedChatOff() async throws {
    let store = IsolatedDefaults()
    defer { store.cleanup() }
    let settings = store.settings()
    let did = Self.freshDID("optout")
    let hash = try MLSAppGroupStorage.accountDidHash(for: did)

    var events: [String] = []
    let options = FirstInstallSetupOptions(
      showPushNotifications: true,
      showEncryptedChat: true,
      circlesMode: .hidden
    )
    let selection = FirstInstallSetupSelection(
      enablePushNotifications: false,
      enableEncryptedChat: false,
      enableCircles: false
    )

    let actions = FirstInstallSetupActions(
      enablePushNotifications: { events.append("push") },
      optInToMLSChat: {
        events.append("mlsOptIn")
        settings.enableMLSChat(for: did)
      },
      optOutOfMLSChat: {
        events.append("mlsOptOut")
        settings.disableMLSChat(for: did)
      },
      persistShowCirclesEntry: { events.append("circlesEntry:\($0)") },
      enableCircles: {
        events.append("circlesEnable")
        return .enabled
      },
      markSetupCompleted: {
        events.append("completed")
        FirstInstallSetupPolicy.markCompleted(for: did, accountHash: hash, defaults: store.standard)
      }
    )

    let executor = FirstInstallSetupExecutor()
    let result = await executor.performContinue(options: options, selection: selection, actions: actions)

    #expect(result == .finished)
    #expect(events == ["mlsOptOut", "completed"])
    #expect(settings.isMLSUserDisabled(for: did))
    #expect(!settings.isMLSRuntimeAllowed(for: did))
    #expect(!settings.shouldPresentMLSIntro(for: did))
    #expect(FirstInstallSetupPolicy.hasCompleted(for: did, accountHash: hash, defaults: store.standard))
  }

  @Test("Continue on Spaces account persists drawer toggle and only authorizes Spaces when toggled ON and needed")
  func continueWithCirclesModes() async throws {
    let store = IsolatedDefaults()
    defer { store.cleanup() }

    // Case 1: needsAuthorization + toggled OFF → persists false, zero OAuth calls
    var enableCalls = 0
    var completed = false
    let needsAuthOptions = FirstInstallSetupOptions(
      showPushNotifications: false,
      showEncryptedChat: false,
      circlesMode: .needsAuthorization
    )
    let offResult = await FirstInstallSetupExecutor().performContinue(
      options: needsAuthOptions,
      selection: FirstInstallSetupSelection(
        enablePushNotifications: false,
        enableEncryptedChat: false,
        enableCircles: false
      ),
      actions: FirstInstallSetupActions(
        enablePushNotifications: {},
        optInToMLSChat: {},
        optOutOfMLSChat: {},
        persistShowCirclesEntry: {
          store.standard.set($0, forKey: FeedsDrawerPreferences.showCirclesEntryKey)
        },
        enableCircles: {
          enableCalls += 1
          return .enabled
        },
        markSetupCompleted: { completed = true }
      )
    )
    #expect(offResult == .finished)
    #expect(enableCalls == 0)
    #expect(completed)
    #expect(store.standard.object(forKey: FeedsDrawerPreferences.showCirclesEntryKey) as? Bool == false)

    // Case 2: needsAuthorization + toggled ON → persists true, runs CircleEnablement
    enableCalls = 0
    completed = false
    let onResult = await FirstInstallSetupExecutor().performContinue(
      options: needsAuthOptions,
      selection: FirstInstallSetupSelection(
        enablePushNotifications: false,
        enableEncryptedChat: false,
        enableCircles: true
      ),
      actions: FirstInstallSetupActions(
        enablePushNotifications: {},
        optInToMLSChat: {},
        optOutOfMLSChat: {},
        persistShowCirclesEntry: {
          store.standard.set($0, forKey: FeedsDrawerPreferences.showCirclesEntryKey)
        },
        enableCircles: {
          enableCalls += 1
          return .enabled
        },
        markSetupCompleted: { completed = true }
      )
    )
    #expect(onResult == .finished)
    #expect(enableCalls == 1)
    #expect(completed)
    #expect(store.standard.object(forKey: FeedsDrawerPreferences.showCirclesEntryKey) as? Bool == true)

    // Case 3: alreadyEnabled + toggled ON → persists true, zero OAuth calls
    enableCalls = 0
    completed = false
    let alreadyEnabledOptions = FirstInstallSetupOptions(
      showPushNotifications: false,
      showEncryptedChat: false,
      circlesMode: .alreadyEnabled
    )
    let alreadyEnabledResult = await FirstInstallSetupExecutor().performContinue(
      options: alreadyEnabledOptions,
      selection: FirstInstallSetupSelection(
        enablePushNotifications: false,
        enableEncryptedChat: false,
        enableCircles: true
      ),
      actions: FirstInstallSetupActions(
        enablePushNotifications: {},
        optInToMLSChat: {},
        optOutOfMLSChat: {},
        persistShowCirclesEntry: {
          store.standard.set($0, forKey: FeedsDrawerPreferences.showCirclesEntryKey)
        },
        enableCircles: {
          enableCalls += 1
          return .enabled
        },
        markSetupCompleted: { completed = true }
      )
    )
    #expect(alreadyEnabledResult == .finished)
    #expect(enableCalls == 0)
    #expect(completed)
  }

  @Test("Cancelling Spaces OAuth finishes cleanly; non-cancellation Circles issue stays inline and avoids re-running Push/MLS on retry")
  func circlesCancellationAndInlineRetrySemantics() async {
    let options = FirstInstallSetupOptions(
      showPushNotifications: true,
      showEncryptedChat: true,
      circlesMode: .needsAuthorization
    )
    let selection = FirstInstallSetupSelection(
      enablePushNotifications: true,
      enableEncryptedChat: true,
      enableCircles: true
    )

    // Cancellation finishes cleanly and marks completed
    var cancelledCompleted = false
    let cancelResult = await FirstInstallSetupExecutor().performContinue(
      options: options,
      selection: selection,
      actions: FirstInstallSetupActions(
        enablePushNotifications: {},
        optInToMLSChat: {},
        optOutOfMLSChat: {},
        persistShowCirclesEntry: { _ in },
        enableCircles: { .cancelled },
        markSetupCompleted: { cancelledCompleted = true }
      )
    )
    #expect(cancelResult == .continueToBackup)
    #expect(cancelledCompleted)

    // Inconclusive / error surfaces inline, keeps sheet open, and retry skips already-applied Push + MLS
    var pushCalls = 0
    var mlsCalls = 0
    var circlesAttempts = 0
    var completed = false
    let executor = FirstInstallSetupExecutor()
    let actions = FirstInstallSetupActions(
      enablePushNotifications: { pushCalls += 1 },
      optInToMLSChat: { mlsCalls += 1 },
      optOutOfMLSChat: {},
      persistShowCirclesEntry: { _ in },
      enableCircles: {
        circlesAttempts += 1
        return circlesAttempts == 1 ? .unconfirmed : .enabled
      },
      markSetupCompleted: { completed = true }
    )

    let firstAttempt = await executor.performContinue(
      options: options,
      selection: selection,
      actions: actions
    )
    if case .needsAttention(let issue) = firstAttempt {
      #expect(issue.tone == .warning)
      #expect(!issue.message.isEmpty)
    } else {
      Issue.record("Expected .needsAttention on first unconfirmed attempt, got \(firstAttempt)")
    }
    #expect(!completed)
    #expect(pushCalls == 1)
    #expect(mlsCalls == 1)
    #expect(circlesAttempts == 1)

    let retryAttempt = await executor.performContinue(
      options: options,
      selection: selection,
      actions: actions
    )
    #expect(retryAttempt == .continueToBackup)
    #expect(completed)
    #expect(pushCalls == 1)
    #expect(mlsCalls == 1)
    #expect(circlesAttempts == 2)
  }

  @Test("MLS opt-in error surfaces inline without marking setup completed")
  func mlsOptInErrorSurfacesInline() async {
    let options = FirstInstallSetupOptions(
      showPushNotifications: false,
      showEncryptedChat: true,
      circlesMode: .needsAuthorization
    )
    let selection = FirstInstallSetupSelection(
      enablePushNotifications: false,
      enableEncryptedChat: true,
      enableCircles: true
    )

    var circlesCalls = 0
    var completed = false
    let result = await FirstInstallSetupExecutor().performContinue(
      options: options,
      selection: selection,
      actions: FirstInstallSetupActions(
        enablePushNotifications: {},
        optInToMLSChat: {
          throw NSError(
            domain: "FirstInstallSetupPolicyTests",
            code: 42,
            userInfo: [NSLocalizedDescriptionKey: "Network unavailable"]
          )
        },
        optOutOfMLSChat: {},
        persistShowCirclesEntry: { _ in },
        enableCircles: {
          circlesCalls += 1
          return .enabled
        },
        markSetupCompleted: { completed = true }
      )
    )

    #expect(
      result
        == .needsAttention(
          FirstInstallSetupInlineIssue(tone: .danger, message: "Couldn’t set up encrypted chat. Try again.")
        )
    )
    #expect(circlesCalls == 0)
    #expect(!completed)
  }

  @Test("Account switch mid-apply aborts remaining actions and does not mark completed")
  func accountSwitchAbortsApply() async {
    var active = true
    var mlsCalls = 0
    var completed = false
    let options = FirstInstallSetupOptions(
      showPushNotifications: true,
      showEncryptedChat: true,
      circlesMode: .hidden
    )
    let selection = FirstInstallSetupSelection(
      enablePushNotifications: true,
      enableEncryptedChat: true,
      enableCircles: false
    )

    let result = await FirstInstallSetupExecutor().performContinue(
      options: options,
      selection: selection,
      actions: FirstInstallSetupActions(
        enablePushNotifications: { active = false },
        optInToMLSChat: { mlsCalls += 1 },
        optOutOfMLSChat: {},
        persistShowCirclesEntry: { _ in },
        enableCircles: { .enabled },
        markSetupCompleted: { completed = true },
        isCurrentAccountStillActive: { active }
      )
    )

    #expect(result == .finished)
    #expect(mlsCalls == 0)
    #expect(!completed)
  }

  #if os(iOS)
  @Test("Sheet renders cleanly in Light and Dim Dark for both standard and Spaces-capable accounts")
  func sheetRendersForStandardAndSpacesAccountsInLightAndDark() async throws {
    let env = ProcessInfo.processInfo.environment
    let captureDir = env["TEST_RUNNER_FIRST_INSTALL_SETUP_CAPTURE_DIR"]
      ?? env["FIRST_INSTALL_SETUP_CAPTURE_DIR"]
    let fontManager = FontManager()

    let scenarios: [(name: String, options: FirstInstallSetupOptions, scheme: ColorScheme)] = [
      (
        "first-install-setup-standard-light",
        FirstInstallSetupOptions(showPushNotifications: true, showEncryptedChat: true, circlesMode: .hidden),
        .light
      ),
      (
        "first-install-setup-standard-dark",
        FirstInstallSetupOptions(showPushNotifications: true, showEncryptedChat: true, circlesMode: .hidden),
        .dark
      ),
      (
        "first-install-setup-spaces-light",
        FirstInstallSetupOptions(showPushNotifications: true, showEncryptedChat: true, circlesMode: .needsAuthorization),
        .light
      ),
      (
        "first-install-setup-spaces-dark",
        FirstInstallSetupOptions(showPushNotifications: true, showEncryptedChat: true, circlesMode: .needsAuthorization),
        .dark
      ),
    ]

    let windowScene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first

    if let captureDir {
      try FileManager.default.createDirectory(
        at: URL(fileURLWithPath: captureDir, isDirectory: true),
        withIntermediateDirectories: true
      )
    }

    for scenario in scenarios {
      let theme = CatbirdThemeColors.resolve(
        colorScheme: scenario.scheme,
        darkThemeMode: .dim,
        accent: .catbird
      )
      let hostView = FirstInstallSetupSheetSnapshotHost(
        options: scenario.options,
        theme: theme,
        colorScheme: scenario.scheme,
        fontManager: fontManager
      )
      let hostingController = UIHostingController(rootView: hostView)
      hostingController.overrideUserInterfaceStyle = scenario.scheme == .dark ? .dark : .light

      let window: UIWindow
      if let windowScene {
        window = UIWindow(windowScene: windowScene)
      } else {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
      }
      window.overrideUserInterfaceStyle = scenario.scheme == .dark ? .dark : .light
      window.rootViewController = hostingController
      window.makeKeyAndVisible()
      window.layoutIfNeeded()

      // Allow SwiftUI sheet presentation animation and layout to settle.
      try await Task.sleep(for: .milliseconds(750))
      window.layoutIfNeeded()

      let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
      let image = renderer.image { _ in
        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
      }
      let pngData = try #require(image.pngData())
      #expect(!pngData.isEmpty)

      if let captureDir {
        let outputURL = URL(fileURLWithPath: captureDir, isDirectory: true)
          .appendingPathComponent("\(scenario.name).png")
        try pngData.write(to: outputURL, options: .atomic)
      }

      window.isHidden = true
      window.rootViewController = nil
    }
  }
  #endif
}

#if os(iOS)
private struct FirstInstallSetupSheetSnapshotHost: View {
  let options: FirstInstallSetupOptions
  let theme: CatbirdThemeColors
  let colorScheme: ColorScheme
  let fontManager: FontManager
  @State private var isPresented = true

  var body: some View {
    theme.surface(.grouped)
      .ignoresSafeArea()
      .environment(\.catbirdTheme, theme)
      .environment(\.colorScheme, colorScheme)
      .fontManager(fontManager)
      .sheet(isPresented: $isPresented) {
        FirstInstallSetupSheet(
            options: options,
            onContinue: { _, _ in .finished },
            onNotNow: { _ in },
            onFinishBackup: {}
        )
        .environment(\.catbirdTheme, theme)
        .environment(\.colorScheme, colorScheme)
        .fontManager(fontManager)
      }
  }
}
#endif
