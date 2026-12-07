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
    VStack(spacing: 12) {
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
    .padding(.horizontal, 16)
    .onAppear {
        
        pcMetadataLogger.debug("PostComposerMetadata: Rendering metadata - parent: \(vm.parentPost != nil), quoted: \(vm.quotedPost != nil), embedURL: \(vm.selectedEmbedURL != nil)")
        
    }
  }

  @ViewBuilder
  func submitValidationMessageView(vm: PostComposerViewModel) -> some View {
    let validation = vm.submitValidationState
    if validation.shouldShowInlineMessage, let message = validation.message {
      HStack(spacing: 8) {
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

  // MARK: - Compact Outline Tags View
  
  @ViewBuilder
  private func compactOutlineTagsView(vm: PostComposerViewModel) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "number")
        .font(.system(size: 12))
        .foregroundColor(.secondary)
      
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach(vm.outlineTags, id: \.self) { tag in
            HStack(spacing: 4) {
              Text(verbatim: "#\(tag)")
                .font(.system(size: 11, weight: .medium))
              Button(action: { removeOutlineTag(tag, vm: vm) }) {
                Image(systemName: "xmark.circle.fill")
                  .font(.system(size: 10))
                  .foregroundColor(.secondary)
              }
              .accessibilityLabel(Text("Remove hashtag \(tag)", comment: "Accessibility label to remove a hashtag chip"))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.1))
            .foregroundColor(.secondary)
            .cornerRadius(6)
          }
          
          if vm.outlineTags.count < 10 {
            Button(action: { showAddTagDialog(vm: vm) }) {
              Image(systemName: "plus.circle")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            }
            .accessibilityLabel("Add Hashtag")
          }
        }
        .padding(.horizontal, 1)
      }
    }
    .padding(.vertical, 4)
  }
  
  // MARK: - Compact Language Chips View
  
  @ViewBuilder
  private func compactLanguageChipsView(vm: PostComposerViewModel) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .center, spacing: 8) {
        Image(systemName: "globe")
          .font(.system(size: 12))
          .foregroundColor(.secondary)
        
        if vm.selectedLanguages.isEmpty {
          // Show add button when no language is set
          Text("No language set")
            .font(.system(size: 11))
            .foregroundColor(.secondary)
          
          Spacer()
        } else {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(vm.selectedLanguages, id: \.self) { lang in
                let langName = locale.localizedString(forLanguageCode: lang.lang.languageCode?.identifier ?? "") ?? lang.lang.minimalIdentifier
                HStack(spacing: 4) {
                  Text(langName)
                    .font(.system(size: 11, weight: .medium))
                  Button(action: { vm.toggleLanguage(lang) }) {
                    Image(systemName: "xmark.circle.fill")
                      .font(.system(size: 10))
                      .foregroundColor(.secondary)
                  }
                  .accessibilityLabel(Text("Remove language \(langName)", comment: "Accessibility label to remove a selected post language chip"))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.1))
                .foregroundColor(.secondary)
                .cornerRadius(6)
              }
            }
            .padding(.horizontal, 1)
          }
        }
      }
      .padding(.vertical, 4)
      
      // Language detection suggestion
      if let suggested = vm.suggestedLanguage,
         !vm.selectedLanguages.contains(suggested),
         !vm.postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        let suggestedName = locale.localizedString(forLanguageCode: suggested.lang.languageCode?.identifier ?? "") ?? suggested.lang.minimalIdentifier
        HStack {
          CatbirdChip(
            title: Text("Detected: \(suggestedName)", comment: "Suggested post language chip; variable is localized language name"),
            systemImage: "wand.and.stars",
            size: .sm
          ) {
            vm.applySuggestedLanguage()
          }
          
          Spacer()
        }
      }
    }
  }
  
  // MARK: - Helper Methods
  
  private func removeOutlineTag(_ tag: String, vm: PostComposerViewModel) {
    vm.outlineTags.removeAll { $0 == tag }
  }
  
  private func showAddTagDialog(vm: PostComposerViewModel) {
    pcMetadataLogger.info("PostComposerMetadata: Add tag button tapped")
    showingOutlineTagsEditor = true
  }
  
  @ViewBuilder
  func quotedPostView(quoted: AppBskyFeedDefs.PostView, vm: PostComposerViewModel) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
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
      .padding(.trailing, 36)

      if case .knownType(let record) = quoted.record,
         let post = record as? AppBskyFeedPost {
        Text(post.text)
          .appFont(AppTextRole.body)
          .lineLimit(3)
          .foregroundColor(.primary)
      }
    }
    .padding(12)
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
