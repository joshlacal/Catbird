import NukeUI
import Petrel
import SwiftUI

/// A public revision uses the normal composer editor, but cannot own a scene draft,
/// be minimized or turn into a new post when the window expires.
@MainActor @Observable
final class ComposerRevision {
  let post: AppBskyFeedDefs.PostView
  let original: PostEditDraft
  let readable: Bool
  private let originalLanguages: [LanguageCodeContainer]
  private let hasEmbed: Bool
  let onSaved: (AppBskyFeedDefs.PostView) -> Void
  var descriptions: [String]
  var unconfirmed = false
  var errorMessage: String?

  init(post: AppBskyFeedDefs.PostView, onSaved: @escaping (AppBskyFeedDefs.PostView) -> Void) {
    self.post = post
    self.onSaved = onSaved
    let record = try? post.record.toData()
    let draft = PostEditDraft(record: record ?? .null)
    original = draft
    // Petrel can hold a lazy, untyped record. Read its tags without normalizing
    // region/script subtags or treating a missing typed cache as an empty list.
    originalLanguages =
      record?["langs"]?.arrayValue?.compactMap { value in
        value.stringValue.map { LanguageCodeContainer(languageCode: $0) }
      } ?? []
    hasEmbed = record?["embed"] != nil
    descriptions = draft.alts
    readable = record?["text"]?.stringValue != nil
  }

  func makeEditor(appState: AppState) -> PostComposerViewModel {
    let editor = PostComposerViewModel(appState: appState)
    updateText(NSAttributedString(string: original.text), in: editor)
    editor.selectedLanguages = originalLanguages
    editor.selectedLabels = Set(original.labels.map { ComAtprotoLabelDefs.LabelValue(rawValue: $0) })
    return editor
  }

  /// Do not unfurl URLs, look up mentions, or infer new facets on a published post.
  func updateText(_ text: NSAttributedString, in editor: PostComposerViewModel) {
    editor.isUpdatingText = true
    defer { editor.isUpdatingText = false }
    editor.postText = text.string
    editor.richAttributedText = text
  }

  func draft(from editor: PostComposerViewModel) -> PostEditDraft {
    var draft = original
    draft.text = editor.postText
    draft.alts = descriptions
    draft.languages = editor.selectedLanguages.map(\.languageTag).joined(separator: ", ")
    draft.labels.formUnion(editor.selectedLabels.map(\.rawValue))
    return draft
  }

  func hasChanges(in editor: PostComposerViewModel) -> Bool {
    readable && !unconfirmed && draft(from: editor) != original
  }

  func canSave(_ editor: PostComposerViewModel, now: Date) -> Bool {
    guard hasChanges(in: editor), PostEditPolicy.canEdit(post, now: now),
      editor.appState.userDID == post.author.did.didString(), !editor.appState.isAccountSwitchSuspended,
      editor.postText.count <= ComposerCounterDisplay.maxCharacters, editor.postText.utf8.count <= 3000,
      descriptions.allSatisfy({ $0.count <= 2000 })
    else { return false }
    return !editor.postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || hasEmbed
  }
}

extension PostComposerViewUIKit {
  func saveRevision(_ revision: ComposerRevision, vm editor: PostComposerViewModel) {
    guard !isSubmitting, revision.canSave(editor, now: Date()) else { return }
    isSubmitting = true
    revision.errorMessage = nil
    let draft = revision.draft(from: editor)
    Task { @MainActor in
      defer { isSubmitting = false }
      do {
        try appState.ageAccess.require(.generalContent)
        let updated = try await PostEditService.save(draft, post: revision.post, state: appState)
        revision.onSaved(updated)
        dismissReason = .submit
        dismiss()
      } catch {
        if case PostEditError.unconfirmed = error { revision.unconfirmed = true }
        revision.errorMessage =
          (error as? PostEditError)?.errorDescription
          ?? UserFacingError.message(for: error, action: "save this edit")
      }
    }
  }

  @ViewBuilder
  func composerSubmitButton(vm editor: PostComposerViewModel) -> some View {
    if let revision {
      TimelineView(.periodic(from: .now, by: 1)) { context in
        Button {
          submitAction(vm: editor)
        } label: {
          if isSubmitting { ProgressView() } else { Text("Save") }
        }
        .buttonStyle(.catbird(.primary, size: .lg))
        .keyboardShortcut(.return, modifiers: .command)
        .accessibilityIdentifier("composer-save-revision")
        .disabled(isSubmitting || !revision.canSave(editor, now: context.date))
      }
    } else if editor.poll != nil {
      Button("Save Draft") { saveDraftAndDismiss(vm: editor) }
        .buttonStyle(.catbird(.primary, size: .lg))
        .keyboardShortcut("s", modifiers: .command)
        .accessibilityIdentifier("composer-save-poll-draft")
        .disabled(hasPendingMediaIntent || !editor.ownsEditingDraft)
    } else {
      ComposerPostToolbarButton(
        vm: editor, isSubmitting: isSubmitting, hasPendingMediaIntent: hasPendingMediaIntent,
        action: { submitAction(vm: editor) })
    }
  }

