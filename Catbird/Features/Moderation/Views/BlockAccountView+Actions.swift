import CatbirdMLS
import CatbirdMLSCore
import Foundation
import Petrel

extension BlockAccountView {
  var viewerDID: String { appState.userDID }

  func toggleMLSSelection(_ conversationID: String) {
    if selectedMLSConversationIDs.contains(conversationID) {
      selectedMLSConversationIDs.remove(conversationID)
    } else {
      selectedMLSConversationIDs.insert(conversationID)
    }
  }

  func toggleMutualGroupSelection(_ convoID: String) {
    if selectedMutualGroupIDs.contains(convoID) {
      selectedMutualGroupIDs.remove(convoID)
    } else {
      selectedMutualGroupIDs.insert(convoID)
    }
  }

  func isViewerOwner(of convo: ChatBskyConvoDefs.ConvoView) -> Bool {
    guard !viewerDID.isEmpty,
      let viewerMember = convo.members.first(where: { $0.did.didString() == viewerDID })
    else {
      return false
    }
    if case .chatBskyActorDefsGroupConvoMember(let groupMember) = viewerMember.kind {
      return groupMember.role.rawValue == ChatBskyActorDefs.MemberRole.owner.rawValue
    }
    return false
  }

  func convoName(_ convo: ChatBskyConvoDefs.ConvoView) -> String {
    if case .chatBskyConvoDefsGroupConvo(let group) = convo.kind, !group.name.isEmpty {
      return group.name
    }
    let otherMembers = convo.members.filter { $0.did.didString() != viewerDID }
    let names = otherMembers.prefix(3).map { $0.displayName ?? "@\($0.handle.description)" }
    let combined = names.joined(separator: ", ")
    return combined.isEmpty
      ? String(localized: "Group Chat", comment: "Fallback title for an unnamed group chat.")
      : combined
  }

  func loadAffectedMLSConversations() async {
    isLoadingMLSCount = true
    defer { isLoadingMLSCount = false }

    let targetDID = profile.did.didString()
    let blockCoordinator = appState.mlsBlockCoordinator
    let reconciliation = await BlockAccountMLSMembershipVerifier.resolveAndVerify(
      suppliedConversations: providedMLSAffectedConversations,
      providedCount: providedMLSAffectedConvoCount,
      targetDID: targetDID,
      fetchAffectedConversations: {
        guard let blockCoordinator else { return nil }
        return await blockCoordinator.affectedConversations(for: targetDID)
      },
      fetchMembersBatch: { conversationIDs in
        guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else { return nil }
        return await mlsCoordinator.listMembersBatch(conversationIds: conversationIDs)
      }
    )

    affectedMLSConversations = reconciliation.conversations
    mlsMemberCounts = reconciliation.verifiedMemberCounts
    unverifiedMLSConversationIDs = reconciliation.unverifiedConversationIDs
    isMLSMembershipVerificationUnavailable = reconciliation.isVerificationUnavailable
    selectedMLSConversationIDs = reconciliation.preselectedConversationIDs
    if reconciliation.conversations.isEmpty && reconciliation.isVerificationUnavailable {
      resolvedMLSAffectedConvoCount = providedMLSAffectedConvoCount ?? 0
    } else {
      resolvedMLSAffectedConvoCount = reconciliation.conversations.count
    }
  }

  func loadMutualGroups() async {
    isLoading = true
    mutualGroupsLoadError = nil
    isFeatureUnavailable = false

    let loadFailureMessage = String(
      localized: "Couldn’t check for shared group chats.",
      comment: "Error when checking mutual group chats before blocking fails."
    )
    guard let client = appState.atProtoClient else {
      isLoading = false
      mutualGroupsLoadError = loadFailureMessage
      return
    }

    do {
      let input = ChatBskyGroupListMutualGroups.Parameters(subject: profile.did)
      let (code, data) = try await client.chat.bsky.group.listMutualGroups(input: input)
      applyMutualGroupsResponse(code: code, data: data, fallbackError: loadFailureMessage)
    } catch {
      handleMutualGroupsError(error, fallbackError: loadFailureMessage)
    }
    isLoading = false
  }

  func applyMutualGroupsResponse(
    code: Int,
    data: ChatBskyGroupListMutualGroups.Output?,
    fallbackError: String
  ) {
    if code >= 200 && code < 300, let data {
      mutualGroups = data.convos
      nextCursor = data.cursor
      mutualGroupsLoadError = nil
    } else if code == 401 || code == 403 || code == 501 {
      isFeatureUnavailable = true
      mutualGroupsLoadError = nil
    } else {
      mutualGroupsLoadError = fallbackError
    }
  }

  func handleMutualGroupsError(_ error: Error, fallbackError: String) {
    let desc = error.localizedDescription
    let isUnavailable =
      desc.localizedCaseInsensitiveContains("unsupported")
      || desc.localizedCaseInsensitiveContains("unauthorized")
      || desc.localizedCaseInsensitiveContains("forbidden")
      || desc.localizedCaseInsensitiveContains("scope")
    if isUnavailable {
      isFeatureUnavailable = true
      mutualGroupsLoadError = nil
    } else {
      mutualGroupsLoadError = fallbackError
    }
  }

