//
//  ATProtoDeveloperSettings.swift
//  Catbird
//
//  Observable preference for ATProto Developer Mode, inspector navigation targets,
//  and clipboard/haptic copy helpers.
//

import Foundation
import Observation
import Petrel

// MARK: - ATProto Developer Settings

/// Device-scoped observable preference controlling ATProto Developer Mode features
/// (record inspection menus, `via` client tags, and expanded CID diff metadata).
@Observable
final class ATProtoDeveloperSettings {
  static let shared = ATProtoDeveloperSettings(defaults: .standard)
  static let storageKey = "blue.catbird.developer.atprotoDeveloperMode"

  @ObservationIgnored private let defaults: UserDefaults

  var isEnabled: Bool {
    didSet {
      guard oldValue != isEnabled else { return }
      defaults.set(isEnabled, forKey: Self.storageKey)
    }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    self.isEnabled = defaults.bool(forKey: Self.storageKey)
  }

  func reset() {
    defaults.removeObject(forKey: Self.storageKey)
    isEnabled = false
  }
}

// MARK: - Inspector Target & Request

/// In-app navigation target pushed onto `ATProtoRecordInspectorSheet`'s own `NavigationStack`.
enum ATProtoInspectorTarget: Hashable, Sendable, Identifiable {
  case record(
    uri: ATProtocolURI,
    pinnedCID: String? = nil,
    liveCID: String? = nil
  )
  case didDocument(did: String)
  case handle(String)

  var id: String {
    switch self {
    case .record(let uri, let pinnedCID, let liveCID):
      return "record:\(uri.uriString()):\(pinnedCID ?? ""):\(liveCID ?? "")"
    case .didDocument(let did):
      return "did:\(did)"
    case .handle(let handle):
      return "handle:\(handle)"
    }
  }

  var displayTitle: String {
    switch self {
    case .record(let uri, _, _):
      return uri.collection ?? String(localized: "ATProto Record", comment: "Fallback title for record inspector.")
    case .didDocument:
      return String(localized: "DID Document", comment: "Navigation title when inspecting a DID document.")
    case .handle(let handle):
      return "@\(handle)"
    }
  }
}

/// Unified scene-level presentation request for `ATProtoRecordInspectorSheet`.
struct SceneRecordInspectorRequest: Identifiable, Equatable, Sendable {
  let id: UUID
  let target: ATProtoInspectorTarget

  init(id: UUID = UUID(), target: ATProtoInspectorTarget) {
    self.id = id
    self.target = target
  }
}

/// Identifies a post revision history sheet presentation for `.sheet(item:)`.
struct PostRevisionHistoryRequest: Identifiable, Equatable, Sendable {
  let id: UUID
  let uri: ATProtocolURI

  init(id: UUID = UUID(), uri: ATProtocolURI) {
    self.id = id
    self.uri = uri
  }
}

// MARK: - Clipboard & Copy Feedback

@MainActor
enum ATProtoDeveloperClipboard {
  static func copy(
    _ value: String,
    label: String,
    toastManager: ToastManager? = nil
  ) {
    PlatformApplication.copyToClipboard(value)
    PlatformHaptics.success()
    toastManager?.show(
      ToastItem(
        message: String(
          localized: "Copied \(label)",
          comment: "Toast confirming a developer value was copied — variable is the field name."
        ),
        icon: "doc.on.doc"
      )
    )
  }

  static func copyATURI(_ uri: String, toastManager: ToastManager? = nil) {
    copy(
      uri,
      label: String(localized: "AT-URI", comment: "Short label for an AT Protocol URI."),
      toastManager: toastManager
    )
  }

  static func copyAuthorDID(_ did: String, toastManager: ToastManager? = nil) {
    copy(
      did,
      label: String(localized: "Author DID", comment: "Short label for an author's DID."),
      toastManager: toastManager
    )
  }
}
