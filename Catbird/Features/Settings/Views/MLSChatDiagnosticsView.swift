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
        diagnosticsToolbarMenu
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
      Text(
        "This deletes the recorded events from this device. This can’t be undone. Anything you already shared or copied isn’t affected."
      )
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

  private var diagnosticsToolbarMenu: some View {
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

// MARK: - Sections & Data Operations

extension MLSChatDiagnosticsView {
  private var headerSection: some View {
    Section {
      VStack(alignment: .leading, spacing: Space.sm) {
        Text(
          "Recent encrypted chat problems and recoveries on this device. Message content, keys, and tokens are never recorded. Tap any event to inspect its technical code and short conversation ID."
        )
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

  private nonisolated static func buildIndexedRecords(_ raw: [MLSDiagnosticRecord]) -> [IndexedDiagnosticRecord] {
    let pairings = MLSDiagnosticInspector.computePairings(for: raw)
    var result: [IndexedDiagnosticRecord] = []
    result.reserveCapacity(raw.count)
    for (idx, record) in raw.enumerated() {
      let friendly = friendlyCodeString(for: record.code)
      let timeLabel = record.occurredAt.formatted(date: .omitted, time: .shortened)
      let timestampMs = Int64(record.occurredAt.timeIntervalSince1970 * 1_000)
      let stableID = "\(timestampMs)-\(record.event.rawValue)-\(record.code)-\(idx)"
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

private struct MLSChatDiagnosticsInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
