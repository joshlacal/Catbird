import Foundation
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Device capability is refreshed outside view/menu construction.
enum CopilotAvailability {
  enum Status: Equatable, Sendable {
    case available
    case disabled
    case requiresNewerOS
    case appleIntelligenceNotEnabled
    case modelNotReady
    case deviceNotEligible
  }

  @MainActor
  private static let shared = CopilotAvailabilityStore(
    featureEnabled: { IntelligenceFeatureFlags.copilotEnabled },
    readModelStatus: { modelStatus() }
  )

  @MainActor static var isAvailable: Bool { status == .available }
  @MainActor static var status: Status { shared.status }
  @MainActor static var unavailableMessage: String? { unavailableMessage(for: status) }

  @MainActor static func refresh() { shared.refresh() }
  @MainActor static func refreshAsync() {
    shared.refreshAsync(probe: { Self.modelStatus() })
  }
  @MainActor static func setApplicationActive(_ isActive: Bool) {
    shared.setApplicationActiveAsync(isActive, probe: { Self.modelStatus() })
  }

  nonisolated private static func modelStatus() -> Status {
    #if canImport(FoundationModels)
    if #available(iOS 26.0, macOS 26.0, *) {
      switch SystemLanguageModel.default.availability {
      case .available:
        return .available
      case .unavailable(.appleIntelligenceNotEnabled):
        return .appleIntelligenceNotEnabled
      case .unavailable(.modelNotReady):
        return .modelNotReady
      case .unavailable:
        return .deviceNotEligible
      }
    }
    return .requiresNewerOS
    #else
    return .deviceNotEligible
    #endif
  }

  static func unavailableMessage(for status: Status) -> String? {
    switch status {
    case .available:
      return nil
    case .appleIntelligenceNotEnabled:
      #if os(macOS)
        return String(
          localized: "Turn on Apple Intelligence in System Settings to use Ask Catbird.",
          comment: "Copilot availability message when Apple Intelligence is disabled on macOS."
        )
      #else
        return String(
          localized: "Turn on Apple Intelligence in Settings to use Ask Catbird.",
          comment: "Copilot availability message when Apple Intelligence is disabled."
        )
      #endif
    case .modelNotReady:
      return String(
        localized: "Apple Intelligence is still getting ready. Try again later.",
        comment: "Copilot availability message while on-device model downloads."
      )
    case .requiresNewerOS:
      #if os(macOS)
        return String(
          localized: "Ask Catbird requires macOS 26 or later.",
          comment: "Copilot availability message on older macOS versions."
        )
      #else
        return String(
          localized: "Ask Catbird requires iOS 26 or later.",
          comment: "Copilot availability message on older OS versions."
        )
      #endif
    case .disabled, .deviceNotEligible:
      return String(localized: "Ask Catbird isn’t available on this device.", comment: "Copilot availability message on unsupported devices.")
    }
  }
}

@MainActor
@Observable
final class CopilotAvailabilityStore {
  // Conservative until the application becomes active; initialization never probes the OS.
  private var cachedStatus: CopilotAvailability.Status = .modelNotReady
  @ObservationIgnored private let featureEnabled: () -> Bool
  @ObservationIgnored private let readModelStatus: () -> CopilotAvailability.Status
  @ObservationIgnored private let retryDelay: Duration
  @ObservationIgnored private var isApplicationActive = false
  @ObservationIgnored private var retryTask: Task<Void, Never>?
  @ObservationIgnored private var probeTask: Task<Void, Never>?
  @ObservationIgnored private var probeGeneration: UInt64 = 0
  @ObservationIgnored private var asyncProbe: (@Sendable () -> CopilotAvailability.Status)?

  var status: CopilotAvailability.Status {
    let cached = cachedStatus
    return featureEnabled() ? cached : .disabled
  }

  init(
    featureEnabled: @escaping () -> Bool,
    readModelStatus: @escaping () -> CopilotAvailability.Status,
    retryDelay: Duration = .seconds(30)
  ) {
    self.featureEnabled = featureEnabled
    self.readModelStatus = readModelStatus
    self.retryDelay = retryDelay
  }

  deinit {
    retryTask?.cancel()
    probeTask?.cancel()
  }

  func setApplicationActive(_ isActive: Bool) {
    guard isActive != isApplicationActive else { return }
    isApplicationActive = isActive
    asyncProbe = nil
    probeGeneration &+= 1
    probeTask?.cancel()
    probeTask = nil
    if isActive {
      refresh()
    } else {
      retryTask?.cancel()
      retryTask = nil
    }
  }

  /// Updates application-active state while probing model availability off the main actor
  /// so FoundationModels XPC does not stall cold launch or foreground transitions.
  func setApplicationActiveAsync(
    _ isActive: Bool,
    probe: @escaping @Sendable () -> CopilotAvailability.Status
  ) {
    guard isActive != isApplicationActive else { return }
    isApplicationActive = isActive
    asyncProbe = isActive ? probe : nil
    probeGeneration &+= 1
    probeTask?.cancel()
    probeTask = nil
    if isActive {
      refreshAsync(probe: probe)
    } else {
      retryTask?.cancel()
      retryTask = nil
    }
  }

  func refresh() {
    probeGeneration &+= 1
    probeTask?.cancel()
    probeTask = nil
    let updated: CopilotAvailability.Status = featureEnabled() ? readModelStatus() : .disabled
    if updated != cachedStatus { cachedStatus = updated }
    scheduleModelDownloadRetry()
  }

  func refreshAsync(probe: @escaping @Sendable () -> CopilotAvailability.Status) {
    probeGeneration &+= 1
    let generation = probeGeneration
    probeTask?.cancel()
    probeTask = nil

    guard featureEnabled() else {
      if cachedStatus != .disabled { cachedStatus = .disabled }
      scheduleModelDownloadRetry()
      return
    }

    probeTask = Task { @MainActor [weak self] in
      let updated = await Task.detached(priority: .utility) {
        probe()
      }.value
      guard let self, !Task.isCancelled, self.probeGeneration == generation else { return }
      self.probeTask = nil
      let resolved: CopilotAvailability.Status = self.featureEnabled() ? updated : .disabled
      if resolved != self.cachedStatus { self.cachedStatus = resolved }
      self.scheduleModelDownloadRetry()
    }
  }

  private func scheduleModelDownloadRetry() {
    retryTask?.cancel()
    retryTask = nil
    guard isApplicationActive, status == .modelNotReady else { return }
    let delay = retryDelay
    retryTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      guard let self, self.isApplicationActive else { return }
      self.retryTask = nil
      if let probe = self.asyncProbe {
        self.refreshAsync(probe: probe)
      } else {
        self.refresh()
      }
    }
  }
}
