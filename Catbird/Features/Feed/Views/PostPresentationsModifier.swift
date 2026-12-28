//
//  PostPresentationsModifier.swift
//  Catbird
//
//  The sheets, alerts and Copilot flow a post's options menu requests.
//

import Petrel
import SwiftUI

// MARK: - Post Presentations

/// Presents what a post's options menu and Copilot request through `PostState`: the report,
/// add-to-list, thread summary, interaction settings, labels and Copilot sheets, and the delete,
/// block, mute user and mute thread confirmations. It also carries out Copilot's confirmed
/// actions and hands Copilot's dedicated proposals (report, delete, add to list, compose) to
/// those presentations once its sheet closes.
///
/// `PostView` applies it to itself. A host that draws posts without `PostView` applies it
/// once with the `PostState`, `PostContextMenuViewModel` and `PostViewModel` of the post whose
/// menu is open. The environment must provide `AppState` and, for Copilot's compose
/// proposals, `SceneNavigationContext`.
struct PostPresentationsModifier: ViewModifier {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.moderationListFilterExemptDID) private var copilotListFilterExemptDID
  @Bindable var postState: PostState
  let contextMenuViewModel: PostContextMenuViewModel
  let viewModel: PostViewModel
  let visibilityContext: PostVisibilityContext
  @State private var isShowingBlockSheet = false
  @State private var blockAffectedConvoCount = 0

  func body(content: Content) -> some View {
    // The sheet is built when it opens, and what `body` doesn’t read itself would be out of date there.
    let affectedConvoCount = blockAffectedConvoCount
    content
      .task(id: postState.showBlockConfirmation) {
        guard postState.showBlockConfirmation else {
          isShowingBlockSheet = false
          return
        }
        let targetDID = postState.currentPostBox.value.author.did.didString()
        if let coord = appState.mlsBlockCoordinator {
          let convos = await coord.affectedConversations(for: targetDID)
          blockAffectedConvoCount = convos.count
        } else {
          blockAffectedConvoCount = 0
        }
        guard !Task.isCancelled, postState.showBlockConfirmation else { return }
        isShowingBlockSheet = true
      }
      .onChange(of: postState.isShowingCopilot) { wasShowing, isShowing in
        if wasShowing && !isShowing, let proposal = postState.pendingDedicatedProposal {
          postState.pendingDedicatedProposal = nil
          handleDedicatedProposal(proposal)
        }
      }
      .deferredPresentations(when: postState.hasPresentation) { anchor in
        anchor
          .modifier(PostRevisionPresenter(state: postState, viewModel: viewModel, menu: contextMenuViewModel))
          .modifier(PostTranslationPresenter(state: postState, post: postState.currentPost))
          .sheet(item: $postState.loggedOutPreviewTarget) { target in
            LoggedOutPreviewSheet(target: target)
          }
          .sheet(isPresented: $postState.showingReportView) {
            if case .circle(let circle) = visibilityContext {
              CircleReportView(
                post: postState.currentPost,
                circle: circle
              )
            } else if let client = appState.atProtoClient {
              let reportingService = ReportingService(client: client)
              let subject = contextMenuViewModel.createReportSubject()
              let description = contextMenuViewModel.getReportDescription()

              ReportFormView(
                reportingService: reportingService,
                subject: subject,
                contentDescription: description
              )
            }
          }
          .sheet(isPresented: $postState.showingAddToListSheet) {
            AddToListSheet(
              userDID: postState.currentPostBox.value.author.did.didString(),
              userHandle: postState.currentPostBox.value.author.handle.description,
              userDisplayName: postState.currentPostBox.value.author.displayName
            )
          }
          .sheet(isPresented: $postState.showingInteractionSettings) {
            PostInteractionSettingsView(
              post: postState.currentPost,
              rootPostURI: contextMenuViewModel.resolvedRootPostURI ?? postState.currentPostBox.value.uri,
              isRootAuthor: contextMenuViewModel.isRootAuthor
            )
          }
          .sheet(isPresented: $postState.showingLabelsOnPost) {
            if let client = appState.atProtoClient {
              let reportingService = ReportingService(client: client)
              let handle = postState.currentPostBox.value.author.handle.description
              LabelsOnMeView(
                labels: postState.allPostLabels,
                targetDescription: String(
                  localized: "Post by @\(handle)",
                  comment: "Target description when viewing labels on a post — variable is the author's handle"
                ),
                viewerDID: appState.userDID,
                reportingService: reportingService
              )
            }
          }
          .sheet(isPresented: $postState.isShowingCopilot) {
            let activeContext = postState.copilotContextToPresent ?? postState.copilotContext
            CatbirdCopilotSheet(
              context: activeContext,
              imageModerationSource: copilotImageModerationSource,
              onConfirmedAction: { proposal in
                try await handleConfirmedCopilotAction(proposal, context: activeContext)
              },
              onDedicatedAction: { proposal in
                postState.pendingDedicatedProposal = proposal
              }
            )
          }
          .alert("Delete Post", isPresented: $postState.showDeleteConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) {
              Task { await contextMenuViewModel.deletePost(visibilityContext: visibilityContext) }
            }
          } message: {
            Text("Are you sure you want to delete this post? This action cannot be undone.")
          }
          .sheet(isPresented: $isShowingBlockSheet, onDismiss: {
            postState.showBlockConfirmation = false
            blockAffectedConvoCount = 0
          }) {
            BlockAccountView(
              profile: postState.currentPostBox.value.author,
              mlsAffectedConvoCount: affectedConvoCount,
              onConfirmBlock: {
                await contextMenuViewModel.blockUser(showFailureToast: false)
              }
            )
          }
          .alert("Mute User", isPresented: $postState.showMuteUserConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Mute", role: .destructive) {
              let duration = postState.pendingMuteDuration
              Task { await contextMenuViewModel.muteUser(duration: duration) }
            }
          } message: {
            Text(postState.muteUserConfirmationMessage(handle: postState.currentPostBox.value.author.handle.description))
          }
          .sheet(item: $postState.recordInspectorTarget) { target in
            ATProtoRecordInspectorSheet(target: target)
              .toastContainer(using: appState.toastManager)
          }
          .alert("Mute Thread", isPresented: $postState.showMuteThreadConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Mute", role: .destructive) {
              let duration = postState.pendingMuteDuration
              Task { await contextMenuViewModel.muteThread(duration: duration) }
            }
          } message: {
            Text(postState.muteThreadConfirmationMessage)
          }
      }
  }

  // MARK: - Copilot

  /// Re-read the actual active account and displayed post at every pixel boundary.
  /// The global lifecycle fence also invalidates a retained sheet when an account
  /// leaves and returns; a same-URI post cannot inherit its former authorization.
  @MainActor
  private var copilotImageModerationSource: CopilotImageModerationSource {
    let ageRevision = appState.ageAccess.revision
    return CopilotImageModerationSource { context, accountDID in
      let manager = AppStateManager.shared
      guard manager.lifecycle.appState === appState, !appState.isTransitioningAccounts,
            accountDID == appState.userDID,
            appState.ageAccess.revision == ageRevision,
            appState.ageAccess.allows(.generalContent) else { return nil }
      return CopilotImageModerationSnapshot.make(
        context: context, accountDID: accountDID,
        accountRevision: manager.settingsAccountContextRevision,
        clientID: appState.atProtoClient.map(ObjectIdentifier.init),
        post: postState.currentPost, policy: appState.moderationPolicy,
        revealedFilter: postState.revealedModerationFilter,
        listFilterExemptDID: copilotListFilterExemptDID)
    }
  }

  @MainActor
  private func handleConfirmedCopilotAction(_ proposal: CopilotProposal, context: CopilotContext) async throws {
    let currentURI = postState.currentPostBox.value.uri.uriString()
    let currentCID = postState.currentPostBox.value.cid.string
    let vm = viewModel
    let menuVm = contextMenuViewModel
    switch proposal {
    case .likePost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else {
        throw CopilotProposalError.staleTarget
      }
      if !vm.isLiked {
        try await vm.toggleLike()
      }

    case .unlikePost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else {
        throw CopilotProposalError.staleTarget
      }
      if vm.isLiked {
        try await vm.toggleLike()
      }

    case .repostPost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else {
        throw CopilotProposalError.staleTarget
      }
      if !vm.isReposted {
        try await vm.toggleRepost()
      }

    case .unrepostPost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else {
        throw CopilotProposalError.staleTarget
      }
      if vm.isReposted {
        try await vm.toggleRepost()
      }

    case .bookmarkPost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else {
        throw CopilotProposalError.staleTarget
      }
      if !vm.isBookmarked {
        try await vm.toggleBookmark()
      }

    case .unbookmarkPost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else {
        throw CopilotProposalError.staleTarget
      }
      if vm.isBookmarked {
        try await vm.toggleBookmark()
      }

    case .hidePost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else {
        throw CopilotProposalError.staleTarget
      }
      if !menuVm.isPostHidden {
        await menuVm.hidePost()
      }

    case .unhidePost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else {
        throw CopilotProposalError.staleTarget
      }
      if menuVm.isPostHidden {
        await menuVm.unhidePost()
      }

    default:
      try await CopilotProposalCoordinator.executeConfirmed(
        proposal,
        context: context,
        expectedAccountDID: appState.userDID,
        appState: appState
      )
    }
  }

  @MainActor
  private func handleDedicatedProposal(_ proposal: CopilotProposal) {
    let state = postState
    let currentURI = state.currentPostBox.value.uri.uriString()
    let currentCID = state.currentPostBox.value.cid.string
    let authorDID = state.currentPostBox.value.author.did.didString()

    switch proposal {
    case .reportPost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else { return }
      state.showingReportView = true

    case .deletePost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else { return }
      guard authorDID == appState.userDID else { return }
      state.showDeleteConfirmation = true

    case .addActorToList(let actorDID):
      guard actorDID == authorDID else { return }
      state.showingAddToListSheet = true

    case .prepareReply(let uri, let cid, let text):
      guard uri == currentURI && cid == currentCID else { return }
      let replyDestination: CircleDestination
      if case .circle(let circle) = visibilityContext {
        replyDestination = .circle(circle)
      } else {
        replyDestination = .public
      }
      sceneContext.presentPostComposer(
        initialText: text, parentPost: state.currentPost, destination: replyDestination)

    case .prepareQuote(let uri, let cid, let text):
      guard uri == currentURI && cid == currentCID else { return }
      sceneContext.presentPostComposer(initialText: text, quotedPost: state.currentPost)
    case .preparePostDraft(let text):
      sceneContext.presentPostComposer(initialText: text)

    default:
      break
    }
  }
}
