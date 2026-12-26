//
//  CircleDetailView.swift
//  Catbird
//

import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

/// View displaying the feed and details for a single specific Circle Space.
struct CircleDetailView: View {
  let circle: CircleSummary
  @Environment(AppState.self) private var appState
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @Binding var path: CatbirdNavigationPath
  @State private var model: CircleFeedModel?
  @State private var ownerHandle: String?
  @State private var errorMessage: String?
  @State private var showingManagementSheet = false
  @State private var isPreparingEncryptedGroup = false
  @State private var encryptedGroupPrefill: EncryptedGroupPrefill?
  @State private var pendingOverflowPrefill: EncryptedGroupPrefill?
  @State private var accessRecovery = CircleAccessRecoveryHelper()
  @State private var storyRow: CircleStoryRowModel?
  @State private var storyViewer: CircleStoryViewerRequest?
  @State private var storyEditor: CircleStoryEditorRequest?
  private var authCoordinator: CircleAppViewAuthCoordinator { .shared }

  init(circle: CircleSummary, path: Binding<CatbirdNavigationPath>) {
    self.circle = circle
    self._path = path
  }

  var body: some View {
    Group {
      if let model, model.accountDID == appState.userDID && !model.isInvalidated {
        switch model.accessState {
        case .active:
          feedContent(model: model)
        case .expired:
          accessExpiredView(model: model)
        case .removed:
          accessRemovedView
        case .unsupported:
          unsupportedView
        case .needsAuthorization:
          needsAuthorizationView(model: model)
        }
      } else {
        ProgressView("Loading \(circle.name)…")
      }
    }
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .navigationTitle(circle.name)
    .modifier(CircleDetailInlineTitleModifier())
    .toolbar {
      if let model, model.accountDID == appState.userDID && !model.isInvalidated,
        model.accessState == .active
      {
        ToolbarItem(placement: .primaryAction) {
          Button {
            sceneContext.presentPostComposer(destination: .circle(circle))
          } label: {
            Image(systemName: "square.and.pencil")
          }
          .accessibilityLabel("New Post in \(circle.name)")
          .accessibilityHint("Composes a private post for this Circle")
        }

        ToolbarItem(placement: .primaryAction) {
          Menu {
            #if os(iOS)
              if circle.owner.didString() == appState.userDID, circle.isEncrypted,
                storyRow?.isSupported == true
              {
                Button {
                  storyEditor = CircleStoryEditorRequest(circle: circle)
                } label: {
                  Label("New Story", systemImage: "plus.circle")
                }
              }
            #endif
            if circle.owner.didString() == appState.userDID {
              Button {
                Task { await prepareEncryptedGroupFromCircle() }
              } label: {
                Label("Start Encrypted Group", systemImage: "lock.shield.fill")
              }
              .disabled(isPreparingEncryptedGroup)
            }

            Button {
              showingManagementSheet = true
            } label: {
              Label("Circle Settings & Members", systemImage: "gearshape")
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }
          .accessibilityLabel("Circle actions and settings")
          .accessibilityHint("Start an encrypted group or open Circle settings and member controls")
        }
      }
    }
    .sheet(isPresented: $showingManagementSheet) {
      CircleManagementView(circle: circle)
        .environment(sceneContext)
    }
    .sheet(item: $encryptedGroupPrefill) { prefill in
      NewConversationView(initialGroupPrefill: prefill)
        .platformAgeProtected(.groupMessaging)
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
    }
    .alert(
      "Group Member Limit",
      isPresented: Binding(
        get: { pendingOverflowPrefill != nil },
        set: { if !$0 { pendingOverflowPrefill = nil } }
      )
    ) {
      Button("Cancel", role: .cancel) { pendingOverflowPrefill = nil }
      Button("Continue with 99 Members") {
        if let prefill = pendingOverflowPrefill {
          pendingOverflowPrefill = nil
          encryptedGroupPrefill = prefill
        }
      }
    } message: {
      if let overflow = pendingOverflowPrefill?.truncatedCount {
        Text(
          "Encrypted groups support up to 99 other members. The first 99 members from \(circle.name) will be selected (\(overflow) omitted).",
          comment: "Alert when starting an encrypted group from a Circle with more than 99 members"
        )
      }
    }
    .circleStoryScreens(viewer: $storyViewer, editor: $storyEditor)
    .task(id: appState.userDID) {
      let row = CircleStoryRowModel(service: appState.circleStoryService)
      storyRow = row
      await row.load()
    }
    .task(id: appState.userDID) {
      let currentDID = appState.userDID
      guard !currentDID.isEmpty else {
        model = nil
        ownerHandle = nil
        errorMessage = nil
        return
      }

      if model?.accountDID != currentDID || model?.isInvalidated == true {
        model = nil
        ownerHandle = nil
        errorMessage = nil
      }

      guard model == nil else { return }

      let newModel = CircleFeedModel(
        service: appState.circleService,
        space: circle.uri,
        accountDID: currentDID,
        activeDIDProvider: { AppStateManager.shared.lifecycle.userDID },
        openerProvider: { [weak appState] in appState?.circlePostOpener() },
        ownerHandleResolver: appState.circleOwnerHandleResolver
      )
      self.model = newModel
      await loadCircleFeed(model: newModel)
    }
    .task(id: "\(appState.userDID):\(circle.owner.didString())") {
      await resolveOwnerHandle()
    }
  }

  // MARK: - Feed Content

  @ViewBuilder
  private func feedContent(model: CircleFeedModel) -> some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        headerView
          .padding()

        Divider()

        if let error = model.error {
          errorBanner(error: error, model: model)
        } else if let errorMessage {
          errorBanner(message: errorMessage, model: model)
        }

        if model.items.isEmpty && !model.isLoading {
          emptyStateView
            .padding(.top, 40)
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

            Divider()
          }

          if model.isLoading && !model.items.isEmpty {
            ProgressView()
              .padding()
          }
        }
      }
    }
    .refreshable {
      await loadCircleFeed(model: model)
      await storyRow?.load()
    }
  }

  @MainActor
  private func loadCircleFeed(model: CircleFeedModel) async {
    errorMessage = nil
    do {
      try await model.load()
    } catch {
      guard model.accountDID == appState.userDID && !model.isInvalidated else { return }
      let typed = error as? CircleError
      if model.accessState == .needsAuthorization || model.accessState == .expired {
        if typed == .authRequired || typed == .notAuthorized || typed == .accessExpired,
          !model.accountDID.isEmpty,
          !authCoordinator.needsAuthorization(for: model.accountDID)
        {
          self.errorMessage = CircleManagementCopy.feedConsentNotAccepted
        } else {
          self.errorMessage = nil
        }
      } else {
        Logger(subsystem: "blue.catbird", category: "CircleDetail")
          .error("Failed to load Circle feed: \(error.localizedDescription, privacy: .public)")
        self.errorMessage =
          typed?.userFacingMessage(
            action: String(localized: "load this Circle", comment: "Action phrase when loading a Circle feed fails")
          )
          ?? UserFacingError.message(
            for: error,
            action: String(localized: "load this Circle", comment: "Action phrase when loading a Circle feed fails")
          )
      }
    }
  }

  // MARK: - Header

  private var resolvedOwnerHandle: String? {
    if let ownerHandle, !ownerHandle.isEmpty {
      return ownerHandle
    }
    if let modelHandle = model?.ownerHandle(for: circle), !modelHandle.isEmpty {
      return modelHandle
    }
    if circle.owner.didString() == appState.userDID,
      let handle = appState.currentUserProfile?.handle.description, !handle.isEmpty
    {
      return handle
    }
    return nil
  }

  private var ownerSubtitleText: String {
    let isOwner = circle.owner.didString() == appState.userDID
    if isOwner {
      if let handle = resolvedOwnerHandle {
        return String(
          localized: "Owned by you (@\(handle))",
          comment: "Circle header subtitle when the signed-in user owns the Circle — %1$@ is their handle."
        )
      }
      return String(
        localized: "Owned by you", comment: "Circle header subtitle when the signed-in user owns the Circle.")
    }
    if let handle = resolvedOwnerHandle {
      return String(
        localized: "Owner: @\(handle)",
        comment: "Circle owner metadata label — %1$@ is the owner's handle, shown after an @."
      )
    }
    return String(
      localized: "Private Circle", comment: "Fallback subtitle while the Circle owner's handle is resolving.")
  }

  @MainActor
  private func resolveOwnerHandle() async {
    if circle.owner.didString() == appState.userDID,
      let handle = appState.currentUserProfile?.handle.description, !handle.isEmpty
    {
      ownerHandle = handle
      return
    }
    if let resolved = await appState.circleOwnerHandleResolver(circle.owner), !resolved.isEmpty {
      ownerHandle = resolved
    }
  }

  private var headerView: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.md) {
        headerIcon

        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(spacing: Space.xs) {
            Text(circle.name)
              .appFont(AppTextRole.title3.weight(.bold))
            if circle.isEncrypted {
              CatbirdBadge("Encrypted", systemImage: "lock.fill", tone: .success)
            }
          }

          Text(ownerSubtitleText)
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
        }

        Spacer()
      }
    }
  }

  /// The story ring while this Circle has a running story.
  @ViewBuilder
  private var headerIcon: some View {
    if let storyRow, let ring = storyRow.ring(for: circle.uri) {
      Button {
        storyViewer = CircleStoryViewerRequest(opening: ring, in: storyRow.rings)
      } label: {
        CircleStoryRingAvatar(ring: ring, size: AvatarSize.lg)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(ring.accessibilityLabel)
      .accessibilityIdentifier("circles.story.headerRing")
    } else {
      Image(systemName: circle.isEncrypted ? "lock.circle.fill" : "person.2.circle.fill")
        .appFont(size: 36)
        .foregroundStyle(
          circle.isEncrypted
            ? catbirdTheme.semantic(.encryptionShield)
            : catbirdTheme.accentChrome
        )
    }
  }

  // MARK: - State Views

  private var emptyStateView: some View {
    CatbirdEmptyState(
      "Nothing Shared Yet",
      message: "Posts shared to this Circle will show up here.",
      mood: .neutral
    ) {
      Button("New Post in \(circle.name)") {
        sceneContext.presentPostComposer(destination: .circle(circle))
      }
      .buttonStyle(.catbird(.primary, size: .md))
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
        Text("Your access to \(circle.name) has expired. Reauthorize to continue.")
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

  private var accessRemovedView: some View {
    ContentUnavailableView {
      Label("Circle Unavailable", systemImage: "person.crop.circle.badge.xmark")
    } description: {
      Text("Your access to \(circle.name) was removed or the Circle was deleted.")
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
    case .failed(let message):
      errorMessage = message
    case .cancelled, .stale:
      break
    }
  }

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
          await loadCircleFeed(model: model)
        }
      }
    )
    .padding(.horizontal, Space.screenMargin)
    .padding(.top, Space.sm)
  }

  @MainActor
  private func prepareEncryptedGroupFromCircle() async {
    guard !isPreparingEncryptedGroup else { return }
    isPreparingEncryptedGroup = true
    defer { isPreparingEncryptedGroup = false }

    do {
      let memberPermissions = try await appState.circleService.listMembers(space: circle.uri)
      let nonSelfDIDs =
        memberPermissions
        .map { $0.did.didString() }
        .filter { $0 != appState.userDID }

      var profileByDID: [String: AppBskyActorDefs.ProfileViewDetailed] = [:]
      if let client = appState.atProtoClient {
        let lookupDIDs = Array(nonSelfDIDs.prefix(MLSGroupSmartSplit.maxGroupParticipants))
        for start in stride(from: 0, to: lookupDIDs.count, by: 25) {
          let chunk = Array(lookupDIDs[start..<min(start + 25, lookupDIDs.count)])
          if let actors = try? chunk.map({ try ATIdentifier(string: $0) }),
            let (code, response) = try? await client.app.bsky.actor.getProfiles(
              input: AppBskyActorGetProfiles.Parameters(actors: actors)
            ),
            (200..<300).contains(code),
            let profiles = response?.profiles
          {
            for profile in profiles {
              profileByDID[profile.did.didString()] = profile
            }
          }
        }
      }

      let participants = nonSelfDIDs.map { did -> MLSParticipantViewModel in
        if let profile = profileByDID[did] {
          return MLSParticipantViewModel(
            id: did,
            handle: profile.handle.description,
            displayName: profile.displayName,
            avatarURL: profile.avatar.flatMap { URL(string: $0.uriString()) }
          )
        }
        return MLSParticipantViewModel(id: did, handle: did, displayName: nil, avatarURL: nil)
      }

      let prefill = EncryptedGroupPrefill(initialTitle: circle.name, participants: participants)
      if prefill.truncatedCount > 0 {
        pendingOverflowPrefill = prefill
      } else {
        encryptedGroupPrefill = prefill
      }
    } catch {
      Logger(subsystem: "blue.catbird", category: "CircleDetail")
        .error("Failed to prepare encrypted group from Circle: \(error.localizedDescription, privacy: .public)")
      errorMessage =
        (error as? CircleError)?.userFacingMessage(
          action: String(
            localized: "prepare an encrypted group",
            comment: "Action phrase when preparing an encrypted group from a Circle fails")
        )
        ?? UserFacingError.message(
          for: error,
          action: String(
            localized: "prepare an encrypted group",
            comment: "Action phrase when preparing an encrypted group from a Circle fails")
        )
    }
  }
}

private struct CircleDetailInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
