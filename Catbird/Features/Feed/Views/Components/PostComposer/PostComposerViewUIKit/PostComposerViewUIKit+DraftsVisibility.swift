extension PostComposerViewUIKit {
  static func shouldShowDraftsButton(
    isRevision: Bool,
    hasSavedDrafts: Bool,
    hasMinimizedDraft: Bool,
    hasPendingOutboxItems: Bool
  ) -> Bool {
    !isRevision && (hasSavedDrafts || hasMinimizedDraft || hasPendingOutboxItems)
  }

  var resolvedShouldShowDraftsButton: Bool {
    Self.shouldShowDraftsButton(
      isRevision: revision != nil,
      hasSavedDrafts: !appState.composerDraftManager.savedDrafts.isEmpty,
      hasMinimizedDraft: editingSession.hasMinimizedDraft,
      hasPendingOutboxItems: ComposerOutbox.shared.hasPendingItems(for: appState.userDID)
    )
  }
}
