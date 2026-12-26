import BluemojiKit
import ImageIO
import SwiftUI

extension EnvironmentValues {
  @Entry var bluemojiCatalog = BluemojiCatalog()
}

/// Posts take a reference. Private media destinations receive only downloaded
/// pixels and alt text, so the recipient never has to fetch from an AppView.
struct BluemojiPicker: View {
  private enum Destination {
    case post(allowsSticker: Bool, select: (BluemojiItem, Bool) -> Bool)
    case image(LocalizedStringKey, (Data, String) -> Void)
  }

  private struct Browse: Hashable {
    let account: String?
    let mine: Bool
    let allowAdult: Bool
    let refresh: Int
    let searching: Bool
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
  @State private var refresh = 0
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
  @State private var request: Task<Void, Never>?

  init(imageAction: LocalizedStringKey = "Attach to Message", onImage: @escaping (Data, String) -> Void) {
    destination = .image(imageAction, onImage)
  }

  init(allowsSticker: Bool, onPick: @escaping (BluemojiItem, Bool) -> Bool) {
    destination = .post(allowsSticker: allowsSticker, select: onPick)
  }

  private var browse: Browse {
    Browse(
      account: appState?.userDID, mine: mine, allowAdult: allowAdult, refresh: refresh,
      searching: !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: Space.md) {
        if let selection, typeSize.isAccessibilitySize || height == .compact {
          ScrollView { selected(selection) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          results
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          if let selection { selected(selection) }
        }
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
      .navigationTitle("Bluemoji")
      .searchable(text: $query, prompt: "Search emoji and stickers")
      .searchFocused($searchFocused)
      .alert("Your draft changed", isPresented: $staleDraft) {
        Button("Return to Draft") { dismiss() }
        Button("Keep Browsing", role: .cancel) {}
      } message: {
        Text("This selection couldn’t be added. Check the current post and its attachments, then try again.")
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", role: .cancel) { dismiss() }
        }
        if appState != nil {
          ToolbarItem(placement: .principal) {
            CatbirdBarPicker("Collection", selection: $mine) {
              Text("Explore").tag(false)
              Text("My Bluemoji").tag(true)
            }
          }
          ToolbarItem(placement: .primaryAction) {
            Button {
              creating = true
            } label: {
              Label("New Bluemoji", systemImage: "plus")
            }
            .accessibilityIdentifier("bluemoji-create")
          }
        }
      }
      .sheet(isPresented: $creating) {
        if let appState {
          BluemojiUploadView(appState: appState) { item in
            published.insert(item, at: 0)
            query = ""
            mine = true
            duplicateAlias = false
            selection = item
            failedImage = false
          }
        }
      }
      .disabled(fetching)
      .task(id: browse) {
        let key = browse
        search.task?.cancel()
        search = PickerSearch<Result>()
        browsePage = nil
        browseFailed = false
        lookUp(key)
        guard !key.searching else { return }
        do {
          let page = try await catalog.search(
            query: "", repo: key.mine ? key.account : nil, allowAdult: key.allowAdult)
          guard !Task.isCancelled, browse == key else { return }
          browsePage = page
        } catch {
          guard !Task.isCancelled, browse == key else { return }
          browseFailed = true
        }
      }
      .onChange(of: query) {
        if !query.isEmpty { selection = nil }
        lookUp(browse)
      }
      .onChange(of: mine) {
        if selection?.id != published.first?.id || !mine { selection = nil }
      }
      .onChange(of: allowAdult) {
        if !allowAdult && selection?.adultOnly == true { selection = nil }
      }
      .onChange(of: appState?.userDID) { dismiss() }
      .onDisappear {
        search.task?.cancel()
        request?.cancel()
      }
    }
    .catbirdSheetChrome()
  }

  private func lookUp(_ key: Browse) {
    search.update(query) { [catalog] value in
      let page = try await catalog.search(
        query: value, repo: key.mine ? key.account : nil, allowAdult: key.allowAdult)
      return [Result(term: value, page: page)]
    }
  }

  @ViewBuilder
  private var results: some View {
    switch search.phase {
    case .searching:
      ProgressView("Searching…")
    case .failed:
      retry { search.retry() }
    case .found(let pages):
      if let match = pages.first, match.term == search.query {
        grid(match.page, term: match.term)
      } else {
        ProgressView("Searching…")
      }
    case .idle:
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
      allowAdult: allowAdult, selection: selection
    ) { item, duplicate in
      searchFocused = false
      duplicateAlias = duplicate
      selection = item
      failedImage = false
    }
    .id(catalogItems.map(\.id) + [term, mine.description, allowAdult.description])
  }

