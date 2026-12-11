//
//  MLSChatDiagnosticsView.swift
//  Catbird
//
//  Diagnostics view for encrypted chat events and failures. The technical code and short
//  conversation ID are kept only in the exported text.
//

import CatbirdMLSCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

private struct IndexedDiagnosticRecord: Identifiable, Equatable, Sendable {
  let id: String
  let record: MLSDiagnosticRecord
  let formattedTime: String
  let friendlyCode: String
}

/// View displaying recent MLS encrypted chat diagnostic records
struct MLSChatDiagnosticsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var records: [IndexedDiagnosticRecord] = []
  @State private var cachedExportText = ""
  @State private var isLoading = false
  @State private var showingCopiedToast = false
  @State private var showingClearConfirmation = false
  @State private var showingSupportSheet = false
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
        Text("Recent encrypted chat problems and recoveries on this device. Message content, keys, and tokens are never recorded. Sharing the export adds each event’s technical code and a short conversation ID, for support.")
          .foregroundStyle(.secondary)
          .appFont(AppTextRole.caption)

        Button {
          showingSupportSheet = true
        } label: {
          Label("Report a Problem", systemImage: "ladybug")
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
        .padding(.top, Space.xs)

        if !records.isEmpty {
          HStack {
            Text("\(records.count) events", comment: "Count of diagnostic events recorded for encrypted chat.")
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
        Image(systemName: "stethoscope")
          .appFont(size: 36)
          .foregroundStyle(.secondary)
          .padding(.top, Space.lg)

        Text("No Events")
          .appFont(AppTextRole.headline)

        Text("No problems are recorded on this device.")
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
      let timeLabel = record.occurredAt.formatted(date: .omitted, time: .shortened)
      let stableID = "\(Int64(record.occurredAt.timeIntervalSince1970 * 1_000))-\(record.event.rawValue)-\(record.code)-\(idx)"
      result.append(
        IndexedDiagnosticRecord(
          id: stableID,
          record: record,
          formattedTime: timeLabel,
          friendlyCode: friendly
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

      // Reason
      Text(verbatim: item.friendlyCode)
        .appFont(AppTextRole.caption)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
    }
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(eventTitle), \(item.friendlyCode), at \(item.formattedTime)")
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

private struct MLSChatDiagnosticsInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.navigationBarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

