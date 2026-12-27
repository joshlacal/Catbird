//
//  CircleOwnerSubtitleHelper.swift
//  Catbird
//

import PetrelCatbird

/// Shared owner handle resolution and subtitle formatting for Circle detail and settings views.
enum CircleOwnerSubtitleHelper {
  @MainActor
  static func resolveOwnerHandle(for circle: CircleSummary, appState: AppState) async -> String? {
    if circle.owner.didString() == appState.userDID,
      let handle = appState.currentUserProfile?.handle.description, !handle.isEmpty
    {
      return handle
    }
    if let resolved = await appState.circleOwnerHandleResolver(circle.owner), !resolved.isEmpty {
      return resolved
    }
    return nil
  }

  @MainActor
  static func subtitle(
    for circle: CircleSummary,
    appState: AppState,
    ownerHandle: String?,
    modelHandle: String? = nil
  ) -> String {
    let isOwner = circle.owner.didString() == appState.userDID
    let resolvedHandle = firstNonEmptyHandle(
      ownerHandle: ownerHandle,
      modelHandle: modelHandle,
      currentUserHandle: isOwner ? appState.currentUserProfile?.handle.description : nil
    )

    if isOwner {
      if let handle = resolvedHandle {
        return String(
          localized: "Owned by you (@\(handle))",
          comment: "Circle header subtitle when the signed-in user owns the Circle — %1$@ is their handle."
        )
      }
      return String(
        localized: "Owned by you",
        comment: "Circle header subtitle when the signed-in user owns the Circle."
      )
    }

    if let handle = resolvedHandle {
      return String(
        localized: "Owner: @\(handle)",
        comment: "Circle owner metadata label — %1$@ is the owner's handle, shown after an @."
      )
    }

    return String(
      localized: "Private Circle",
      comment: "Fallback subtitle while the Circle owner's handle is resolving."
    )
  }

  private static func firstNonEmptyHandle(
    ownerHandle: String?,
    modelHandle: String?,
    currentUserHandle: String?
  ) -> String? {
    if let ownerHandle, !ownerHandle.isEmpty {
      return ownerHandle
    }
    if let modelHandle, !modelHandle.isEmpty {
      return modelHandle
    }
    if let currentUserHandle, !currentUserHandle.isEmpty {
      return currentUserHandle
    }
    return nil
  }
}
