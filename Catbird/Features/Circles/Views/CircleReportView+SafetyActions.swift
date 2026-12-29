import Foundation
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

extension CircleReportView {
  var authorLabel: String {
    let handle = author.handle.description.trimmingCharacters(in: .whitespacesAndNewlines)
    if !handle.isEmpty {
      return handle.hasPrefix("@") ? handle : "@\(handle)"
    }
    if let displayName = author.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !displayName.isEmpty {
      return displayName
    }
    return author.did.didString()
  }

  var safetyOptions: PrivateReportSafetyPolicy.CircleOptions {
    PrivateReportSafetyPolicy.circleOptions(
      currentUserDID: appState.userDID,
      authorDID: author.did.didString(),
      circleOwnerDID: circle.owner.didString(),
      isCircleMuted: circle.muted,
      isCircleEncrypted: circle.isEncrypted
    )
  }

  var confirmationMessage: String {
    let reassurance =
      isStory
      ? String(
        localized: "Reports include metadata only and never share story content.",
        comment: "Metadata-only reassurance shown after submitting a Circle story report"
      )
      : String(
        localized: "Reports include metadata only and never share post content.",
        comment: "Metadata-only reassurance shown after submitting a Circle post report"
      )
    return "\(CatbirdModeration.sent) \(reassurance)"
  }

  var safetyActions: [PrivateReportSafetyAction] {
    let options = safetyOptions
    guard options.hasAnyAction else { return [] }
    var items: [PrivateReportSafetyAction] = []
    if options.canMuteAuthor {
      items.append(muteAuthorAction)
    }
    if options.canBlockAuthor {
      items.append(blockAuthorAction)
    }
    if options.canMuteCircle {
      items.append(muteCircleAction)
    }
    if options.canRemoveMember {
      items.append(removeMemberAction)
    }
    return items
  }

  private var muteAuthorAction: PrivateReportSafetyAction {
    PrivateReportSafetyAction(
      id: "mute-author",
      title: String(
        localized: "Mute \(authorLabel)",
        comment: "Post-report action to mute the reported Circle author"
      ),
      completedTitle: String(
        localized: "Muted \(authorLabel)",
        comment: "Post-report confirmation after muting the reported Circle author"
      ),
      systemImage: "speaker.slash",
      role: .standard,
      isLoading: isMutingAuthor,
      isCompleted: didMuteAuthor,
      isDisabled: didBlockAuthor,
      accessibilityHint: String(
        localized: "Hides posts from this account across your feeds",
        comment: "VoiceOver hint for muting a reported Circle author"
      )
    ) {
      Task { await muteAuthor() }
    }
  }

  private var blockAuthorAction: PrivateReportSafetyAction {
    PrivateReportSafetyAction(
      id: "block-author",
      title: String(
        localized: "Block \(authorLabel)",
        comment: "Post-report action to block the reported Circle author"
      ),
      completedTitle: String(
        localized: "Blocked \(authorLabel)",
        comment: "Post-report confirmation after blocking the reported Circle author"
      ),
      systemImage: "person.crop.circle.badge.xmark",
      role: .destructive,
      isLoading: isBlockingAuthor,
      isCompleted: didBlockAuthor,
      accessibilityHint: String(
        localized: "Blocks this account and declines pending encrypted chat requests",
        comment: "VoiceOver hint for blocking a reported Circle author"
      )
    ) {
      showingBlockConfirmation = true
    }
  }

  private var muteCircleAction: PrivateReportSafetyAction {
    PrivateReportSafetyAction(
      id: "mute-circle",
      title: String(
        localized: "Mute Circle \"\(circle.name)\"",
        comment: "Post-report action to mute the Circle where the reported item appeared"
      ),
      completedTitle: String(
        localized: "Muted Circle \"\(circle.name)\"",
        comment: "Post-report confirmation after muting the Circle"
      ),
      systemImage: "bell.slash",
      role: .standard,
      isLoading: isMutingCircle,
      isCompleted: didMuteCircle,
      accessibilityHint: String(
        localized: "Mutes posts and notifications from this Circle",
        comment: "VoiceOver hint for muting a Circle from the post-report screen"
      )
    ) {
      Task { await muteCircle() }
    }
  }

  private var removeMemberAction: PrivateReportSafetyAction {
    PrivateReportSafetyAction(
      id: "remove-member",
      title: String(
        localized: "Remove from Circle",
        comment: "Post-report owner action to remove the reported author from the Circle"
      ),
      completedTitle: String(
        localized: "Removed from Circle",
        comment: "Post-report confirmation after removing the reported author from the Circle"
      ),
      systemImage: "person.badge.minus",
      role: .destructive,
      isLoading: isRemovingMember,
      isCompleted: didRemoveMember,
      accessibilityHint: circle.isEncrypted
        ? String(
          localized: "Removes this member from the Circle and rotates encryption keys",
          comment: "VoiceOver hint for removing a member from an encrypted Circle"
        )
        : String(
          localized: "Removes this member from the Circle",
          comment: "VoiceOver hint for removing a member from a Circle"
        )
    ) {
      showingRemoveConfirmation = true
    }
  }

