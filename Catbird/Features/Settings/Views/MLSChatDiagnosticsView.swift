//
//  MLSChatDiagnosticsView.swift
//  Catbird
//
//  Diagnostics instrument for encrypted chat events, severity filtering,
//  failure-to-recovery pairing, and inline technical code inspection.
//

import CatbirdMLSCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Filter & Pairing Helpers (Pure & Unit-Testable)

enum MLSDiagnosticCategory: String, CaseIterable, Identifiable, Sendable {
  case all
  case failures
  case pauses
  case recoveries

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all:
      return String(localized: "All", comment: "Filter chip showing all encrypted chat diagnostic events")
    case .failures:
      return String(localized: "Failures", comment: "Filter chip showing failed encrypted chat diagnostic events")
    case .pauses:
      return String(localized: "Pauses", comment: "Filter chip showing paused or waiting encrypted chat diagnostic events")
    case .recoveries:
      return String(localized: "Recoveries", comment: "Filter chip showing recovered encrypted chat diagnostic events")
    }
  }

  func matches(_ event: MLSDiagnosticEvent) -> Bool {
    switch self {
    case .all:
      return true
    case .failures:
      switch event {
      case .sendFailed, .conversationLoadFailed, .decryptRefused:
        return true
      case .streamPaused, .rejoinWaiting, .sendRecovered, .streamResumed:
        return false
      }
    case .pauses:
      switch event {
      case .streamPaused, .rejoinWaiting:
        return true
      case .sendFailed, .conversationLoadFailed, .decryptRefused, .sendRecovered, .streamResumed:
        return false
      }
    case .recoveries:
      switch event {
      case .sendRecovered, .streamResumed:
        return true
      case .sendFailed, .conversationLoadFailed, .decryptRefused, .streamPaused, .rejoinWaiting:
        return false
      }
    }
  }
}

struct MLSDiagnosticPairing: Equatable, Sendable {
  enum Role: Equatable, Sendable {
    case recoveredOrigin
    case recoveryResolution
  }

  let role: Role
  let summary: String
}

enum MLSDiagnosticInspector {
  /// Pairs recovery events (`.sendRecovered` -> `.sendFailed`, `.streamResumed` -> `.streamPaused`)
  /// in a newest-first diagnostic array and returns per-index pairing summaries.
  nonisolated static func computePairings(for newestFirstRecords: [MLSDiagnosticRecord]) -> [Int: MLSDiagnosticPairing] {
    var pairings: [Int: MLSDiagnosticPairing] = [:]
    var claimedOrigins: Set<Int> = []

    for recoveryIndex in newestFirstRecords.indices {
      let recovery = newestFirstRecords[recoveryIndex]
      let expectedOrigin: MLSDiagnosticEvent? =
        switch recovery.event {
        case .sendRecovered: .sendFailed
        case .streamResumed: .streamPaused
        default: nil
        }
      guard let expectedOrigin else { continue }

      // `newestFirstRecords` is ordered newest-first, so earlier events sit at indices > recoveryIndex.
      guard let originIndex = ((recoveryIndex + 1)..<newestFirstRecords.count).first(where: { candidateIndex in
        guard !claimedOrigins.contains(candidateIndex) else { return false }
        let candidate = newestFirstRecords[candidateIndex]
        guard candidate.event == expectedOrigin else { return false }
        guard candidate.occurredAt <= recovery.occurredAt else { return false }
        if let recConvo = recovery.conversationIDPrefix,
           let origConvo = candidate.conversationIDPrefix
        {
          return recConvo == origConvo
        }
        return true
      }) else { continue }

      claimedOrigins.insert(originIndex)
      let origin = newestFirstRecords[originIndex]
      let elapsed = max(0, recovery.occurredAt.timeIntervalSince(origin.occurredAt))
      let durationLabel = formatRecoveryDuration(elapsed)
      let recoveredTime = recovery.occurredAt.formatted(date: .omitted, time: .shortened)

      pairings[recoveryIndex] = MLSDiagnosticPairing(
        role: .recoveryResolution,
        summary: String(
          localized: "Recovered after \(durationLabel)",
          comment: "Diagnostic pairing label on a recovery row showing time since failure or pause"
        )
      )
      pairings[originIndex] = MLSDiagnosticPairing(
        role: .recoveredOrigin,
        summary: String(
          localized: "Recovered at \(recoveredTime)",
          comment: "Diagnostic pairing label on a failure or pause row showing when it recovered"
        )
      )
    }

    return pairings
  }

