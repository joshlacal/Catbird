//
//  CirclesFeedView.swift
//  Catbird
//

import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

/// View displaying the unified feed of all Circles the user belongs to,
/// along with a switcher and directory of owned and joined Circles.
struct CirclesFeedView: View {
  private enum ViewMode: Hashable {
    case feed
    case circles
  }

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Binding var path: CatbirdNavigationPath
  @State private var circles: [CircleSummary] = []
  @State private var isLoadingCircles = false
  @State private var circlesErrorMessage: String?
  @State private var circleOwnerHandles: [String: String] = [:]
  @State private var selectedMode: ViewMode = .feed
  @State private var showingCreateCircleSheet = false
  @State private var feedReloadTrigger = 0
  @State private var storyRow: CircleStoryRowModel?
  @State private var storyViewer: CircleStoryViewerRequest?
  @State private var storyEditor: CircleStoryEditorRequest?
  @AppStorage("circles.explainerDismissed") private var explainerDismissed = false

  init(path: Binding<CatbirdNavigationPath>) {
    self._path = path
  }

  private var ownedCircles: [CircleSummary] {
    circles.filter { $0.owner.didString() == appState.userDID }
  }

  private var joinedCircles: [CircleSummary] {
    circles.filter { $0.owner.didString() != appState.userDID }
  }

  var body: some View {
    CircleFeedContainerView(
      configuration: .unified,
      reloadTrigger: feedReloadTrigger,
      composeCircles: { _ in circles },
      onReset: {
        circles = []
        circleOwnerHandles = [:]
        circlesErrorMessage = nil
        storyRow = nil
      },
      onActiveReady: { _ in
        let row = CircleStoryRowModel(service: appState.circleStoryService)
        storyRow = row
        async let listLoad: Void = loadCircles()
        async let storyLoad: Void = row.load()
        _ = await (listLoad, storyLoad)
      },
      content: { model, actions in
        activeCirclesContent(model: model, actions: actions)
      },
      toolbar: { model, _ in
        // Already while the page loads, so that the title does not flash first.
        ToolbarItem(placement: .principal) {
          modePicker
        }
        if model != nil {
          ToolbarItem(placement: .primaryAction) {
            CircleCreateControl(storyCircles: postableStoryCircles) {
              showingCreateCircleSheet = true
            } onNewStory: {
              storyEditor = CircleStoryEditorRequest(circle: $0)
            }
          }
        }
      }
    )
    .navigationTitle("Circles")
    .platformInlineNavigationTitle()
    .sheet(isPresented: $showingCreateCircleSheet) {
      CreateCircleView { created in
        handleCircleCreated(created)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .circleDeleted)) { notification in
      guard let spaceURI = notification.userInfo?["spaceURI"] as? String else { return }
      let targetAccountDID = notification.userInfo?["accountDID"] as? String ?? ""
      guard targetAccountDID.isEmpty || targetAccountDID == appState.userDID else { return }
      circles.removeAll { $0.uri.uriString() == spaceURI }
    }
    .onReceive(NotificationCenter.default.publisher(for: .circleMuteStateChanged)) { notification in
      let targetAccountDID = notification.userInfo?["accountDID"] as? String ?? ""
      guard targetAccountDID.isEmpty || targetAccountDID == appState.userDID else { return }
      Task { await loadCircles() }
    }
    .circleStoryScreens(viewer: $storyViewer, editor: $storyEditor)
  }

  // MARK: - Active Content

  private var modePicker: some View {
    CatbirdBarPicker("Circles View", selection: $selectedMode) {
      Text("Feed").tag(ViewMode.feed)
      Text("My Circles", comment: "Shows the Circles this account owns or joined.").tag(ViewMode.circles)
    }
  }

  @ViewBuilder
  private func activeCirclesContent(model: CircleFeedModel, actions: CircleFeedActions) -> some View {
    switch selectedMode {
    case .feed:
      feedListView(model: model, actions: actions)
    case .circles:
      myCirclesListView(actions: actions)
    }
  }

  // MARK: - Feed List

  @ViewBuilder
  private func feedListView(model: CircleFeedModel, actions: CircleFeedActions) -> some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        if !explainerDismissed || circles.isEmpty {
          circlesExplainerCard
            .padding(.horizontal, Space.screenMargin)
            .padding(.vertical, Space.sm)
        }

        storyStrip

        if !circles.isEmpty {
          yourCirclesStrip
          CatbirdHairline()
        }

        actions.errorBanner(for: model)

