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

  // Callbacks
  public var onActivated: (() -> Void)?
  public var onSignOut: (() -> Void)?

  // State
  @State private var placeInQueue: Int?
  @State private var initialObservedPlace: Int?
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
    initialPlaceInQueue: Int? = nil,
    initialEstimatedTimeMs: Int? = nil,
    onActivated: (() -> Void)? = nil,
    onSignOut: (() -> Void)? = nil
  ) {
    self.onActivated = onActivated
    self.onSignOut = onSignOut
    let normalizedPlace = initialPlaceInQueue.map { max(1, $0) }
    self._placeInQueue = State(initialValue: normalizedPlace)
    self._initialObservedPlace = State(initialValue: normalizedPlace)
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
              .padding(.horizontal, Space.sm)
            }

            queueStatusCard

            if let error = errorMessage {
              HStack(spacing: Space.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                  .foregroundStyle(theme.semantic(.danger))
                Text(error)
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(theme.semantic(.danger))
                  .multilineTextAlignment(.leading)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, Space.xs)
            }
          }
          .padding(.horizontal, Space.xl)
          .padding(.bottom, Space.xxl)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actionButtons }
      }
      .navigationTitle("Waiting List")
      .modifier(SignupQueuedInlineTitleModifier())
      .confirmationDialog("Sign Out?", isPresented: $showingSignOutConfirmation, titleVisibility: .visible) {
        Button("Sign Out", role: .destructive) { handleSignOut() }
        Button("Stay in Line", role: .cancel) {}
      } message: {
        Text(
          "You’ll be signed out of this pending account. You can sign back in later to check your place in line."
        )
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

  // MARK: - Queue Status Card

  private var queueStatusCard: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      if let place = placeInQueue {
        HStack(alignment: .center, spacing: Space.md) {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text("Position in Queue")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))

            Text("#\(place)")
              .appFont(AppTextRole.largeTitle, weight: .bold, monospacedDigits: true)
              .monospacedDigit()
              .foregroundStyle(theme.accentText)
              .lineLimit(1)
              .minimumScaleFactor(0.7)
          }

          Spacer(minLength: Space.sm)

          Image(systemName: "person.3.fill")
            .catbirdSymbol(.prominent)
            .foregroundStyle(theme.text(.tertiary))
            .accessibilityHidden(true)
        }

        queueProgressStrip(currentPlace: place)
        CatbirdHairline()
      }

      VStack(alignment: .leading, spacing: Space.sm) {
        statusInfoRow(
          icon: "clock.fill", text: formattedEstimateText, role: AppTextRole.subheadline,
          color: theme.text(.secondary), monospacedDigits: false
        )
        statusInfoRow(
          icon: "arrow.trianglehead.2.clockwise", text: lastCheckedText, role: AppTextRole.caption,
          color: theme.text(.tertiary), monospacedDigits: true
        )
      }
    }
    .padding(Space.lg)
    .catbirdCard(.panel)
    .catbirdElevation(.raised)
  }

  private func statusInfoRow(
    icon: String, text: String, role: AppTextRole, color: Color, monospacedDigits: Bool
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.md) {
      Image(systemName: icon)
        .catbirdSymbol(.inline)
        .foregroundStyle(color)
        .accessibilityHidden(true)
      Text(text)
        .appFont(role, monospacedDigits: monospacedDigits)
        .monospacedDigit()
        .foregroundStyle(color)
        .multilineTextAlignment(.leading)
      Spacer(minLength: 0)
    }
  }

  private func queueProgressStrip(currentPlace: Int) -> some View {
    let progress = Self.queueProgress(initialPlace: initialObservedPlace, currentPlace: currentPlace)
    let spotsMoved = initialObservedPlace.map { max(0, $0 - currentPlace) } ?? 0

    return VStack(alignment: .leading, spacing: Space.xs) {
      GeometryReader { proxy in
        ZStack(alignment: .leading) {
          Radius.capsule.fill(theme.border(.subtle))
          Radius.capsule
            .fill(theme.accentChrome)
            .frame(width: max(Space.sm, proxy.size.width * progress))
        }
      }
      .frame(height: Space.xs)
      .accessibilityHidden(true)

      if spotsMoved > 0 {
        Text("Moved up \(spotsMoved) spots since you joined")
          .appFont(AppTextRole.caption, monospacedDigits: true)
          .monospacedDigit()
          .foregroundStyle(theme.text(.secondary))
      }
    }
  }

  private var actionButtons: some View {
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

      Button("Sign Out", role: .destructive) { showingSignOutConfirmation = true }
        .buttonStyle(.catbird(.quiet, size: .md))
        .disabled(isCheckingStatus)
    }
    .padding(.horizontal, Space.xxl)
    .padding(.top, Space.md)
    .padding(.bottom, Space.xxl)
    .background(theme.surface(.grouped))
  }

  private var formattedEstimateText: String { Self.formatEstimate(ms: estimatedTimeMs) }

  private var lastCheckedText: String {
    if let lastCheckedAt {
      let formattedTime = lastCheckedAt.formatted(date: .omitted, time: .shortened)
      return String(localized: "Last checked \(formattedTime) · Refreshes every minute")
    }
    return String(localized: "Checking status automatically every minute")
  }

  private static let retryQueueError = String(localized: "Couldn’t check your place in line. Retrying automatically.")
  private static let verifyAccountError = String(
    localized: "Couldn’t verify your account yet. Tap Check My Status to try again."
  )

  /// Normalized 0...1 progress ratio across observed 60-second queue polls.
  public static func queueProgress(initialPlace: Int?, currentPlace: Int?) -> Double {
    guard let currentPlace else { return 0.08 }
    if currentPlace <= 1 { return 1.0 }
    guard let initialPlace, initialPlace > 1 else { return 0.08 }
    let moved = max(0, initialPlace - currentPlace)
    return min(1.0, max(0.08, Double(moved) / Double(initialPlace - 1)))
  }

  public static func formatEstimate(ms: Int?) -> String {
    guard let ms, ms > 0 else { return String(localized: "Estimating wait time…") }
    let minutes = (ms / 1000) / 60
    let hours = minutes / 60
    if hours > 0 { return String(localized: "Estimated wait: ~\(hours) hours") }
    if minutes > 0 { return String(localized: "Estimated wait: ~\(minutes) minutes") }
    return String(localized: "Estimated wait: less than a minute")
  }

  // MARK: - Polling & Status Check

  private func startPolling() {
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

  private func stopPolling() {
    pollingTask?.cancel()
    pollingTask = nil
  }

  private func checkQueueStatus(isManual: Bool) async {
    guard !isCheckingStatus else { return }
    guard let client = appState.atProtoClient else {
      if isManual {
        errorMessage = String(localized: "Couldn’t check your place in line. Try again.")
      }
      return
    }

    isCheckingStatus = true
    if isManual { errorMessage = nil }

    do {
      let (code, output) = try await client.com.atproto.temp.checkSignupQueue()
      await MainActor.run { applyQueueResponse(code: code, output: output, isManual: isManual) }
    } catch {
      await MainActor.run {
        self.isCheckingStatus = false
        self.logger.error("Signup queue check failed: \(error.localizedDescription)")
        if isManual { self.errorMessage = Self.retryQueueError }
      }
    }
  }

  @MainActor
  private func applyQueueResponse(code: Int, output: ComAtprotoTempCheckSignupQueue.Output?, isManual: Bool) {
    isCheckingStatus = false
    guard code == 200, let queueOutput = output else {
      if isManual {
        logger.error("checkSignupQueue returned HTTP \(code)")
        errorMessage = Self.retryQueueError
      }
      return
    }

    lastCheckedAt = Date()
    if let newPlace = queueOutput.placeInQueue {
      let normalized = max(1, newPlace)
      if initialObservedPlace == nil { initialObservedPlace = normalized }
      placeInQueue = normalized
    }
    if let newEst = queueOutput.estimatedTimeMs { estimatedTimeMs = newEst }

    if queueOutput.activated {
      logger.info("Account is now activated! Transitioning to session refresh and onboarding")
      handleActivated()
    } else {
      logger.debug("Account remains queued. Place: \(self.placeInQueue ?? 0), Est: \(self.estimatedTimeMs ?? 0)ms")
    }
  }

  private func handleActivated() {
    guard !hasStartedOnboarding else { return }
    stopPolling()

    Task { @MainActor in
      guard let client = appState.atProtoClient else {
        errorMessage = String(
          localized: "Couldn’t finish setting up your account. Tap Check My Status to try again."
        )
        startPolling()
        return
      }

      do {
        _ = try await client.refreshToken()
        logger.info("Successfully refreshed session after queue activation")

        let (sessionCode, sessionOutput) = try await client.com.atproto.server.getSession()
        guard sessionCode == 200, sessionOutput != nil else {
          logger.error("Session probe returned HTTP \(sessionCode) after activation")
          errorMessage = Self.verifyAccountError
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
        errorMessage = Self.verifyAccountError
        startPolling()
      }
    }
  }

  private func handleSignOut() {
    stopPolling()
    appState.onboardingManager.isSignupQueued = false
    appState.onboardingManager.signupQueueState = nil

    if let onSignOut {
      onSignOut()
    } else {
      Task { @MainActor in
        let did = appState.userDID
        dismiss()
        // Removing the signed-in account signs it out first and returns to sign-in.
        try? await AppStateManager.shared.authentication.removeAccount(did: did, erasingChats: true)
      }
    }
  }
}

private struct SignupQueuedInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
