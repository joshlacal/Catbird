import BluemojiKit
import SwiftUI

/// Posts take a reference. Private media destinations receive only downloaded
/// pixels and alt text, so the recipient never has to fetch from an AppView.
struct BluemojiPicker: View {
  private enum Destination {
    case post(allowsSticker: () -> Bool, select: (BluemojiItem, Bool) -> Bool)
    case image(LocalizedStringKey, (Data, String) -> Void)
  }

  private struct Browse: Hashable {
    let account: String?
    let mine: Bool
    let allowAdult: Bool
    let refresh: Int
  }

  private struct Lookup: Equatable {
    let scope: Browse
    let term: String
  }

  private let destination: Destination
  @Environment(\.bluemojiCatalog) private var catalog
  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.adultContentEnabled) private var allowAdult
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.verticalSizeClass) private var height
  @FocusState private var searchFocused: Bool
  @AccessibilityFocusState private var previewFocused: Bool
  @State private var staleDraft = false
  @State private var duplicateAlias = false
  @State private var query = ""
  @State private var mine = false
  @State private var stickersOnly = false
  @State private var refresh = 0
  @State private var pageScope: Browse?
  @State private var browsePage: BluemojiPage?
  @State private var browseFailed = false
  private struct Result {
    let term: String
    let page: BluemojiPage
  }

  @State private var search = PickerSearch<Result>()
  @State private var selection: BluemojiItem?
  @State private var published: [BluemojiItem] = []
  @State private var creating = false
  @State private var fetching = false
  @State private var failedImage = false
  @State private var artwork: (item: BluemojiItem, frame: BluemojiArtwork.Frame)?
  @State private var previewAttempt = 0
  @State private var request: Task<Void, Never>?

  init(imageAction: LocalizedStringKey = "Attach to Message", onImage: @escaping (Data, String) -> Void) {
    destination = .image(imageAction, onImage)
  }

  init(allowsSticker: @escaping () -> Bool, onPick: @escaping (BluemojiItem, Bool) -> Bool) {
    destination = .post(allowsSticker: allowsSticker, select: onPick)
  }

  private var browse: Browse {
    Browse(
      account: appState?.userDID, mine: mine, allowAdult: allowAdult, refresh: refresh)
  }

  private var lookup: Lookup {
    Lookup(scope: browse, term: query.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  // Only edits made in the search field clear the preview. Publishing also
  // resets the query, but should leave the newly created item selected.
  private var searchText: Binding<String> {
    Binding(
      get: { query },
      set: { value in
        guard value != query else { return }
        selection = nil
        query = value
      })
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: Space.md) {
        selectionContent
        if selection == nil {
          Text("Searches and image requests go to moji.blue.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .multilineTextAlignment(.center)
            .padding(.horizontal, Space.screenMargin)
            .padding(.bottom, Space.sm)
        }
      }
      .background(theme.surface(.canvas))
      .disabled(fetching)
      .navigationTitle("Bluemoji")
      .searchable(text: searchText, prompt: "Search emoji and stickers")
      .searchFocused($searchFocused)
      .alert("Your draft changed", isPresented: $staleDraft) {
        Button("Return to Draft") { dismiss() }
      } message: {
        Text("This selection couldn’t be added. Check the current post and its attachments, then try again.")
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", role: .cancel) {
            request?.cancel()
            dismiss()
          }
          .accessibilityIdentifier("bluemoji-cancel")
        }
        if appState != nil {
          ToolbarItem(placement: .principal) {
            CatbirdBarPicker("Collection", selection: $mine) {
              Text("Explore").tag(false)
              Text("My Bluemoji").tag(true)
            }
            .disabled(fetching)
          }
          ToolbarItem(placement: .primaryAction) {
            Button {
              creating = true
            } label: {
              Label("New Bluemoji", systemImage: "plus")
            }
            .accessibilityIdentifier("bluemoji-create")
            .disabled(fetching)
          }
        }
      }
      .sheet(isPresented: $creating) {
        if let appState {
          BluemojiUploadView(appState: appState) { item in
            published.insert(item, at: 0)
            if item.stickerURL == nil { stickersOnly = false }
            query = ""
            mine = true
            duplicateAlias = false
            selection = item
            failedImage = false
          }
        }
      }
      .task(id: lookup) { [snapshot = lookup] in
        await load(snapshot)
      }
      .onChange(of: stickersOnly) {
        if stickersOnly && selection?.stickerURL == nil { selection = nil }
      }
      .onChange(of: mine) {
        if selection?.id != published.first?.id || !mine { selection = nil }
      }
      .onChange(of: allowAdult) {
        if !allowAdult && selection?.adultOnly == true { selection = nil }
      }
      .onChange(of: appState?.userDID) { dismiss() }
      .onChange(of: selection) {
        if artwork?.item != selection { artwork = nil }
      }
      .onDisappear {
        search.task?.cancel()
        request?.cancel()
      }
    }
    .catbirdSheetChrome()
  }
}

