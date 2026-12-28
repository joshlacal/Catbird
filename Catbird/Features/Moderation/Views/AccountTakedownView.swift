//
//  AccountTakedownView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 8/24/26.
//

import OSLog
import SwiftUI
import Petrel

/// Full-screen interstitial view shown when the authenticated account has been taken down or suspended.
struct AccountTakedownView: View {
  let appState: AppState
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(\.catbirdTheme) private var theme

  @State private var showingAppealForm: Bool = false
  @State private var appealDetails: String = ""
  @State private var isSubmitting: Bool = false
  @State private var appealSubmitted: Bool = false
  @State private var errorMessage: String? = nil
  @State private var isSigningOut: Bool = false
  @State private var showingAccountSwitcher: Bool = false
  @FocusState private var isAppealFocused: Bool

  private let logger = Logger(subsystem: "blue.catbird", category: "AccountTakedownView")
  private let maxAppealCharacters: Int = 1000

  private var isOverLimit: Bool {
    appealDetails.count > maxAppealCharacters
  }

  private var canSubmit: Bool {
    !appealDetails.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isOverLimit && !isSubmitting
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: Space.xxl) {
          headerView

          if appealSubmitted {
            appealSubmittedView
          } else if showingAppealForm {
            appealFormView
          } else {
            actionButtonsView
          }

          if let errorMessage = errorMessage {
            errorBanner(errorMessage)
          }

          Spacer(minLength: Space.x3l)
        }
        .padding(.horizontal, Space.xxl)
        .padding(.vertical, Space.x3l)
        .catbirdMeasure(.prose)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Account Status")
      .platformInlineNavigationTitle()
      .sheet(isPresented: $showingAccountSwitcher) {
        AccountSwitcherView()
          .environment(appStateManager)
      }
    }
  }

  // MARK: - Header

  private var headerView: some View {
    VStack(spacing: Space.lg) {
      Image(systemName: "exclamationmark.triangle.fill")
        .catbirdSymbol(.hero)
        .foregroundStyle(theme.semantic(.danger))
        .padding(.top, Space.lg)
        .accessibilityHidden(true)

      Text("Account Taken Down")
        .appFont(AppTextRole.title1.weight(.bold))
        .foregroundStyle(theme.text(.primary))
        .multilineTextAlignment(.center)

      CatbirdNotice(tone: .danger, message: Text(statusMessage))
    }
  }

  private var statusMessage: String {
    let reason = "has been taken down for violating the Terms of Service or Community Guidelines."
    if let handle = appState.currentUserProfile?.handle.description ?? appStateManager.authentication.handle {
      return "Your account (@\(handle)) \(reason)"
    }
    return "Your account \(reason)"
  }

  // MARK: - Initial Actions

  private var actionButtonsView: some View {
    VStack(spacing: Space.md) {
      Button {
        errorMessage = nil
        showingAppealForm = true
      } label: {
        Label("Submit Appeal", systemImage: "doc.badge.plus")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

      Button {
        showingAccountSwitcher = true
      } label: {
        Label("Switch / Add Account", systemImage: "person.2.circle")
      }
      .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
      .disabled(isSigningOut)

      Button {
        Task {
          await handleSignOut()
        }
      } label: {
        Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
      }
      .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true, isLoading: isSigningOut))
      .disabled(isSigningOut)
    }
    .padding(.top, Space.sm)
  }

  // MARK: - Appeal Form

  private var appealFormView: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("Appeal Takedown")
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))

        Text("Explain why you believe your account should be restored. A moderator will review your appeal.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }

      VStack(alignment: .trailing, spacing: Space.sm) {
        TextField(
          "Explain why your account should be restored",
          text: $appealDetails,
          prompt: Text("Explain why your account should be restored")
            .foregroundStyle(theme.text(.secondary)),
          axis: .vertical
        )
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.primary))
        .lineLimit(5...10)
        .focused($isAppealFocused)
        .padding(Space.md)
        .catbirdTextFieldChrome(isFocused: isAppealFocused, hasError: isOverLimit)

        Text("\(appealDetails.count)/\(maxAppealCharacters)")
          .appFont(AppTextRole.caption)
          .monospacedDigit()
          .foregroundStyle(isOverLimit ? theme.semantic(.danger) : theme.text(.secondary))
      }

      HStack(spacing: Space.md) {
        Button("Cancel") {
          isAppealFocused = false
          showingAppealForm = false
          errorMessage = nil
        }
        .buttonStyle(.catbird(.tonal, size: .md))
        .disabled(isSubmitting)

        Spacer()

        Button {
          isAppealFocused = false
          Task {
            await submitAppeal()
          }
        } label: {
          Text("Submit Appeal")
        }
        .buttonStyle(.catbird(.primary, size: .md, isLoading: isSubmitting))
        .disabled(!canSubmit && !isSubmitting)
      }
    }
    .padding(Space.lg)
    .catbirdCard(.panel)
  }

  // MARK: - Submitted State

  private var appealSubmittedView: some View {
    VStack(spacing: Space.lg) {
      CatbirdNotice(
        tone: .success,
        title: Text("Appeal Submitted"),
        message: Text(
          "Your appeal was received and is waiting for a moderator to review it. You’ll be notified when a decision is made."
        )
      )

      VStack(spacing: Space.md) {
        Button {
          showingAccountSwitcher = true
        } label: {
          Label("Switch / Add Account", systemImage: "person.2.circle")
        }
        .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
        .disabled(isSigningOut)

        Button {
          Task {
            await handleSignOut()
          }
        } label: {
          Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
        }
        .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true, isLoading: isSigningOut))
        .disabled(isSigningOut)
      }
    }
    .padding(Space.lg)
    .catbirdCard(.panel)
  }

  // MARK: - Error Banner

  private func errorBanner(_ message: String) -> some View {
    CatbirdNotice(tone: .error, message: Text(message))
  }
    
    // MARK: - Actions
    
    private func submitAppeal() async {
        guard canSubmit else { return }
        isSubmitting = true
        errorMessage = nil
        
        guard let client = appState.atProtoClient else {
            errorMessage = String(localized: "You’re signed out. Sign in again to submit an appeal.", comment: "Account takedown appeal error when signed out.")
            isSubmitting = false
            return
        }
        
        let reportingService = ReportingService(client: client)
        
        do {
            let success = try await reportingService.submitAccountAppeal(
                userDID: appState.userDID,
                details: appealDetails.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            
            if success {
                appealSubmitted = true
                showingAppealForm = false
            } else {
                errorMessage = String(localized: "Couldn’t send your appeal. Try again later.", comment: "Account takedown appeal error.")
            }
        } catch let appealError as LabelAppealError {
            logger.error("Account appeal rejected: \(appealError.localizedDescription, privacy: .public)")
            if appealError == .alreadyAppealed {
                errorMessage = String(localized: "You’ve already appealed this decision, and it’s under review.", comment: "Account takedown appeal error when appeal was already submitted.")
            } else {
                errorMessage = String(localized: "Couldn’t send your appeal. Check your connection and try again.", comment: "Account takedown appeal error.")
            }
        } catch {
            logger.error("Account appeal failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Couldn’t send your appeal. Check your connection and try again.", comment: "Account takedown appeal error.")
        }
        
        isSubmitting = false
    }
    
    private func handleSignOut() async {
        isSigningOut = true
        await appStateManager.logout()
        isSigningOut = false
    }
}
