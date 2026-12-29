import CatbirdMLSCore
import Foundation
import Observation

// MARK: - Per-Channel Notification Mode Presentation (`Spec §6.5`, `OQ-7`)

enum WorkspaceChannelNotificationPresentation {
  static let allModes: [ChannelNotificationMode] = [.all, .mentions, .muted]

  static func defaultMode(forMemberCount memberCount: UInt32) -> ChannelNotificationMode {
    ChannelNotificationMode.defaultForChannelMemberCount(memberCount)
  }

  static func label(for mode: ChannelNotificationMode) -> String {
    switch mode {
    case .all:
      return String(localized: "All Messages", comment: "Channel notification mode label for all messages.")
    case .mentions:
      return String(localized: "Mentions Only", comment: "Channel notification mode label for mentions only.")
    case .muted:
      return String(localized: "Muted", comment: "Channel notification mode label for muted channel.")
    }
  }

  static func shortLabel(for mode: ChannelNotificationMode) -> String {
    switch mode {
    case .all:
      return String(localized: "All", comment: "Short label for all-messages channel notifications.")
    case .mentions:
      return String(localized: "Mentions", comment: "Short label for mentions-only channel notifications.")
    case .muted:
      return String(localized: "Muted", comment: "Short label for muted channel notifications.")
    }
  }

  static func detail(for mode: ChannelNotificationMode) -> String {
    switch mode {
    case .all:
      return String(
        localized: "Receive push notifications for every new message in this channel.",
        comment: "Description for all-messages channel notification mode."
      )
    case .mentions:
      return String(
        localized: "Quiet background wakes; highlights unread mentions when synced.",
        comment: "Description for mentions-only channel notification mode."
      )
    case .muted:
      return String(
        localized: "Suppress push notifications and unread badges for this channel.",
        comment: "Description for muted channel notification mode."
      )
    }
  }

  static func systemImage(for mode: ChannelNotificationMode) -> String {
    switch mode {
    case .all: return "bell.fill"
    case .mentions: return "at"
    case .muted: return "bell.slash.fill"
    }
  }
}

// MARK: - Non-Blocking D-1 Verification Progress Presentation (`Spec §6.4 #4`)

struct WorkspaceChannelVerificationPresentation: Equatable, Sendable {
  let badgeText: String
  let systemImage: String
  let tone: CatbirdTone
  let detailMessage: String
  let isVerifying: Bool
  let hasWarnings: Bool

  init(progress: ChannelVerificationProgress) {
    if progress.failedLeaves > 0 || !progress.quarantinedLeafIdentities.isEmpty {
      let count = max(Int(progress.failedLeaves), progress.quarantinedLeafIdentities.count)
      self.badgeText = String(
        localized: "\(count) Unverified",
        comment: "Badge label when channel D-1 verification found failed or quarantined device proofs."
      )
      self.systemImage = "exclamationmark.shield.fill"
      self.tone = .warning
      self.detailMessage = String(
        localized:
          "\(count) device proof(s) failed verification and are quarantined. Verified members continue chatting normally.",
        comment: "Non-blocking explanation for quarantined channel D-1 proofs."
      )
      self.isVerifying = false
      self.hasWarnings = true
    } else if progress.fullyVerified {
      self.badgeText = String(
        localized: "Verified",
        comment: "Badge label when every channel device leaf passed D-1 verification."
      )
      self.systemImage = "checkmark.shield.fill"
      self.tone = .success
      self.detailMessage = String(
        localized: "All \(progress.totalLeaves) active device keys verified against ATProto repositories.",
        comment: "Explanation when all channel device leaves are verified."
      )
      self.isVerifying = false
      self.hasWarnings = false
    } else {
      self.badgeText = String(
        localized: "Verifying \(progress.verifiedLeaves)/\(progress.totalLeaves)",
        comment: "Badge label while channel D-1 device-key verification runs in background."
      )
      self.systemImage = "shield.lefthalf.filled"
      self.tone = .info
      self.detailMessage = String(
        localized:
          "Verifying \(progress.pendingLeaves) remaining device key(s) in the background without interrupting chat.",
        comment: "Non-blocking explanation while channel D-1 verification is in progress."
      )
      self.isVerifying = true
      self.hasWarnings = false
    }
  }
}

// MARK: - Paginated Member Drawer Models & Controller (`Spec §6.4 #1–#2`)

struct WorkspaceChannelMemberRowModel: Identifiable, Equatable, Sendable {
  let participant: ChannelRosterParticipant
  let leaves: [ChannelRosterLeaf]

  var id: String { participant.userDid }

  var dormantLeafCount: Int {
    leaves.filter { $0.isDormant || $0.deviceStatus.lowercased() == "dormant" }.count
  }

  var activeLeafCount: Int {
    max(0, Int(participant.leafCount) - dormantLeafCount)
  }

  var hasDormantLeaves: Bool { dormantLeafCount > 0 }

  var allLeavesDormant: Bool {
    dormantLeafCount > 0 && dormantLeafCount >= max(1, Int(participant.leafCount))
  }

  var roleDisplayName: String? {
    switch participant.role.lowercased() {
    case "admin":
      return String(localized: "Admin", comment: "Channel roster admin badge.")
    case "moderator":
      return String(localized: "Moderator", comment: "Channel roster moderator badge.")
    default:
      return nil
    }
  }

