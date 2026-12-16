//
//  PostComposerViewUIKit+Metadata.swift
//  Catbird
//

import SwiftUI
import Petrel
import NukeUI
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
      HStack(spacing: Space.sm) {
        if let avatarURL = quoted.author.finalAvatarURL() {
          LazyImage(request: ImageLoadingManager.imageRequest(
            for: avatarURL,
            targetSize: CGSize(width: 20, height: 20)
          )) { state in
            if let image = state.image {
              image
                .resizable()
                .aspectRatio(contentMode: .fill)
            } else {
              Image(systemName: "person.circle.fill")
                .foregroundStyle(.secondary)
            }
          }
          .pipeline(ImageLoadingManager.shared.pipeline)
          .frame(width: 20, height: 20)
          .clipShape(Circle())
        }

        EmbeddedAuthorNameView(
          name: quoted.author.displayName ?? quoted.author.handle.description,
          verification: quoted.author.verification
        )
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(.primary)
        .lineLimit(1)
        .layoutPriority(1)

        Text(verbatim: "@\(quoted.author.handle.description)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .padding(.trailing, Space.x3l + Space.xs)

      if let post = quoted.record.decoded(AppBskyFeedPost.self) {
        Text(post.text)
          .appFont(AppTextRole.body)
          .lineLimit(3)
          .foregroundColor(.primary)
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(platformColor: .platformSecondarySystemBackground))
    .clipShape(RoundedRectangle(cornerRadius: 18))
    .overlay(
      RoundedRectangle(cornerRadius: 18)
        .stroke(Color.gray.opacity(0.3), lineWidth: 1)
    )
    .overlay(alignment: .topTrailing) {
      Button(action: {
        pcMetadataLogger.info("PostComposerMetadata: Removing quoted post")
        vm.quotedPost = nil
        if vm.isThreadMode && vm.threadEntries.indices.contains(vm.currentThreadIndex) {
          vm.threadEntries[vm.currentThreadIndex].quotedPost = nil
        }
      }) {
        Image(systemName: "xmark.circle.fill")
          .foregroundColor(.secondary)
          .appFont(AppTextRole.body)
          .frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .buttonStyle(PlainButtonStyle())
      .accessibilityLabel("Remove Quoted Post")
    }
  }
  // Note: legacy inline link card view replaced by ComposeURLCardView.
}
