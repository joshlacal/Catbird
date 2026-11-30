//
//  MLSChatDiagnosticsView.swift
//  Catbird
//
//  Diagnostics view for encrypted chat events, failures, and coordinates.
//

import CatbirdMLSCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

private struct DiagnosticMetadataTag: Equatable, Sendable {
  let label: String
  let value: String
}

private struct IndexedDiagnosticRecord: Identifiable, Equatable, Sendable {
  let id: String
  let record: MLSDiagnosticRecord
  let formattedTime: String
  let friendlyCode: String
  let tags: [DiagnosticMetadataTag]
}

/// View displaying recent MLS encrypted chat diagnostic records
struct MLSChatDiagnosticsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var records: [IndexedDiagnosticRecord] = []
  @State private var cachedExportText = ""
  @State private var isLoading = false
  @State private var showingCopiedToast = false
  @State private var loadTask: Task<Void, Never>?
  @State private var toastDismissTask: Task<Void, Never>?

  var body: some View {
    ResponsiveContentView {
      List {
        headerSection

        if records.isEmpty && !isLoading {
          emptyStateSection
        } else {
          recordsSection
        }
      }
    }
    .navigationTitle("Chat Diagnostics")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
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
            clearRecords()
          } label: {
            Label("Clear Trail", systemImage: "trash")
          }
          .disabled(records.isEmpty)
        } label: {
          Image(systemName: "ellipsis.circle")
        }
      }
    }
    .overlay(alignment: .bottom) {
      if showingCopiedToast {
        toastView
          .transition(.move(edge: .bottom).combined(with: .opacity))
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
      VStack(alignment: .leading, spacing: 6) {
        Text("Recent encrypted chat activity, recovery events, and delivery errors. No message content, keys, or tokens are ever recorded.")
          .foregroundStyle(.secondary)
          .appFont(AppTextRole.caption)

        if !records.isEmpty {
          HStack {
            Text("\(records.count) events recorded", comment: "Count of diagnostic events recorded for MLS encrypted chat.")
              .appFont(AppTextRole.caption2)
              .foregroundStyle(.tertiary)
            Spacer()
            ShareLink(item: cachedExportText) {
              Label("Export", systemImage: "square.and.arrow.up")
                .appFont(AppTextRole.caption2)
            }
          }
          .padding(.top, 2)
        }
      }
      .padding(.vertical, 2)
    }
  }

  private var emptyStateSection: some View {
    Section {
      VStack(spacing: 12) {
        Image(systemName: "checkmark.shield.fill")
          .appFont(size: 36)
          .foregroundStyle(.green)
          .padding(.top, 16)

        Text("No Diagnostic Events")
          .appFont(AppTextRole.headline)

        Text("Encrypted chat is healthy. No delivery failures, coordination errors, or recovery pauses have been recorded.")
          .multilineTextAlignment(.center)
          .foregroundStyle(.secondary)
          .appFont(AppTextRole.caption)
          .padding(.horizontal)
          .padding(.bottom, 16)
      }
      .frame(maxWidth: .infinity)
      .listRowBackground(Color.clear)
    }
  }

  private var recordsSection: some View {
    Section("Recent Events") {
      ForEach(records) { item in
        DiagnosticRecordRow(item: item)
      }
    }
  }

  // MARK: - Toast

  private var toastView: some View {
    Text("Copied to clipboard")
      .appFont(AppTextRole.subheadline).fontWeight(.bold)
      .foregroundStyle(.white)
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .background(.black.opacity(0.8), in: Capsule())
      .padding(.bottom, 24)
  }

  // MARK: - Data Operations (Off Main-Actor Buffer Read)

  private nonisolated static func buildIndexedRecords(_ raw: [MLSDiagnosticRecord]) -> [IndexedDiagnosticRecord] {
    var result: [IndexedDiagnosticRecord] = []
    result.reserveCapacity(raw.count)
    for (idx, record) in raw.enumerated() {
      let friendly = friendlyCodeString(for: record.code)
      let tags = makeMetadataTags(for: record)
      let timeLabel = record.occurredAt.formatted(date: .omitted, time: .shortened)
      let stableID = "\(Int64(record.occurredAt.timeIntervalSince1970 * 1_000))-\(record.event.rawValue)-\(record.code)-\(idx)"
      result.append(
        IndexedDiagnosticRecord(
          id: stableID,
          record: record,
          formattedTime: timeLabel,
          friendlyCode: friendly,
          tags: tags
        )
      )
    }
    return result
  }

  private nonisolated static func friendlyCodeString(for code: String) -> String {
    switch code {
    case "400 StaleCoordinates", "StaleCoordinates":
      return "Stale Coordinates (outdated group state)"
    case "429 RateLimited", "RateLimited":
      return "Rate Limited (gateway busy)"
    case "502 UpstreamTimeout", "502":
      return "Gateway Timeout (502)"
    case "RecipientNotReady":
      return "Recipient Not Ready (peer device key missing)"
    case "ConversationAlreadyExists":
      return "Conversation Already Exists"
    case "SecretReuse":
      return "Secret Reuse (stream desync)"
    case "GenerationMismatch":
      return "Generation Mismatch (sequence collision)"
    default:
      return code
    }
  }

  private nonisolated static func makeMetadataTags(for record: MLSDiagnosticRecord) -> [DiagnosticMetadataTag] {
    var tags: [DiagnosticMetadataTag] = []
    if let convo = record.conversationIDPrefix, !convo.isEmpty {
      tags.append(DiagnosticMetadataTag(label: "convo", value: String(convo.prefix(8))))
    }
    if let epoch = record.epoch {
      tags.append(DiagnosticMetadataTag(label: "epoch", value: "\(epoch)"))
    }
    if let gen = record.generation {
      tags.append(DiagnosticMetadataTag(label: "gen", value: "\(gen)"))
    }
    if let sv = record.stateVersion {
      tags.append(DiagnosticMetadataTag(label: "stateVer", value: "\(sv)"))
    }
    if let attempt = record.attempt {
      tags.append(DiagnosticMetadataTag(label: "attempt", value: "#\(attempt)"))
    }
    if let retry = record.retryAfter, retry > 0 {
      let formattedRetry = retry.formatted(.number.precision(.fractionLength(1)))
      tags.append(DiagnosticMetadataTag(label: "retryIn", value: "\(formattedRetry)s"))
    }
    return tags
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
    cachedExportText = ""
    isLoading = false
  }

  private func copyToClipboard() {
    #if canImport(UIKit)
    UIPasteboard.general.string = cachedExportText
    #endif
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

  private var record: MLSDiagnosticRecord { item.record }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      // Top line: Status Icon + Event Name + Time
      HStack(alignment: .center, spacing: 6) {
        eventIcon
          .appFont(AppTextRole.caption)

        Text(eventTitle)
          .appFont(AppTextRole.subheadline).fontWeight(.semibold)
          .foregroundStyle(eventColor)

        Spacer()

        Text(verbatim: item.formattedTime)
          .appFont(AppTextRole.caption2)
          .foregroundStyle(.secondary)
      }

      // Code / Reason
      HStack(alignment: .top, spacing: 4) {
        Text("Code:")
          .appFont(AppTextRole.caption2).fontWeight(.medium)
          .foregroundStyle(.secondary)
        Text(verbatim: item.friendlyCode)
          .appFont(AppTextRole.caption2).monospaced()
          .foregroundStyle(.primary)
          .textSelection(.enabled)
      }

      // Metadata Grid / Badges
      if !item.tags.isEmpty {
        FlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
          ForEach(item.tags, id: \.label) { tag in
            HStack(spacing: 3) {
              Text(tag.label)
                .appFont(size: 10, weight: .medium)
                .foregroundStyle(.secondary)
              Text(verbatim: tag.value)
                .appFont(size: 10, weight: .semibold).monospaced()
                .foregroundStyle(.primary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.12), in: Radius.xs.shape)
          }
        }
      }
    }
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(eventTitle), code \(item.friendlyCode), at \(item.formattedTime)")
  }

  // MARK: - Presentation Helpers

  private var eventTitle: String {
    switch record.event {
    case .sendFailed:
      return String(localized: "Send Failed", comment: "MLS chat diagnostic event title.")
    case .sendRecovered:
      return String(localized: "Send Recovered", comment: "MLS chat diagnostic event title.")
    case .streamPaused:
      return String(localized: "Stream Paused", comment: "MLS chat diagnostic event title.")
    case .streamResumed:
      return String(localized: "Stream Resumed", comment: "MLS chat diagnostic event title.")
    case .rejoinWaiting:
      return String(localized: "Rejoin Waiting", comment: "MLS chat diagnostic event title.")
    case .conversationLoadFailed:
      return String(localized: "Load Failed", comment: "MLS chat diagnostic event title.")
    case .decryptRefused:
      return String(localized: "Decryption Refused", comment: "MLS chat diagnostic event title.")
    }
  }

  private var eventColor: Color {
    switch record.event {
    case .sendFailed, .conversationLoadFailed, .decryptRefused:
      return .red
    case .streamPaused, .rejoinWaiting:
      return .orange
    case .sendRecovered, .streamResumed:
      return .green
    }
  }

  @ViewBuilder
  private var eventIcon: some View {
    switch record.event {
    case .sendFailed:
      Image(systemName: "exclamationmark.circle.fill")
        .foregroundStyle(.red)
    case .sendRecovered:
      Image(systemName: "checkmark.circle.fill")
        .foregroundStyle(.green)
    case .streamPaused:
      Image(systemName: "pause.circle.fill")
        .foregroundStyle(.orange)
    case .streamResumed:
      Image(systemName: "play.circle.fill")
        .foregroundStyle(.green)
    case .rejoinWaiting:
      Image(systemName: "clock.arrow.circlepath")
        .foregroundStyle(.orange)
    case .conversationLoadFailed:
      Image(systemName: "xmark.octagon.fill")
        .foregroundStyle(.red)
    case .decryptRefused:
      Image(systemName: "lock.slash.fill")
        .foregroundStyle(.red)
    }
  }
}

