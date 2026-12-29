//
//  MultiAccountPostActionSheet.swift
//  Catbird
//
//  Compact half-sheet opened on long-press of Like or Repost when >=2 accounts
//  are authenticated. Executes strictly through the chosen account's session
//  with strict PostShadowManager isolation and transient Undo toast confirmation.
//

import OSLog
import Petrel
import SwiftUI

private let multiAccountSheetLogger = Logger(
  subsystem: "blue.catbird", category: "MultiAccountPostActionSheet"
)

struct MultiAccountPostActionSheet: View {
  let request: CrossAccountPostActionRequest
  let primaryAppState: AppState

  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  @State private var accounts: [CrossAccountActionAccount] = []
  @State private var engagements: [String: CrossAccountViewerEngagement] = [:]
  @State private var isLoadingStates = true
  @State private var inFlightAccountDID: String?
  @State private var errorMessage: String?

  private var coordinator: MultiAccountPostActionCoordinator {
    MultiAccountPostActionCoordinator(primaryAppState: primaryAppState)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.sm) {
          if let errorMessage {
            CatbirdNotice(tone: .danger, message: Text(verbatim: errorMessage))
              .padding(.horizontal, Space.screenMargin)
              .padding(.top, Space.sm)
          }

          Text(
            request.kind == .like
              ? LocalizedStringKey("Choose an account to like or remove a like without switching your active timeline.")
              : LocalizedStringKey(
                "Choose an account to repost or remove a repost without switching your active timeline.")
          )
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .padding(.horizontal, Space.screenMargin)
          .padding(.top, Space.xs)

          VStack(spacing: 0) {
            ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
              MultiAccountActionRow(
                account: account,
                kind: request.kind,
                engagement: engagements[account.did],
                isLoadingStates: isLoadingStates,
                isBusy: inFlightAccountDID == account.did,
                isDisabled: inFlightAccountDID != nil
              ) {
                Task { await performAction(for: account) }
              }
              if index < accounts.count - 1 {
                CatbirdHairline(extent: .leadingInset(Space.screenMargin + AvatarSize.md + Space.md))
              }
            }
          }
          .padding(.vertical, Space.xs)
        }
      }
      .background(theme.surface(.canvas))
      .navigationTitle(Text(verbatim: request.kind.sheetTitle))
      .modifier(MultiAccountSheetTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark")
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .disabled(inFlightAccountDID != nil)
          .accessibilityLabel(Text("Close", comment: "Closes the cross-account action sheet"))
        }
      }
    }
    .presentationDetents([.medium])
    .presentationDragIndicator(.visible)
    .task(id: request.id) {
      await loadAccountsAndStates()
    }
    .accessibilityIdentifier("multiAccountPostAction.sheet")
  }

  private func loadAccountsAndStates() async {
    isLoadingStates = true
    defer { isLoadingStates = false }
    let available = MultiAccountPostActionCoordinator.availableActionAccounts(
      primaryAppState: primaryAppState
    )
    accounts = available
    engagements = await coordinator.loadEngagements(for: request.post, accounts: available)
  }

  private func performAction(for account: CrossAccountActionAccount) async {
    guard inFlightAccountDID == nil else { return }
    inFlightAccountDID = account.did
    errorMessage = nil
    defer { inFlightAccountDID = nil }

    let activeCoordinator = coordinator
    let currentEngagement = engagements[account.did]
    do {
      let outcome = try await activeCoordinator.toggle(
        request.kind,
        for: request.post,
        as: account,
        currentEngagement: currentEngagement
      )
      CatbirdFeedback.play(outcome.feedbackEvent)
      var updated = currentEngagement ?? CrossAccountViewerEngagement()
      updated.setRecordURI(outcome.newRecordURI, for: request.kind)
      engagements[account.did] = updated
      showOutcomeToast(outcome: outcome, coordinator: activeCoordinator)
      dismiss()
    } catch {
      multiAccountSheetLogger.error("Cross-account action failed: \(error.localizedDescription, privacy: .public)")
      let actionPhrase =
        request.kind == .like
        ? String(localized: "update like for @\(account.handle)", comment: "Cross-account like failure action")
        : String(localized: "update repost for @\(account.handle)", comment: "Cross-account repost failure action")
      errorMessage =
        UserFacingError.message(for: error, action: actionPhrase)
        ?? String(
          localized: "Couldn’t complete that action right now. Try again.",
          comment: "Fallback cross-account failure copy")
    }
  }

  private func showOutcomeToast(
    outcome: CrossAccountActionOutcome,
    coordinator activeCoordinator: MultiAccountPostActionCoordinator
  ) {
    let toastManager = primaryAppState.toastManager
    let post = request.post
    toastManager.show(
      ToastItem(
        message: outcome.toastMessage,
        icon: outcome.toastIcon,
        duration: 4.5,
        actionTitle: String(localized: "Undo", comment: "Undo button on cross-account action toast"),
        action: {
          Task { @MainActor in
            do {
              try await activeCoordinator.undo(outcome, for: post)
              CatbirdFeedback.play(outcome.undoFeedbackEvent)
              toastManager.show(
                ToastItem(
                  message: String(
                    localized: "Undid action for @\(outcome.account.handle)",
                    comment: "Toast confirming cross-account undo"
                  ),
                  icon: "arrow.uturn.backward.circle.fill"
                )
              )
            } catch {
              toastManager.showError(
                error,
                action: String(localized: "undo that action", comment: "Undo failure action phrase")
              )
            }
          }
        }
      )
    )
  }
}

private struct MultiAccountActionRow: View {
  let account: CrossAccountActionAccount
  let kind: CrossAccountPostActionKind
  let engagement: CrossAccountViewerEngagement?
  let isLoadingStates: Bool
  let isBusy: Bool
  let isDisabled: Bool
  let onTap: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private var isAlreadyActive: Bool {
    engagement?.recordURI(for: kind) != nil
  }

  var body: some View {
    Button(action: onTap) {
      HStack(spacing: Space.md) {
        CatbirdAvatar(
          url: account.avatarURL,
          displayName: account.displayName,
          handle: account.handle,
          size: AvatarSize.md,
          did: account.did
        )

        VStack(alignment: .leading, spacing: Space.hairline) {
          HStack(spacing: Space.xs) {
            Text(verbatim: account.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? "@\(account.handle)")
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
              .lineLimit(1)

            if account.isPrimary {
              CatbirdBadge(Text("Active", comment: "Active timeline badge"), tone: .info)
            }
          }

          Text(verbatim: "@\(account.handle)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }

        Spacer(minLength: Space.sm)
        trailingStatus
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isDisabled)
    .accessibilityIdentifier("multiAccountPostAction.row.\(account.did)")
  }

  @ViewBuilder
  private var trailingStatus: some View {
    if isBusy || (isLoadingStates && engagement == nil) {
      ProgressView()
        .controlSize(.small)
    } else if isAlreadyActive {
      CatbirdBadge(
        Text(verbatim: kind.activeStatusLabel),
        systemImage: kind.activeSymbol,
        tone: kind == .like ? .danger : .success
      )
    } else {
      HStack(spacing: Space.xs) {
        Image(systemName: kind.inactiveSymbol)
          .catbirdSymbol(.inline)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHidden(true)
        Text(verbatim: kind.inactiveActionLabel)
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(theme.accentText)
      }
    }
  }
}

private struct MultiAccountSheetTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
