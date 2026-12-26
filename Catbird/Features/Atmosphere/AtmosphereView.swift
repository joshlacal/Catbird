import NukeUI
import Petrel
import SwiftUI

struct AtmosphereView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @State private var model = AtmosphereModel()
  @State private var selection = AtmosphereModel.Tab.activity
  @State private var category: String?

  private struct Request: Hashable {
    let tab: AtmosphereModel.Tab
    let account: String
    let available: Bool
  }

  private var request: Request {
    let policy = appState.moderationPolicy
    let available =
      !appState.isAccountSwitchSuspended && appState.ageAccess.allows(.generalContent)
      && policy.isConfirmed && policy.accountDID == appState.userDID
    return Request(tab: selection, account: appState.userDID, available: available)
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: Space.md) {
        Picker("Atmosphere", selection: $selection) {
          Text("Activity").tag(AtmosphereModel.Tab.activity)
          Text("Explore").tag(AtmosphereModel.Tab.explore)
          Text("Apps").tag(AtmosphereModel.Tab.apps)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, Space.screenMargin)
        if request.available {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.md) {
              if model.account == request.account, model.tab == selection {
                cards
                if model.isLoading {
                  ProgressView().frame(maxWidth: .infinity)
                } else if let message = model.errorMessage {
                  Text(message).appFont(AppTextRole.subheadline)
                  Button("Try Again") {
                    Task { await model.load(selection, appState: appState, more: model.cursor != nil) }
                  }
                  .buttonStyle(.catbird(.tonal, size: .md))
                } else if model.cursor != nil {
                  Button("Load More") {
                    Task { await model.load(selection, appState: appState, more: true) }
                  }
                  .buttonStyle(.catbird(.tonal, size: .md))
                }
              }
            }
            .padding(.horizontal, Space.screenMargin)
            .padding(.bottom, Space.lg)
          }
          .id(selection)
          .refreshable { await model.load(selection, appState: appState) }
        } else {
          ContentUnavailableView(
            "Atmosphere unavailable", systemImage: "globe",
            description: Text("Your account and moderation preferences must be ready first."))
        }
      }
      .navigationTitle("Atmosphere")
      .catbirdSheetToolbar(cancelTitle: "Done", onCancel: { dismiss() })
      .task(id: request) {
        category = nil
        await model.load(selection, appState: appState)
      }
    }
    .catbirdSheetChrome(usesGroupedBackground: true)
  }

  @ViewBuilder private var cards: some View {
    let mutedWords = ((try? appState.preferencesManager.getLocalPreferences())?.mutedWords ?? []).toPetrelMutedWords()
    let policy = appState.moderationPolicy
    let visible = model.items.filter { $0.allowed(policy: policy, mutedWords: mutedWords) }
    let recommended = model.recommendations.filter { $0.allowed(policy: policy, mutedWords: mutedWords) }
    let categories = Set(visible.compactMap(\.category)).sorted()
    let filter = category.flatMap { categories.contains($0) ? $0 : nil }
    if selection == .apps && !categories.isEmpty {
      Picker("Category", selection: $category) {
        Text("All categories").tag(String?.none)
        ForEach(categories, id: \.self) { option in
          Text(option).tag(Optional(option))
        }
      }
      .pickerStyle(.menu)
    }
    if visible.isEmpty && recommended.isEmpty && !model.isLoading && model.errorMessage == nil {
      ContentUnavailableView(
        "No recent items", systemImage: "globe",
        description: Text("Try another tab or pull to refresh."))
    }
    if !recommended.isEmpty {
      Text("Recommended").appFont(AppTextRole.headline)
      ForEach(recommended) { item in AtmosphereCard(content: item) }
    }
    if selection == .explore {
      ForEach([AtmosphereContent.Kind.article, .publication, .gallery, .livestream], id: \.self) { kind in
        let section = visible.filter { $0.kind == kind }
        if !section.isEmpty {
          Text(kind.sectionTitle).appFont(AppTextRole.headline)
          ForEach(section) { item in AtmosphereCard(content: item) }
        }
      }
    } else {
      ForEach(visible.filter { filter == nil || $0.category == filter }) { item in
        AtmosphereCard(content: item)
      }
    }
  }
}

