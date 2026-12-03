//
//  CircleDetailView.swift
//  Catbird
//

import SwiftUI
import Petrel
import PetrelCatbird

/// View displaying the feed and details for a single specific Circle Space.
struct CircleDetailView: View {
  let circle: CircleSummary
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @Binding var path: NavigationPath
  @State private var model: CircleFeedModel?
  @State private var errorMessage: String?
  @State private var showingManagementSheet = false
  @State private var isPreparingEncryptedGroup = false
  @State private var encryptedGroupPrefill: EncryptedGroupPrefill?
  @State private var pendingOverflowPrefill: EncryptedGroupPrefill?
  private var authCoordinator: CircleAppViewAuthCoordinator { .shared }

  init(circle: CircleSummary, path: Binding<NavigationPath>) {
    self.circle = circle
    self._path = path
  }

  var body: some View {
    Group {
      if let model {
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
        ProgressView("Loading \(circle.name)...")
      }
    }
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .navigationTitle(circle.name)
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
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
    .task {
      if model == nil {
        let currentDID = appState.userDID
        let newModel = CircleFeedModel(
          service: appState.circleService,
          space: circle.uri,
          accountDID: currentDID,
          activeDIDProvider: { AppStateManager.shared.lifecycle.userDID },
          openerProvider: { [weak appState] in appState?.circlePostOpener() },
          ownerHandleResolver: appState.circleOwnerHandleResolver
        )
        self.model = newModel
        do {
          try await newModel.load()
        } catch {
          let typed = error as? CircleError
          if newModel.accessState == .needsAuthorization {
            if (typed == .authRequired || typed == .notAuthorized),
               !currentDID.isEmpty,
               !authCoordinator.needsAuthorization(for: currentDID) {
              self.errorMessage = CircleManagementCopy.feedConsentNotAccepted
            } else {
              self.errorMessage = nil
            }
          } else {
            self.errorMessage = error.localizedDescription
          }
        }
      }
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
        }

        if model.items.isEmpty && !model.isLoading {
          emptyStateView
            .padding(.top, 40)
        } else {
          ForEach(Array(model.items.enumerated()), id: \.element.post.postURI) { index, item in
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
      try? await model.load()
    }
  }

  // MARK: - Header

  private var headerView: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        Image(systemName: "person.2.circle.fill")
          .appFont(size: 36)
          .foregroundStyle(Color.accentColor)

        VStack(alignment: .leading, spacing: 2) {
          Text(circle.name)
            .appFont(AppTextRole.title3).fontWeight(.bold)

          Text("Owner: @\(circle.owner.didString())", comment: "Circle owner metadata label — %1$@ is the owner's DID, shown after an @.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
        }

        Spacer()
      }
    }
  }

  // MARK: - State Views

  private var emptyStateView: some View {
    ContentUnavailableView {
      Label("No Posts Yet", systemImage: "bubble.left.and.bubble.right")
    } description: {
      Text("Posts shared to this Circle will appear here.")
    }
  }

  @ViewBuilder
  private func accessExpiredView(model: CircleFeedModel) -> some View {
    ContentUnavailableView {
      Label("Access Expired", systemImage: "lock.badge.clock")
    } description: {
      Text("Your access to \(circle.name) has expired. Reauthorize to continue.")
    } actions: {
      Button("Reauthorize") {
        Task {
          try? await model.load()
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
          let currentDID = appState.userDID
          guard !currentDID.isEmpty, let did = try? DID(didString: currentDID) else { return }
          if authCoordinator.needsAuthorization(for: currentDID) {
            await authCoordinator.authorize(did: did, using: webAuthenticationSession)
          }
          guard !authCoordinator.needsAuthorization(for: currentDID) else { return }
          do {
            try await model.load()
            if model.accessState == .active {
              errorMessage = nil
            }
          } catch {
            let typed = error as? CircleError
            if (typed == .authRequired || typed == .notAuthorized),
               !authCoordinator.needsAuthorization(for: currentDID) {
              errorMessage = CircleManagementCopy.feedConsentNotAccepted
            } else {
              errorMessage = error.localizedDescription
            }
          }
        }
      }
      .buttonStyle(.catbird(.primary, size: .md))
      .disabled(authCoordinator.state == .authorizing)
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
    CatbirdNotice(
      tone: .warning,
      message: Text(error.localizedDescription),
      actionTitle: Text("Retry"),
      action: {
        Task {
          try? await model.load()
        }
      }
    )
    .padding(.horizontal)
    .padding(.top, 8)
  }

  @MainActor
  private func prepareEncryptedGroupFromCircle() async {
    guard !isPreparingEncryptedGroup else { return }
    isPreparingEncryptedGroup = true
    defer { isPreparingEncryptedGroup = false }

    do {
      let memberPermissions = try await appState.circleService.listMembers(space: circle.uri)
      let nonSelfDIDs = memberPermissions
        .map { $0.did.didString() }
        .filter { $0 != appState.userDID }

      var profileByDID: [String: AppBskyActorDefs.ProfileViewDetailed] = [:]
      if let client = appState.atProtoClient {
        let lookupDIDs = Array(nonSelfDIDs.prefix(MLSGroupSmartSplit.maxGroupParticipants))
        for start in stride(from: 0, to: lookupDIDs.count, by: 25) {
          let chunk = Array(lookupDIDs[start ..< min(start + 25, lookupDIDs.count)])
          if let actors = try? chunk.map({ try ATIdentifier(string: $0) }),
             let (code, response) = try? await client.app.bsky.actor.getProfiles(
               input: AppBskyActorGetProfiles.Parameters(actors: actors)
             ),
             (200 ..< 300).contains(code),
             let profiles = response?.profiles {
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
      errorMessage = error.localizedDescription
    }
  }
}