  @ViewBuilder
  func revisionDetails(_ revision: ComposerRevision) -> some View {
    @Bindable var revision = revision
    VStack(alignment: .leading, spacing: Space.md) {
      if !revision.readable {
        CatbirdNotice(tone: .warning, message: "This post couldn’t be loaded. Refresh it and try again.")
      }
      ForEach(revision.descriptions.indices, id: \.self) { index in
        HStack(alignment: .top, spacing: Space.md) {
          #if os(iOS)
            if let thumbnail = thumbnailURL(for: revision.post, index: index) {
              LazyImage(url: thumbnail) { state in
                if let image = state.image { image.resizable().scaledToFill() }
              }
              .frame(width: AvatarSize.xl, height: AvatarSize.xl)
              .catbirdClip(.md)
              .accessibilityHidden(true)
            }
          #endif
          VStack(alignment: .leading, spacing: Space.xs) {
            Text("Image \(index + 1) description").appFont(AppTextRole.caption)
            TextField("Alt text", text: $revision.descriptions[index], axis: .vertical)
              .lineLimit(2...8)
              .accessibilityLabel("Alt text for image \(index + 1)")
              .appFont(AppTextRole.body)
            if revision.descriptions[index].count > 2000 {
              Text("Descriptions can have up to 2,000 characters.").foregroundStyle(catbirdTheme.semantic(.danger))
            }
          }
        }
        .padding(Space.md)
        .background(catbirdTheme.surface(.grouped))
        .catbirdClip(.md)
      }
      Text(
        "You can edit once within five minutes. Earlier versions stay public. Keep attachments, links, mentions and hashtags unchanged."
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(catbirdTheme.text(.secondary))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Space.lg)
    .accessibilityIdentifier("composer-revision-details")
  }

  #if os(iOS)
    private func thumbnailURL(for post: AppBskyFeedDefs.PostView, index: Int) -> URL? {
      let gate = PostModerationPresentation.make(post: post, policy: appState.moderationPolicy)
      let urls = PostImageMedia(post.embed).photos
      guard appState.moderationPolicy.isConfirmed, !gate.isFilteredFromList,
        !gate.concealsBody, !gate.concealsMedia, urls.indices.contains(index),
        let url = URL(string: urls[index].uriString()), url.scheme == "https"
      else { return nil }
      return url
    }
  #endif

  func revisionAccessory(_ revision: ComposerRevision, vm editor: PostComposerViewModel) -> some View {
    VStack(spacing: Space.sm) {
      if let message = revision.errorMessage {
        CatbirdNotice(tone: .warning, message: Text(message))
      }
      HStack(spacing: Space.md) {
        Button {
          showingLanguagePicker = true
        } label: {
          Image(systemName: "globe")
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        }
        .accessibilityLabel("Languages")
        .accessibilityValue(editor.selectedLanguages.map(\.languageTag).joined(separator: ", "))
        if revision.original.allowsLabels {
          Button {
            showingLabelSelector = true
          } label: {
            Image(systemName: editor.selectedLabels.isEmpty ? "tag" : "tag.fill")
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          }
          .accessibilityLabel("Content Labels")
        }
        Spacer()
        TimelineView(.periodic(from: .now, by: 1)) { context in
          let deadline = revision.post.indexedAt.date.addingTimeInterval(PostEditPolicy.window)
          if deadline > context.date {
            Label {
              Text(timerInterval: context.date...deadline, countsDown: true).monospacedDigit()
            } icon: {
              Image(systemName: "hourglass")
            }
            .foregroundStyle(
              deadline.timeIntervalSince(context.date) <= 10
                ? catbirdTheme.semantic(.danger) : catbirdTheme.text(.secondary)
            )
            .accessibilityLabel("Time left to edit")
          } else {
            Text("Editing closed")
          }
        }
        .appFont(AppTextRole.subheadline)
        CharacterLimitIndicatorWrapper(currentCount: editor.postText.count)
      }
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
  }
}