struct AtmospherePostPreview: View {
  let data: AppBskyEmbedExternal.ViewDataUnion
  let external: AppBskyEmbedExternal.ViewExternal
  let readOnly: Bool
  @Environment(AppState.self) private var appState
  @Environment(\.moderationPolicy) private var policy

  var body: some View {
    if let content = AtmosphereContent(data, outer: external) {
      let mutedWords = ((try? appState.preferencesManager.getLocalPreferences())?.mutedWords ?? []).toPetrelMutedWords()
      if content.allowed(policy: policy, mutedWords: mutedWords, embedded: true) {
        ExternalEmbedLabelGate(labels: content.labels) {
          AtmosphereCard(content: content, readOnly: readOnly)
        }
      } else {
        Label("Link hidden by moderation", systemImage: "eye.slash")
          .appFont(AppTextRole.subheadline)
      }
    } else {
      Label("Preview unavailable", systemImage: "link.badge.plus")
        .appFont(AppTextRole.subheadline)
    }
  }
}

private struct AtmosphereCard: View {
  let content: AtmosphereContent
  var readOnly = false
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if readOnly {
      preview
    } else {
      Link(destination: content.url) { preview }
        .buttonStyle(.plain)
    }
  }

  private var preview: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if let activity = content.activity {
        HStack(spacing: Space.sm) {
          Text(activity).lineLimit(2)
          Spacer(minLength: Space.sm)
          if let date = content.indexedAt { Text(date, style: .relative) }
        }
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
      }
      if let thumbnail = content.image {
        LazyImage(url: thumbnail) { state in
          if let image = state.image {
            image.resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 240)
              .accessibilityLabel(Text(content.alt))
              .accessibilityHidden(content.alt.isEmpty)
          }
        }
        .pipeline(ImageLoadingManager.shared.pipeline)
        .catbirdClip(.md)
      }
      HStack(spacing: Space.sm) {
        Label(content.kind.title, systemImage: content.kind.icon)
        if let detail = content.detail ?? content.category, !detail.isEmpty {
          Text(detail).lineLimit(2)
        }
      }
      .appFont(AppTextRole.caption)
      .foregroundStyle(theme.accentText)
      Text(content.title).appFont(AppTextRole.headline).lineLimit(3)
      if !content.summary.isEmpty {
        Text(content.summary).appFont(AppTextRole.subheadline).lineLimit(4)
      }
      HStack(spacing: Space.sm) {
        if let profile = content.profiles.first {
          Text("@" + profile.handle.value).lineLimit(1)
        }
        Spacer(minLength: Space.sm)
        Label(content.url.host ?? content.url.absoluteString, systemImage: "arrow.up.right")
          .lineLimit(1).truncationMode(.middle).layoutPriority(1)
      }
      .appFont(AppTextRole.caption)
      .foregroundStyle(theme.text(.secondary))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.md)
    .catbirdCard()
    .contentShape(Rectangle())
  }
}

extension AtmosphereContent.Kind {
  fileprivate var title: LocalizedStringKey {
    switch self {
    case .article: "Article"
    case .publication: "Publication"
    case .gallery: "Gallery"
    case .livestream: "Livestream"
    case .app: "App"
    case .link: "Link"
    }
  }

  fileprivate var sectionTitle: LocalizedStringKey {
    switch self {
    case .article: "Articles"
    case .publication: "Publications"
    case .gallery: "Galleries"
    case .livestream: "Livestreams"
    case .app: "Apps"
    case .link: "Links"
    }
  }

  fileprivate var icon: String {
    switch self {
    case .article: "doc.richtext"
    case .publication: "newspaper"
    case .gallery: "photo.on.rectangle"
    case .livestream: "video"
    case .app: "square.grid.2x2"
    case .link: "link"
    }
  }
}
