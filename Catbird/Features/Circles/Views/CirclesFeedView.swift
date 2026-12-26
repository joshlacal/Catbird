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
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Binding var path: CatbirdNavigationPath
  @State private var model: CircleFeedModel?
  @State private var circles: [CircleSummary] = []
  @State private var isLoadingCircles = false
  @State private var circlesErrorMessage: String?
  @State private var circleOwnerHandles: [String: String] = [:]
  @State private var selectedMode: ViewMode = .feed
  @State private var errorMessage: String?
  @State private var showingCreateCircleSheet = false
  @State private var accessRecovery = CircleAccessRecoveryHelper()
  @State private var storyRow: CircleStoryRowModel?
  @State private var storyViewer: CircleStoryViewerRequest?
  @State private var storyEditor: CircleStoryEditorRequest?
  @AppStorage("circles.explainerDismissed") private var explainerDismissed = false
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  private var authCoordinator: CircleAppViewAuthCoordinator { .shared }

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
    Group {
      if let model, model.accountDID == appState.userDID && !model.isInvalidated {
        switch model.accessState {
        case .active:
          activeCirclesContent(model: model)
        case .expired:
          accessExpiredView(model: model)
        case .removed:
          accessRemovedView(model: model)
        case .unsupported:
          unsupportedView
        case .needsAuthorization:
          needsAuthorizationView(model: model)
        }
      } else {
        ProgressView("Loading Circles…")
      }
    }
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .navigationTitle("Circles")
    .modifier(CirclesInlineTitleModifier())
    .toolbar {
      if model?.accessState == .active {
        if !circles.isEmpty {
          ToolbarItem(placement: .primaryAction) {
            composeToolbarButton
          }
        }
        ToolbarItem(placement: .primaryAction) {
          Button {
            showingCreateCircleSheet = true
          } label: {
            Image(systemName: "plus")
          }
          .accessibilityLabel("Create Circle")
          .accessibilityHint("Opens sheet to create a new named Circle")
        }
      }
    }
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
    .task(id: appState.userDID) {
      storyRow = CircleStoryRowModel(service: appState.circleStoryService)
      if model?.accessState == .active { await storyRow?.load() }
    }
    .task(id: appState.userDID) {
      let currentDID = appState.userDID
      guard !currentDID.isEmpty else { return }

      if model?.accountDID != currentDID || model?.isInvalidated == true {
        model = nil
        circles = []
        circleOwnerHandles = [:]
        circlesErrorMessage = nil
        errorMessage = nil
      }

      guard model == nil else { return }

      let newModel = CircleFeedModel(
        service: appState.circleService,
        accountDID: currentDID,
        activeDIDProvider: { AppStateManager.shared.lifecycle.userDID },
        openerProvider: { [weak appState] in appState?.circlePostOpener() },
        ownerHandleResolver: appState.circleOwnerHandleResolver
      )
      model = newModel
      do {
        try await newModel.load()
      } catch {
        if newModel.accountDID == appState.userDID && !newModel.isInvalidated {
          let typed = error as? CircleError
          if newModel.accessState == .needsAuthorization || newModel.accessState == .expired {
            if typed == .authRequired || typed == .notAuthorized || typed == .accessExpired,
              !authCoordinator.needsAuthorization(for: currentDID)
            {
              errorMessage = CircleManagementCopy.feedConsentNotAccepted
            } else {
              errorMessage = nil
            }
          } else {
            Logger(subsystem: "blue.catbird", category: "CirclesFeed")
              .error("Failed to load Circles feed: \(error.localizedDescription, privacy: .public)")
            errorMessage =
              typed?.userFacingMessage(
                action: String(
                  localized: "load your Circles", comment: "Action phrase when loading the Circles feed fails")
              )
              ?? UserFacingError.message(
                for: error,
                action: String(
                  localized: "load your Circles", comment: "Action phrase when loading the Circles feed fails")
              )
          }
        }
      }
      guard newModel.accountDID == appState.userDID && !newModel.isInvalidated else { return }
      if newModel.accessState == .active {
        await loadCircles()
        await storyRow?.load()
      }
      // Keep browser consent on the Authorize action. Merely restoring a
      // previously selected tab must not start another authorization.
    }
  }

  // MARK: - Active Content

  @ViewBuilder
  private func activeCirclesContent(model: CircleFeedModel) -> some View {
    VStack(spacing: 0) {
      Picker("Circles View", selection: $selectedMode) {
        Text("Feed").tag(ViewMode.feed)
        if circles.isEmpty {
          Text("My Circles").tag(ViewMode.circles)
        } else {
          Text(
            "My Circles (\(circles.count))",
            comment: "Segment label for viewing owned and joined Circles — %1$lld is the total number of Circles."
          )
          .tag(ViewMode.circles)
        }
      }
      .pickerStyle(.segmented)
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)

      switch selectedMode {
      case .feed:
        feedListView(model: model)
      case .circles:
        myCirclesListView(model: model)
      }
    }
  }

  // MARK: - Compose Toolbar Action

  @ViewBuilder
  private var composeToolbarButton: some View {
    if circles.count == 1, let singleCircle = circles.first {
      Button {
        sceneContext.presentPostComposer(destination: .circle(singleCircle))
      } label: {
        Image(systemName: "square.and.pencil")
      }
      .accessibilityLabel("New Circle Post")
      .accessibilityHint("Composes a post for \(singleCircle.name)")
    } else {
      Menu {
        ForEach(circles, id: \.uri) { circle in
          Button {
            sceneContext.presentPostComposer(destination: .circle(circle))
          } label: {
            Label(circle.name, systemImage: circle.isEncrypted ? "lock.fill" : "person.2.fill")
          }
        }
      } label: {
        Image(systemName: "square.and.pencil")
      }
      .accessibilityLabel("New Circle Post")
      .accessibilityHint("Choose a Circle to compose a private post")
    }
  }

  // MARK: - Feed List

  @ViewBuilder
  private func feedListView(model: CircleFeedModel) -> some View {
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

        if let error = model.error {
          errorBanner(error: error, model: model)
        } else if let errorMessage {
          errorBanner(message: errorMessage, model: model)
        }

        if model.items.isEmpty && !model.isLoading {
          emptyStateView(model: model)
            .padding(.top, Space.x4l)
        } else {
          // A post variant this build cannot read has no URI; key it by position.
          ForEach(Array(model.items.enumerated()), id: \.element.post.feedRowKey) { index, item in
            let opened = item.post.postURI.flatMap { model.opened[$0] }
            CircleFeedItemRow(
              item: item,
              opened: opened,
              ownerHandle: model.ownerHandle(for: item.circle),
              path: $path,
              appState: appState
            )
            .id(CircleFeedItemRow.identity(item: item, opened: opened))
            .onAppear {
              if index >= model.items.count - 3 {
                Task {
                  try? await model.loadMore()
                }
              }
            }

            CatbirdHairline()
          }

          if model.isLoading && !model.items.isEmpty {
            ProgressView()
              .padding(Space.lg)
          }
        }
      }
    }
    .refreshable {
      errorMessage = nil
      async let feedLoad: Void = { _ = try? await model.load() }()
      async let listLoad: Void = loadCircles()
      async let storyLoad: Void? = storyRow?.load()
      _ = await (feedLoad, listLoad, storyLoad)
    }
  }

  private var postableStoryCircles: [CircleSummary] {
    #if os(iOS)
      storyRow?.isSupported == true ? ownedCircles.filter(\.isEncrypted) : []
    #else
      []
    #endif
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
  private func myCirclesListView(model: CircleFeedModel) -> some View {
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
            Button("Create a Circle") {
              showingCreateCircleSheet = true
            }
            .buttonStyle(.catbird(.primary, size: .md))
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
      .padding(Space.screenMargin)
    }
    .refreshable {
      await loadCircles()
      try? await model.load()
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
      var cursor: String? = nil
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
    Task {
      await loadCircles()
      try? await model?.load()
    }
  }

  // MARK: - State Views

  @ViewBuilder
  private func emptyStateView(model: CircleFeedModel) -> some View {
    CatbirdEmptyState(
      "Nothing Shared Yet",
      message: circles.isEmpty
        ? "Create a private Circle for close friends, then share posts only members can see."
        : "Posts shared to your private Circles will show up here.",
      mood: .neutral
    ) {
      if circles.isEmpty {
        Button("Create a Circle") {
          showingCreateCircleSheet = true
        }
        .buttonStyle(.catbird(.primary, size: .md))
      } else if circles.count == 1, let singleCircle = circles.first {
        Button("New Post in \(singleCircle.name)") {
          sceneContext.presentPostComposer(destination: .circle(singleCircle))
        }
        .buttonStyle(.catbird(.primary, size: .md))
      } else {
        Menu {
          ForEach(circles, id: \.uri) { circle in
            Button {
              sceneContext.presentPostComposer(destination: .circle(circle))
            } label: {
              Label(circle.name, systemImage: circle.isEncrypted ? "lock.fill" : "person.2.fill")
            }
          }
        } label: {
          Text("New Circle Post")
        }
        .buttonStyle(.catbird(.primary, size: .md))
      }
      Button("Refresh") {
        Task {
          errorMessage = nil
          try? await model.load()
          await loadCircles()
        }
      }
      .buttonStyle(.catbird(.tonal, size: .md))
    }
  }

  @ViewBuilder
  private func accessExpiredView(model: CircleFeedModel) -> some View {
    ContentUnavailableView {
      Label("Access Expired", systemImage: "lock.badge.clock")
    } description: {
      if let errorMessage {
        Text(errorMessage)
      } else if case .failed(let message) = authCoordinator.state {
        Text(message)
      } else {
        Text("Your session or access token for this Circle has expired. Reauthorize to continue.")
      }
    } actions: {
      Button("Reauthorize") {
        Task {
          errorMessage = nil
          await recoverAccess(model: model)
        }
      }
      .buttonStyle(.catbird(.primary, size: .md))
    }
  }

  @ViewBuilder
  private func accessRemovedView(model: CircleFeedModel) -> some View {
    ContentUnavailableView {
      Label("Circle Unavailable", systemImage: "person.crop.circle.badge.xmark")
    } description: {
      Text("Your access to this Circle was removed or the Circle is no longer available.")
    }
  }

  @MainActor
  private func recoverAccess(model: CircleFeedModel) async {
    let outcome = await accessRecovery.recover(
      model: model,
      appState: appState,
      appStateManager: appStateManager,
      webAuthenticationSession: webAuthenticationSession
    )
    switch outcome {
    case .recovered:
      errorMessage = nil
      await loadCircles()
      await storyRow?.load()
    case .failed(let message):
      errorMessage = message
    case .cancelled, .stale:
      break
    }
  }

  /// The AppView refused the read for want of its own OAuth grant. This is a
  /// second, separate consent from gateway sign-in, and it is recoverable —
  /// never treated as a deleted Circle.
  @ViewBuilder
  private func needsAuthorizationView(model: CircleFeedModel) -> some View {
    ContentUnavailableView {
      Label("Authorize Circles", systemImage: "lock.shield")
    } description: {
      if let errorMessage {
        Text(errorMessage)
      } else if case .failed(let message) = authCoordinator.state {
        Text(message)
      } else {
        Text(
          "Catbird needs your permission to read your Circles. This approval is separate from signing in."
        )
      }
    } actions: {
      Button("Authorize") {
        Task {
          errorMessage = nil
          await recoverAccess(model: model)
        }
      }
      .buttonStyle(.catbird(.primary, size: .md))
      .accessibilityIdentifier("circles.authorizeAppView")
    }
  }

  private var unsupportedView: some View {
    ContentUnavailableView {
      Label("Circles Unsupported", systemImage: "exclamationmark.triangle")
    } description: {
      Text("This server does not support Spaces protocol for private Circles.")
    }
  }

  @ViewBuilder
  private func errorBanner(error: CircleError, model: CircleFeedModel) -> some View {
    errorBanner(message: error.userFacingMessage(), model: model)
  }

  @ViewBuilder
  private func errorBanner(message: String, model: CircleFeedModel) -> some View {
    CatbirdNotice(
      tone: .warning,
      message: Text(message),
      actionTitle: Text("Retry"),
      action: {
        Task {
          errorMessage = nil
          try? await model.load()
        }
      }
    )
    .padding(.horizontal, Space.screenMargin)
    .padding(.top, Space.sm)
  }
}

private struct CirclesInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