  var roleSymbol: String? {
    switch participant.role.lowercased() {
    case "admin": return "crown.fill"
    case "moderator": return "shield.fill"
    default: return nil
    }
  }
}

@MainActor
@Observable
final class WorkspaceChannelRosterState {
  static let defaultPageSize: UInt32 = 50
  static let maxSnapshotRestarts = 5

  let conversationId: String
  var participants: [ChannelRosterParticipant] = []
  var leavesByUserDID: [String: [ChannelRosterLeaf]] = [:]
  var memberCount: UInt32 = 0
  var leafCount: UInt32 = 0
  var rosterVersion: Int64?
  var nextCursor: String?
  var isLoadingInitial = false
  var isLoadingMore = false
  var isCleaningUpDormant = false
  var errorMessage: String?
  var snapshotRestartCount = 0
  var lastCleanupRemovedCount: UInt32?

  init(conversationId: String) {
    self.conversationId = conversationId
  }

  var hasMore: Bool { nextCursor != nil }

  var rows: [WorkspaceChannelMemberRowModel] {
    participants.map { participant in
      WorkspaceChannelMemberRowModel(
        participant: participant,
        leaves: leavesByUserDID[participant.userDid] ?? []
      )
    }
  }

  var totalDormantLeafCount: Int {
    leavesByUserDID.values.reduce(into: 0) { total, leaves in
      total += leaves.filter { $0.isDormant || $0.deviceStatus.lowercased() == "dormant" }.count
    }
  }

  func loadInitial(appState: AppState, store: WorkspaceStore, pageSize: UInt32 = defaultPageSize) async {
    guard !isLoadingInitial else { return }
    isLoadingInitial = true
    errorMessage = nil
    snapshotRestartCount = 0
    defer { isLoadingInitial = false }
    await loadFromFirstPage(appState: appState, store: store, pageSize: pageSize)
  }

  func loadNextPage(appState: AppState, store: WorkspaceStore, pageSize: UInt32 = defaultPageSize) async {
    guard !isLoadingInitial, !isLoadingMore, let cursor = nextCursor else { return }
    isLoadingMore = true
    errorMessage = nil
    defer { isLoadingMore = false }

    do {
      let page = try await store.fetchConversationRosterPage(
        appState: appState,
        conversationId: conversationId,
        cursor: cursor,
        limit: pageSize,
        rosterVersion: rosterVersion
      )
      appendPage(page)
    } catch {
      if MLSClientCoordinator.isSnapshotChangedError(error) {
        snapshotRestartCount += 1
        if snapshotRestartCount <= Self.maxSnapshotRestarts {
          await loadFromFirstPage(appState: appState, store: store, pageSize: pageSize)
          return
        }
      }
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "load more channel members", comment: "Error action when roster pagination fails.")
      )
    }
  }

  func cleanupDormantLeaves(appState: AppState, store: WorkspaceStore, maxRemovals: UInt32 = 64) async {
    guard !isCleaningUpDormant else { return }
    isCleaningUpDormant = true
    errorMessage = nil
    defer { isCleaningUpDormant = false }

    do {
      let removed = try await store.cleanupDormantLeaves(
        appState: appState,
        conversationId: conversationId,
        maxRemovals: maxRemovals
      )
      lastCleanupRemovedCount = removed
      await loadFromFirstPage(appState: appState, store: store, pageSize: Self.defaultPageSize)
    } catch {
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "clean up dormant devices", comment: "Error action when dormant cleanup fails.")
      )
    }
  }

  private func loadFromFirstPage(appState: AppState, store: WorkspaceStore, pageSize: UInt32) async {
    var attempts = 0
    while attempts <= Self.maxSnapshotRestarts {
      do {
        let page = try await store.fetchConversationRosterPage(
          appState: appState,
          conversationId: conversationId,
          cursor: nil,
          limit: pageSize,
          rosterVersion: nil
        )
        resetPages()
        appendPage(page)
        return
      } catch {
        if MLSClientCoordinator.isSnapshotChangedError(error) {
          attempts += 1
          snapshotRestartCount += 1
          if attempts <= Self.maxSnapshotRestarts {
            continue
          }
        }
        errorMessage = UserFacingError.message(
          for: error,
          action: String(localized: "load channel members", comment: "Error action when roster load fails.")
        )
        return
      }
    }
  }

  private func resetPages() {
    participants = []
    leavesByUserDID = [:]
    rosterVersion = nil
    nextCursor = nil
  }

  private func appendPage(_ page: PaginatedRosterPage) {
    rosterVersion = page.rosterVersion
    memberCount = max(memberCount, page.memberCount)
    leafCount = max(leafCount, page.leafCount)
    nextCursor = page.nextCursor

    var existingDIDs = Set(participants.map(\.userDid))
    for participant in page.participants where existingDIDs.insert(participant.userDid).inserted {
      participants.append(participant)
    }
    for leaf in page.leaves {
      var list = leavesByUserDID[leaf.userDid] ?? []
      if !list.contains(where: { $0.deviceId == leaf.deviceId }) {
        list.append(leaf)
        leavesByUserDID[leaf.userDid] = list
      }
    }
  }
}