        if model.items.isEmpty && !model.isLoading {
          emptyStateView(actions: actions)
            .padding(.top, Space.xs)
        } else {
          CircleFeedItemsList(model: model, path: $path)
        }
      }
    }
    .refreshable {
      async let feedLoad: Void = actions.reload()
      async let listLoad: Void = loadCircles()
      async let storyLoad: Void? = storyRow?.load()
      _ = await (feedLoad, listLoad, storyLoad)
    }
  }

  private var postableStoryCircles: [CircleSummary] {
    storyRow?.isSupported == true ? ownedCircles.filter(\.isEncrypted) : []
  }

  @ViewBuilder
  private var storyStrip: some View {
    if let storyRow, !storyRow.rings.isEmpty || !postableStoryCircles.isEmpty {
      CircleStoryRow(
        rings: storyRow.rings,
        postable: postableStoryCircles,
        onOpen: { storyViewer = CircleStoryViewerRequest(opening: $0, in: storyRow.rings) },
        onNew: { storyEditor = CircleStoryEditorRequest(circle: $0) }
      )
    }
  }

  @ViewBuilder
  private var circlesExplainerCard: some View {
    CatbirdNotice(
      tone: .info,
      title: Text("Private feed for close friends"),
      message: Text(
        "Posts shared in a Circle are visible only to members you invite — separate from public Lists and encrypted group chats."
      ),
      actionTitle: circles.isEmpty ? nil : Text("Got It"),
      action: circles.isEmpty ? nil : { explainerDismissed = true }
    )
  }

  @ViewBuilder
  private var yourCirclesStrip: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack {
        Text("Your Circles")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.secondary))
        Spacer()
        Button("Manage All") {
          selectedMode = .circles
        }
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(catbirdTheme.accentText)
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .padding(.horizontal, Space.screenMargin)

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(circles, id: \.uri) { circle in
            CatbirdChip(
              title: Text(verbatim: circle.name),
              systemImage: circle.isEncrypted ? "lock.fill" : "person.2.fill",
              isSelected: false,
              size: .md
            ) {
              path.append(NavigationDestination.circleDetail(circle))
            }
            .accessibilityHint("Opens \(circle.name) feed and settings")
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.bottom, Space.sm)
      }
    }
  }

  // MARK: - My Circles Directory

  @ViewBuilder
  private func myCirclesListView(actions: CircleFeedActions) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Space.md) {
        if let circlesErrorMessage {
          CatbirdNotice(
            tone: .warning,
            message: Text(circlesErrorMessage),
            actionTitle: Text("Retry"),
            action: {
              Task { await loadCircles() }
            }
          )
        }

        if isLoadingCircles && circles.isEmpty {
          HStack(spacing: Space.sm) {
            ProgressView()
            Text("Loading your Circles…")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(catbirdTheme.text(.secondary))
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, Space.x3l)
        } else if circles.isEmpty {
          circlesExplainerCard
          CatbirdEmptyState(
            "No Circles Yet",
            message: "Create a private Circle for close friends, family, or small groups."
          ) {
            if !appState.isCatbirdAccountRestricted {
              Button("Create a Circle") {
                showingCreateCircleSheet = true
              }
              .buttonStyle(.catbird(.primary, size: .md))
            }
          }
        } else {
          if !ownedCircles.isEmpty {
            VStack(alignment: .leading, spacing: Space.sm) {
              CatbirdSectionHeader("Owned by You")
              ForEach(ownedCircles, id: \.uri) { circle in
                circleDirectoryRow(circle: circle, isOwner: true)
              }
            }
          }

          if !joinedCircles.isEmpty {
            VStack(alignment: .leading, spacing: Space.sm) {
              CatbirdSectionHeader("Joined")
              ForEach(joinedCircles, id: \.uri) { circle in
                circleDirectoryRow(circle: circle, isOwner: false)
              }
            }
          }
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
    }
    .refreshable {
      await loadCircles()
      await actions.reload()
    }
  }

  @ViewBuilder
  private func circleDirectoryRow(circle: CircleSummary, isOwner: Bool) -> some View {
    Button {
      path.append(NavigationDestination.circleDetail(circle))
    } label: {
      HStack(spacing: Space.md) {
        ZStack {
          Circle()
            .fill(catbirdTheme.surface(.elevated))
            .frame(width: AvatarSize.md, height: AvatarSize.md)
          Image(systemName: circle.isEncrypted ? "lock.fill" : "person.2.fill")
            .foregroundStyle(
              circle.isEncrypted
                ? catbirdTheme.semantic(.encryptionShield)
                : catbirdTheme.accentChrome
            )
            .accessibilityHidden(true)
        }

        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(spacing: Space.xs) {
            Text(verbatim: circle.name)
              .appFont(AppTextRole.headline)
              .foregroundStyle(catbirdTheme.text(.primary))
              .lineLimit(1)

            if circle.isEncrypted {
              CatbirdBadge("Encrypted", systemImage: "lock.fill", tone: .success)
            }
            if circle.muted == true {
              CatbirdBadge("Muted", systemImage: "speaker.slash", tone: .neutral)
            }
          }

          if isOwner, appState.circleAttention[circle.uri] != nil {
            CatbirdBadge("Check members", systemImage: "exclamationmark.triangle.fill", tone: .warning)
          }

          Text(circleRowSubtitle(for: circle, isOwner: isOwner))
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .lineLimit(1)
        }

        Spacer(minLength: Space.sm)

        Image(systemName: "chevron.right")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .accessibilityHidden(true)
      }
      .padding(Space.md)
      .frame(minHeight: ControlHeight.minHitTarget)
      .catbirdCard(.panel)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHint("Opens \(circle.name) feed and settings")
  }

  private func circleRowSubtitle(for circle: CircleSummary, isOwner: Bool) -> String {
    var parts: [String] = []
    if isOwner {
      parts.append(String(localized: "Owned by you", comment: "Subtitle indicating the current user owns a Circle."))
    } else if let handle = circleOwnerHandles[circle.owner.didString()] {
      parts.append(String(localized: "By @\(handle)", comment: "Subtitle showing the Circle owner's handle."))
    }
    if let count = circle.memberCount {
      parts.append(
        count == 1
          ? String(localized: "1 member", comment: "Singular member count for a Circle.")
          : String(localized: "\(count) members", comment: "Plural member count for a Circle.")
      )
    }
    return parts.isEmpty
      ? String(localized: "Private Circle", comment: "Fallback subtitle for a Circle row.")
      : parts.joined(separator: " · ")
  }

  // MARK: - Circle Directory Loading

  @MainActor
  private func loadCircles() async {
    let currentDID = appState.userDID
    guard !currentDID.isEmpty else { return }
    isLoadingCircles = true
    circlesErrorMessage = nil
    defer { isLoadingCircles = false }

    do {
      var collected: [CircleSummary] = []
      var cursor: String?
      var pageCount = 0
      repeat {
        let page = try await appState.circleService.listCircles(cursor: cursor)
        guard appState.userDID == currentDID else { return }
        collected.append(contentsOf: page.circles)
        cursor = page.cursor
        pageCount += 1
      } while cursor != nil && !cursor!.isEmpty && pageCount < 10

      var seen = Set<String>()
      circles = collected.filter { seen.insert($0.uri.uriString()).inserted }
      await resolveOwnerHandles(for: circles, expectedDID: currentDID)
    } catch {
      guard appState.userDID == currentDID else { return }
      if (error as? CircleError) == .accountRestricted {
        appState.isCatbirdAccountRestricted = true
      }
      Logger(subsystem: "blue.catbird", category: "CirclesFeed")
        .error("Failed to list Circles: \(error.localizedDescription, privacy: .public)")
      circlesErrorMessage =
        (error as? CircleError)?.userFacingMessage(
          action: String(localized: "load your Circles", comment: "Action phrase when listing Circles fails")
        )
        ?? UserFacingError.message(
          for: error,
          action: String(localized: "load your Circles", comment: "Action phrase when listing Circles fails")
        )
    }
  }

  @MainActor
  private func resolveOwnerHandles(for list: [CircleSummary], expectedDID: String) async {
    let resolver = appState.circleOwnerHandleResolver
    for circle in list {
      let didKey = circle.owner.didString()
      guard didKey != expectedDID, circleOwnerHandles[didKey] == nil else { continue }
      if let handle = await resolver(circle.owner) {
        guard appState.userDID == expectedDID else { return }
        circleOwnerHandles[didKey] = handle
      }
    }
  }

  private func handleCircleCreated(_ created: CircleSummary) {
    if !circles.contains(where: { $0.uri == created.uri }) {
      circles.insert(created, at: 0)
    }
    path.append(NavigationDestination.circleDetail(created))
    feedReloadTrigger += 1
    Task {
      await loadCircles()
    }
  }
}

// MARK: - Empty State

extension CirclesFeedView {
  @ViewBuilder
  fileprivate func emptyStateView(actions: CircleFeedActions) -> some View {
    CatbirdEmptyState(
      "Nothing Shared Yet",
      message: circles.isEmpty
        ? "Create a private Circle for close friends, then share posts only members can see."
        : "Posts shared to your private Circles will show up here.",
      mood: .neutral
    ) {
      if !appState.isCatbirdAccountRestricted {
        if circles.isEmpty {
          Button("Create a Circle") {
            showingCreateCircleSheet = true
          }
          .buttonStyle(.catbird(.primary, size: .md))
        } else {
          CircleComposeControl(circles: circles) { circles.newPostTitle }
            .buttonStyle(.catbird(.primary, size: .md))
        }
      }
      Button("Refresh") {
        Task {
          await actions.reload()
          await loadCircles()
        }
      }
      .buttonStyle(.catbird(.tonal, size: .md))
    }
  }
}