  nonisolated static func formatRecoveryDuration(_ seconds: TimeInterval) -> String {
    let rounded = Int(seconds.rounded())
    if rounded < 1 {
      return String(localized: "<1s", comment: "Sub-second recovery duration in diagnostics")
    }
    if rounded < 60 {
      return String(localized: "\(rounded)s", comment: "Recovery duration in seconds in diagnostics")
    }
    let minutes = rounded / 60
    let remSeconds = rounded % 60
    if minutes < 60 {
      if remSeconds > 0 {
        return String(localized: "\(minutes)m \(remSeconds)s", comment: "Recovery duration in minutes and seconds")
      }
      return String(localized: "\(minutes)m", comment: "Recovery duration in minutes")
    }
    let hours = minutes / 60
    let remMinutes = minutes % 60
    if remMinutes > 0 {
      return String(localized: "\(hours)h \(remMinutes)m", comment: "Recovery duration in hours and minutes")
    }
    return String(localized: "\(hours)h", comment: "Recovery duration in hours")
  }
}

private struct IndexedDiagnosticRecord: Identifiable, Equatable, Sendable {
  let id: String
  let record: MLSDiagnosticRecord
  let formattedTime: String
  let friendlyCode: String
  let pairing: MLSDiagnosticPairing?
}

/// View displaying recent MLS encrypted chat diagnostic records
struct MLSChatDiagnosticsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var records: [IndexedDiagnosticRecord] = []
  @State private var selectedCategory: MLSDiagnosticCategory = .all
  @State private var expandedRecordIDs: Set<String> = []
  @State private var cachedExportText = ""
  @State private var isLoading = false
  @State private var showingCopiedToast = false
  @State private var showingClearConfirmation = false
  @State private var showingSupportSheet = false
  @State private var loadTask: Task<Void, Never>?
  @State private var toastDismissTask: Task<Void, Never>?

  private var filteredRecords: [IndexedDiagnosticRecord] {
    guard selectedCategory != .all else { return records }
    return records.filter { selectedCategory.matches($0.record.event) }
  }

  private func count(for category: MLSDiagnosticCategory) -> Int {
    guard category != .all else { return records.count }
    return records.reduce(0) { $0 + (category.matches($1.record.event) ? 1 : 0) }
  }

  var body: some View {
    ResponsiveContentView {
      List {
        headerSection

        if !records.isEmpty {
          filterSection
        }

        if records.isEmpty && !isLoading {
          emptyStateSection
        } else if filteredRecords.isEmpty && !isLoading {
          filteredEmptySection
        } else {
          recordsSection
        }
      }
    }
    .navigationTitle("Chat Diagnostics")
    .modifier(MLSChatDiagnosticsInlineTitleModifier())
    .sheet(isPresented: $showingSupportSheet) {
      SupportReportSheet(
        mlsRuntimeAllowed: appState.isMLSRuntimeAllowed,
        initialCategory: .encryptedChat,
        defaultIncludeMLSDiagnostics: true
      )
    }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          Button {
            showingSupportSheet = true
          } label: {
            Label("Report a Problem", systemImage: "ladybug")
          }

          ShareLink(item: cachedExportText) {
            Label("Share Diagnostics", systemImage: "square.and.arrow.up")
          }
          .disabled(records.isEmpty)

          Button {
            copyToClipboard()
          } label: {
            Label("Copy Trail", systemImage: "doc.on.doc")
          }
          .disabled(records.isEmpty)

          Divider()

          Button {
            loadRecords()
          } label: {
            Label("Refresh", systemImage: "arrow.clockwise")
          }

          Button(role: .destructive) {
            showingClearConfirmation = true
          } label: {
            Label("Clear Trail", systemImage: "trash")
          }
          .disabled(records.isEmpty)
        } label: {
          Image(systemName: "ellipsis.circle")
        }
      }
    }
    .confirmationDialog(
      "Clear Diagnostic Events?",
      isPresented: $showingClearConfirmation,
      titleVisibility: .visible
    ) {
      Button("Clear Events", role: .destructive) {
        clearRecords()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This deletes the recorded events from this device. This can’t be undone. Anything you already shared or copied isn’t affected.")
    }
    .overlay(alignment: .bottom) {
      if showingCopiedToast {
        toastView
          .catbirdTransition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .task {
      loadRecords()
    }
    .onDisappear {
      loadTask?.cancel()
      toastDismissTask?.cancel()
    }
  }

  // MARK: - Sections

  private var headerSection: some View {
    Section {
      VStack(alignment: .leading, spacing: Space.sm) {
        Text("Recent encrypted chat problems and recoveries on this device. Message content, keys, and tokens are never recorded. Tap any event to inspect its technical code and short conversation ID.")
          .foregroundStyle(catbirdTheme.text(.secondary))
          .appFont(AppTextRole.caption)

        Button {
          showingSupportSheet = true
        } label: {
          Label("Report a Problem", systemImage: "ladybug")
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
        .padding(.top, Space.xs)

        if !records.isEmpty {
          HStack(spacing: Space.sm) {
            Text("\(records.count) events", comment: "Count of diagnostic events recorded for encrypted chat.")
              .appFont(AppTextRole.caption2)
              .monospacedDigit()
              .foregroundStyle(catbirdTheme.text(.tertiary))
            Spacer()
            ShareLink(item: cachedExportText) {
              Label("Export", systemImage: "square.and.arrow.up")
                .appFont(AppTextRole.caption2)
            }
          }
          .padding(.top, Space.hairline)
        }
      }
      .padding(.vertical, Space.hairline)
    }
  }

  private var filterSection: some View {
    Section {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(MLSDiagnosticCategory.allCases) { category in
            let itemCount = count(for: category)
            CatbirdChip(
              title: Text(verbatim: itemCount > 0 ? "\(category.title) (\(itemCount))" : category.title),
              isSelected: selectedCategory == category,
              size: .sm
            ) {
              Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
                selectedCategory = category
              }
            }
            .accessibilityIdentifier("mls-diagnostics-filter-\(category.rawValue)")
          }
        }
        .padding(.vertical, Space.xs)
      }
      .listRowInsets(EdgeInsets(top: 0, leading: Space.lg, bottom: 0, trailing: Space.lg))
    }
  }

  private var emptyStateSection: some View {
    Section {
      VStack(spacing: Space.md) {
        Image(systemName: "stethoscope")
          .catbirdSymbol(.prominent)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .padding(.top, Space.lg)

        Text("No Events")
          .appFont(AppTextRole.headline)
          .foregroundStyle(catbirdTheme.text(.primary))

        Text("No problems are recorded on this device.")
          .multilineTextAlignment(.center)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .appFont(AppTextRole.caption)
          .padding(.horizontal, Space.lg)
          .padding(.bottom, Space.lg)
      }
      .frame(maxWidth: .infinity)
      .listRowBackground(Color.clear)
    }
  }

  private var filteredEmptySection: some View {
    Section {
      VStack(spacing: Space.sm) {
        Text("No \(selectedCategory.title) Recorded")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))

        Text("Switch filters to inspect other recorded events.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, Space.lg)
    }
  }

  private var recordsSection: some View {
    Section("Recent Events") {
      ForEach(filteredRecords) { item in
        DiagnosticRecordRow(
          item: item,
          isExpanded: expandedRecordIDs.contains(item.id),
          onToggleExpand: {
            Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
              if expandedRecordIDs.contains(item.id) {
                expandedRecordIDs.remove(item.id)
              } else {
                expandedRecordIDs.insert(item.id)
              }
            }
          }
        )
      }
    }
  }

  // MARK: - Toast

  private var toastView: some View {
    HStack(spacing: Space.sm) {
      Image(systemName: "checkmark.circle.fill")
        .catbirdSymbol(.compact)
        .foregroundStyle(catbirdTheme.semantic(.success))
        .accessibilityHidden(true)

      Text("Copied to clipboard")
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(catbirdTheme.text(.primary))
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
    .background(catbirdTheme.surface(.elevated), in: Radius.capsule)
    .overlay {
      Radius.capsule
        .strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1)
    }
    .catbirdElevation(.floating)
    .padding(.bottom, Space.xxl)
    .accessibilityIdentifier("mls-diagnostics-copied-toast")
  }

  // MARK: - Data Operations (Off Main-Actor Buffer Read)

  private nonisolated static func buildIndexedRecords(_ raw: [MLSDiagnosticRecord]) -> [IndexedDiagnosticRecord] {
    let pairings = MLSDiagnosticInspector.computePairings(for: raw)
    var result: [IndexedDiagnosticRecord] = []
    result.reserveCapacity(raw.count)
    for (idx, record) in raw.enumerated() {
      let friendly = friendlyCodeString(for: record.code)
      let timeLabel = record.occurredAt.formatted(date: .omitted, time: .shortened)
      let stableID = "\(Int64(record.occurredAt.timeIntervalSince1970 * 1_000))-\(record.event.rawValue)-\(record.code)-\(idx)"
      result.append(
        IndexedDiagnosticRecord(
          id: stableID,
          record: record,
          formattedTime: timeLabel,
          friendlyCode: friendly,
          pairing: pairings[idx]
        )
      )
    }
    return result
  }

  private nonisolated static func friendlyCodeString(for code: String) -> String {
    switch code {
    case "400 StaleCoordinates", "StaleCoordinates":
      return String(localized: "The conversation was out of date", comment: "Plain-language diagnostic reason.")
    case "429 RateLimited", "RateLimited":
      return String(localized: "The server was busy", comment: "Plain-language diagnostic reason.")
    case "502 UpstreamTimeout", "502":
      return String(localized: "The server took too long to respond", comment: "Plain-language diagnostic reason.")
    case "RecipientNotReady":
      return String(localized: "The recipient’s device wasn’t ready yet", comment: "Plain-language diagnostic reason.")
    case "ConversationAlreadyExists":
      return String(localized: "The conversation already exists", comment: "Plain-language diagnostic reason.")
    case "SecretReuse":
      return String(localized: "Messages arrived out of sync", comment: "Plain-language diagnostic reason.")
    case "GenerationMismatch":
      return String(localized: "Messages arrived out of order", comment: "Plain-language diagnostic reason.")
    default:
      return code
    }
  }

  private func loadRecords() {
    loadTask?.cancel()
    isLoading = true
    // Non-blocking read & export precompute off MainActor
    loadTask = Task.detached(priority: .userInitiated) {
      let fetched = MLSDiagnostics.recent(limit: 100)
      let exported = fetched.isEmpty ? "" : MLSDiagnostics.exportText()
      let indexed = Self.buildIndexedRecords(fetched)
      await MainActor.run {
        guard !Task.isCancelled else { return }
        self.records = indexed
        self.cachedExportText = exported
        self.isLoading = false
      }
    }
  }

  private func clearRecords() {
    loadTask?.cancel()
    MLSDiagnostics.clear()
    records = []
    expandedRecordIDs = []
    cachedExportText = ""
    isLoading = false
  }

  private func copyToClipboard() {
    PlatformApplication.copyToClipboard(cachedExportText)
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      showingCopiedToast = true
    }
    toastDismissTask?.cancel()
    toastDismissTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      Motion.withAnimation(Motion.exit, reduceMotion: reduceMotion) {
        showingCopiedToast = false
      }
    }
  }
}