extension BluemojiPicker {
  /// Keep the grid mounted behind the larger preview. Removing it would
  /// discard the user's scroll position and the pages loaded by Show more.
  @ViewBuilder
  private var selectionContent: some View {
    let previewOnly = selection != nil && (typeSize.isAccessibilitySize || height == .compact)
    let searching = !lookup.term.isEmpty
    let hideBrowser = previewOnly || searching
    ZStack {
      if pageScope == browse {
        VStack(spacing: Space.md) { browseResults }
          .opacity(hideBrowser ? 0 : 1)
          .accessibilityHidden(hideBrowser)
          .allowsHitTesting(!hideBrowser)
      }
      if searching {
        searchResults
          .opacity(previewOnly ? 0 : 1)
          .accessibilityHidden(previewOnly)
          .allowsHitTesting(!previewOnly)
      }
      if let selection, previewOnly {
        ScrollView { selected(selection) }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    if let selection, !previewOnly { selected(selection) }
  }

  /// One lookup per term or collection change. A search leaves the browse
  /// page intact, so clearing the field can return to it immediately.
  private func load(_ snapshot: Lookup) async {
    guard !Task.isCancelled, snapshot == lookup else { return }
    let key = snapshot.scope
    if pageScope != key {
      search.task?.cancel()
      search = PickerSearch<Result>()
      pageScope = key
      browsePage = nil
      browseFailed = false
    }
    let repo = key.mine ? key.account : nil
    search.update(snapshot.term) { [catalog] value in
      let page = try await catalog.search(query: value, repo: repo, allowAdult: key.allowAdult)
      return [Result(term: value, page: page)]
    }
    guard snapshot.term.isEmpty, browsePage == nil else { return }
    browseFailed = false
    do {
      let page = try await catalog.search(query: "", repo: repo, allowAdult: key.allowAdult)
      guard !Task.isCancelled, snapshot == lookup else { return }
      browsePage = page
    } catch {
      guard !Task.isCancelled, snapshot == lookup else { return }
      browseFailed = true
    }
  }

  @ViewBuilder
  private var searchResults: some View {
    switch search.phase {
    case .idle, .searching:
      ProgressView("Searching…")
    case .failed:
      retry { search.retry() }
    case .found(let pages):
      if let match = pages.first, match.term == lookup.term {
        grid(match.page, term: match.term)
      } else {
        ProgressView("Searching…")
      }
    }
  }

  @ViewBuilder
  private var browseResults: some View {
    if browsePage != nil || (mine && !published.isEmpty) {
      if browseFailed {
        CatbirdNotice(
          tone: .warning, message: "Couldn’t load the rest of your collection.",
          actionTitle: "Try Again", action: { refresh += 1 }
        )
        .padding(.horizontal, Space.screenMargin)
      }
      grid(browsePage, term: "")
    } else if browseFailed {
      retry { refresh += 1 }
    } else {
      ProgressView("Loading Bluemoji…")
    }
  }

  private func retry(_ action: @escaping () -> Void) -> some View {
    CatbirdNotice(
      tone: .warning, message: "Couldn’t load Bluemoji. Check your connection and try again.",
      actionTitle: "Try Again", action: action
    )
    .padding(Space.lg)
  }

  private func grid(_ page: BluemojiPage?, term: String) -> some View {
    let catalogItems = page?.items ?? []
    return BluemojiResults(
      items: mine && term.isEmpty ? published + catalogItems : catalogItems,
      cursor: page?.cursor, query: term, repo: mine ? appState?.userDID : nil,
      allowAdult: allowAdult, selection: selection, stickersOnly: $stickersOnly
    ) { item, duplicate in
      searchFocused = false
      duplicateAlias = duplicate
      if selection == item && failedImage { retryPreview() }
      selection = item
      failedImage = false
    }
    .id(catalogItems.map(\.id) + [term, mine.description, allowAdult.description])
  }

}

// MARK: - Selection and delivery

extension BluemojiPicker {
  private func retryPreview() {
    artwork = nil
    failedImage = false
    previewAttempt += 1
  }

  private func receivePreview(_ frame: BluemojiArtwork.Frame?, for item: BluemojiItem, attempt: Int) {
    guard selection == item, previewAttempt == attempt else { return }
    artwork = frame.map { (item, $0) }
    failedImage = frame == nil
  }

  private func preview(_ item: BluemojiItem, forImage: Bool = false, showArtwork: Bool = true) -> some View {
    HStack(spacing: Space.md) {
      if showArtwork {
        BluemojiThumbnail(item: item, large: forImage) { [previewAttempt] frame in
          guard forImage || item.stickerURL == item.imageURL else { return }
          receivePreview(frame, for: item, attempt: previewAttempt)
        }
        .id(previewAttempt)
        .frame(width: AvatarSize.xl, height: AvatarSize.xl)
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(verbatim: item.name).appFont(AppTextRole.headline).lineLimit(2)
        if let alt = item.alt?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty {
          Text(verbatim: alt).appFont(AppTextRole.footnote).foregroundStyle(theme.text(.secondary))
            .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
        }
        if duplicateAlias {
          Text(verbatim: item.did).appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1).truncationMode(.middle)
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityFocused($previewFocused)
      .task(id: item) { previewFocused = true }
      Spacer(minLength: 0)
      CatbirdIconButton(systemImage: "xmark", label: "Clear selection", style: .quiet) {
        selection = nil
      }
    }
    .padding(.horizontal, Space.screenMargin)
  }

  private func selected(_ item: BluemojiItem) -> some View {
    VStack(spacing: Space.sm) {
      CatbirdHairline()
      switch destination {
      case .post(let canAttach, let select):
        let state = BluemojiStickerPreview(
          ready: artwork?.item == item, failed: failedImage, retry: retryPreview,
          receive: { [previewAttempt] in receivePreview($0, for: item, attempt: previewAttempt) })
        let options = BluemojiPostOptions(item: item, allowsSticker: canAttach(), preview: state) { sticker in
          guard selection == item, !sticker || artwork?.item == item else { return }
          if select(item, sticker) { dismiss() } else { staleDraft = true }
        }
        preview(item, showArtwork: !options.comparesArtwork)
        options.id(previewAttempt)
      case .image(let title, let onImage):
        preview(item, forImage: true)
        BluemojiImageAction(
          title: title, frame: artwork?.item == item ? artwork?.frame : nil, failed: failedImage, fetching: fetching,
          retry: retryPreview,
          attach: { attach(item, frame: $0, onImage: onImage) })
      }
    }
    .padding(.bottom, Space.md)
    // Reset the pixels synchronously when moving between two rows. Waiting for
    // the new thumbnail task can leave the old art beside a different name.
    .id(item)
  }

  private func attach(
    _ item: BluemojiItem, frame: BluemojiArtwork.Frame, onImage: @escaping (Data, String) -> Void
  ) {
    guard !fetching else { return }
    let account = appState?.userDID
    fetching = true
    failedImage = false
    request = Task {
      defer { fetching = false }
      do {
        let data = try await BluemojiArtwork.shared.attachment(frame)
        guard !Task.isCancelled, selection == item, appState?.userDID == account,
          appState?.isAccountSwitchSuspended != true, !item.adultOnly || allowAdult
        else { return }
        let description = item.alt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        onImage(data, description.isEmpty ? item.name : description)
        dismiss()
      } catch {
        if !Task.isCancelled { failedImage = true }
      }
    }
  }
}
