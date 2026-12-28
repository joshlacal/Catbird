import Accessibility
import Petrel
import PetrelCatbird
import SwiftUI

struct CommunityExamplesView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var showsExplanation = false
  @State private var preview: HydratedSamplePost?
  @State private var author: CommunityAuthorExplanation?
  @State private var visitedSettings = false
  @State private var reset: CommunityExampleHideStore.Snapshot?
  @State private var showReset = false
  @State private var changeFailed = false
  let model: CommunityDetailModel
  let epoch: UInt64
  let content: CommunityVisibility.Resolved
  let checkedAt: Date
  let path: Binding<CatbirdNavigationPath>?
  let retry: () -> Void

  private var examples: [HydratedSamplePost] {
    content.examples(rendersNativePosts: path != nil, isHidden: model.hiddenExamples.contains)
  }

  var body: some View {
    let posts = examples
    let initial = min(3, Set(posts.map(\.authorDID)).count)
    let visible = posts.prefix(initial + model.extraExamples)
    LazyVStack(alignment: .leading, spacing: Space.sm) {
      heading
        .padding(.horizontal, Space.screenMargin)
      hideSettings
        .padding(.horizontal, Space.screenMargin)
      ForEach(Array(visible.enumerated()), id: \.element.uri) { index, example in
        exampleRow(example, index: index)
        CatbirdHairline()
      }
      if content.postsFailed {
        CatbirdNotice(
          tone: .warning, message: "Some examples couldn’t load.",
          actionTitle: "Retry posts", action: retry
        )
        .padding(.horizontal, Space.screenMargin)
        .accessibilityIdentifier("community.retryPosts")
      } else if posts.isEmpty && !model.hiddenExamples.isUnreadable {
        Text("No examples to show right now.")
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
          .padding(.horizontal, Space.screenMargin)
          .accessibilityIdentifier("community.emptyExamples")
      }
      if visible.count < posts.count {
        Button("More examples") {
          let additional = min(3, posts.count - visible.count)
          model.extraExamples += additional
          AccessibilityNotification.Announcement(
            String(localized: "More examples added")
          ).post()
        }
        .buttonStyle(.catbird(.tonal, fullWidth: true))
        .padding(.horizontal, Space.screenMargin)
        .accessibilityIdentifier("community.more")
      }
    }
    .onChange(of: posts.map(\.uri)) { _, available in
      if let preview, !available.contains(preview.uri) { self.preview = nil }
    }
    .onChange(of: model.hiddenExamples) { _, _ in showReset = false }
    .onChange(of: currentAuthor) { _, current in
      if current != author { author = nil }
    }
    .sheet(item: $author, onDismiss: recheckAfterSettings) { selected in
      PlatformAgeProtectedContent(operation: .generalContent) {
        if currentAuthor == selected, let community = model.detail?.community {
          CommunityAuthorSheet(community: community.title, checkedAt: selected.checkedAt) {
            visitedSettings = true
          }
        }
      }
      .catbirdSheetChrome()
    }
    .sheet(item: $preview) { sample in
      PlatformAgeProtectedContent(operation: .generalContent) {
        if model.acceptsExamples(from: epoch), examples.contains(where: { $0.uri == sample.uri }) {
          CommunitySampleSheet(sample: sample)
        }
      }
      .catbirdSheetChrome()
    }
  }

  @ViewBuilder
  private var hideSettings: some View {
    let hidden = model.hiddenExamples
    if hidden.isUnreadable {
      CatbirdNotice(tone: .warning, message: "Can’t read hidden examples. Clear the list to see examples again.")
    } else if let uri = model.lastHiddenExample {
      CatbirdNotice(
        message: "Hidden across Communities for this account on this device.",
        actionTitle: "Undo", action: { change(.undo(uri, hidden)) }
      )
    }
    if changeFailed {
      CatbirdNotice(tone: .warning, message: "Couldn’t update hidden examples. Check your choices and try again.")
    }
    if !hidden.isEmpty {
      Button("Clear hidden examples") {
        reset = hidden
        showReset = true
      }
      .buttonStyle(.catbird(.quiet, size: .sm))
      .accessibilityIdentifier("community.clearHidden")
      .confirmationDialog(
        "Clear hidden examples?", isPresented: $showReset, titleVisibility: .visible, presenting: reset
      ) { confirmed in
        Button("Clear list", role: .destructive) { change(.clear(confirmed)) }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text(
          "Examples you hid in Communities may appear again for this account on this device. Your other filters still apply."
        )
      }
    }
  }

  private func change(_ update: CommunityExampleHideStore.Change) {
    guard model.id.viewerDID == appState.userDID, model.acceptsExamples(from: epoch) else { return }
    changeFailed = !model.updateExamples(update, from: epoch)
    guard !changeFailed else { return }
    if case .hide = update {
      AccessibilityNotification.Announcement(
        String(localized: "Hidden across Communities for this account on this device")
      ).post()
    }
  }

  private var heading: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs))
      : AnyLayout(HStackLayout(spacing: Space.xs))
    return VStack(alignment: .leading, spacing: Space.xs) {
      layout {
        CatbirdSectionHeader("Public posts")
        Button {
          showsExplanation.toggle()
        } label: {
          Label("Why these?", systemImage: "info.circle")
            .appFont(AppTextRole.subheadline.weight(.medium))
            .foregroundStyle(theme.accentText)
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showsExplanation ? Text("Expanded") : Text("Collapsed"))
        .accessibilityIdentifier("community.why")
      }
      if showsExplanation {
        Text(
          "Based on public Bluesky conversations. These examples illustrate the subject. Appearing here doesn’t mean someone joined a group. Suggestions can use your public follows."
        )
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("community.explanation")
        Text(
          "This device remembers your last \(CommunityExampleHideStore.limit) hides. Hiding is private and sends no feedback."
        )
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
        Text("Checked \(checkedAt, style: .time)")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
      }
      Text("“Hide example” affects only Communities for this account on this device. Home stays the same.")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder
  private func exampleRow(_ sample: HydratedSamplePost, index: Int) -> some View {
    // Never pair by position. A service can reorder or withhold individual rows.
    if let post = content.view(for: sample), let path {
      EnhancedFeedPost(feedViewPost: AppBskyFeedDefs.FeedViewPost(post: post), path: path)
      controls(sample)
    } else {
      // A presentation-only sample has no authenticated thread or verified
      // media. Keep it text only with a single action to read the full text.
      Button {
        preview = sample
      } label: {
        CompactPostCard(
          avatarURL: nil, displayName: sample.authorDisplayName, handle: sample.authorHandle,
          text: sample.text, lineLimit: 6, showsChrome: false
        )
        .allowsHitTesting(false)
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint("Reads the full example")
      .accessibilityIdentifier("community.post.\(index)")
      controls(sample)
    }
  }

  private var currentAuthor: CommunityAuthorExplanation? {
    guard let author, let post = examples.first(where: { $0.uri == author.id }) else { return nil }
    return explanation(for: post)
  }

  private func explanation(for post: HydratedSamplePost) -> CommunityAuthorExplanation? {
    guard post.authorDID == appState.userDID, model.acceptsExamples(from: epoch) else { return nil }
    return CommunityAuthorExplanation(
      post: post, content: content, page: model.id,
      key: .init(revision: CommunityVisibility.revision(for: appState), epoch: epoch), checkedAt: checkedAt)
  }

  private func recheckAfterSettings() {
    defer { visitedSettings = false }
    guard visitedSettings, model.id.viewerDID == appState.userDID, model.acceptsExamples(from: epoch) else { return }
    retry()
  }

  private func controls(_ post: HydratedSamplePost) -> some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs))
      : AnyLayout(HStackLayout(spacing: Space.sm))
    return layout {
      if let selected = explanation(for: post) {
        Button("Why is my post here?") {
          if selected == explanation(for: post) { author = selected }
        }
        .buttonStyle(.catbird(.quiet, size: .sm, fullWidth: typeSize.isAccessibilitySize))
        .accessibilityIdentifier("community.author.why")
      }
      Button("Hide example", systemImage: "eye.slash") {
        change(.hide(post.uri))
      }
      .buttonStyle(.catbird(.quiet, size: .sm))
      .accessibilityLabel(Text("Hide example by \(post.authorDisplayName) across Communities"))
      .accessibilityHint("For this account on this device only")
      .accessibilityIdentifier("community.hideExample")
    }
    .padding(.horizontal, Space.xs)
  }
}

private struct CommunitySampleSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  let sample: HydratedSamplePost

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.md) {
          Text(verbatim: sample.authorDisplayName)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
            .accessibilityAddTraits(.isHeader)
          Text(verbatim: "@\(sample.authorHandle)")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
          Text(verbatim: sample.text)
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(.primary))
          if let date = sample.createdAt {
            Text(date.formatted(date: .abbreviated, time: .shortened))
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.screenMargin)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Example post")
      .platformInlineNavigationTitle()
      .catbirdSheetToolbar(cancelTitle: "Done", onCancel: { dismiss() })
    }
  }
}
