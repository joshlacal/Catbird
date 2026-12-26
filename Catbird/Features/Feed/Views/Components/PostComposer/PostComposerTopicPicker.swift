import Foundation
import Petrel
import SwiftUI

/// Limits from app.bsky.feed.post#topic, shared with app.bsky.feed.searchTopics.
enum ComposerTopic {
  static let maxGraphemes = 100
  static let maxBytes = 1_000

  static func fits(_ text: String) -> Bool {
    text.utf8.count <= maxBytes && text.count <= maxGraphemes
  }

  static func normalized(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard fits(trimmed),
      trimmed.unicodeScalars.contains(where: {
        !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint
      })
    else { return nil }
    return trimmed
  }
}

enum ComposerTopicIssue: LocalizedError, Equatable {
  case invalid
  case privateAudience
  case missingContent(Int)

  var errorDescription: String? {
    switch self {
    case .invalid:
      String(localized: "Change or remove the topic before posting.")
    case .privateAudience:
      String(localized: "Remove the public topic before posting to a Circle.")
    case .missingContent(let position):
      String(localized: "Add content to post \(position) or remove its topic.")
    }
  }
}

extension PostComposerViewModel {
  // The thread entry owns the topic, including for a single post. Reordering,
  // audio preparation, and delayed outbox retries all use those same entries.
  var selectedTopic: AppBskyFeedPost.Topic? {
    guard threadEntries.indices.contains(currentThreadIndex) else { return nil }
    return threadEntries[currentThreadIndex].topic
  }

  var allowsTopicSelection: Bool {
    destination == .public && unresolvedCircleAudience == nil
      && !isPosting && !isSubmissionActive && !appState.isAccountSwitchSuspended
  }

  func setTopic(_ value: String?, entryID: UUID) {
    guard !isPosting, !isSubmissionActive, !appState.isAccountSwitchSuspended,
      threadEntries.indices.contains(currentThreadIndex),
      threadEntries[currentThreadIndex].id == entryID
    else { return }
    if let value {
      guard allowsTopicSelection, let normalized = ComposerTopic.normalized(value),
        normalized != selectedTopic?.value
      else { return }
      threadEntries[currentThreadIndex].topic = AppBskyFeedPost.Topic(value: normalized)
    } else {
      threadEntries[currentThreadIndex].topic = nil
    }
    saveDraftIfNeeded()
  }

  var topicIssue: ComposerTopicIssue? {
    for (index, entry) in threadEntries.enumerated() {
      guard let topic = entry.topic else { continue }
      guard destination == .public, unresolvedCircleAudience == nil else { return .privateAudience }
      guard ComposerTopic.fits(topic.value), ComposerTopic.normalized(topic.value) != nil else { return .invalid }
      // Empty entries are ordinarily skipped when sending a thread. A topic must
      // never be silently discarded or shifted onto another entry.
      let includesContent =
        index == currentThreadIndex
        ? hasContent
        : !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          || !entry.mediaItems.isEmpty || entry.videoItem != nil || entry.selectedGif != nil
          || entry.bluemoji.sticker != nil
          || postingQuoteReference(for: entry) != nil
      if !includesContent { return .missingContent(index + 1) }
    }
    return nil
  }
}

