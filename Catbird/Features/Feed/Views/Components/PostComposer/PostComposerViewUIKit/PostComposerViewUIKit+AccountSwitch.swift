//
//  PostComposerViewUIKit+AccountSwitch.swift
//  Catbird
//
//  Handles both full account-transfer switches and in-place posting-account
//  switching inside the composer without losing draft text or media, including
//  inline block & threadgate reply-permission preflight feedback.
//

import Petrel
import SwiftUI

// MARK: - In-Place Account Picker Request

struct ComposerInlineAccountPickerRequest: Identifiable {
  let id = UUID()
}

// MARK: - PostComposerViewUIKit Account Switch Extension

extension PostComposerViewUIKit {
  /// Only the verified switch callback may close the source editor.
  /// Cancel, same-account selection and failed authentication leave it open.
  func handleAccountSwitchComplete(
    _ outcome: AccountSwitchOutcome,
    vm: PostComposerViewModel,
    snapshot: ComposerEditingSnapshot?
  ) {
    guard case let .switched(accountDID, reopenID) = outcome,
          let snapshot, reopenID != nil,
          accountDID != snapshot.claim.accountDID,
      snapshot.claim == vm.editingClaim
    else { return }
    _ = vm.detachEditingDraftForTransfer(snapshot)
    autoSaveTask?.cancel()
    suppressAutoSaveOnDismiss = true
    dismiss()
  }

  /// Opens the lightweight in-place posting account picker when multiple public
  /// accounts are signed in, preserving draft text, facets, and attached media.
  /// Falls back to the full AccountSwitcherView when only one account is signed in
  /// or when switching a Circle destination.
  func openComposerAccountSwitcher(viewModel: PostComposerViewModel) {
    if revision == nil,
      viewModel.destination == .public,
      MultiAccountPostActionCoordinator.hasMultipleAuthenticatedAccounts()
    {
      inlineAccountPickerRequest = ComposerInlineAccountPickerRequest()
      return
    }
    if hasContent(vm: viewModel) {
      viewModel.saveDraftIfNeeded()
    }
    accountSwitchSnapshot = viewModel.captureEditingSnapshot()
    showingAccountSwitcher = accountSwitchSnapshot != nil
  }

  func openFullAccountSwitcherFromInlinePicker(viewModel: PostComposerViewModel) {
    inlineAccountPickerRequest = nil
    if hasContent(vm: viewModel) {
      viewModel.saveDraftIfNeeded()
    }
    accountSwitchSnapshot = viewModel.captureEditingSnapshot()
    showingAccountSwitcher = accountSwitchSnapshot != nil
  }

  /// Available authenticated accounts formatted for the inline composer account picker.
  func composerPostingAccounts(viewModel: PostComposerViewModel) -> [ComposerPostingAccount] {
    let available = MultiAccountPostActionCoordinator.availableActionAccounts(
      primaryAppState: appState
    )
    if available.isEmpty {
      return [viewModel.activePostingAccount]
    }
    return available.map { account in
      ComposerPostingAccount(
        did: account.did,
        handle: account.handle,
        displayName: account.displayName,
        avatarURL: account.avatarURL
      )
    }
  }

  /// Callback passed into `RichEditorContainer` to capture stripped tracking links for Undo.
  func trackingLinkStrippedHandler(
    for viewModel: PostComposerViewModel
  ) -> TrackingLinkStrippedCallback? {
    guard revision == nil else { return nil }
    return { result, previousText, previousSelection, previousFacets in
      _ = viewModel.recordCleanedTrackingLinkPaste(
        result,
        previousText: previousText,
        previousSelection: previousSelection,
        previousLinkFacets: previousFacets
      )
    }
  }
}

// MARK: - Tappable Author Avatar / @handle Pill

struct ComposerPostingAccountPill: View {
  let account: ComposerPostingAccount
  let isReply: Bool
  let canSwitchInPlace: Bool
  let isDisabled: Bool
  let onTap: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: onTap) {
      HStack(spacing: Space.sm) {
        CatbirdAvatar(
          url: account.avatarURL,
          displayName: account.displayName,
          handle: account.handle,
          size: AvatarSize.xs,
          did: account.did
        )

        if isReply {
          Text(
            "Replying as @\(account.handle)",
            comment: "Inline composer account switcher pill label when composing a reply"
          )
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)
        } else {
          Text(verbatim: "@\(account.handle)")
            .appFont(AppTextRole.footnote.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
        }

        if canSwitchInPlace {
          Image(systemName: "chevron.up.chevron.down")
            .catbirdSymbol(.inline, weight: .semibold)
            .foregroundStyle(theme.text(.secondary))
            .accessibilityHidden(true)
        }
      }
    }
    .buttonStyle(.catbird(.outline, size: .sm))
    .frame(minHeight: ControlHeight.minHitTarget)
    .disabled(isDisabled)
    .accessibilityIdentifier("composer.postingAccountPill")
    .accessibilityLabel(
      isReply
        ? Text("Replying as @\(account.handle)", comment: "VoiceOver label for reply account switcher pill")
        : Text("Posting as @\(account.handle)", comment: "VoiceOver label for post account switcher pill")
    )
    .accessibilityHint(
      canSwitchInPlace
        ? Text(
          "Switch posting account without losing your draft.",
          comment: "VoiceOver hint for inline account switcher pill"
        )
        : Text("Manage accounts.", comment: "VoiceOver hint when only one account is signed in")
    )
  }
}

