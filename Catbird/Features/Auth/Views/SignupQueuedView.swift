import Foundation
import OSLog
import Petrel
import SwiftUI

/// Non-dismissible wait screen for users placed in the signup queue during account creation
public struct SignupQueuedView: View {
  @Environment(AppState.self) private var appState
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  public var onActivated: (() -> Void)?
  public var onSignOut: (() -> Void)?
  @State private var placeInQueue: Int?
  @State private var initialPlaceInQueue: Int?
  @State private var estimatedTimeMs: Int?
  @State private var lastCheckedAt: Date?
  @State private var isCheckingStatus: Bool = false
  @State private var errorMessage: String?
  @State private var pollingTask: Task<Void, Never>?
  @State private var hasStartedOnboarding: Bool = false
  @State private var isVisible: Bool = false
  @State private var showingSignOutConfirmation: Bool = false
  private let logger = Logger(subsystem: "blue.catbird", category: "SignupQueuedView")

  public init(
    initialPlaceInQueue: Int? = nil, initialEstimatedTimeMs: Int? = nil,
    onActivated: (() -> Void)? = nil, onSignOut: (() -> Void)? = nil
  ) {
    self.onActivated = onActivated
    self.onSignOut = onSignOut
    let clampedInitial = initialPlaceInQueue.map { max(1, $0) }
    self._placeInQueue = State(initialValue: clampedInitial)
    self._initialPlaceInQueue = State(initialValue: clampedInitial)
    self._estimatedTimeMs = State(initialValue: initialEstimatedTimeMs)
  }

  public var body: some View {
    NavigationStack {
      ZStack {
        theme.surface(.grouped)
          .ignoresSafeArea()

        ScrollView {
          VStack(spacing: Space.xxl) {
            BirdSpinner(size: AvatarSize.xxl, role: .companion, mood: .neutral)
              .padding(.top, Space.xl)
            VStack(spacing: Space.sm) {
              Text("You’re in Line")
                .appFont(AppTextRole.title1, weight: .bold)
                .foregroundStyle(theme.text(.primary))
                .multilineTextAlignment(.center)
              Text(
                "Bluesky is getting a lot of new sign-ups right now. Your account is in line and will be ready soon."
              )
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
              .multilineTextAlignment(.center)
            }
            .padding(.horizontal, Space.xxl)
            queueStatusCard
              .padding(.horizontal, Space.xl)
            if let error = errorMessage {
              HStack(spacing: Space.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                  .foregroundStyle(theme.semantic(.danger))
                Text(error)
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(theme.semantic(.danger))
              }
              .padding(.horizontal, Space.xxl)
            }
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, Space.lg)

          if dynamicTypeSize.isAccessibilitySize {
            queueActionButtons
          }
        }
        .safeAreaInset(edge: .bottom) {
          if !dynamicTypeSize.isAccessibilitySize {
            queueActionButtons
          }
        }
      }
      .navigationTitle("Waiting List")
      .modifier(OnboardingInlineTitleModifier())
      .confirmationDialog("Sign Out?", isPresented: $showingSignOutConfirmation, titleVisibility: .visible) {
        Button("Sign Out", role: .destructive) { handleSignOut() }
        Button("Stay in Line", role: .cancel) {}
      } message: {
        Text(
          "You’ll be signed out of this pending account. You can sign back in later to check your place in line.",
          comment: "Confirmation dialog message before signing out from the signup waiting list.")
      }
      .task {
        isVisible = true
        await checkQueueStatus(isManual: false)
        guard !Task.isCancelled && isVisible else { return }
        startPolling()
      }
      .onAppear { isVisible = true }
      .onDisappear {
        isVisible = false
        stopPolling()
      }
    }
    .interactiveDismissDisabled(true)
  }

  public static func queueProgress(initial: Int?, current: Int?) -> Double {
    guard let initial, let current else { return 0 }
    let clampedInitial = max(1, initial)
    let clampedCurrent = max(1, current)
    guard clampedInitial > 1 else { return 1.0 }
    let moved = max(0, clampedInitial - clampedCurrent)
    return min(1.0, Double(moved) / Double(clampedInitial - 1))
  }

