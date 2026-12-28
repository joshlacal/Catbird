//
//  AccountDeactivatedView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 8/24/26.
//

import SwiftUI
import Petrel

/// Full-screen interstitial view shown when the authenticated account is deactivated.
struct AccountDeactivatedView: View {
  let appState: AppState
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(\.catbirdTheme) private var theme

  @State private var isReactivating: Bool = false
  @State private var isSigningOut: Bool = false
  @State private var showingAccountSwitcher: Bool = false
  @State private var errorMessage: String? = nil

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: Space.xxl) {
          headerView

          if let errorMessage = errorMessage {
            errorBanner(errorMessage)
          }

          actionButtonsView

          Spacer(minLength: Space.x3l)
        }
        .padding(.horizontal, Space.xxl)
        .padding(.vertical, Space.x3l)
        .catbirdMeasure(.prose)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Account Deactivated")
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
      Image(systemName: "person.crop.circle.badge.xmark")
        .catbirdSymbol(.hero)
        .foregroundStyle(theme.semantic(.warning))
        .padding(.top, Space.lg)
        .accessibilityHidden(true)

      Text("Account Deactivated")
        .appFont(AppTextRole.title1.weight(.bold))
        .foregroundStyle(theme.text(.primary))
        .multilineTextAlignment(.center)

      CatbirdNotice(tone: .warning, message: Text(statusMessage))
    }
  }

  private var statusMessage: String {
    let details = "is deactivated. Posts, feeds, and other social features are unavailable until you reactivate it."
    if let handle = appState.currentUserProfile?.handle.description ?? appStateManager.authentication.handle {
      return "Your account (@\(handle)) \(details)"
    }
    return "Your account \(details)"
  }

  // MARK: - Actions

  private var actionButtonsView: some View {
    VStack(spacing: Space.md) {
      Button {
        Task {
          await handleReactivate()
        }
      } label: {
        Label("Reactivate Account", systemImage: "arrow.clockwise.circle.fill")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isReactivating))
      .disabled(isReactivating || isSigningOut)

      Button {
        showingAccountSwitcher = true
      } label: {
        Label("Switch / Add Account", systemImage: "person.2.circle")
      }
      .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
      .disabled(isReactivating || isSigningOut)

      Button {
        Task {
          await handleSignOut()
        }
      } label: {
        Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
      }
      .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true, isLoading: isSigningOut))
      .disabled(isReactivating || isSigningOut)
    }
    .padding(.top, Space.sm)
  }

  // MARK: - Error Banner

  private func errorBanner(_ message: String) -> some View {
    CatbirdNotice(tone: .error, message: Text(message))
  }
    
    // MARK: - Handlers
    
    private func handleReactivate() async {
        isReactivating = true
        errorMessage = nil
        
        do {
            try await appStateManager.reactivateAccount(appState: appState)
        } catch {
            errorMessage = UserFacingError.message(for: error, action: "reactivate your account")
        }
        
        isReactivating = false
    }
    
    private func handleSignOut() async {
        isSigningOut = true
        await appStateManager.logout()
        isSigningOut = false
    }
}