  private func selected(_ item: BluemojiItem) -> some View {
    VStack(spacing: Space.sm) {
      CatbirdHairline()
      HStack(spacing: Space.md) {
        BluemojiThumbnail(item: item, large: true)
          .frame(width: AvatarSize.xl, height: AvatarSize.xl)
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
      if failedImage {
        CatbirdNotice(tone: .warning, message: "Couldn’t load this image. Try again or choose another.")
          .padding(.horizontal, Space.screenMargin)
      }
      switch destination {
      case .post(let allowsSticker, let select):
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Space.sm) { postActions(item, allowsSticker, select) }
          VStack(spacing: Space.xs) { postActions(item, allowsSticker, select) }
        }
        .padding(.horizontal, Space.screenMargin)
        if !allowsSticker && item.stickerURL != nil {
          Text("Remove the current attachment to add a sticker.")
            .appFont(AppTextRole.footnote).foregroundStyle(theme.text(.secondary))
        }
      case .image(let title, let onImage):
        Button {
          loadImage(item, onImage: onImage)
        } label: {
          if fetching { ProgressView() } else { Text(title) }
        }
        .buttonStyle(.catbird(.primary))
        .accessibilityIdentifier("bluemoji-add-image")
        .padding(.horizontal, Space.screenMargin)
      }
    }
    .padding(.bottom, Space.md)
  }

  @ViewBuilder
  private func postActions(
    _ item: BluemojiItem, _ allowsSticker: Bool, _ select: @escaping (BluemojiItem, Bool) -> Bool
  ) -> some View {
    Button("Insert Emoji") {
      if select(item, false) { dismiss() } else { staleDraft = true }
    }
    .buttonStyle(.catbird(.primary))
    .accessibilityIdentifier("bluemoji-insert")
    if allowsSticker && item.stickerURL != nil {
      Button("Add Sticker") {
        if select(item, true) { dismiss() } else { staleDraft = true }
      }
      .buttonStyle(.catbird(.tonal))
      .accessibilityIdentifier("bluemoji-add-sticker")
    }
  }