  public static func formatEstimate(ms: Int?) -> String {
    guard let ms, ms > 0 else {
      return String(
        localized: "Estimating wait time…", comment: "Placeholder shown while calculating signup queue wait time.")
    }
    let totalSeconds = ms / 1000
    let minutes = totalSeconds / 60
    let hours = minutes / 60

    if hours > 0 {
      return String(
        localized: "Estimated wait: ~\(hours) hours", comment: "Estimated wait time in hours in the signup queue.")
    } else if minutes > 0 {
      return String(
        localized: "Estimated wait: ~\(minutes) minutes", comment: "Estimated wait time in minutes in the signup queue."
      )
    } else {
      return String(
        localized: "Estimated wait: less than a minute",
        comment: "Estimated wait time when under one minute in the signup queue.")
    }
  }
}

extension SignupQueuedView {
  fileprivate var queueActionButtons: some View {
    VStack(spacing: Space.md) {
      Button {
        Task { await checkQueueStatus(isManual: true) }
      } label: {
        HStack(spacing: Space.sm) {
          Image(systemName: "arrow.clockwise")
          Text("Check My Status")
        }
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isCheckingStatus))

      Button(role: .destructive) {
        showingSignOutConfirmation = true
      } label: {
        Text("Sign Out")
      }
      .buttonStyle(.catbird(.quiet, size: .md))
      .disabled(isCheckingStatus)
    }
    .padding(.horizontal, Space.xxl)
    .padding(.top, Space.md)
    .padding(.bottom, Space.xxl)
    .background(theme.surface(.grouped))
  }

  fileprivate var queueStatusCard: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      if let place = placeInQueue {
        HStack(alignment: .top, spacing: Space.md) {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(
              "Position in Queue", comment: "Header label above the user's numeric position in the signup waiting list."
            )
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))

            Text("#\(place)", comment: "User's numbered position in the signup waiting list, e.g. #42.")
              .appFont(AppTextRole.largeTitle, weight: .bold, design: .rounded, monospacedDigits: true)
              .foregroundStyle(theme.accentText)
              .minimumScaleFactor(0.75)
          }

          Spacer(minLength: Space.sm)

          Image(systemName: "person.3.fill")
            .appFont(AppTextRole.title1)
            .foregroundStyle(theme.text(.tertiary))
            .accessibilityHidden(true)
        }
        .padding(.horizontal, Space.lg)
        .padding(.top, Space.lg)

        queueProgressSection(currentPlace: place)
          .padding(.horizontal, Space.lg)

        CatbirdHairline(extent: .contentInset(Space.lg))
      }

      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(spacing: Space.md) {
          Image(systemName: "clock.fill")
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(.secondary))
            .accessibilityHidden(true)

          Text(Self.formatEstimate(ms: estimatedTimeMs))
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))

          Spacer(minLength: 0)
        }

        if let checkedAt = lastCheckedAt {
          Text(
            "Last checked \(checkedAt.formatted(date: .omitted, time: .shortened))",
            comment: "Timestamp showing when the signup queue position was last refreshed."
          )
          .appFont(AppTextRole.caption, monospacedDigits: true)
          .foregroundStyle(theme.text(.tertiary))
        }
      }
      .padding(.horizontal, Space.lg)
      .padding(.bottom, Space.lg)
      .padding(.top, placeInQueue == nil ? Space.lg : 0)
    }
    .catbirdCard(.panel, radius: .lg)
    .catbirdElevation(.raised)
  }

  @ViewBuilder
  fileprivate func queueProgressSection(currentPlace: Int) -> some View {
    let progress = Self.queueProgress(initial: initialPlaceInQueue, current: currentPlace)
    let spotsAdvanced = max(0, (initialPlaceInQueue ?? currentPlace) - currentPlace)

    VStack(alignment: .leading, spacing: Space.xs) {
      ProgressView(value: progress, total: 1.0)
        .tint(theme.accentChrome)

      if spotsAdvanced > 0 {
        Text(
          spotsAdvanced == 1
            ? "Moved up 1 spot since joining the queue"
            : "Moved up \(spotsAdvanced) spots since joining the queue",
          comment: "Status line showing how many places forward the user moved in the signup queue."
        )
        .appFont(AppTextRole.caption, monospacedDigits: true)
        .foregroundStyle(theme.text(.secondary))
      }
    }
  }

  fileprivate func startPolling() {
    guard isVisible else { return }
    stopPolling()
    pollingTask = Task { @MainActor in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(60))
        if Task.isCancelled { break }
        await checkQueueStatus(isManual: false)
      }
    }
  }

  fileprivate func stopPolling() {
    pollingTask?.cancel()
    pollingTask = nil
  }

  fileprivate static var retryQueueCheckMessage: String {
    String(
      localized: "Couldn’t check your place in line. Retrying automatically.",
      comment: "Error when checking signup queue status fails and will retry automatically.")
  }

  fileprivate static var verifyAccountErrorMessage: String {
    String(
      localized: "Couldn’t verify your account yet. Tap Check My Status to try again.",
      comment: "Error when verifying activated account session fails.")
  }

  fileprivate func checkQueueStatus(isManual: Bool) async {
    guard !isCheckingStatus else { return }
    guard let client = appState.atProtoClient else {
      if isManual {
        errorMessage = String(
          localized: "Couldn’t check your place in line. Try again.",
          comment: "Error when manually checking signup queue status without an active client.")
      }
      return
    }

    isCheckingStatus = true
    if isManual { errorMessage = nil }

    do {
      let (code, output) = try await client.com.atproto.temp.checkSignupQueue()
      await MainActor.run {
        self.isCheckingStatus = false
        self.applyQueueResponse(code: code, output: output, isManual: isManual)
      }
    } catch {
      await MainActor.run {
        self.isCheckingStatus = false
        self.logger.error("Signup queue check failed: \(error.localizedDescription)")
        if isManual { self.errorMessage = Self.retryQueueCheckMessage }
      }
    }
  }

  @MainActor
  fileprivate func applyQueueResponse(code: Int, output: ComAtprotoTempCheckSignupQueue.Output?, isManual: Bool) {
    guard code == 200, let queueOutput = output else {
      if isManual {
        logger.error("checkSignupQueue returned HTTP \(code)")
        errorMessage = Self.retryQueueCheckMessage
      }
      return
    }

    if let newPlace = queueOutput.placeInQueue {
      let clampedPlace = max(1, newPlace)
      if initialPlaceInQueue == nil { initialPlaceInQueue = clampedPlace }
      placeInQueue = clampedPlace
    }
    if let newEst = queueOutput.estimatedTimeMs { estimatedTimeMs = newEst }
    lastCheckedAt = Date()

    if queueOutput.activated {
      logger.info("Account is now activated! Transitioning to session refresh and onboarding")
      handleActivated()
    } else {
      logger.debug("Account remains queued. Place: \(self.placeInQueue ?? 0), Est: \(self.estimatedTimeMs ?? 0)ms")
    }
  }

  fileprivate func handleActivated() {
    guard !hasStartedOnboarding else { return }
    stopPolling()

    Task { @MainActor in
      guard let client = appState.atProtoClient else {
        errorMessage = String(
          localized: "Couldn’t finish setting up your account. Tap Check My Status to try again.",
          comment: "Error when account activation after signup queue cannot access client.")
        startPolling()
        return
      }

      do {
        _ = try await client.refreshToken()
        logger.info("Successfully refreshed session after queue activation")
        let (sessionCode, sessionOutput) = try await client.com.atproto.server.getSession()
        guard sessionCode == 200, sessionOutput != nil else {
          logger.error("Session probe returned HTTP \(sessionCode) after activation")
          errorMessage = Self.verifyAccountErrorMessage
          startPolling()
          return
        }

        hasStartedOnboarding = true
        appState.onboardingManager.isSignupQueued = false
        appState.onboardingManager.signupQueueState = nil
        if let onActivated {
          onActivated()
        } else {
          appState.onboardingManager.checkForWelcomeOnboarding(for: appState.userDID)
          dismiss()
        }
      } catch {
        logger.error("Token refresh / verification after activation failed: \(error.localizedDescription)")
        errorMessage = Self.verifyAccountErrorMessage
        startPolling()
      }
    }
  }

  fileprivate func handleSignOut() {
    stopPolling()
    appState.onboardingManager.isSignupQueued = false
    appState.onboardingManager.signupQueueState = nil
    if let onSignOut {
      onSignOut()
    } else {
      Task { @MainActor in
        let did = appState.userDID
        dismiss()
        try? await AppStateManager.shared.authentication.removeAccount(did: did, erasingChats: true)
      }
    }
  }
}
