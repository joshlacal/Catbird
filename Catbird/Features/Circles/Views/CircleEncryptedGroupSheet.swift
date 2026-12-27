//
//  CircleEncryptedGroupSheet.swift
//  Catbird
//

import Petrel
import SwiftUI

/// Shared batched profile hydration and participant mapping for Circles screens.
enum CircleMemberProfileHydrator {
  static let batchSize = 25

  /// Fetches detailed profiles in chunks of 25 (the `getProfiles` endpoint cap).
  /// Failed batches are skipped without throwing so already-hydrated profiles remain intact.
  static func fetchProfiles(
    for didStrings: [String],
    client: ATProtoClient?
  ) async -> [String: AppBskyActorDefs.ProfileViewDetailed] {
    guard let client, !didStrings.isEmpty else { return [:] }
    var profileByDID: [String: AppBskyActorDefs.ProfileViewDetailed] = [:]
    for start in stride(from: 0, to: didStrings.count, by: batchSize) {
      let chunk = Array(didStrings[start..<min(start + batchSize, didStrings.count)])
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
    return profileByDID
  }

  /// Maps Circle member DIDs (excluding `currentUserDID`) to `MLSParticipantViewModel`.
  static func makeParticipants(
    from memberDIDs: [String],
    excluding currentUserDID: String,
    profiles: [String: AppBskyActorDefs.ProfileViewDetailed]
  ) -> [MLSParticipantViewModel] {
    memberDIDs
      .filter { $0 != currentUserDID }
      .map { did in
        if let profile = profiles[did] {
          return MLSParticipantViewModel(
            id: did,
            handle: profile.handle.description,
            displayName: profile.displayName,
            avatarURL: profile.avatar.flatMap { URL(string: $0.uriString()) }
          )
        }
        return MLSParticipantViewModel(id: did, handle: did, displayName: nil, avatarURL: nil)
      }
  }

  /// Builds an `EncryptedGroupPrefill` for starting an MLS group from Circle members.
  static func makePrefill(
    circleName: String,
    memberDIDs: [String],
    excluding currentUserDID: String,
    profiles: [String: AppBskyActorDefs.ProfileViewDetailed]
  ) -> EncryptedGroupPrefill {
    let participants = makeParticipants(
      from: memberDIDs,
      excluding: currentUserDID,
      profiles: profiles
    )
    return EncryptedGroupPrefill(initialTitle: circleName, participants: participants)
  }
}

extension View {
  /// Presents the encrypted group composer sheet and 99-member overflow alert
  /// shared by `CircleDetailView` and `CircleManagementView`.
  func circleEncryptedGroupSheet(
    circleName: String,
    prefill: Binding<EncryptedGroupPrefill?>,
    pendingOverflow: Binding<EncryptedGroupPrefill?>
  ) -> some View {
    modifier(
      CircleEncryptedGroupSheetModifier(
        circleName: circleName,
        prefill: prefill,
        pendingOverflow: pendingOverflow
      )
    )
  }
}

private struct CircleEncryptedGroupSheetModifier: ViewModifier {
  let circleName: String
  @Binding var prefill: EncryptedGroupPrefill?
  @Binding var pendingOverflow: EncryptedGroupPrefill?

  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext

  func body(content: Content) -> some View {
    content
      .sheet(item: $prefill) { groupPrefill in
        NewConversationView(initialGroupPrefill: groupPrefill)
          .platformAgeProtected(.groupMessaging)
          .applyAppStateEnvironment(appState)
          .environment(sceneContext)
      }
      .alert(
        "Group Member Limit",
        isPresented: Binding(
          get: { pendingOverflow != nil },
          set: { if !$0 { pendingOverflow = nil } }
        )
      ) {
        Button("Cancel", role: .cancel) { pendingOverflow = nil }
        Button("Continue with 99 Members") {
          if let overflowPrefill = pendingOverflow {
            pendingOverflow = nil
            prefill = overflowPrefill
          }
        }
      } message: {
        if let overflow = pendingOverflow?.truncatedCount {
          Text(
            "Encrypted groups support up to 99 other members. The first 99 members from \(circleName) will be selected (\(overflow) omitted).",
            comment: "Alert when starting an encrypted group from a Circle with more than 99 members"
          )
        }
      }
  }
}
