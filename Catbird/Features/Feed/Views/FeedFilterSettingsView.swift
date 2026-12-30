import SwiftUI

#if DEBUG
extension EnvironmentValues {
  @Entry var feedPreferenceLoadObserver: FeedPreferenceEditor.DebugLoadObserver?
  @Entry var feedPreferenceEditorFactory: (@MainActor (AppState) -> FeedPreferenceEditor)?
}
#endif

struct FeedFilterSettingsView: View {
  @Environment(AppState.self) private var appState
  #if DEBUG
  @Environment(\.feedPreferenceLoadObserver) private var loadObserver
  @Environment(\.feedPreferenceEditorFactory) private var editorFactory
  #endif
  var initialFocus: SettingsControlID?
  @State private var editor: FeedPreferenceEditor?
  @State private var reconciledFilter: String?

  var isEditable: Bool {
    editor?.hasLoaded == true && editor?.isSaving == false && editor?.pending == nil
  }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus, isReady: editor?.isLoading == false) {
      SettingsScopeSection()
      SettingsPersistenceStatusSection(settings: appState.appSettings)

      let activeChips = activeFilterChips
      if !activeChips.isEmpty {
        Section {
          ActiveFilterSummaryStrip(
            chips: activeChips,
            syncedEnabled: isEditable
          )
        }
      }

      Section {
        if let editor, editor.hasLoaded {
          visibilityRow(localID: "Hide Replies", synced: editor.confirmed?.hideReplies ?? false, control: "feed.replies")
          visibilityRow(localID: "Hide Reposts", synced: editor.confirmed?.hideReposts ?? false, control: "feed.reposts")
          visibilityRow(localID: "Hide Quote Posts", synced: editor.confirmed?.hideQuotePosts ?? false, control: "feed.quotes")
        } else if editor?.isLoading != false {
          ProgressView("Loading Bluesky preferences…")
        } else {
          Text("Load your Bluesky preferences to change which posts appear.").foregroundStyle(.secondary)
          Button("Retry Loading") { Task { await editor?.load() } }
        }
      } header: { Text("Post Visibility") } footer: {
        Text("Choose which kinds of posts appear in your feeds. Turning one of these off shows those posts again everywhere they were hidden. Your own replies are always shown.")
      }
      .disabled(!isEditable && editor?.hasLoaded == true)

      if let editor, editor.hasLoaded {
        Section {
          Toggle("Hide Replies to People You Don’t Follow", isOn: Binding(
            get: { editor.displayedHideRepliesByUnfollowed },
            set: { value in editor.scheduleSubmit(.unfollowedReplies(value)) }
          )).settingsControl(.init(rawValue: "feed.unfollowedReplies"))

          ReplyLikeThresholdSliderRow(
            savedThreshold: editor.displayedReplyLikeThreshold,
            isDisabled: !isEditable || repliesAreHidden,
            onCommit: { newValue in
              editor.scheduleSubmit(.minimumLikes(newValue))
            }
          )
          .settingsControl(.init(rawValue: "feed.replyLikeThreshold"))
        } header: { Text("Reply Details") } footer: {
          Text("In Following and list feeds, this keeps self-threads and direct replies to people you follow. Catbird saves these settings with your account, including when all replies are hidden.")
        }
        .disabled(!isEditable || repliesAreHidden)
      }

      Section {
        Picker("Post Types", selection: Binding(
          get: { appState.feedFilterSettings.contentType },
          set: { appState.feedFilterSettings.setContentType($0) }
        )) {
          ForEach(Self.selectableContentTypes) { type in
            Text(shortSegmentTitle(for: type)).tag(type)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Post Types")
        .settingsControl(.init(rawValue: "feed.contentType"))

        if appState.feedFilterSettings.contentType == .conflicting {
          CatbirdNotice(
            tone: .warning,
            message: Text(
              "Text Only and Images and Videos Only are both stored as enabled. Together they hide every post. Choose All, Text, or Media above to replace those choices."
            )
          )
        }
        localToggle("Hide Link Posts", id: "Hide Link Posts", control: "feed.hideLinkPosts")
        Toggle("Hide Posts with Blocked Quotes", isOn: Binding(
          get: { appState.feedFilterSettings.hideBlockedEmbeds },
          set: { appState.feedFilterSettings.setHideBlockedEmbeds($0) }
        )).settingsControl(.init(rawValue: "feed.hideBlockedQuotes"))
        Toggle("Hide Reply-Gated Posts", isOn: Binding(
          get: { appState.feedFilterSettings.hideReplyGatedPosts },
          set: { appState.feedFilterSettings.setHideReplyGatedPosts($0) }
        )).settingsControl(.init(rawValue: "feed.hideReplyGatedPosts"))
        localToggle("Hide Repeated Parent Posts", id: "Hide Duplicate Posts", control: "feed.duplicates")
      } header: { FeedSettingsSourceHeader(title: "Post Types & Links", source: .thisDevice) } footer: {
        Text("Post types, blocked quotes, reply-gated posts, and link filters apply to Catbird feeds on this device. Your own posts are never hidden. Repeated parent filtering hides a standalone post when it already appears in a reply thread. Changes refresh loaded feeds.")
      }
      Section {
        NavigationLink {
          TimelineAccountsView()
        } label: {
          let count = appState.feedFilterSettings.timelineHiddenAuthorDIDs.count
            + appState.feedFilterSettings.timelineSlowedAuthors.count
          SettingsNavigationRow(
            title: "Hidden & Slowed Accounts",
            summary: count == 0
              ? String(localized: "No one hidden or slowed down", comment: "Summary when no accounts are hidden from or slowed down in timelines")
              : String(
                localized: "\(count) accounts hidden or slowed down",
                comment: "Summary count of accounts hidden from or slowed down in timelines — variable is the number of accounts"
              ),
            systemImage: TimelineAuthorChoices.slowSymbol,
            family: .feeds
          )
        }.settingsControl(.init(rawValue: "feed.timelineAccounts"))
      } header: { FeedSettingsSourceHeader(title: "Hidden & Slowed Accounts", source: .thisDevice) } footer: {
        Text("See less of someone without muting them. These choices apply to Following, feeds and lists, and only you can see them.")
      }
      Section {
        NavigationLink {
          OriginalsOnlyAccountsView()
        } label: {
          let count = appState.feedFilterSettings.mutedRepostAuthorDIDs.count
          SettingsNavigationRow(
            title: "Hidden Reposts",
            summary: count == 0
              ? String(localized: "No accounts have reposts hidden", comment: "Summary when no accounts are configured for Originals-Only repost hiding")
              : String(
                localized: "\(count) accounts have reposts hidden",
                comment: "Summary count of accounts whose reposts are hidden — variable is the number of accounts"
              ),
            systemImage: "arrow.2.squarepath",
            family: .feeds
          )
        }.settingsControl(.init(rawValue: "intel.originalsOnly"))
      } header: { FeedSettingsSourceHeader(title: "Hidden Reposts", source: .thisDevice) } footer: {
        Text("Keep an account’s original posts while hiding its reposts. You can also choose accounts when you set up feeds in Find Communities.")
      }
      Section {
        NavigationLink {
          MuteWordsSettingsView()
        } label: {
          let count = mutedWordCount
          SettingsNavigationRow(
            title: "Muted Words & Tags",
            summary: count == 0
              ? String(localized: "No muted words or tags", comment: "Summary when no muted words are configured")
              : String(
                localized: "\(count) muted words or tags",
                comment: "Summary count of muted words and tags — variable is the count"
              ),
            systemImage: "text.badge.minus",
            family: .moderation
          )
        }
      } header: { FeedSettingsSourceHeader(title: "Muted Words", source: .synced) } footer: {
        Text("Hide posts containing specific words, phrases, or hashtags across your feeds.")
      }
      Section {
        NavigationLink {
          LanguageSettingsView(initialFocus: .init(rawValue: "languages.hideOtherLanguages"))
        } label: {
          SettingsNavigationRow(title: "Reading Languages", summary: languageSummary, systemImage: "character.bubble", family: .language)
        }.settingsControl(.init(rawValue: "feed.languageFilter"))
      } footer: {
        Text("Language settings control which languages appear in your feeds.")
      }
      if let editor {
        if editor.isSaving { Section { ProgressView("Saving Bluesky preference…") } }
        if let error = editor.error {
          Section {
            CatbirdNotice(tone: .danger, message: Text(error))
            if editor.pending != nil {
              Button("Retry Saving") { Task { await editor.retry() } }.disabled(editor.isSaving)
              Button("Discard Attempt", role: .cancel) { editor.discardAttempt() }.disabled(editor.isSaving)
            }
          }
        }
      }
    }
    .navigationTitle("Feed Filtering")
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .task(id: appState.userDID) {
      #if DEBUG
      let editor: FeedPreferenceEditor
      if let editorFactory {
        editor = editorFactory(appState)
      } else if let loadObserver {
        editor = FeedPreferenceEditor(appState: appState, observingLoads: loadObserver)
      } else {
        editor = FeedPreferenceEditor(appState: appState)
      }
      #else
      let editor = FeedPreferenceEditor(appState: appState)
      #endif
      self.editor = editor
      await editor.load()
    }
    .confirmationDialog(reconciledDialogTitle, isPresented: Binding(
      get: { reconciledFilter != nil }, set: { if !$0 { reconciledFilter = nil } }
    ), titleVisibility: .visible) {
      Button(reconciledButtonTitle) {
        guard let id = reconciledFilter else { return }
        reconciledFilter = nil
        changeVisibility(id, hidden: false)
      }
      Button("Cancel", role: .cancel) { reconciledFilter = nil }
    } message: {
      Text("These posts will appear in your feeds again, here and in other Bluesky apps. Other filters still apply.")
    }
  }

  var repliesAreHidden: Bool { appState.feedFilterSettings.hideReplies || (editor?.confirmed?.hideReplies ?? false) }
  var currentEditor: FeedPreferenceEditor? { editor }
  var currentAppState: AppState { appState }
  private var reconciledDialogTitle: String {
    switch reconciledFilter {
    case "Hide Replies":
      return String(localized: "Show Replies?", comment: "Confirmation dialog title when re-enabling replies in feeds")
    case "Hide Reposts":
      return String(localized: "Show Reposts?", comment: "Confirmation dialog title when re-enabling reposts in feeds")
    case "Hide Quote Posts":
      return String(localized: "Show Quote Posts?", comment: "Confirmation dialog title when re-enabling quote posts in feeds")
    default:
      return String(localized: "Show Posts?", comment: "Fallback confirmation dialog title when re-enabling hidden post types")
    }
  }
  private var reconciledButtonTitle: String {
    switch reconciledFilter {
    case "Hide Replies":
      return String(localized: "Show Replies", comment: "Confirmation button to show replies in feeds again")
    case "Hide Reposts":
      return String(localized: "Show Reposts", comment: "Confirmation button to show reposts in feeds again")
    case "Hide Quote Posts":
      return String(localized: "Show Quote Posts", comment: "Confirmation button to show quote posts in feeds again")
    default:
      return String(localized: "Show Posts", comment: "Fallback confirmation button to show hidden posts again")
    }
  }
  var mutedWordCount: Int {
    (try? appState.preferencesManager.getLocalPreferences())?.mutedWords.count ?? 0
  }
  private var languageSummary: String {
    appState.appSettings.hideNonPreferredLanguages || appState.feedFilterSettings.isFilterEnabled(name: "Filter by Language")
      ? String(localized: "Filtering to preferred reading languages", comment: "Summary when feed language filtering is active")
      : String(localized: "Showing every language", comment: "Summary when feed language filtering is off")
  }
  func requestShowVisibility(_ localID: String, sources: FeedFilterSources) {
    if sources.local {
      reconciledFilter = localID
    } else {
      changeVisibility(localID, hidden: false)
    }
  }
  private func visibilityRow(localID: String, synced: Bool, control: String) -> some View {
    let sources = FeedFilterSources(local: appState.feedFilterSettings.isFilterEnabled(name: localID), synced: synced)
    return Toggle(isOn: Binding(get: { sources.isHidden }, set: { hidden in
      if !hidden && sources.local { reconciledFilter = localID } else { changeVisibility(localID, hidden: hidden) }
    })) {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(FeedFilter.localizedName(for: localID))
        Text(sources.description).appFont(AppTextRole.caption).foregroundStyle(.secondary)
      }
    }.settingsControl(.init(rawValue: control))
  }
  private func localToggle(_ title: LocalizedStringKey, id: String, control: String) -> some View {
    Toggle(title, isOn: Binding(
      get: { appState.feedFilterSettings.isFilterEnabled(name: id) },
      set: { appState.feedFilterSettings.setFilter(id: id, enabled: $0) }
    )).settingsControl(.init(rawValue: control))
  }
  private func changeVisibility(_ id: String, hidden: Bool) {
    guard let editor, isEditable else { return }
    let synced: Bool
    let edit: FeedPreferenceEdit
    switch id {
    case "Hide Replies": synced = editor.confirmed?.hideReplies ?? false; edit = .replies(hidden)
    case "Hide Reposts": synced = editor.confirmed?.hideReposts ?? false; edit = .reposts(hidden)
    case "Hide Quote Posts": synced = editor.confirmed?.hideQuotePosts ?? false; edit = .quotes(hidden)
    default: return
    }
    if !hidden && !synced { appState.feedFilterSettings.setFilter(id: id, enabled: false); return }
    Task {
      await editor.submit(edit) {
        if !hidden { appState.feedFilterSettings.setFilter(id: id, enabled: false) }
      }
    }
  }
}
