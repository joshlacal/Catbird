import CatbirdShared
import Foundation
import SwiftUI
import UIKit

/// Native SwiftUI inline composer presented inside the iOS Share Extension sheet.
struct ShareComposerView: View {
  @Bindable var viewModel: ShareComposerViewModel
  let onCancel: () -> Void
  let onOpenInCatbird: () -> Void
  let onSaveDraft: () -> Void

  @FocusState private var isEditorFocused: Bool

  var body: some View {
    VStack(spacing: ShareSpacing.hairline) {
      ShareComposerHeaderBar(
        viewModel: viewModel,
        onCancel: onCancel,
        onOpenInCatbird: onOpenInCatbird
      )
      Divider()
      contentArea
      if viewModel.phase == .ready || viewModel.phase == .saving || isSavedInline {
        Divider()
        ShareComposerFooterBar(viewModel: viewModel, onSaveDraft: onSaveDraft)
      }
    }
    .background(ShareColors.surface)
    .onChange(of: viewModel.phase) { _, newPhase in
      if newPhase == .ready {
        isEditorFocused = true
      }
    }
  }

  private var isSavedInline: Bool {
    if case .savedInline = viewModel.phase {
      return true
    }
    return false
  }

  @ViewBuilder
  private var contentArea: some View {
    switch viewModel.phase {
    case .loading:
      VStack(spacing: ShareSpacing.medium) {
        ProgressView()
        Text("Loading shared content…")
          .shareFont(.bodySmall)
          .foregroundStyle(ShareColors.textSecondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .padding(ShareSpacing.extraLarge)

    case .signedOut:
      ShareStatusPlaceholder(
        symbol: "person.crop.circle.badge.exclamationmark",
        title: "Sign in to Catbird",
        message: "Open Catbird and sign in to an account before sharing content."
      )

    case .empty:
      ShareStatusPlaceholder(
        symbol: "square.and.arrow.up.trianglebadge.exclamationmark",
        title: "Nothing to Share",
        message: "This item can’t be shared to Catbird."
      )

    case .ready, .saving, .savedInline:
      composerScrollBody
    }
  }

  private var composerScrollBody: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: ShareSpacing.medium) {
        SharePostTextEditor(text: $viewModel.postText, isFocused: $isEditorFocused)

        if let warning = viewModel.warningBannerMessage {
          ShareWarningBanner(message: warning)
        }

        if viewModel.hasMixedMediaConflict {
          Picker("Attachment Type", selection: $viewModel.mixedMediaChoice) {
            Text("Photos (\(viewModel.images.count))")
              .tag(ShareMixedMediaChoice.photos)
            Text("Video")
              .tag(ShareMixedMediaChoice.video)
          }
          .pickerStyle(.segmented)
        }

        if viewModel.showsPhotos {
          SharePhotoThumbnailStrip(
            images: viewModel.images,
            onRemove: { viewModel.removeImage(id: $0) }
          )
        } else if viewModel.showsVideo, let video = viewModel.video {
          ShareVideoPreviewCard(
            video: video,
            onRemove: { viewModel.removeVideo() }
          )
        }

        if let linkURL = viewModel.primaryLinkURL {
          ShareLinkPreviewCard(url: linkURL, title: viewModel.linkTitle)
        }

        if let errorMessage = viewModel.inlineErrorMessage {
          ShareWarningBanner(message: errorMessage)
        }
      }
      .padding(.horizontal, ShareSpacing.large)
      .padding(.vertical, ShareSpacing.medium)
    }
    .scrollDismissesKeyboard(.interactively)
  }
}

// MARK: - Header & Footer Bars

private struct ShareComposerHeaderBar: View {
  let viewModel: ShareComposerViewModel
  let onCancel: () -> Void
  let onOpenInCatbird: () -> Void

  var body: some View {
    HStack(spacing: ShareSpacing.small) {
      Button("Cancel", action: onCancel)
        .shareFont(.bodyLarge)
        .foregroundStyle(ShareColors.accent)
        .frame(minHeight: ShareControlSize.minHitTarget)

      Spacer(minLength: ShareSpacing.extraSmall)

      accountSelector

      Spacer(minLength: ShareSpacing.extraSmall)

      Button("Open in Catbird", action: onOpenInCatbird)
        .buttonStyle(SharePrimaryPillButtonStyle())
        .disabled(!viewModel.canSubmit)
    }
    .padding(.horizontal, ShareSpacing.large)
    .padding(.vertical, ShareSpacing.extraSmall)
  }

  @ViewBuilder
  private var accountSelector: some View {
    if let selected = viewModel.selectedAccount {
      if viewModel.canSwitchAccounts {
        Menu {
          ForEach(viewModel.accounts, id: \.did) { account in
            Button {
              viewModel.selectAccount(account)
            } label: {
              HStack {
                Text("\(account.displayName) (\(ShareComposerHelpers.displayHandle(for: account)))")
                if account.did == selected.did {
                  Image(systemName: "checkmark")
                }
              }
            }
          }
        } label: {
          accountChipLabel(for: selected, showsChevron: true)
        }
        .accessibilityLabel("Select account, currently \(ShareComposerHelpers.displayHandle(for: selected))")
      } else {
        accountChipLabel(for: selected, showsChevron: false)
      }
    }
  }

  private func accountChipLabel(for account: WidgetAccount, showsChevron: Bool) -> some View {
    HStack(spacing: ShareSpacing.extraSmall) {
      ShareAccountAvatar(
        displayName: account.displayName,
        handle: account.handle,
        size: ShareControlSize.avatar
      )
      Text(ShareComposerHelpers.displayHandle(for: account))
        .shareFont(.headlineSmall)
        .foregroundStyle(ShareColors.textPrimary)
        .lineLimit(1)
        .truncationMode(.tail)
      if showsChevron {
        Image(systemName: "chevron.down")
          .shareFont(.labelSmall)
          .foregroundStyle(ShareColors.textSecondary)
      }
    }
    .padding(.horizontal, ShareSpacing.extraSmall)
    .frame(minHeight: ShareControlSize.minHitTarget)
  }
}

private struct ShareComposerFooterBar: View {
  let viewModel: ShareComposerViewModel
  let onSaveDraft: () -> Void

  var body: some View {
    HStack(spacing: ShareSpacing.medium) {
      if case .savedInline(let message) = viewModel.phase {
        HStack(spacing: ShareSpacing.extraSmall) {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(ShareColors.success)
          Text(message)
            .shareFont(.labelMedium)
            .foregroundStyle(ShareColors.textPrimary)
        }
        .frame(minHeight: ShareControlSize.minHitTarget)
      } else {
        Button("Save Draft", action: onSaveDraft)
          .shareFont(.labelMedium)
          .foregroundStyle(viewModel.canSubmit ? ShareColors.accent : ShareColors.textSecondary)
          .disabled(!viewModel.canSubmit)
          .frame(minHeight: ShareControlSize.minHitTarget)
      }

      Spacer()

      Text("\(viewModel.remainingGraphemes)")
        .shareFont(.counterTabular)
        .foregroundStyle(viewModel.isOverCharacterLimit ? ShareColors.error : ShareColors.textSecondary)
        .accessibilityLabel("\(viewModel.remainingGraphemes) characters remaining")
    }
    .padding(.horizontal, ShareSpacing.large)
    .padding(.vertical, ShareSpacing.extraSmall)
    .background(ShareColors.surface)
  }
}
