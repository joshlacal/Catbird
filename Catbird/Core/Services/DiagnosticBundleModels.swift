//
//  DiagnosticBundleModels.swift
//  Catbird
//
//  Problem categories and environment metadata types used when assembling
//  redacted on-device diagnostic bundles.
//

import Foundation

// MARK: - Problem Category

enum DiagnosticProblemCategory: String, CaseIterable, Identifiable, Sendable {
  case general
  case feed
  case sync
  case encryptedChat
  case notifications
  case account
  case other

  var id: String { rawValue }

  var title: String {
    switch self {
    case .general:
      return String(localized: "General Issue", comment: "Support report problem category.")
    case .feed:
      return String(localized: "Feeds & Timeline", comment: "Support report problem category.")
    case .sync:
      return String(localized: "Sync & Loading", comment: "Support report problem category.")
    case .encryptedChat:
      return String(localized: "Encrypted Chat", comment: "Support report problem category.")
    case .notifications:
      return String(localized: "Notifications", comment: "Support report problem category.")
    case .account:
      return String(localized: "Account & Sign In", comment: "Support report problem category.")
    case .other:
      return String(localized: "Other", comment: "Support report problem category.")
    }
  }

  var systemImage: String {
    switch self {
    case .general: return "wrench.and.screwdriver"
    case .feed: return "newspaper"
    case .sync: return "arrow.triangle.2.circlepath"
    case .encryptedChat: return "lock.shield"
    case .notifications: return "bell"
    case .account: return "person.crop.circle"
    case .other: return "ellipsis.circle"
    }
  }

  /// Stable English label written into the diagnostic file header for support triage.
  var exportLabel: String {
    switch self {
    case .general: return "General Issue"
    case .feed: return "Feeds & Timeline"
    case .sync: return "Sync & Loading"
    case .encryptedChat: return "Encrypted Chat"
    case .notifications: return "Notifications"
    case .account: return "Account & Sign In"
    case .other: return "Other"
    }
  }
}

// MARK: - Environment Metadata

struct DiagnosticEnvironmentMetadata: Sendable, Equatable {
  let appVersion: String
  let osVersion: String
  let deviceModel: String
  let platform: String
  let mlsRuntimeAllowed: Bool
  let generatedAt: Date

  init(
    appVersion: String,
    osVersion: String,
    deviceModel: String,
    platform: String,
    mlsRuntimeAllowed: Bool,
    generatedAt: Date = Date()
  ) {
    self.appVersion = appVersion
    self.osVersion = osVersion
    self.deviceModel = deviceModel
    self.platform = platform
    self.mlsRuntimeAllowed = mlsRuntimeAllowed
    self.generatedAt = generatedAt
  }

  @MainActor
  static func current(
    mlsRuntimeAllowed: Bool,
    bundle: Bundle = .main,
    generatedAt: Date = Date()
  ) -> DiagnosticEnvironmentMetadata {
    let platformName: String
    #if os(iOS)
      platformName = "iOS"
    #elseif os(macOS)
      platformName = "macOS"
    #else
      platformName = "Apple"
    #endif

    return DiagnosticEnvironmentMetadata(
      appVersion: bundle.appVersionString,
      osVersion: PlatformDeviceInfo.systemVersion,
      deviceModel: PlatformDeviceInfo.deviceModel,
      platform: platformName,
      mlsRuntimeAllowed: mlsRuntimeAllowed,
      generatedAt: generatedAt
    )
  }

  var mlsStatusLabel: String {
    mlsRuntimeAllowed ? "Enabled" : "Disabled"
  }

  var formattedSummary: String {
    let timestamp = Self.iso8601String(from: generatedAt)
    return [
      "App Version: \(appVersion)",
      "Platform: \(platform)",
      "OS Version: \(osVersion)",
      "Device Model: \(deviceModel)",
      "MLS Runtime: \(mlsStatusLabel)",
      "Generated: \(timestamp)"
    ].joined(separator: "\n")
  }

  static func iso8601String(from date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: date)
  }
}

// MARK: - Bundle Request

struct DiagnosticBundleRequest: Sendable, Equatable {
  let environment: DiagnosticEnvironmentMetadata
  let category: DiagnosticProblemCategory
  let userNotes: String
  let includeAppLogs: Bool
  let includeMLSDiagnostics: Bool
  let logTimeRange: LogTimeRange

  init(
    environment: DiagnosticEnvironmentMetadata,
    category: DiagnosticProblemCategory = .general,
    userNotes: String = "",
    includeAppLogs: Bool = true,
    includeMLSDiagnostics: Bool = false,
    logTimeRange: LogTimeRange = .lastHour
  ) {
    self.environment = environment
    self.category = category
    self.userNotes = userNotes
    self.includeAppLogs = includeAppLogs
    self.includeMLSDiagnostics = includeMLSDiagnostics
    self.logTimeRange = logTimeRange
  }
}