struct ComposerTopicControl: View {
  let editor: PostComposerViewModel
  @State private var presentsPicker = false
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if editor.selectedTopic != nil || (editor.allowsTopicSelection && !editor.isEditingPollPost) {
      HStack(spacing: Space.xs) {
        if let topic = editor.selectedTopic {
          Button {
            presentsPicker = true
          } label: {
            Label {
              Text(verbatim: topic.value)
            } icon: {
              Image(systemName: "tag.fill")
            }
            .appFont(AppTextRole.footnote.weight(.medium))
            .foregroundStyle(theme.accentText)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(!editor.allowsTopicSelection)
          .accessibilityLabel(Text("Topic, \(topic.value)"))
          .accessibilityIdentifier("composer.topic")
          CatbirdIconButton(systemImage: "xmark", label: "Remove topic", size: .sm) {
            editor.setTopic(nil, entryID: editor.currentThreadEntry.id)
          }
          .disabled(editor.isSubmissionActive || editor.isPosting)
          .accessibilityIdentifier("composer.removeTopic")
        } else {
          CatbirdChip(title: "Add topic", systemImage: "tag", size: .sm) {
            presentsPicker = true
          }
          .accessibilityIdentifier("composer.topic")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .sheet(isPresented: $presentsPicker) {
        PostComposerTopicPicker(editor: editor)
          .catbirdSheetChrome(detents: [.medium, .large])
      }
    }
  }
}

private struct PostComposerTopicPicker: View {
  let editor: PostComposerViewModel
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @State private var query: String
  @State private var entryID: UUID
  @State private var suggestions: [String] = []
  @State private var lookupFailed = false
  @State private var loading = false

  init(editor: PostComposerViewModel) {
    self.editor = editor
    _query = State(initialValue: editor.selectedTopic?.value ?? "")
    _entryID = State(initialValue: editor.currentThreadEntry.id)
  }

  private var selection: String? { ComposerTopic.normalized(query) }

  private var validationError: String? {
    let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.count > ComposerTopic.maxGraphemes {
      return String(localized: "Topics can have up to 100 characters.")
    }
    if value.utf8.count > ComposerTopic.maxBytes {
      return String(localized: "This topic is too long. Try using fewer characters.")
    }
    return nil
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.md) {
          CatbirdTextField(
            text: $query, prompt: String(localized: "Search or enter a topic"),
            leadingSystemImage: "magnifyingglass", validationError: validationError,
            onSubmit: { if let selection { select(selection) } }
          )
          Text("A topic helps people discover this public post. Remove the topic to switch to a Circle.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
          if loading {
            ProgressView()
          } else if lookupFailed {
            Text("Suggestions are unavailable. You can still enter a topic.")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          } else {
            ForEach(suggestions, id: \.self) { value in
              Button {
                select(value)
              } label: {
                Label {
                  Text(verbatim: value)
                } icon: {
                  Image(systemName: "tag")
                }
                .appFont(AppTextRole.body)
                .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
            }
          }
        }
        .padding(Space.lg)
      }
      .navigationTitle("Topic")
      .catbirdSheetToolbar(
        onCancel: { dismiss() }, confirmTitle: "Done",
        confirmDisabled: selection == nil || !editor.allowsTopicSelection,
        onConfirm: { if let selection { select(selection) } }
      )
      .task(id: query) { await lookup(query) }
    }
  }

  private func select(_ value: String) {
    editor.setTopic(value, entryID: entryID)
    dismiss()
  }

  /// Only this presented picker queries the AppView. It sends the topic prefix,
  /// never the draft body, private audience, or the contents of other entries.
  private func lookup(_ raw: String) async {
    suggestions = []
    lookupFailed = false
    loading = false
    let prefix = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard prefix.isEmpty || ComposerTopic.normalized(prefix) != nil else { return }
    loading = true
    defer { if !Task.isCancelled && query == raw { loading = false } }
    do {
      if !prefix.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
      guard !Task.isCancelled, editor.allowsTopicSelection, editor.currentThreadEntry.id == entryID,
        let client = editor.appState.atProtoClient
      else { return }
      let params = AppBskyFeedSearchTopics.Parameters(q: prefix.isEmpty ? nil : prefix, limit: 10)
      let (status, response) = try await client.app.bsky.feed.searchTopics(input: params)
      guard !Task.isCancelled, query == raw, editor.allowsTopicSelection,
        client === editor.appState.atProtoClient, editor.currentThreadEntry.id == entryID
      else { return }
      guard (200..<300).contains(status), let response else {
        lookupFailed = true
        return
      }
      var seen = Set<String>()
      suggestions = response.topics.compactMap { topic in
        guard let value = ComposerTopic.normalized(topic.value), seen.insert(value).inserted else { return nil }
        return value
      }
    } catch {
      if !Task.isCancelled && query == raw { lookupFailed = true }
    }
  }
}
