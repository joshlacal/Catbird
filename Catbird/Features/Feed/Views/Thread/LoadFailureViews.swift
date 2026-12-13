//
//  LoadFailureViews.swift
//  Catbird
//

import SwiftUI

/// Full-screen state shown when the first page of a list fails to load.
struct ListLoadFailureView: View {
  let title: LocalizedStringKey
  let error: Error
  let signInAction: (() -> Void)?
  let onRetry: () -> Void

  init(
    title: LocalizedStringKey,
    error: Error,
    signInAction: (() -> Void)? = nil,
    onRetry: @escaping () -> Void
  ) {
    self.title = title
    self.error = error
    self.signInAction = signInAction
    self.onRetry = onRetry
  }

  var body: some View {
    ContentUnavailableView {
      Label(title, systemImage: UserFacingError.recoverySystemImage(for: error))
    } description: {
      Text(UserFacingError.recoveryExplanation(for: error))
    } actions: {
      ErrorRecoveryActionsView(
        error: error,
        retryAction: onRetry,
        signInAction: signInAction
      )
    }
  }
}

/// Inline row shown when a later page fails, so already-loaded rows stay visible.
struct ListPageFailureRow: View {
  let onRetry: () -> Void

  var body: some View {
    VStack(spacing: 8) {
      Text("Couldn’t load more.")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(Color.secondary)
        .multilineTextAlignment(.center)
      Button("Try Again", action: onRetry)
        .buttonStyle(.catbird(.tonal, size: .sm))
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 8)
  }
}
