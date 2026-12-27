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
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Binding var path: CatbirdNavigationPath
  @State private var ownerHandle: String?
  @State private var showingManagementSheet = false
  @State private var isPreparingEncryptedGroup = false
  @State private var encryptedGroupPrefill: EncryptedGroupPrefill?
  @State private var pendingOverflowPrefill: EncryptedGroupPrefill?
  @State private var storyRow: CircleStoryRowModel?
  @State private var storyViewer: CircleStoryViewerRequest?
  @State private var storyEditor: CircleStoryEditorRequest?

  init(circle: CircleSummary, path: Binding<CatbirdNavigationPath>) {
    self.circle = circle
    self._path = path
  }

  var body: some View {
    CircleFeedContainerView(
      space: circle.uri,
      configuration: .singleCircle(name: circle.name),
      composeCircles: { _ in [circle] },
      onReset: {
        ownerHandle = nil
        storyRow = nil
        encryptedGroupPrefill = nil
        pendingOverflowPrefill = nil
      },
      onActiveReady: { _ in
        let row = CircleStoryRowModel(service: appState.circleStoryService)
        storyRow = row
        await row.load()
      },
      content: { model, actions in
        feedContent(model: model, actions: actions)
      },
      toolbar: { _, actions in
        if let actions {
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
                  Task { await prepareEncryptedGroupFromCircle(setError: actions.setErrorMessage) }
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
    )
    .navigationTitle(circle.name)
    .platformInlineNavigationTitle()
    .sheet(isPresented: $showingManagementSheet) {
      CircleManagementView(circle: circle)
        .environment(sceneContext)
    }
    .circleEncryptedGroupSheet(
      circleName: circle.name,
      prefill: $encryptedGroupPrefill,
      pendingOverflow: $pendingOverflowPrefill
    )
    .circleStoryScreens(viewer: $storyViewer, editor: $storyEditor)
    .task(id: "\(appState.userDID):\(circle.owner.didString())") {
      guard !appState.userDID.isEmpty else {
        ownerHandle = nil
        return
      }
      if let resolved = await CircleOwnerSubtitleHelper.resolveOwnerHandle(for: circle, appState: appState) {
        ownerHandle = resolved
      }
    }
  }

  // MARK: - Feed Content

  @ViewBuilder
  private func feedContent(model: CircleFeedModel, actions: CircleFeedActions) -> some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        headerView(model: model)
          .padding()

        CatbirdHairline()

        actions.errorBanner(for: model)

        if model.items.isEmpty && !model.isLoading {
          emptyStateView
            .padding(.top, Space.x4l)
        } else {
          CircleFeedItemsList(model: model, path: $path)
        }
      }
    }
    .refreshable {
      async let feedLoad: Void = actions.reload()
      async let storyLoad: Void? = storyRow?.load()
      _ = await (feedLoad, storyLoad)
    }
  }

  // MARK: - Header

  private func headerView(model: CircleFeedModel) -> some View {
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

          Text(
            CircleOwnerSubtitleHelper.subtitle(
              for: circle,
              appState: appState,
              ownerHandle: ownerHandle,
              modelHandle: model.ownerHandle(for: circle)
            )
          )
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

  // MARK: - Empty State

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

  // MARK: - Encrypted Group

  @MainActor
  private func prepareEncryptedGroupFromCircle(setError: @MainActor (String?) -> Void) async {
    guard !isPreparingEncryptedGroup else { return }
    isPreparingEncryptedGroup = true
    defer { isPreparingEncryptedGroup = false }

    do {
      let memberPermissions = try await appState.circleService.listMembers(space: circle.uri)
      let nonSelfDIDs =
        memberPermissions
        .map { $0.did.didString() }
        .filter { $0 != appState.userDID }
      let lookupDIDs = Array(nonSelfDIDs.prefix(MLSGroupSmartSplit.maxGroupParticipants))
      let profileByDID = await CircleMemberProfileHydrator.fetchProfiles(
        for: lookupDIDs,
        client: appState.atProtoClient
      )
      let prefill = CircleMemberProfileHydrator.makePrefill(
        circleName: circle.name,
        memberDIDs: nonSelfDIDs,
        excluding: appState.userDID,
        profiles: profileByDID
      )
      if prefill.truncatedCount > 0 {
        pendingOverflowPrefill = prefill
      } else {
        encryptedGroupPrefill = prefill
      }
    } catch {
      Logger(subsystem: "blue.catbird", category: "CircleDetail")
        .error("Failed to prepare encrypted group from Circle: \(error.localizedDescription, privacy: .public)")
      let action = String(
        localized: "prepare an encrypted group",
        comment: "Action phrase when preparing an encrypted group from a Circle fails"
      )
      setError(
        (error as? CircleError)?.userFacingMessage(action: action)
          ?? UserFacingError.message(for: error, action: action)
      )
    }
  }
}