// MARK: - Inline Reply Permission Preflight Banner

struct ComposerReplyPermissionBanner: View {
  let state: ReplyPermissionPreflightState
  let canSwitchAccount: Bool
  let onSwitchAccount: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    switch state {
    case .notApplicable, .allowed:
      EmptyView()
    case .checking(let handle):
      HStack(spacing: Space.sm) {
        ProgressView()
          .controlSize(.small)
        Text(
          "Checking reply permissions for @\(handle)…",
          comment: "Inline status shown while checking block and threadgate reply permissions"
        )
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
        Spacer(minLength: 0)
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
      .catbirdCard(.panel, radius: .sm)
      .accessibilityIdentifier("composer.replyPreflight.checking")
    case .blocked(let denial):
      CatbirdNotice(
        tone: denial.kind == .threadgateRestricted ? .warning : .danger,
        title: Text(verbatim: denial.title),
        message: Text(verbatim: denial.message),
        actionTitle: canSwitchAccount
          ? Text("Switch Account", comment: "Action button on reply restriction banner to pick another account")
          : nil,
        action: canSwitchAccount ? onSwitchAccount : nil
      )
      .accessibilityIdentifier("composer.replyPreflight.blocked")
    }
  }
}

// MARK: - Inline Composer Account Picker Sheet

struct ComposerInlineAccountPickerSheet: View {
  let accounts: [ComposerPostingAccount]
  let selectedAccountDID: String
  let primaryAccountDID: String
  let onSelectAccount: (ComposerPostingAccount) -> Void
  let onManageAccounts: () -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.sm) {
          Text(
            "Switch which account publishes this post. Your draft text and attachments stay in place.",
            comment: "Helper text in the in-place composer account picker sheet"
          )
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .padding(.horizontal, Space.screenMargin)
          .padding(.top, Space.xs)

          VStack(spacing: 0) {
            ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
              accountRow(account)
              if index < accounts.count - 1 {
                CatbirdHairline(extent: .leadingInset(Space.screenMargin + AvatarSize.md + Space.md))
              }
            }
          }

          CatbirdHairline()
            .padding(.top, Space.xs)

          Button {
            dismiss()
            onManageAccounts()
          } label: {
            HStack(spacing: Space.md) {
              Image(systemName: "person.2.badge.gearshape")
                .catbirdSymbol(.row)
                .foregroundStyle(theme.accentText)
                .accessibilityHidden(true)
              Text("Manage Accounts & Sign In…", comment: "Button to open full account switcher from composer")
                .appFont(AppTextRole.subheadline.weight(.medium))
                .foregroundStyle(theme.accentText)
              Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.screenMargin)
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("composer.inlineAccountPicker.manage")
        }
        .padding(.vertical, Space.sm)
      }
      .background(theme.surface(.canvas))
      .navigationTitle(
        Text("Post As", comment: "Navigation title for the in-place composer posting account picker")
      )
      .modifier(InlineAccountPickerTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark")
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .accessibilityLabel(Text("Close", comment: "Closes the in-place posting account picker"))
        }
      }
    }
    .presentationDetents([.medium])
    .presentationDragIndicator(.visible)
    .accessibilityIdentifier("composer.inlineAccountPicker")
  }

  private func accountRow(_ account: ComposerPostingAccount) -> some View {
    let isSelected = account.did == selectedAccountDID
    return Button {
      onSelectAccount(account)
      dismiss()
    } label: {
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
            Text(
              verbatim: account.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? "@\(account.handle)"
            )
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)

            if account.did == primaryAccountDID {
              CatbirdBadge(
                Text("Timeline", comment: "Badge noting the primary timeline account in the composer picker"),
                tone: .neutral
              )
            }
          }

          Text(verbatim: "@\(account.handle)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }

        Spacer(minLength: Space.sm)

        if isSelected {
          Image(systemName: "checkmark.circle.fill")
            .catbirdSymbol(.row, weight: .semibold)
            .foregroundStyle(theme.accentChrome)
            .accessibilityLabel(Text("Selected", comment: "VoiceOver label for selected posting account"))
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("composer.inlineAccountPicker.row.\(account.did)")
  }
}

private struct InlineAccountPickerTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
