import CatbirdMLSCore
import Foundation
import Petrel

/// A change to a workspace's name or description. A `nil` field is left as the record has it.
struct WorkspaceProfileEdit: Sendable, Equatable {
  static let maximumNameLength = 64
  static let maximumDescriptionLength = 2000

  var displayName: String?
  /// An empty description removes the description.
  var description: String?

  /// The workspace name as it is saved, or `nil` when it can't be used.
  static func validName(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty || trimmed.count > maximumNameLength ? nil : trimmed
  }

  /// The description as it is saved: trimmed, and `nil` when nothing is left.
  static func savedDescription(_ raw: String) throws -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count <= maximumDescriptionLength else { throw WorkspaceProfileEditError.descriptionTooLong }
    return trimmed.isEmpty ? nil : trimmed
  }

  /// `record` with this change. Every other field stays, including the picture and ones the app
  /// doesn't know.
  func applied(to record: [String: Any]) throws -> [String: Any] {
    var updated = record
    updated["$type"] = WorkspaceGroupWriter.aboutCollection
    if let displayName {
      guard let valid = Self.validName(displayName) else { throw WorkspaceProfileEditError.badName }
      updated["displayName"] = valid
    }
    if let description {
      updated["description"] = try Self.savedDescription(description)
    }
    return updated
  }
}

enum WorkspaceProfileEditError: UserFacingLocalizedError, Equatable, Sendable {
  case badName
  case descriptionTooLong

  var errorDescription: String? {
    switch self {
    case .badName:
      String(
        localized: "Enter a workspace name of up to 64 characters.",
        comment: "Validation error for an empty or too long workspace name."
      )
    case .descriptionTooLong:
      String(
        localized: "The description can be up to 2,000 characters.",
        comment: "Validation error for a workspace description that is too long."
      )
    }
  }
}

extension WorkspaceGroupWriter {
  static let aboutCollection = "org.atgrp.about"
  static let aboutRecordKey = "self"

  /// The space that holds what a group says about itself.
  static func profileSpace(groupDID: String) -> String {
    "\(ATProtocolURI.spaceURIPrefix)\(groupDID)/org.atgrp.meta/self"
  }

  /// Reads the group's profile record, changes what `edit` names and writes it back as the group.
  func updateProfile(groupDID: String, edit: WorkspaceProfileEdit) async throws {
    let space = Self.profileSpace(groupDID: groupDID)
    let records = try await records(groupDID: groupDID, space: space, collection: Self.aboutCollection)
    let current = try records.first(where: { $0.rkey == Self.aboutRecordKey })?.fields() ?? [:]
    try await put(
      groupDID: groupDID,
      space: space,
      collection: Self.aboutCollection,
      rkey: Self.aboutRecordKey,
      record: try edit.applied(to: current)
    )
  }
}

extension WorkspaceStore {
  /// Renames a workspace or changes its description. Returns whether it was saved.
  @discardableResult
  func updateWorkspaceProfile(
    appState: AppState,
    workspace: WorkspaceSummary,
    edit: WorkspaceProfileEdit
  ) async -> Bool {
    isSubmitting = true
    statusBannerError = nil
    defer { isSubmitting = false }

    do {
      let writer = try WorkspaceOperations.groupWriter(appState: appState, workspace: workspace)
      try await writer.updateProfile(groupDID: workspace.groupDid, edit: edit)
    } catch {
      statusBannerError = UserFacingError.message(
        for: error,
        action: String(localized: "save this workspace", comment: "Error action when editing a workspace fails.")
      )
      return false
    }
    applyProfileEdit(edit, groupDID: workspace.groupDid)
    await refreshIfPermitted(appState: appState)
    return true
  }

  /// Shows a saved change at once, without waiting for the workspace to be read again.
  func applyProfileEdit(_ edit: WorkspaceProfileEdit, groupDID: String) {
    guard let index = workspaces.firstIndex(where: { $0.groupDid == groupDID }) else { return }
    if let name = edit.displayName.flatMap(WorkspaceProfileEdit.validName) {
      workspaces[index].displayName = name
    }
    if let description = edit.description {
      workspaces[index].description = try? WorkspaceProfileEdit.savedDescription(description)
    }
  }
}
