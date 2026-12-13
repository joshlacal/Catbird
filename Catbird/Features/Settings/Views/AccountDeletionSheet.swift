import AuthenticationServices
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI
import SwiftData
import UniformTypeIdentifiers
#if canImport(SafariServices)
import SafariServices
#endif

struct IdentifiableURL: Identifiable {
  let id = UUID()
  let url: URL
}

struct AccountDeletionSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @Environment(\.modelContext) private var modelContext
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @State private var flow: AccountDeletionFlow
  @State private var inAppBrowserURL: IdentifiableURL?
  @State private var confirmingDataErasure = false
  @State private var confirmingLocalOnlyErasure = false
  @State private var isErasingData = false
  @State private var erasureError: String?

  // Step 1 guardrails: reversible deactivation and .car data export
  @State private var confirmingDeactivation = false
  @State private var isDeactivatingAccount = false
  @State private var isExportingData = false
  @State private var exportDocument: CARFileDocument?
  @State private var isShowingFileExporter = false
  @State private var exportFilename = "repository.car"
  @State private var exportTask: Task<Void, Never>?
  @State private var guardrailError: String?

  // Native 2-step PDS permanent account deletion (Guideline 5.1.1(v))
  @State private var isRequestingDeletionCode = false
  @State private var hasRequestedDeletionCode = false
  @State private var showManualCodeEntry = false
  @State private var deletionPassword = ""
  @State private var requiresAuthFactorToken = false
  @State private var deletionAuthFactorToken = ""
  @State private var deletionConfirmationToken = ""
  @State private var confirmingPermanentDeletion = false
  @State private var isDeletingHostedAccount = false
  @State private var permanentDeletionNotice: String?
  @State private var permanentDeletionError: String?

  // Encrypted Chat enrollment preflight
  @State private var chatPreflightState: AccountDeletionChatPreflightState?
  @State private var isCheckingChatPreflight = false
  @State private var preflightTask: Task<Void, Never>?

  init(target: AccountDeletionTarget) {
    _flow = State(initialValue: AccountDeletionFlow(target: target))
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("Account") {
          if let handle = flow.target.handle, !handle.isEmpty {
            Text(verbatim: "@\(handle)")
              .appFont(AppTextRole.headline)
          } else {
            Text(verbatim: flow.target.did)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(.secondary)
              .textSelection(.enabled)
          }
          if flow.target.purpose != .eraseCatbirdData {
            LabeledContent("Account Provider") {
              if let host = providerHost {
                Text(host)
              } else if flow.isResolvingDestination {
                ProgressView()
                  .accessibilityLabel("Finding your account provider")
              } else {
                Text("Unavailable")
                  .foregroundStyle(.secondary)
              }
            }
          }
        }

        if flow.target.purpose == .deletionOptions {
          Section {
            CatbirdNotice(
              tone: .info,
              title: "Want a Temporary Break Instead?",
              message: deactivateNoticeMessage,
              actionTitle: "Deactivate Account",
              action: { confirmingDeactivation = true }
            )
            .disabled(!isCurrentAccount || isDeactivatingAccount || isDeletingHostedAccount)
            .accessibilityIdentifier("AccountDeletion.DeactivateNotice")

            if isDeactivatingAccount {
              ProgressView("Deactivating account…")
            }

            Button {
              exportRepositoryData()
            } label: {
              if isExportingData {
                HStack {
                  Text("Preparing Your Download…")
                  Spacer()
                  ProgressView()
                }
              } else {
                Label("Download Your Posts and Data", systemImage: "arrow.down.doc")
              }
            }
            .disabled(!isCurrentAccount || isExportingData || isDeletingHostedAccount || isDeactivatingAccount)
            .accessibilityIdentifier("AccountDeletion.ExportData")

            if let guardrailError {
              CatbirdNotice(tone: .error, message: Text(guardrailError))
                .accessibilityIdentifier("AccountDeletion.GuardrailError")
            }
          } header: {
            Text("Before You Delete")
          } footer: {
            Text("Download saves a copy of your public Bluesky data (posts, likes, follows, and profile) as a .car file before permanent removal.")
          }

          Section {
            chatPreflightBanner(for: .deletionOptions)

            Text("Permanently delete your hosted Bluesky / AT Protocol account and all Catbird data directly in the app. Enter your account password first so your hosting provider can email a one-time confirmation code.")
              .foregroundStyle(.secondary)

            SecureField("Account password", text: $deletionPassword)
              .modifier(PasswordInputModifier())
              .accessibilityIdentifier("AccountDeletion.Password")

            if requiresAuthFactorToken {
              TextField("2FA sign-in code (from email)", text: $deletionAuthFactorToken)
                .modifier(OneTimeCodeInputModifier())
                .accessibilityIdentifier("AccountDeletion.AuthFactorToken")
            }

            Button(action: requestDeletionCode) {
              HStack {
                Text(hasRequestedDeletionCode ? "Resend Email Confirmation Code" : "Send Email Confirmation Code")
                Spacer()
                if isRequestingDeletionCode {
                  ProgressView()
                } else {
                  Image(systemName: "envelope.badge.shield.half.filled")
                }
              }
            }
            .disabled(!canRequestDeletionCode)
            .accessibilityIdentifier("AccountDeletion.RequestDeleteCode")

            if !hasRequestedDeletionCode {
              Button(showManualCodeEntry ? "Hide Code Entry" : "I Already Have a Confirmation Code") {
                showManualCodeEntry.toggle()
              }
              .disabled(!isCurrentAccount || !canProceedWithChatPreflight || isDeletingHostedAccount || isDeactivatingAccount)
              .accessibilityIdentifier("AccountDeletion.ToggleCodeEntry")
            }

            if let permanentDeletionNotice {
              Text(permanentDeletionNotice)
                .appFont(AppTextRole.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("AccountDeletion.CodeSentNotice")
            }

            if hasRequestedDeletionCode || showManualCodeEntry {
              TextField("Email confirmation code", text: $deletionConfirmationToken)
                .modifier(OneTimeCodeInputModifier())
                .accessibilityIdentifier("AccountDeletion.ConfirmationToken")

              if !deletionConfirmationToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  && !AccountDeletionConfirmationCode.isValid(deletionConfirmationToken)
              {
                Text("Enter the 10-character confirmation code from your email (for example, XXXXX-XXXXX).")
                  .appFont(AppTextRole.footnote)
                  .foregroundStyle(catbirdTheme.text(.secondary))
                  .accessibilityIdentifier("AccountDeletion.CodeFormatHint")
              }

              Button(role: .destructive) {
                confirmingPermanentDeletion = true
              } label: {
                HStack {
                  Text("Permanently Delete Account")
                  Spacer()
                  if isDeletingHostedAccount {
                    ProgressView()
                  }
                }
              }
              .disabled(!canSubmitPermanentDeletion)
              .accessibilityIdentifier("AccountDeletion.ConfirmDelete")
            }

            if let permanentDeletionError {
              Text(permanentDeletionError)
                .appFont(AppTextRole.footnote)
                .foregroundStyle(.red)
                .accessibilityIdentifier("AccountDeletion.PermanentDeleteError")
            }
          } header: {
            Text("Delete Account Permanently")
          } footer: {
            VStack(alignment: .leading, spacing: 8) {
              Text(permanentDeletionFooterText)
              Text("Circles you own are deleted for everyone in them, and your posts and likes are removed from other people's Circles.")
                .accessibilityIdentifier("AccountDeletion.CirclesWarning")
            }
          }
        }

        if flow.target.purpose == .manageAccount || flow.target.purpose == .deletionOptions {
          Section {
            if flow.target.purpose == .deletionOptions {
              Text("External Hosting Provider Fallback")
                .appFont(AppTextRole.subheadline)
            }
            Text(handoffExplanation)
              .foregroundStyle(.secondary)

            Button(action: openAccountPage) {
              HStack {
                Text(continueTitle)
                Spacer()
                if flow.isResolvingDestination || isOpening {
                  ProgressView()
                } else {
                  Image(systemName: "arrow.up.right")
                }
              }
            }
            .disabled(!flow.canOpen || !isCurrentAccount)
            .accessibilityIdentifier("AccountDeletion.OpenProvider")

            if let statusMessage {
              Text(statusMessage)
                .appFont(AppTextRole.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("AccountDeletion.Status")
            }
            if flow.phase == .failed, let destination = flow.destination {
              Text(destination.url.absoluteString)
                .appFont(AppTextRole.footnote)
                .textSelection(.enabled)
            }
          } footer: {
            Text("If the website is signed in to a different account, switch accounts there first. Opening this page does not change or delete an account.")
          }
        }

        if flow.target.purpose == .eraseCatbirdData {
          Section {
            chatPreflightBanner(for: .eraseCatbirdData)

            Button(role: .destructive) {
              confirmingDataErasure = true
            } label: {
              HStack {
                Text("Erase Catbird Cloud & Local Data")
                Spacer()
                if isErasingData {
                  ProgressView()
                }
              }
            }
            .disabled(isErasingData || !isCurrentAccount || !canProceedWithChatPreflight)
            .accessibilityIdentifier("AccountDeletion.EraseData")

            if let erasureError {
              Text(erasureError)
                .appFont(AppTextRole.footnote)
                .foregroundStyle(.red)
                .accessibilityIdentifier("AccountDeletion.ErasureError")
            }

            if erasureError != nil || chatPreflightState == .verificationUnavailable {
              Button(role: .destructive) {
                confirmingLocalOnlyErasure = true
              } label: {
                HStack {
                  Text("Sign Out & Erase Local Device Data Only")
                  Spacer()
                  Image(systemName: "iphone.slash")
                }
              }
              .disabled(isErasingData || !isCurrentAccount)
              .accessibilityIdentifier("AccountDeletion.EraseLocalOnly")
            }
          } header: {
            Text("Catbird Data")
          } footer: {
            Text(eraseCatbirdDataFooterText)
          }
        }

        if flow.target.purpose != .manageAccount, let privacyURL = LegalConfig.privacyPolicyURL {
          Section {
            Link("Catbird Privacy Policy", destination: privacyURL)
          } footer: {
            Text("Hosted account deletion and removal of data held by Catbird are separate. See the privacy policy for Catbird data-removal instructions.")
          }
        }
      }
      .navigationTitle(navigationTitleText)
      #if os(iOS)
      .toolbarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done", role: .cancel) {
            deletionPassword = ""
            deletionAuthFactorToken = ""
            flow.cancel()
            dismiss()
          }
          .accessibilityIdentifier("AccountDeletion.Cancel")
        }
      }
      #if os(iOS)
      .sheet(item: $inAppBrowserURL) { item in
        SafariView(url: item.url)
      }
      #endif
      .confirmationDialog("Erase Catbird Cloud & Local Data?", isPresented: $confirmingDataErasure, titleVisibility: .visible) {
        Button("Erase Catbird Cloud & Local Data", role: .destructive) {
          eraseAccountData(skipRemoteMLSErasure: false)
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(eraseCatbirdDataConfirmationMessage)
      }
      .confirmationDialog("Erase Local Device Data Only?", isPresented: $confirmingLocalOnlyErasure, titleVisibility: .visible) {
        Button("Sign Out & Erase Local Device Data Only", role: .destructive) {
          eraseAccountData(skipRemoteMLSErasure: true)
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Catbird's encrypted chat servers could not be reached. Continuing will immediately sign out and erase all keys, chat databases, drafts, settings and Circle keys on this device, while server-side ciphertext or backups may remain until deleted later.")
      }
      .confirmationDialog("Deactivate Account?", isPresented: $confirmingDeactivation, titleVisibility: .visible) {
        Button("Deactivate Account", role: .destructive) {
          deactivateAccount()
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(deactivateConfirmationMessage)
      }
      .confirmationDialog("Permanently Delete Account?", isPresented: $confirmingPermanentDeletion, titleVisibility: .visible) {
        Button("Permanently Delete Account", role: .destructive) {
          performPermanentAccountDeletion()
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(permanentDeletionConfirmationMessage)
      }
      .fileExporter(
        isPresented: $isShowingFileExporter,
        document: exportDocument,
        contentType: UTType(filenameExtension: "car") ?? .data,
        defaultFilename: exportFilename
      ) { result in
        if case .failure = result {
          guardrailError = String(localized: "Your data wasn’t saved. Try exporting again.", comment: "Export failure inside AccountDeletionSheet.")
        }
        exportDocument = nil
      }
      .task {
        if flow.target.purpose != .eraseCatbirdData {
          await resolveAccountPage()
        }
      }
      .task {
        if flow.target.purpose != .manageAccount {
          await resolveChatEnrollmentPreflight()
        }
      }
      .onChange(of: appState.userDID) { _, did in
        flow.accountDidChange(to: did, revision: accountRevision)
        if !isCurrentAccount {
          chatPreflightState = nil
        }
      }
      .onChange(of: accountRevision) { _, revision in
        flow.accountDidChange(to: appState.userDID, revision: revision)
        if !isCurrentAccount {
          chatPreflightState = nil
        }
      }
      .onDisappear {
        exportTask?.cancel()
        exportTask = nil
        preflightTask?.cancel()
        preflightTask = nil
        deletionPassword = ""
        deletionAuthFactorToken = ""
        flow.cancel()
      }
    }
  }

  private var navigationTitleText: String {
    switch flow.target.purpose {
    case .manageAccount:
      return String(localized: "Manage Hosted Account", comment: "Navigation title for managing hosted account via provider")
    case .eraseCatbirdData:
      return String(localized: "Erase Catbird Data", comment: "Navigation title for erasing Catbird cloud and local data")
    case .deletionOptions:
      return String(localized: "Delete Account", comment: "Navigation title for permanent account deletion")
    }
  }

  private var providerHost: String? {
    flow.destination.map { AccountManagementPageResolver.displayHost(of: $0.url) }
  }

  private var accountRevision: UInt64 {
    AppStateManager.shared.settingsAccountContextRevision
  }

  private var isCurrentAccount: Bool {
    appState.userDID == flow.target.did
      && SettingsAccountBoundary.isCurrent(flow.target.did, revision: flow.target.accountRevision)
  }

  private var isOpening: Bool {
    if case .opening = flow.phase { return true }
    return false
  }

  private var continueTitle: String {
    guard let destination = flow.destination else {
      return flow.isResolvingDestination ? "Finding Your Account Provider…" : "Provider Website Unavailable"
    }
    if flow.target.purpose == .deletionOptions {
      return destination.kind == .accountSettings ? "Continue Account Deletion" : "Open Hosting Provider Website"
    }
    return destination.kind == .accountSettings ? "Open Account Settings" : "Open Hosting Provider Website"
  }

  private var handoffExplanation: String {
    if flow.target.purpose == .deletionOptions {
      return "If your external hosting provider uses passwordless OAuth and does not accept password confirmation above, you can also complete deletion on your provider’s website."
    }
    if flow.destination?.kind == .providerWebsite {
      return "Open your hosting provider’s website and look for account settings to manage your handle, email, or sign-in options."
    }
    return "Manage your handle, email, and sign-in options on your hosting provider’s website."
  }

  private var isVerifiedNotEnrolledInChat: Bool {
    chatPreflightState == .notEnrolled
  }

  private var canProceedWithChatPreflight: Bool {
    guard !isCheckingChatPreflight else { return false }
    switch chatPreflightState {
    case .notEnrolled, .approvedOnThisDevice:
      return true
    case .requiresDeviceApproval, .verificationUnavailable, .none:
      return false
    }
  }

  private var deactivateNoticeMessage: LocalizedStringKey {
    if isVerifiedNotEnrolledInChat {
      return "Deactivating hides your profile and posts without losing your handle or social graph. You can reactivate anytime by signing back in."
    }
    return "Deactivating hides your profile and posts without losing your handle, social graph, or encrypted chat backups. You can reactivate anytime by signing back in."
  }

  private var deactivateConfirmationMessage: LocalizedStringKey {
    if isVerifiedNotEnrolledInChat {
      return "Your profile, posts, and feeds will be temporarily hidden. Your handle and social graph stay intact, and you can reactivate anytime by signing back in."
    }
    return "Your profile, posts, and feeds will be temporarily hidden. Your handle, social graph, and encrypted chat backups stay intact, and you can reactivate anytime by signing back in."
  }

  private var permanentDeletionFooterText: LocalizedStringKey {
    if isVerifiedNotEnrolledInChat {
      return "Your password is verified directly with your hosting provider in memory and is never saved. Deleting permanently removes your profile, posts, and local Catbird data."
    }
    return "Your password is verified directly with your hosting provider in memory and is never saved. Deleting your hosted account permanently removes your profile, posts, social graph, and all Catbird encrypted chat data."
  }

  private var permanentDeletionConfirmationMessage: LocalizedStringKey {
    if isVerifiedNotEnrolledInChat {
      return "This permanently deletes your Bluesky account, removes Circles you own and your Circle posts, and erases local Catbird data once your hosting provider confirms deletion. This cannot be undone."
    }
    return "This permanently deletes your Bluesky account, removes Circles you own and your Circle posts, and erases all encrypted chat backups and local Catbird data once your hosting provider confirms deletion. This cannot be undone."
  }

  private var eraseCatbirdDataFooterText: LocalizedStringKey {
    if isVerifiedNotEnrolledInChat {
      return "Erase everything Catbird holds for this account on Catbird’s servers and on this device: your sign-in with Catbird’s servers, notification registrations, drafts, local settings, and the Circle keys stored on this device. Your Bluesky account and posts are not deleted."
    }
    return "Erase everything Catbird holds for this account on Catbird’s servers and on this device: encrypted chat data, your sign-in with Catbird’s servers, notification registrations, drafts, local settings, and the Circle keys stored on this device. Your Bluesky account and posts are not deleted."
  }

  private var eraseCatbirdDataConfirmationMessage: LocalizedStringKey {
    if isVerifiedNotEnrolledInChat {
      return "This ends your sign-in with Catbird’s servers, stops push notifications, removes all drafts, local settings and Circle keys on this device, and signs you out."
    }
    return "This erases your encrypted chat data stored with Catbird, ends your sign-in with Catbird’s servers, stops push notifications, removes all drafts, local settings and Circle keys on this device, and signs you out."
  }

  @ViewBuilder
  private func chatPreflightBanner(for purpose: AccountDeletionTarget.Purpose) -> some View {
    if isCheckingChatPreflight && chatPreflightState == nil {
      HStack(spacing: Space.sm) {
        ProgressView()
        Text("Checking Encrypted Chat status…")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
      }
      .accessibilityIdentifier("AccountDeletion.ChatPreflightChecking")
    } else {
      switch chatPreflightState {
      case .notEnrolled:
        HStack(alignment: .top, spacing: Space.sm) {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(CatbirdTone.success.color(in: catbirdTheme))
            .accessibilityHidden(true)
          Text(
            purpose == .eraseCatbirdData
              ? "Encrypted Chat not active on this account. Ready to erase directly."
              : "Encrypted Chat not active on this account. Ready to delete directly."
          )
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
        }
        .accessibilityIdentifier("AccountDeletion.ChatPreflightNotEnrolled")
      case .requiresDeviceApproval:
        let message: LocalizedStringKey =
          purpose == .eraseCatbirdData
          ? "This account has Encrypted Chat enabled on another device. Approve this device in Encrypted Chat or erase from an approved device before continuing."
          : "This account has Encrypted Chat enabled on another device. Approve this device in Encrypted Chat or delete your account from an approved device before continuing."
        CatbirdNotice(
          tone: .warning,
          title: "Encrypted Chat Approval Required",
          message: message,
          actionTitle: "Check Again",
          action: { retryChatPreflight() }
        )
        .disabled(!isCurrentAccount || isCheckingChatPreflight)
        .accessibilityIdentifier("AccountDeletion.ChatPreflightRequiresApproval")
      case .verificationUnavailable:
        let message: LocalizedStringKey =
          purpose == .eraseCatbirdData
          ? "Catbird couldn’t check whether this account has Encrypted Chat devices right now. Check your connection and retry, or erase local device data only."
          : "Catbird couldn’t check whether this account has Encrypted Chat devices right now. Check your connection and retry before deleting your account."
        CatbirdNotice(
          tone: .warning,
          title: "Couldn’t Verify Encrypted Chat Status",
          message: message,
          actionTitle: "Retry",
          action: { retryChatPreflight() }
        )
        .disabled(!isCurrentAccount || isCheckingChatPreflight)
        .accessibilityIdentifier("AccountDeletion.ChatPreflightUnavailable")
      case .approvedOnThisDevice, .none:
        EmptyView()
      }
    }
  }

  private var canRequestDeletionCode: Bool {
    isCurrentAccount
      && canProceedWithChatPreflight
      && !isRequestingDeletionCode
      && !isDeletingHostedAccount
      && !isDeactivatingAccount
      && !deletionPassword.isEmpty
  }

  private var canSubmitPermanentDeletion: Bool {
    isCurrentAccount
      && canProceedWithChatPreflight
      && !isDeletingHostedAccount
      && !isDeactivatingAccount
      && AccountDeletionConfirmationCode.isValid(deletionConfirmationToken)
      && !deletionPassword.isEmpty
  }

  private var statusMessage: String? {
    switch flow.phase {
    case .ready, .cancelled, .opening:
      return nil
    case .opened:
      return "The website opened. Catbird can’t confirm changes or deletion made there."
    case .failed:
      return "Couldn’t open the website. Copy this address into your browser instead:"
    case .accountChanged:
      return "Your account changed. Close this page and start again from the account you want to manage."
    case .unavailable:
      return "Your hosting provider couldn’t be resolved. Close this page and try again."
    }
  }

  private func resolveAccountPage() async {
    flow.accountDidChange(to: appState.userDID, revision: accountRevision)
    guard flow.isResolvingDestination else { return }
    let target = flow.target
    guard isCurrentAccount, let client = appState.atProtoClient else {
      flow.resolveDestination(nil, currentDID: appState.userDID, currentRevision: accountRevision)
      return
    }
    let originatingAppState = appState
    do {
      let destination = try await originatingAppState.performSettingsAccountOperation {
        try Task.checkCancellation()
        guard (await client.getCurrentAccount())?.did == target.did,
              SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision) else {
          throw CancellationError()
        }
        try Task.checkCancellation()
        let pdsURL = try await client.resolveDIDToPDSURL(did: target.did)
        try Task.checkCancellation()
        guard SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision) else {
          throw CancellationError()
        }
        return await AccountManagementPageResolver().destination(
          forPDS: pdsURL,
          accountHandle: target.handle,
          userDID: target.did
        )
      }
      guard !Task.isCancelled else { return }
      flow.resolveDestination(destination, currentDID: appState.userDID, currentRevision: accountRevision)
    } catch {
      guard !Task.isCancelled else { return }
      flow.resolveDestination(nil, currentDID: appState.userDID, currentRevision: accountRevision)
    }
  }

  private func retryChatPreflight() {
    guard isCurrentAccount, !isCheckingChatPreflight else { return }
    preflightTask?.cancel()
    preflightTask = Task { @MainActor in
      await resolveChatEnrollmentPreflight()
    }
  }

  private func resolveChatEnrollmentPreflight() async {
    let target = flow.target
    guard isCurrentAccount else {
      chatPreflightState = nil
      return
    }
    let originatingAppState = appState
    isCheckingChatPreflight = true
    defer { isCheckingChatPreflight = false }

    let result = await AccountDeletionCoordinator.resolveChatEnrollmentPreflight(
      forDID: target.did,
      appStateOverride: originatingAppState,
      clientOverride: originatingAppState.atProtoClient
    )
    guard !Task.isCancelled,
      SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision)
    else {
      return
    }
    chatPreflightState = result
  }

  private func openAccountPage() {
    guard isCurrentAccount,
          let attempt = flow.prepareToOpen(currentDID: appState.userDID, currentRevision: accountRevision) else { return }
    #if os(iOS)
    inAppBrowserURL = IdentifiableURL(url: attempt.url)
    flow.finishOpening(attempt.id, accepted: true, currentDID: appState.userDID, currentRevision: accountRevision)
    #else
    openURL(attempt.url) { accepted in
      flow.finishOpening(attempt.id, accepted: accepted, currentDID: appState.userDID, currentRevision: accountRevision)
    }
    #endif
  }

  private func requestDeletionCode() {
    guard canRequestDeletionCode, let client = appState.atProtoClient else { return }
    let password = deletionPassword
    let factor = deletionAuthFactorToken
    isRequestingDeletionCode = true
    permanentDeletionError = nil
    permanentDeletionNotice = nil
    let target = flow.target
    let originatingAppState = appState
    Task { @MainActor in
      defer { isRequestingDeletionCode = false }
      do {
        try await originatingAppState.performSettingsAccountOperation {
          try Task.checkCancellation()
          guard (await client.getCurrentAccount())?.did == target.did,
                SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision) else {
            throw CancellationError()
          }
          let pdsURL = try await client.resolveDIDToPDSURL(did: target.did)
          try Task.checkCancellation()
          guard SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision) else {
            throw CancellationError()
          }
          try await AccountDeletionCoordinator.requestHostedAccountDeletionCode(
            forDID: target.did,
            password: password,
            authFactorToken: factor,
            pdsURL: pdsURL
          )
        }
        hasRequestedDeletionCode = true
        permanentDeletionNotice = "Check your email for the deletion confirmation code, then enter it below to confirm permanent account deletion."
      } catch is CancellationError {
        return
      } catch let err as PDSDirectDeletionError {
        Logger(subsystem: "blue.catbird", category: "AccountDeletion")
          .error("Failed to request deletion confirmation code: \(err.localizedDescription, privacy: .public)")
        if case .authFactorTokenRequired = err {
          requiresAuthFactorToken = true
        }
        permanentDeletionError = UserFacingError.message(for: err)
      } catch {
        Logger(subsystem: "blue.catbird", category: "AccountDeletion")
          .error("Failed to request deletion confirmation code: \(error.localizedDescription, privacy: .public)")
        permanentDeletionError = Self.describePermanentDeletionError(error)
      }
    }
  }

  private func performPermanentAccountDeletion() {
    guard canSubmitPermanentDeletion, let client = appState.atProtoClient else { return }
    let normalizedToken = AccountDeletionConfirmationCode.normalize(deletionConfirmationToken)
    let password = deletionPassword
    let factor = deletionAuthFactorToken
    let target = flow.target
    let originatingAppState = appState
    isDeletingHostedAccount = true
    permanentDeletionError = nil

    Task { @MainActor in
      do {
        try await originatingAppState.performSettingsAccountOperation {
          try Task.checkCancellation()
          guard (await client.getCurrentAccount())?.did == target.did,
                SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision) else {
            throw CancellationError()
          }
          let pdsURL = try await client.resolveDIDToPDSURL(did: target.did)
          try Task.checkCancellation()
          guard SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision) else {
            throw CancellationError()
          }
          try await AccountDeletionCoordinator.performHostedAccountDeletion(
            forDID: target.did,
            password: password,
            confirmationToken: normalizedToken,
            authFactorToken: factor,
            pdsURL: pdsURL,
            modelContext: modelContext,
            appStateOverride: originatingAppState,
            clientOverride: client,
            chatPreflightState: chatPreflightState
          )
        }
        deletionPassword = ""
        deletionAuthFactorToken = ""
        deletionConfirmationToken = ""
        dismiss()
      } catch is CancellationError {
        isDeletingHostedAccount = false
      } catch let err as PDSDirectDeletionError {
        Logger(subsystem: "blue.catbird", category: "AccountDeletion")
          .error("Failed to perform permanent account deletion: \(err.localizedDescription, privacy: .public)")
        if case .authFactorTokenRequired = err {
          requiresAuthFactorToken = true
        }
        permanentDeletionError = UserFacingError.message(for: err)
        isDeletingHostedAccount = false
      } catch {
        Logger(subsystem: "blue.catbird", category: "AccountDeletion")
          .error("Failed to perform permanent account deletion: \(error.localizedDescription, privacy: .public)")
        permanentDeletionError = Self.describePermanentDeletionError(error)
        isDeletingHostedAccount = false
      }
    }
  }

  private func exportRepositoryData() {
    guard isCurrentAccount, !isExportingData, let client = appState.atProtoClient else { return }
    let target = flow.target
    let originatingAppState = appState
    let handle = target.handle ?? target.did
    let sanitizedHandle = handle.replacingOccurrences(of: "/", with: "-")
    exportFilename = "\(sanitizedHandle)-repository.car"
    isExportingData = true
    guardrailError = nil

    exportTask?.cancel()
    exportTask = Task { @MainActor in
      defer { isExportingData = false }
      do {
        try await originatingAppState.performSettingsAccountOperation {
          try Task.checkCancellation()
          guard (await client.getCurrentAccount())?.did == target.did,
                SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision) else {
            throw CancellationError()
          }
          let (code, output) = try await client.com.atproto.sync.getRepo(
            input: .init(did: try DID(didString: target.did))
          )
          guard !Task.isCancelled,
                SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision) else {
            return
          }
          if code == 200, let output, !output.data.isEmpty {
            self.exportDocument = CARFileDocument(data: output.data)
            self.isShowingFileExporter = true
          } else {
            self.guardrailError = String(localized: "Couldn’t get your data from Bluesky. Try again.", comment: "Export failure inside AccountDeletionSheet.")
          }
        }
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled,
              SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision) else {
          return
        }
        guardrailError = UserFacingError.message(for: error, action: "download your data")
          ?? String(
            localized: "Couldn’t download your data right now. Please try again.",
            comment: "Fallback error when exporting account data fails before account deletion."
          )
      }
    }
  }

  private func deactivateAccount() {
    guard isCurrentAccount, !isDeactivatingAccount else { return }
    let target = flow.target
    let originatingAppState = appState
    isDeactivatingAccount = true
    guardrailError = nil

    Task { @MainActor in
      defer { isDeactivatingAccount = false }
      do {
        try await appStateManager.authentication.ensureGatewayPermission(.accountStatusManage) { authURL in
          try await webAuthenticationSession.authenticateCatbird(
            using: authURL,
            callbackRoute: .permissionCallback,
            preferredBrowserSession: .shared
          )
        }
        guard !Task.isCancelled,
              originatingAppState.userDID == target.did,
              SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision),
              let client = originatingAppState.atProtoClient else {
          return
        }
        try await AccountDeletionCoordinator.deactivateHostedAccount(
          forDID: target.did,
          accountRevision: target.accountRevision,
          client: client,
          appState: originatingAppState
        )
        guard SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision) else { return }
        await appStateManager.logout(isManual: true)
        dismiss()
      } catch is CancellationError {
        return
      } catch GatewayPermissionError.cancelled, GatewayPermissionError.stateChanged {
        return
      } catch {
        guard SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision) else { return }
        guardrailError = UserFacingError.message(for: error, action: "deactivate your account")
          ?? String(
            localized: "Couldn’t deactivate your account right now. Please try again.",
            comment: "Fallback error when deactivating an account fails."
          )
      }
    }
  }

  static func describePermanentDeletionError(_ error: Error) -> String {
    if let directError = error as? PDSDirectDeletionError,
       let message = UserFacingError.message(for: directError) {
      return message
    }
    let raw = String(describing: error)
    if raw.contains("ExpiredToken") {
      return String(localized: "That confirmation code has expired. Request a new email confirmation code and try again.", comment: "Account deletion error when confirmation code expired.")
    }
    if raw.contains("InvalidToken") {
      return String(localized: "That confirmation code is invalid. Check the code from your email and try again.", comment: "Account deletion error when confirmation code is invalid.")
    }
    return UserFacingError.message(
      for: error,
      action: String(localized: "delete your account", comment: "Action phrase when permanent account deletion fails")
    ) ?? String(localized: "Couldn’t delete your account. Try again.", comment: "Fallback error when permanent account deletion fails")
  }

  private func eraseAccountData(skipRemoteMLSErasure: Bool) {
    guard isCurrentAccount, !isErasingData else { return }
    isErasingData = true
    erasureError = nil
    let did = flow.target.did
    let originatingAppState = appState
    let preflightState = chatPreflightState
    Task { @MainActor in
      do {
        try await AccountDeletionCoordinator.eraseCatbirdData(
          forDID: did,
          modelContext: modelContext,
          skipRemoteMLSErasure: skipRemoteMLSErasure,
          appStateOverride: originatingAppState,
          clientOverride: originatingAppState.atProtoClient,
          chatPreflightState: preflightState
        )
        dismiss()
      } catch {
        Logger(subsystem: "blue.catbird", category: "AccountDeletion")
          .error("Failed to erase Catbird account data: \(error.localizedDescription, privacy: .public)")
        erasureError = UserFacingError.message(
          for: error,
          action: String(localized: "erase your Catbird data", comment: "Action phrase when erasing Catbird account data fails")
        )
        isErasingData = false
      }
    }
  }
}

private struct PasswordInputModifier: ViewModifier {
  func body(content: Content) -> some View {
    content
      .textContentType(.password)
      .autocorrectionDisabled()
  }
}

private struct OneTimeCodeInputModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content
      .textContentType(.oneTimeCode)
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
    #else
    content
      .textContentType(.oneTimeCode)
      .autocorrectionDisabled()
    #endif
  }
}

#if os(iOS)
struct SafariView: UIViewControllerRepresentable {
  let url: URL
  var onDismiss: (() -> Void)? = nil

  func makeUIViewController(context: Context) -> SFSafariViewController {
    let configuration = SFSafariViewController.Configuration()
    configuration.entersReaderIfAvailable = false
    let controller = SFSafariViewController(url: url, configuration: configuration)
    controller.dismissButtonStyle = .close
    controller.delegate = context.coordinator
    return controller
  }

  func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}

  func makeCoordinator() -> Coordinator {
    Coordinator(onDismiss: onDismiss)
  }

  final class Coordinator: NSObject, SFSafariViewControllerDelegate {
    let onDismiss: (() -> Void)?

    init(onDismiss: (() -> Void)?) {
      self.onDismiss = onDismiss
    }

    func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
      onDismiss?()
    }
  }
}
#endif
