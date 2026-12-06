import Foundation
import OSLog
import Petrel
import SwiftUI

/// Non-dismissible wait screen for users placed in the signup queue during account creation
public struct SignupQueuedView: View {
    @Environment(AppState.self) private var appState
    @Environment(AppStateManager.self) private var appStateManager
    @Environment(\.dismiss) private var dismiss
    
    // Callbacks
    public var onActivated: (() -> Void)?
    public var onSignOut: (() -> Void)?
    
    // State
    @State private var placeInQueue: Int?
    @State private var estimatedTimeMs: Int?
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
        self._placeInQueue = State(initialValue: initialPlaceInQueue.map { max(1, $0) })
        self._estimatedTimeMs = State(initialValue: initialEstimatedTimeMs)
    }
    
    public var body: some View {
        NavigationStack {
            ZStack {
                // Background
                Color(platformColor: .platformSystemGroupedBackground)
                    .ignoresSafeArea()
                
                VStack(spacing: 28) {
                    Spacer(minLength: 24)
                    
                    // Icon
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.12))
                            .frame(width: 100, height: 100)
                        
                        Image(systemName: "hourglass.circle.fill")
                            .font(.system(size: 64, weight: .regular))
                            .foregroundStyle(Color.accentColor)
                            .symbolEffect(.pulse, options: .repeating)
                    }
                    
                    // Title & Description
                    VStack(spacing: 8) {
                        Text("You’re in Line")
                            .appFont(AppTextRole.title1)
                            .fontWeight(.bold)
                        
                        Text("Bluesky is getting a lot of new sign-ups right now. Your account is in line and will be ready soon.")
                            .appFont(AppTextRole.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                    
                    // Queue Status Card
                    queueStatusCard
                        .padding(.horizontal, 20)
                    
                    if let error = errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(error)
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(.red)
                        }
                        .padding(.horizontal, 24)
                    }
                    
                    Spacer(minLength: 24)
                    
                    // Action Buttons
                    VStack(spacing: 12) {
                        Button {
                            Task {
                                await checkQueueStatus(isManual: true)
                            }
                        } label: {
                            HStack(spacing: 8) {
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
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("Waiting List")
            .modifier(SignupQueuedInlineTitleModifier())
            .confirmationDialog(
                "Sign Out?",
                isPresented: $showingSignOutConfirmation,
                titleVisibility: .visible
            ) {
                Button("Sign Out", role: .destructive) {
                    handleSignOut()
                }
                Button("Stay in Line", role: .cancel) {}
            } message: {
                Text(
                    "You’ll be signed out of this pending account. You can sign back in later to check your place in line.",
                    comment: "Confirmation dialog message before signing out from the signup waiting list."
                )
            }
            .task {
                isVisible = true
                await checkQueueStatus(isManual: false)
                guard !Task.isCancelled && isVisible else { return }
                startPolling()
            }
            .onAppear {
                isVisible = true
            }
            .onDisappear {
                isVisible = false
                stopPolling()
            }
        }
        .interactiveDismissDisabled(true)
    }
    
    // MARK: - Queue Status Card
    
    private var queueStatusCard: some View {
        VStack(spacing: 16) {
            if let place = placeInQueue {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Position in Queue", comment: "Header label above the user's numeric position in the signup waiting list.")
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(.secondary)
                        
                        Text("#\(place)", comment: "User's numbered position in the signup waiting list, e.g. #42.")
                            .font(.system(size: 36, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.accentColor)
                    }
                    
                    Spacer()
                    
                    Image(systemName: "person.3.fill")
                        .appFont(AppTextRole.title1)
                        .foregroundStyle(.secondary.opacity(0.6))
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                
                Divider()
                    .padding(.horizontal, 16)
            }
            
            HStack(spacing: 12) {
                Image(systemName: "clock.fill")
                    .appFont(AppTextRole.body)
                    .foregroundStyle(.secondary)
                
                Text(formattedEstimateText)
                    .appFont(AppTextRole.subheadline)
                    .foregroundStyle(.secondary)
                
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .padding(.top, placeInQueue == nil ? 16 : 0)
        }
        .background(Color(platformColor: .platformSecondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
    
    private var formattedEstimateText: String {
        Self.formatEstimate(ms: estimatedTimeMs)
    }
    
    public static func formatEstimate(ms: Int?) -> String {
        guard let ms, ms > 0 else {
            return String(
                localized: "Estimating wait time…",
                comment: "Placeholder shown while calculating signup queue wait time."
            )
        }
        let totalSeconds = ms / 1000
        let minutes = totalSeconds / 60
        let hours = minutes / 60
        
        if hours > 0 {
            return String(
                localized: "Estimated wait: ~\(hours) hours",
                comment: "Estimated wait time in hours in the signup queue."
            )
        } else if minutes > 0 {
            return String(
                localized: "Estimated wait: ~\(minutes) minutes",
                comment: "Estimated wait time in minutes in the signup queue."
            )
        } else {
            return String(
                localized: "Estimated wait: less than a minute",
                comment: "Estimated wait time when under one minute in the signup queue."
            )
        }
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
                errorMessage = String(
                    localized: "Couldn’t check your place in line. Try again.",
                    comment: "Error when manually checking signup queue status without an active client."
                )
            }
            return
        }
        
        isCheckingStatus = true
        if isManual {
            errorMessage = nil
        }
        
        do {
            let (code, output) = try await client.com.atproto.temp.checkSignupQueue()
            
            await MainActor.run {
                self.isCheckingStatus = false
                
                guard code == 200, let queueOutput = output else {
                    if isManual {
                        self.logger.error("checkSignupQueue returned HTTP \(code)")
                        self.errorMessage = String(
                            localized: "Couldn’t check your place in line. Retrying automatically.",
                            comment: "Error when checking signup queue status fails and will retry automatically."
                        )
                    }
                    return
                }
                
                // Preserve existing position/estimate if new response omits them
                if let newPlace = queueOutput.placeInQueue {
                    self.placeInQueue = max(1, newPlace)
                }
                if let newEst = queueOutput.estimatedTimeMs {
                    self.estimatedTimeMs = newEst
                }
                
                if queueOutput.activated {
                    logger.info("Account is now activated! Transitioning to session refresh and onboarding")
                    handleActivated()
                } else {
                    logger.debug("Account remains queued. Place: \(self.placeInQueue ?? 0), Est: \(self.estimatedTimeMs ?? 0)ms")
                }
            }
        } catch {
            await MainActor.run {
                self.isCheckingStatus = false
                self.logger.error("Signup queue check failed: \(error.localizedDescription)")
                if isManual {
                    self.errorMessage = String(
                        localized: "Couldn’t check your place in line. Retrying automatically.",
                        comment: "Error when checking signup queue status fails and will retry automatically."
                    )
                }
            }
        }
    }
    
    private func handleActivated() {
        guard !hasStartedOnboarding else { return }
        stopPolling()
        
        Task { @MainActor in
            guard let client = appState.atProtoClient else {
                errorMessage = String(
                    localized: "Couldn’t finish setting up your account. Tap Check My Status to try again.",
                    comment: "Error when account activation after signup queue cannot access client."
                )
                startPolling()
                return
            }
            
            // Refresh OAuth session to exchange queued token for activated session
            do {
                _ = try await client.refreshToken()
                logger.info("Successfully refreshed session after queue activation")
                
                // Verify session is actually active and usable via getSession probe
                let (sessionCode, sessionOutput) = try await client.com.atproto.server.getSession()
                guard sessionCode == 200, sessionOutput != nil else {
                    logger.error("Session probe returned HTTP \(sessionCode) after activation")
                    errorMessage = String(
                        localized: "Couldn’t verify your account yet. Tap Check My Status to try again.",
                        comment: "Error when verifying activated account session fails."
                    )
                    startPolling()
                    return
                }
                
                hasStartedOnboarding = true
                
                // Dismiss queue screen and trigger onboarding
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
                errorMessage = String(
                    localized: "Couldn’t verify your account yet. Tap Check My Status to try again.",
                    comment: "Error when verifying activated account session fails."
                )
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
                try? await AppStateManager.shared.authentication.removeAccount(did: did)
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