  func loadMoreMutualGroups() async {
    guard let cursor = nextCursor, !cursor.isEmpty, !isLoadingMore else { return }
    isLoadingMore = true
    defer { isLoadingMore = false }

    guard let client = appState.atProtoClient else { return }
    do {
      let input = ChatBskyGroupListMutualGroups.Parameters(subject: profile.did, cursor: cursor)
      let (code, data) = try await client.chat.bsky.group.listMutualGroups(input: input)
      if code >= 200 && code < 300, let data {
        let existingIDs = Set(mutualGroups.map(\.id))
        mutualGroups.append(contentsOf: data.convos.filter { !existingIDs.contains($0.id) })
        nextCursor = data.cursor
      } else {
        errorMessage = String(
          localized: "Couldn’t load more group chats. Try again.",
          comment: "Error when paginating mutual group chats fails."
        )
      }
    } catch {
      errorMessage = UserFacingError.message(for: error, action: "load more group chats")
    }
  }

  func makeBatchTargets() -> ([BlockAccountMLSTarget], [BlockAccountMutualGroupTarget]) {
    let mlsTargets =
      affectedMLSConversations
      .filter { selectedMLSConversationIDs.contains($0.conversationID) }
      .map {
        BlockAccountMLSTarget(
          conversationID: $0.conversationID,
          title: BlockAccountBatchExecutor.mlsConversationTitle($0.title)
        )
      }
    let groupTargets =
      mutualGroups
      .filter { selectedMutualGroupIDs.contains($0.id) }
      .map {
        BlockAccountMutualGroupTarget(
          convoID: $0.id,
          title: convoName($0),
          isViewerOwner: isViewerOwner(of: $0)
        )
      }
    return (mlsTargets, groupTargets)
  }

  func makeBatchActions(mlsCoordinator: MLSClientCoordinator?) -> BlockAccountBatchActions {
    BlockAccountBatchActions(
      hasMLSCoordinator: mlsCoordinator != nil,
      leaveMLS: { conversationID in
        guard let mlsCoordinator else { throw MlsError.ContextNotInitialized(message: "") }
        _ = try await mlsCoordinator.leaveConversation(conversationId: conversationID)
        await MLSImageCache.shared.purge(for: mlsCoordinator.accountDid)
        NotificationCenter.default.post(
          name: Notification.Name("MLSConversationLeft"),
          object: conversationID
        )
      },
      removeGroupMember: { convoID in
        try await appState.chatManager.removeGroupMember(
          convoId: convoID,
          memberDID: profile.did.didString()
        )
      },
      leaveMutualGroup: { convoID in
        await appState.chatManager.leaveConversation(convoId: convoID)
      },
      confirmBlock: onConfirmBlock
    )
  }

  func executeBatchAndBlock() async {
    isBlocking = true
    errorMessage = nil
    batchFailureMessages = []

    let (mlsTargets, groupTargets) = makeBatchTargets()
    let mlsCoordinator = mlsTargets.isEmpty ? nil : await appState.getOrOpenMLSCoordinator()
    let result = await BlockAccountBatchExecutor.execute(
      mlsTargets: mlsTargets,
      mutualGroupTargets: groupTargets,
      actions: makeBatchActions(mlsCoordinator: mlsCoordinator)
    )
    applyBatchResult(result)
  }

  func applyBatchResult(_ result: BlockAccountBatchResult) {
    if !result.succeededMLSIDs.isEmpty {
      affectedMLSConversations.removeAll { result.succeededMLSIDs.contains($0.conversationID) }
      selectedMLSConversationIDs.subtract(result.succeededMLSIDs)
      unverifiedMLSConversationIDs.subtract(result.succeededMLSIDs)
      isMLSMembershipVerificationUnavailable = !unverifiedMLSConversationIDs.isEmpty
      resolvedMLSAffectedConvoCount = affectedMLSConversations.count
      appState.updateMLSUnreadCount()
    }
    if !result.succeededGroupIDs.isEmpty {
      mutualGroups.removeAll { result.succeededGroupIDs.contains($0.id) }
      selectedMutualGroupIDs.subtract(result.succeededGroupIDs)
    }

    isBlocking = false
    if !result.failures.isEmpty {
      batchFailureMessages = result.failures
      return
    }
    if result.didBlock {
      dismiss()
    } else {
      errorMessage = blockFailureMessage
    }
  }

  func performBlockOnly() async {
    isBlocking = true
    errorMessage = nil
    batchFailureMessages = []
    let result = await BlockAccountBatchExecutor.executeBlockOnly(
      actions: makeBatchActions(mlsCoordinator: nil)
    )
    isBlocking = false
    if result.didBlock {
      dismiss()
    } else {
      errorMessage = blockFailureMessage
    }
  }

  var blockFailureMessage: String {
    String(
      localized: "Couldn’t block @\(profile.handle.description). Check your connection and try again.",
      comment: "Error when blocking an account fails — variable is the user's handle."
    )
  }
}