  private func loadImage(_ item: BluemojiItem, onImage: @escaping (Data, String) -> Void) {
    guard !fetching else { return }
    let account = appState?.userDID
    fetching = true
    failedImage = false
    request = Task {
      defer { fetching = false }
      do {
        let data = try await catalog.imageData(for: item, sticker: item.stickerURL != nil)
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

private struct BluemojiResults: View {
  let items: [BluemojiItem]
  let cursor: String?
  let query: String
  let repo: String?
  let allowAdult: Bool
  let selection: BluemojiItem?
  let pick: (BluemojiItem, Bool) -> Void
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.bluemojiCatalog) private var catalog
  @State private var extra: [BluemojiItem] = []
  @State private var fetched: Set<String> = []
  @State private var next: String?
  @State private var loading = false
  @State private var failed = false

  private var all: [BluemojiItem] {
    var seen = Set<String>()
    return (items + extra).filter { (allowAdult || !$0.adultOnly) && seen.insert($0.id).inserted }
  }

  var body: some View {
    let items = all
    let counts = Dictionary(grouping: items, by: \.name).mapValues(\.count)
    ScrollView {
      VStack(alignment: .leading, spacing: Space.md) {
        if items.isEmpty {
          if !query.isEmpty {
            ContentUnavailableView.search(text: query)
          } else if repo != nil {
            CatbirdEmptyState("No Bluemoji yet", message: "Use the plus button to create your first one.")
          } else {
            CatbirdEmptyState("No trending emoji yet", message: "Try searching for a favorite.")
          }
        } else {
          if query.isEmpty && repo == nil {
            Text("Trending this week")
              .appFont(AppTextRole.sectionHeading)
              .accessibilityAddTraits(.isHeader)
          }
          LazyVGrid(columns: [GridItem(.adaptive(minimum: AvatarSize.xl), spacing: Space.md)], spacing: Space.lg) {
            ForEach(items) { item in
              let duplicate = (counts[item.name] ?? 0) > 1
              let alt = item.alt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
              let label = [item.name, alt, duplicate ? item.did : ""].filter { !$0.isEmpty }.joined(separator: ", ")
              Button {
                pick(item, duplicate)
              } label: {
                VStack(spacing: Space.xs) {
                  BluemojiThumbnail(item: item)
                    .frame(width: AvatarSize.lg, height: AvatarSize.lg)
                    .padding(Space.sm)
                    .background(selection?.id == item.id ? theme.hue(.mulberry).wash : theme.surface(.grouped))
                    .catbirdClip(.lg)
                    .overlay {
                      if selection?.id == item.id {
                        Radius.lg.shape.stroke(theme.accentChrome, lineWidth: Space.hairline)
                      }
                    }
                    .overlay(alignment: .bottomTrailing) {
                      if item.stickerURL != nil {
                        Image(systemName: "rectangle.on.rectangle")
                          .catbirdSymbol(.inline)
                          .foregroundStyle(theme.hue(.mulberry).ink)
                          .accessibilityHidden(true)
                      }
                    }
                  Text(verbatim: String(item.name.dropFirst().dropLast()))
                    .lineLimit(1)
                    .appFont(AppTextRole.caption)
                    .foregroundStyle(theme.text(.secondary))
                  if duplicate {
                    Text(verbatim: "…" + item.did.suffix(6)).appFont(AppTextRole.caption)
                      .foregroundStyle(theme.text(.secondary)).lineLimit(1)
                  }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityLabel(Text(verbatim: label))
              .accessibilityValue(item.stickerURL == nil ? Text("Emoji") : Text("Emoji and sticker"))
              .accessibilityAddTraits(selection?.id == item.id ? .isSelected : [])
              .accessibilityIdentifier("bluemoji-item-\(item.name)")
            }
          }
        }
        if let token = fetched.isEmpty ? cursor : next, !fetched.contains(token) {
          Button {
            Task { await more(token) }
          } label: {
            if loading { ProgressView() } else if failed { Text("Retry loading more") } else { Text("Show more") }
          }
          .buttonStyle(.catbird(.tonal))
          .disabled(loading)
          .frame(maxWidth: .infinity)
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.bottom, Space.md)
    }
    .scrollDismissesKeyboard(.interactively)
    .background(theme.surface(.canvas))
  }

  private func more(_ token: String) async {
    guard !loading else { return }
    loading = true
    defer { loading = false }
    do {
      let page = try await catalog.search(query: query, repo: repo, cursor: token, allowAdult: allowAdult)
      fetched.insert(token)
      next = page.cursor
      extra.append(contentsOf: page.items)
      failed = false
    } catch {
      failed = true
    }
  }
}

/// Catalog bytes are cached by URL in the SDK. Finish decoding the first frame
/// off the main actor before handing it to the scrolling grid or feed.
actor BluemojiArtwork {
  static let shared = BluemojiArtwork()

  func decode(_ data: Data) throws -> CGImage {
    try Task.checkCancellation()
    let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, options)
    else { throw BluemojiError.invalidImage }
    return image
  }
}

struct BluemojiThumbnail: View {
  let item: BluemojiItem
  var large = false
  @Environment(\.bluemojiCatalog) private var catalog
  @State private var image: CGImage?
  @State private var failed = false

  var body: some View {
    Group {
      if let image {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
      } else if failed {
        Image(systemName: "photo.badge.exclamationmark").catbirdSymbol(.row)
      } else {
        ProgressView()
      }
    }
    .accessibilityHidden(true)
    .task(id: item) {
      image = nil
      failed = false
      do {
        let data = try await catalog.imageData(for: item, sticker: large && item.stickerURL != nil)
        try Task.checkCancellation()
        let result = try await BluemojiArtwork.shared.decode(data)
        try Task.checkCancellation()
        image = result
      } catch {
        if !Task.isCancelled { failed = true }
      }
    }
  }
}

struct BluemojiAttachment: View {
  let item: BluemojiItem
  var remove: (() -> Void)?
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.adultContentEnabled) private var allowAdult

  var body: some View {
    HStack(spacing: Space.md) {
      if !item.adultOnly || allowAdult {
        BluemojiThumbnail(item: item, large: true)
          .frame(width: AvatarSize.xxl, height: AvatarSize.xxl)
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(verbatim: item.name).appFont(AppTextRole.headline)
        Text(verbatim: item.alt ?? String(localized: "Sticker"))
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(3)
      }
      Spacer(minLength: 0)
      if let remove {
        CatbirdIconButton(systemImage: "xmark", label: "Remove sticker", style: .muted, action: remove)
          .accessibilityIdentifier("bluemoji-remove-sticker")
      }
    }
    .padding(Space.md)
    .catbirdCard(.embed)
  }
}
