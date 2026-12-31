import SwiftUI

// MARK: - Severity Filter

enum SystemLogSeverityFilter: String, CaseIterable, Identifiable {
  case all
  case error
  case notice
  case info
  case debug

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all:
      return String(localized: "All", comment: "System log severity filter chip showing all entries.")
    case .error:
      return String(localized: "Error", comment: "System log severity filter chip showing errors and faults.")
    case .notice:
      return String(localized: "Notice", comment: "System log severity filter chip showing notices.")
    case .info:
      return String(localized: "Info", comment: "System log severity filter chip showing informational entries.")
    case .debug:
      return String(localized: "Debug", comment: "System log severity filter chip showing debug entries.")
    }
  }

  func matches(_ level: LogLevel) -> Bool {
    switch self {
    case .all: return true
    case .error: return level == .error || level == .fault
    case .notice: return level == .notice
    case .info: return level == .info
    case .debug: return level == .debug
    }
  }
}

// MARK: - Interactive Status Strip

struct SystemLogStatusBarView: View {
  let filteredCount: Int
  let isLoading: Bool
  let timeRange: LogTimeRange
  let exportText: String
  let onSelectTimeRange: (LogTimeRange) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.sm) {
      Text("\(filteredCount) entries", comment: "Count of filtered system log entries shown in the status bar.")
        .appFont(AppTextRole.caption, monospacedDigits: true)
        .foregroundStyle(theme.text(.secondary))

      Text(verbatim: "·")
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.tertiary))
        .accessibilityHidden(true)

      Menu {
        ForEach(LogTimeRange.allCases, id: \.self) { range in
          Button {
            onSelectTimeRange(range)
          } label: {
            if range == timeRange {
              Label(range.displayName, systemImage: "checkmark")
            } else {
              Text(range.displayName)
            }
          }
        }
      } label: {
        HStack(spacing: Space.xs) {
          Text(timeRange.displayName)
          Image(systemName: "chevron.up.chevron.down")
            .catbirdSymbol(.inline)
        }
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }

      if isLoading {
        ProgressView()
          .controlSize(.small)
      }

      Spacer()

      ShareLink(item: exportText) {
        Label("Export", systemImage: "square.and.arrow.up")
          .appFont(AppTextRole.footnote, weight: .medium)
          .foregroundStyle(filteredCount == 0 ? theme.text(.disabled) : theme.accentText)
          .frame(minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .disabled(filteredCount == 0)
    }
    .padding(.horizontal, Space.screenMargin)
  }
}

// MARK: - Empty, Error, and Loading States

struct SystemLogEmptyStateView: View {
  let isLoading: Bool
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: Space.lg) {
      if isLoading {
        ProgressView("Loading logs…")
      } else {
        Image(systemName: "doc.text.magnifyingglass")
          .catbirdSymbol(.hero)
          .foregroundStyle(theme.text(.secondary))

        Text("No Log Entries")
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))

        Text("Nothing matches the current filters. Change the filters or refresh to look again.")
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)
      }
    }
    .padding(Space.screenMargin)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct SystemLogErrorView: View {
  let error: Error
  let onRetry: () async -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: Space.lg) {
      Image(systemName: "exclamationmark.triangle")
        .catbirdSymbol(.hero)
        .foregroundStyle(theme.semantic(.warning))

      Text("Couldn’t Load Logs")
        .appFont(AppTextRole.headline)
        .foregroundStyle(theme.text(.primary))

      Text(
        UserFacingError.message(
          for: error,
          action: String(localized: "load system logs", comment: "Action phrase when loading system logs fails")
        )
          ?? String(
            localized: "Couldn’t load system logs. Try again.",
            comment: "Fallback error when loading system logs fails"
          )
      )
      .appFont(AppTextRole.body)
      .foregroundStyle(theme.text(.secondary))
      .multilineTextAlignment(.center)

      Button("Retry") {
        Task { await onRetry() }
      }
      .buttonStyle(.catbird(.primary))
    }
    .padding(Space.screenMargin)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct SystemLogLoadingView: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: Space.lg) {
      ProgressView()
        .controlSize(.large)

      Text("Loading logs…")
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.secondary))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// MARK: - Log Entry Row & Detail

struct SystemLogEntryRow: View {
  let entry: LogEntry
  let onTap: () -> Void
  @Environment(\.catbirdTheme) private var theme

  private var severityColor: Color {
    entry.level.semanticColor(in: theme)
  }

  var body: some View {
    Button(action: onTap) {
      VStack(alignment: .leading, spacing: Space.xs) {
        HStack(spacing: Space.xs) {
          Image(systemName: entry.level.systemImage)
            .catbirdSymbol(.inline)
            .foregroundStyle(severityColor)
            .accessibilityHidden(true)

          Text(entry.level.displayName)
            .appFont(AppTextRole.caption, weight: .semibold)
            .foregroundStyle(severityColor)

          Spacer()

          Text(entry.formattedTimestamp)
            .appFont(AppTextRole.caption, design: .monospaced, monospacedDigits: true)
            .foregroundStyle(theme.text(.secondary))
        }

        Text(entry.message)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
          .lineLimit(3)
          .multilineTextAlignment(.leading)

        Text(verbatim: "\(entry.subsystem) · \(entry.category)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
      }
      .padding(.vertical, Space.xs)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

struct SystemLogDetailView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  let logEntry: LogEntry

  private var severityColor: Color {
    logEntry.level.semanticColor(in: theme)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.xs) {
              Image(systemName: logEntry.level.systemImage)
                .catbirdSymbol(.compact)
                .foregroundStyle(severityColor)
              Text(logEntry.level.displayName)
                .appFont(AppTextRole.headline)
                .foregroundStyle(severityColor)
              Spacer()
            }

            Text(logEntry.fullTimestamp)
              .appFont(AppTextRole.body, monospacedDigits: true)
              .foregroundStyle(theme.text(.secondary))
          }

          VStack(alignment: .leading, spacing: Space.xs) {
            Text("Message")
              .appFont(AppTextRole.subheadline, weight: .semibold)
              .foregroundStyle(theme.text(.primary))

            Text(logEntry.message)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
              .textSelection(.enabled)
          }

          VStack(alignment: .leading, spacing: Space.sm) {
            Text("Metadata")
              .appFont(AppTextRole.subheadline, weight: .semibold)
              .foregroundStyle(theme.text(.primary))

            SystemLogDetailRow(label: "Subsystem", value: logEntry.subsystem)
            SystemLogDetailRow(label: "Category", value: logEntry.category)
            SystemLogDetailRow(label: "Process", value: logEntry.process)
            SystemLogDetailRow(label: "Thread", value: String(logEntry.thread))
          }
        }
        .padding(Space.screenMargin)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Log Entry")
      .modifier(SystemLogInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Button("Done") {
            dismiss()
          }
        }
      }
    }
  }
}

private struct SystemLogDetailRow: View {
  let label: LocalizedStringKey
  let value: String
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.sm) {
      Text(label)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
        .frame(minWidth: 80, alignment: .leading)

      Text(value)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.primary))
        .textSelection(.enabled)

      Spacer()
    }
  }
}

struct SystemLogInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

extension LogLevel {
  fileprivate func semanticColor(in theme: CatbirdThemeColors) -> Color {
    switch self {
    case .fault, .error:
      return theme.semantic(.danger)
    case .notice:
      return theme.semantic(.warning)
    case .info, .debug:
      return theme.text(.secondary)
    }
  }
}
