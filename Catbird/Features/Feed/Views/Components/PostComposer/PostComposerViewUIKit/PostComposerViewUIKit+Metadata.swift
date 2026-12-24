//
//  PostComposerViewUIKit+Metadata.swift
//  Catbird
//

import SwiftUI
import Petrel
import os

private let pcMetadataLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Catbird", category: "PostComposerMetadata")

extension PostComposerViewUIKit {
  
  @ViewBuilder
  func metadataSection(vm: PostComposerViewModel) -> some View {
    VStack(spacing: Space.md) {
      ComposerTopicControl(editor: vm)
      if let quoted = vm.quotedPost {
        quotedPostView(quoted: quoted, vm: vm)
      }
      
      if let embedURL = vm.selectedEmbedURL,
         let card = vm.urlCards[embedURL] {
        ComposeURLCardView(
          card: card,
          onRemove: {
            pcMetadataLogger.info("PostComposerMetadata: Removing URL card for: \(embedURL)")
            vm.removeURLCard(for: embedURL)
          },
          willBeUsedAsEmbed: vm.willBeUsedAsEmbed(for: embedURL),
          onRemoveURLFromText: {
            pcMetadataLogger.info("PostComposerMetadata: Removing URL from text: \(embedURL)")
            vm.removeURLFromText(for: embedURL)
          },
          urlPresentInText: !vm.urlsKeptForEmbed.contains(embedURL)
        )
        .onAppear {
            pcMetadataLogger.debug("PostComposerMetadata: Displaying URL card for: \(embedURL)")

        }
      }
    }
    .padding(.horizontal, Space.lg)
    .onAppear {
        
        pcMetadataLogger.debug("PostComposerMetadata: Rendering metadata - parent: \(vm.parentPost != nil), quoted: \(vm.quotedPost != nil), embedURL: \(vm.selectedEmbedURL != nil)")
        
    }
  }

  @ViewBuilder
  func submitValidationMessageView(vm: PostComposerViewModel) -> some View {
    let validation = vm.submitValidationState
    if validation.shouldShowInlineMessage, let message = validation.message {
      HStack(spacing: Space.sm) {
        Image(systemName: "exclamationmark.circle.fill")
          .appFont(AppTextRole.caption)
          .fontWeight(.semibold)
        Text(message)
          .appFont(AppTextRole.caption)
          .fontWeight(.medium)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      .foregroundColor(.red)
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .background(Color.red.opacity(0.08))
      .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
      .accessibilityElement(children: .combine)
      if vm.inlineKeyRefreshCircle != nil {
        Button {
          Task { await vm.refreshDestinationKeys() }
        } label: {
          Label("Refresh", systemImage: "arrow.clockwise")
            .appFont(AppTextRole.caption)
        }
        .buttonStyle(.borderless)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("composer.encryptionKeysRefresh")
      }
      if vm.videoUploadBlockedCode == "unconfirmed_email" {
        Button {
          Task { await vm.resendVerificationEmail() }
        } label: {
          Label("Resend Verification Email", systemImage: "envelope.badge")
        }
        .buttonStyle(.catbird(.tonal, size: .sm, isLoading: vm.isResendingVerificationEmail))
        .disabled(vm.isResendingVerificationEmail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("composer.resendVerificationEmail")
      }
    }
  }

  @ViewBuilder
  func quotedPostView(quoted: AppBskyFeedDefs.PostView, vm: PostComposerViewModel) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .top, spacing: Space.sm) {
        if let avatarURL = quoted.author.finalAvatarURL() {
          CatbirdAvatar(
            url: avatarURL, displayName: quoted.author.displayName, handle: quoted.author.handle.description,
            size: AvatarSize.xs, did: quoted.author.did.didString(), labels: quoted.author.labels
          )
          .accessibilityHidden(true)
        }

        ComposerQuoteAuthor(
          name: quoted.author.displayName,
          handle: quoted.author.handle.description,
          verification: quoted.author.verification
        )
      }
      .padding(.trailing, ControlHeight.minHitTarget - Space.md + Space.xs)

      if let post = quoted.record.decoded(AppBskyFeedPost.self) {
        Text(post.text)
          .appFont(AppTextRole.body)
          .lineLimit(3)
          .foregroundStyle(catbirdTheme.text(.primary))
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed)
    .overlay(alignment: .topTrailing) {
      Button(action: {
        pcMetadataLogger.info("PostComposerMetadata: Removing quoted post")
        vm.quotedPost = nil
        if vm.isThreadMode && vm.threadEntries.indices.contains(vm.currentThreadIndex) {
          vm.threadEntries[vm.currentThreadIndex].quotedPost = nil
        }
      }) {
        Image(systemName: "xmark.circle.fill")
          .foregroundStyle(catbirdTheme.text(.secondary))
          .catbirdSymbol(.row)
          .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(PlainButtonStyle())
      .accessibilityLabel("Remove Quoted Post")
    }
  }
  // Note: legacy inline link card view replaced by ComposeURLCardView.
}

/// Keep the verified name and the handle readable even next to the remove button.
struct ComposerQuoteAuthor: View {
  let name: String?
  let handle: String
  let verification: AppBskyActorDefs.VerificationState?

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.sm) {
        authorName
        authorHandle
      }
      .fixedSize(horizontal: true, vertical: false)

      VStack(alignment: .leading, spacing: Space.xs) {
        authorName
        authorHandle
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var authorName: some View {
    EmbeddedAuthorNameView(name: name ?? handle, verification: verification)
      .appFont(AppTextRole.subheadline.weight(.semibold))
      .foregroundStyle(theme.text(.primary))
  }

  private var authorHandle: some View {
    Text(verbatim: "@\(handle)")
      .appFont(AppTextRole.caption)
      .foregroundStyle(theme.text(.secondary))
  }
}