  @MainActor
  func muteAuthor() async {
    guard !isMutingAuthor, !didMuteAuthor, !didBlockAuthor else { return }
    isMutingAuthor = true
    followUpError = nil
    defer { isMutingAuthor = false }

    do {
      let muted = try await appState.graphManager.mute(did: author.did.didString())
      if muted {
        didMuteAuthor = true
      } else {
        followUpError = String(
          localized: "Couldn’t mute \(authorLabel). Try again.",
          comment: "Error when muting a reported Circle author fails"
        )
      }
    } catch {
      Logger(subsystem: "blue.catbird", category: "CircleReport")
        .error("Failed to mute Circle author: \(error.localizedDescription, privacy: .public)")
      followUpError =
        UserFacingError.message(
          for: error,
          action: String(
            localized: "mute this account",
            comment: "Action phrase when muting a reported Circle author fails"
          )
        )
        ?? String(
          localized: "Couldn’t mute \(authorLabel). Try again.",
          comment: "Fallback error when muting a reported Circle author fails"
        )
    }
  }

  @MainActor
  func blockAuthor() async {
    guard !isBlockingAuthor, !didBlockAuthor else { return }
    isBlockingAuthor = true
    followUpError = nil
    defer { isBlockingAuthor = false }

    let targetDID = author.did.didString()
    do {
      if let coordinator = appState.mlsBlockCoordinator {
        try await coordinator.block(did: targetDID)
      } else {
        guard try await appState.graphManager.block(did: targetDID) else {
          followUpError = String(
            localized: "Couldn’t block \(authorLabel). Try again.",
            comment: "Error when blocking a reported Circle author fails"
          )
          return
        }
      }
      didBlockAuthor = true
    } catch {
      Logger(subsystem: "blue.catbird", category: "CircleReport")
        .error("Failed to block Circle author: \(error.localizedDescription, privacy: .public)")
      followUpError =
        UserFacingError.message(
          for: error,
          action: String(
            localized: "block this account",
            comment: "Action phrase when blocking a reported Circle author fails"
          )
        )
        ?? String(
          localized: "Couldn’t block \(authorLabel). Try again.",
          comment: "Fallback error when blocking a reported Circle author fails"
        )
    }
  }

  @MainActor
  func muteCircle() async {
    guard !isMutingCircle, !didMuteCircle else { return }
    isMutingCircle = true
    followUpError = nil
    defer { isMutingCircle = false }

    do {
      let updatedMuted = try await appState.circleService.updatePreferences(space: circle.uri, muted: true)
      if updatedMuted {
        let accountDID = appState.userDID
        await CircleFeedCache.shared.purgeMutedSpaceFromUnified(accountDID: accountDID, space: circle.uri)
        await CircleNotificationCache.shared.purgeMutedSpace(accountDID: accountDID, space: circle.uri)
        NotificationCenter.default.post(
          name: .circleMuteStateChanged,
          object: nil,
          userInfo: [
            "accountDID": accountDID,
            "spaceURI": circle.uri.uriString()
          ]
        )
        didMuteCircle = true
      } else {
        followUpError = String(
          localized: "Couldn’t mute Circle \"\(circle.name)\". Try again.",
          comment: "Error when muting a Circle from the post-report screen fails"
        )
      }
    } catch {
      Logger(subsystem: "blue.catbird", category: "CircleReport")
        .error("Failed to mute Circle: \(error.localizedDescription, privacy: .public)")
      followUpError =
        UserFacingError.message(
          for: error,
          action: String(
            localized: "mute this Circle",
            comment: "Action phrase when muting a Circle from the post-report screen fails"
          )
        )
        ?? String(
          localized: "Couldn’t mute Circle \"\(circle.name)\". Try again.",
          comment: "Fallback error when muting a Circle from the post-report screen fails"
        )
    }
  }

  @MainActor
  func removeAuthorFromCircle() async {
    guard !isRemovingMember, !didRemoveMember else { return }
    isRemovingMember = true
    followUpError = nil
    defer { isRemovingMember = false }

    do {
      try await appState.circleService.removeMember(circle: circle, did: author.did)
      didRemoveMember = true
    } catch {
      Logger(subsystem: "blue.catbird", category: "CircleReport")
        .error("Failed to remove Circle member: \(error.localizedDescription, privacy: .public)")
      followUpError =
        UserFacingError.message(
          for: error,
          action: String(
            localized: "remove this member from the Circle",
            comment: "Action phrase when removing a reported member from a Circle fails"
          )
        )
        ?? String(
          localized: "Couldn’t remove \(authorLabel) from the Circle. Try again.",
          comment: "Fallback error when removing a reported member from a Circle fails"
        )
    }
  }
}