// MARK: - Row View

private struct DiagnosticRecordRow: View {
  let item: IndexedDiagnosticRecord
  let isExpanded: Bool
  let onToggleExpand: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  private var record: MLSDiagnosticRecord { item.record }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Button(action: onToggleExpand) {
        VStack(alignment: .leading, spacing: Space.xs) {
          // Top line: Status Icon + Event Name + Time + Disclosure chevron
          HStack(alignment: .center, spacing: Space.sm) {
            eventIcon
              .catbirdSymbol(.inline)
              .accessibilityHidden(true)

            Text(eventTitle)
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(eventColor)
              .multilineTextAlignment(.leading)

            Spacer(minLength: Space.sm)

            Text(verbatim: item.formattedTime)
              .appFont(AppTextRole.caption2)
              .monospacedDigit()
              .foregroundStyle(catbirdTheme.text(.secondary))

            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
              .catbirdSymbol(.inline)
              .foregroundStyle(catbirdTheme.text(.tertiary))
              .accessibilityHidden(true)
          }

          // Reason
          Text(verbatim: item.friendlyCode)
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .multilineTextAlignment(.leading)

          // Failure-to-recovery pairing line
          if let pairing = item.pairing {
            HStack(spacing: Space.xs) {
              Image(
                systemName: pairing.role == .recoveryResolution
                  ? "arrow.turn.down.right"
                  : "checkmark.circle"
              )
              .catbirdSymbol(.inline)
              .foregroundStyle(catbirdTheme.semantic(.success))
              .accessibilityHidden(true)

              Text(verbatim: pairing.summary)
                .appFont(AppTextRole.caption2)
                .monospacedDigit()
                .foregroundStyle(catbirdTheme.semantic(.success))
            }
          }
        }
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(rowAccessibilityLabel)
      .accessibilityHint(
        Text(
          isExpanded
            ? "Collapse technical details"
            : "Expand technical code and conversation ID",
          comment: "VoiceOver hint on a diagnostic event row"
        )
      )

      if isExpanded {
        technicalDetailCard
      }
    }
    .padding(.vertical, Space.xs)
  }

  private var technicalDetailCard: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      technicalField(
        label: String(localized: "Technical Code", comment: "Label for technical error code in expanded diagnostic row"),
        value: record.code
      )

      if let conversationPrefix = record.conversationIDPrefix, !conversationPrefix.isEmpty {
        technicalField(
          label: String(localized: "Conversation ID", comment: "Label for short conversation ID prefix in expanded diagnostic row"),
          value: conversationPrefix
        )
      }

      if let epoch = record.epoch {
        technicalField(
          label: String(localized: "Epoch", comment: "Label for MLS epoch in expanded diagnostic row"),
          value: String(epoch)
        )
      }

      if let attempt = record.attempt {
        technicalField(
          label: String(localized: "Attempt", comment: "Label for retry attempt count in expanded diagnostic row"),
          value: String(attempt)
        )
      }

      if let retryAfter = record.retryAfter, retryAfter > 0 {
        technicalField(
          label: String(localized: "Retry After", comment: "Label for retry delay in expanded diagnostic row"),
          value: MLSDiagnosticInspector.formatRecoveryDuration(retryAfter)
        )
      }

      if let pairing = item.pairing {
        technicalField(
          label: String(localized: "Recovery Pairing", comment: "Label for failure-to-recovery pairing status"),
          value: pairing.summary
        )
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.md)
    .catbirdCard(.embed, radius: .sm)
    .accessibilityIdentifier("mls-diagnostics-detail-\(item.id)")
  }

  private func technicalField(label: String, value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
      Text(label)
        .appFont(AppTextRole.caption2)
        .foregroundStyle(catbirdTheme.text(.tertiary))

      Spacer(minLength: Space.sm)

      Text(verbatim: value)
        .appFont(AppTextRole.caption.monospaced())
        .monospacedDigit()
        .foregroundStyle(catbirdTheme.text(.primary))
        .textSelection(.enabled)
        .multilineTextAlignment(.trailing)
    }
  }

  private var rowAccessibilityLabel: String {
    var parts = ["\(eventTitle), \(item.friendlyCode), at \(item.formattedTime)"]
    if let pairing = item.pairing {
      parts.append(pairing.summary)
    }
    return parts.joined(separator: ", ")
  }

  // MARK: - Presentation Helpers

  private var eventTitle: String {
    switch record.event {
    case .sendFailed:
      return String(localized: "A message didn’t send", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .sendRecovered:
      return String(localized: "A message sent after a retry", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .streamPaused:
      return String(localized: "Live updates paused", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .streamResumed:
      return String(localized: "Live updates resumed", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .rejoinWaiting:
      return String(localized: "Waiting to rejoin a conversation", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .conversationLoadFailed:
      return String(localized: "A conversation didn’t load", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    case .decryptRefused:
      return String(localized: "A message couldn’t be opened", comment: "Encrypted chat diagnostic event, as a plain sentence.")
    }
  }

  private var eventColor: Color {
    switch record.event {
    case .sendFailed, .conversationLoadFailed, .decryptRefused:
      return catbirdTheme.semantic(.danger)
    case .streamPaused, .rejoinWaiting:
      return catbirdTheme.semantic(.warning)
    case .sendRecovered, .streamResumed:
      return catbirdTheme.semantic(.success)
    }
  }

  @ViewBuilder
  private var eventIcon: some View {
    switch record.event {
    case .sendFailed:
      Image(systemName: "exclamationmark.circle.fill")
        .foregroundStyle(catbirdTheme.semantic(.danger))
    case .sendRecovered:
      Image(systemName: "checkmark.circle.fill")
        .foregroundStyle(catbirdTheme.semantic(.success))
    case .streamPaused:
      Image(systemName: "pause.circle.fill")
        .foregroundStyle(catbirdTheme.semantic(.warning))
    case .streamResumed:
      Image(systemName: "play.circle.fill")
        .foregroundStyle(catbirdTheme.semantic(.success))
    case .rejoinWaiting:
      Image(systemName: "clock.arrow.circlepath")
        .foregroundStyle(catbirdTheme.semantic(.warning))
    case .conversationLoadFailed:
      Image(systemName: "xmark.octagon.fill")
        .foregroundStyle(catbirdTheme.semantic(.danger))
    case .decryptRefused:
      Image(systemName: "lock.slash.fill")
        .foregroundStyle(catbirdTheme.semantic(.danger))
    }
  }
}

private struct MLSChatDiagnosticsInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.navigationBarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

