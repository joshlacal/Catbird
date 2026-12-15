#if os(iOS)
  import SwiftUI

  // MARK: - Profile State & FAB Views

  struct ProfileLoadingStateView: View {
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(spacing: Space.md) {
        ProgressView()
        Text("Loading profile…")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(theme.surface(.canvas))
    }
  }

  struct ProfileErrorStateView: View {
    let error: Error?
    let onRetry: @MainActor () -> Void
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      Group {
        if case ProfileError.unavailable? = error as? ProfileError {
          ContentUnavailableView(
            "Account Unavailable",
            systemImage: "person.crop.circle.badge.exclamationmark",
            description: Text("This account may have been deactivated, suspended or deleted.")
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(theme.surface(.canvas))
        } else if let error {
          ErrorStateView(
            error: error,
            context: String(
              localized: "Failed to load profile",
              comment: "Error context shown when loading a user profile fails."
            ),
            retryAction: onRetry
          )
        } else {
          VStack(spacing: Space.lg) {
            Image(systemName: "exclamationmark.triangle")
              .appFont(size: AvatarSize.lg)
              .foregroundStyle(theme.text(.primary))

            Text("Profile Not Found")
              .appFont(AppTextRole.title2.weight(.semibold))
              .foregroundStyle(theme.text(.primary))

            Text("This profile may not exist, or you may not be able to view it.")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
              .multilineTextAlignment(.center)
              .padding(.horizontal, Space.lg)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(theme.surface(.canvas))
        }
      }
    }
  }

  /// Compact 62×62 FAB button hosted inside `CatbirdFABHostView` on the iPad Profile tab root.
  struct ProfileComposeFABButton: View {
    let appState: AppState
    let sceneContext: SceneNavigationContext
    let actions: MainComposeOverlayActions

    @Environment(\.catbirdTheme) private var theme
    @State private var showingClearDraftConfirmation = false

    private var session: SceneComposerEditingSession {
      sceneContext.composerEditingSession
    }

    private var canShowAskCatbird: Bool {
      FAB.allowsAskCatbird(
        isAvailable: CopilotAvailability.isAvailable,
        userDID: appState.userDID,
        allowsGeneralContent: appState.ageAccess.allows(.generalContent)
      )
    }

    var body: some View {
      Menu {
        ForEach(FAB.quickActions(hasCamera: false, availableCameraMediaTypes: [])) { action in
          Button {
            switch action {
            case .newPost: actions.newPost()
            case .browseDrafts: actions.showDrafts()
            case .takePhoto: actions.takePhoto()
            case .recordVideo: actions.recordVideo()
            }
          } label: {
            Label(action.localizedTitle, systemImage: action.systemImage)
          }
        }

        if canShowAskCatbird {
          Divider()
          Button {
            sceneContext.presentCopilot(context: .general)
          } label: {
            Label("Ask Catbird", systemImage: "sparkles")
          }
        }

        if session.hasMinimizedDraft {
          Divider()
          Button(role: .destructive) {
            showingClearDraftConfirmation = true
          } label: {
            Label("Clear Draft", systemImage: "trash")
          }
        }
      } label: {
        ZStack {
          Image(systemName: session.hasMinimizedDraft ? "doc.text" : "pencil")
            .appFont(AppTextRole.title2.weight(.medium))
            .foregroundStyle(theme.onAccent)
        }
        .frame(width: FAB.circleSize, height: FAB.circleSize)
        .contentShape(Circle())
      } primaryAction: {
        PlatformHaptics.light()
        actions.compose()
      }
      .clipShape(Circle())
      .catbirdGlass(.clear, in: Circle(), interactive: true, tinted: true)
      .catbirdElevation(.floating)
      .accessibilityLabel(
        session.hasMinimizedDraft
          ? String(localized: "Resume draft", comment: "Accessibility label on compose FAB with draft.")
          : String(localized: "Compose post", comment: "Accessibility label on compose FAB.")
      )
      .accessibilityIdentifier("compose.fab")
      .confirmationDialog(
        session.savedDraftID != nil
          ? String(localized: "Discard Draft Changes?", comment: "Confirm discarding draft changes.")
          : String(localized: "Clear Draft?", comment: "Confirm clearing draft."),
        isPresented: $showingClearDraftConfirmation,
        titleVisibility: .visible
      ) {
        if session.savedDraftID != nil {
          Button("Revert Changes (Keep Saved Draft)") {
            actions.revertDraft()
          }
        }
        Button(
          session.savedDraftID != nil ? "Delete Saved Draft" : "Clear Draft",
          role: .destructive
        ) {
          actions.clearDraft()
        }
        Button("Cancel", role: .cancel) {}
      }
    }
  }
#endif
