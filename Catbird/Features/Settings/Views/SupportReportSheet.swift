//
//  SupportReportSheet.swift
//  Catbird
//
//  Unified cross-platform in-app support handoff sheet that assembles a redacted
//  local diagnostic bundle with device metadata, OSLog entries, and optional
//  encrypted chat diagnostics.
//

import SwiftUI

struct SupportReportSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.openURL) private var openURL
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  @State private var viewModel: SupportDiagnosticsViewModel
  @State private var isPreviewExpanded = false

  @MainActor
  init(
    mlsRuntimeAllowed: Bool,
    initialCategory: DiagnosticProblemCategory = .general,
    defaultIncludeMLSDiagnostics: Bool = false,
    initialNotes: String = ""
  ) {
    self._viewModel = State(
      initialValue: SupportDiagnosticsViewModel(
        mlsRuntimeAllowed: mlsRuntimeAllowed,
        initialCategory: initialCategory,
        defaultIncludeMLSDiagnostics: defaultIncludeMLSDiagnostics,
        initialNotes: initialNotes
      )
    )
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          privacyNotice
          categorySection
          deviceSummarySection
          notesSection
          diagnosticsOptionsSection
          previewSection
          handoffActionsSection
        }
        .padding(Space.screenMargin)
        .catbirdMeasure(.form)
      }
      .background(theme.surface(.grouped))
      .navigationTitle("Report a Problem")
      .modifier(SupportReportSheetPlatformModifier())
      .catbirdSheetToolbar(cancelTitle: "Close", onCancel: { dismiss() })
    }
    .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
    .task {
      viewModel.rebuildBundle()
    }
    .onChange(of: viewModel.category) { _, _ in
      viewModel.rebuildBundle()
    }
    .onChange(of: viewModel.includeAppLogs) { _, _ in
      viewModel.rebuildBundle()
    }
    .onChange(of: viewModel.includeMLSDiagnostics) { _, _ in
      viewModel.rebuildBundle()
    }
    .onChange(of: viewModel.logTimeRange) { _, _ in
      viewModel.rebuildBundle()
    }
    .onDisappear {
      viewModel.cancelPendingTasks()
      viewModel.cleanupExportedFiles()
    }
  }

  // MARK: - Sections

  private var privacyNotice: some View {
    CatbirdNotice(
      tone: .info,
      title: "Prepared On This Device",
      message: "Account IDs, auth tokens, cookies, and private message contents are automatically redacted before anything is shown or shared."
    )
  }

  private var categorySection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "What Needs Help?",
        subtitle: "Choose the area closest to the problem."
      )

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(DiagnosticProblemCategory.allCases) { category in
            CatbirdChip(
              title: Text(verbatim: category.title),
              systemImage: category.systemImage,
              isSelected: viewModel.category == category,
              size: .md
            ) {
              Motion.withAnimation(MotionIntent.instant, reduceMotion: reduceMotion) {
                viewModel.category = category
              }
            }
          }
        }
        .padding(.vertical, Space.xs)
      }
    }
  }

  private var deviceSummarySection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Device Summary",
        subtitle: "Included automatically in your diagnostic bundle."
      )

      VStack(alignment: .leading, spacing: Space.sm) {
        summaryRow(label: "App Version", value: viewModel.environment.appVersion)
        summaryRow(label: "Platform", value: viewModel.environment.platform)
        summaryRow(label: "OS Version", value: viewModel.environment.osVersion)
        summaryRow(label: "Device Model", value: viewModel.environment.deviceModel)
        summaryRow(label: "Encrypted Chat", value: viewModel.environment.mlsStatusLabel)
      }
      .padding(Space.lg)
      .frame(maxWidth: .infinity, alignment: .leading)
      .catbirdCard(.embed)
    }
  }

  private var notesSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Optional Notes",
        subtitle: "Briefly describe what happened and any steps to reproduce it."
      )

      TextField(
        "What went wrong?",
        text: $viewModel.userNotes,
        axis: .vertical
      )
      .lineLimit(3...6)
      .appFont(AppTextRole.body)
      .foregroundStyle(theme.text(.primary))
      .padding(Space.md)
      .frame(minHeight: ControlHeight.minHitTarget, alignment: .topLeading)
      .catbirdCard(.embed)
      .onSubmit {
        viewModel.rebuildBundle()
      }
      .onChange(of: viewModel.userNotes) { _, _ in
        viewModel.scheduleNotesRebuild()
      }
    }
  }

  private var diagnosticsOptionsSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Diagnostic Attachments",
        subtitle: "Everything is generated locally and never uploaded automatically."
      )

      VStack(alignment: .leading, spacing: Space.md) {
        Toggle(isOn: $viewModel.includeAppLogs) {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text("Include Recent App Logs")
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
            Text("Recent redacted system log entries from Catbird on this device.")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(minHeight: ControlHeight.minHitTarget)

        if viewModel.includeAppLogs {
          HStack(spacing: Space.md) {
            Text("Time Window")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
            Spacer(minLength: Space.sm)
            Picker("Time Window", selection: $viewModel.logTimeRange) {
              ForEach(LogTimeRange.allCases, id: \.self) { range in
                Text(verbatim: range.displayName).tag(range)
              }
            }
            .labelsHidden()
            .frame(minHeight: ControlHeight.minHitTarget)
          }
        }

        if viewModel.isMLSRuntimeAllowed {
          Divider()

          Toggle(isOn: $viewModel.includeMLSDiagnostics) {
            VStack(alignment: .leading, spacing: Space.xs) {
              Text("Include Encrypted Chat Diagnostics")
                .appFont(AppTextRole.body)
                .foregroundStyle(theme.text(.primary))
              Text("Adds recent encrypted chat delivery and recovery events without message contents or keys.")
                .appFont(AppTextRole.footnote)
                .foregroundStyle(theme.text(.secondary))
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .frame(minHeight: ControlHeight.minHitTarget)
        }
      }
      .padding(Space.lg)
      .frame(maxWidth: .infinity, alignment: .leading)
      .catbirdCard(.embed)
    }
  }

  private var previewSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text("Bundle Preview")
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
            .accessibilityAddTraits(.isHeader)
          Text(previewSubtitle)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        Spacer(minLength: Space.sm)
        Button {
          Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
            isPreviewExpanded.toggle()
          }
        } label: {
          Text(isPreviewExpanded ? "Hide" : "Inspect")
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
      }

      if isPreviewExpanded {
        Group {
          if viewModel.isBuilding && viewModel.bundle == nil {
            HStack(spacing: Space.md) {
              ProgressView()
              Text("Preparing redacted diagnostic bundle…")
                .appFont(AppTextRole.footnote)
                .foregroundStyle(theme.text(.secondary))
            }
            .padding(Space.lg)
          } else {
            ScrollView {
              Text(verbatim: viewModel.bundle?.fullText ?? viewModel.summaryText)
                .appFont(AppTextRole.caption.monospaced())
                .foregroundStyle(theme.text(.primary))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.md)
            }
            .frame(maxHeight: 240)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .catbirdCard(.embed)
      }
    }
  }

  private var handoffActionsSection: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      CatbirdSectionHeader(
        "Share or Contact Support",
        subtitle: "Export the diagnostic file or copy your device summary before opening support."
      )

      if let feedback = viewModel.copyFeedback {
        CatbirdNotice(
          tone: .success,
          message: Text(verbatim: feedback.message)
        )
        .catbirdAnimation(MotionIntent.enter, value: viewModel.copyFeedback)
      }

      if let bundle = viewModel.bundle {
        ShareLink(
          item: bundle.file,
          preview: SharePreview(bundle.suggestedFilename, icon: Image(systemName: "doc.text"))
        ) {
          Label("Share Diagnostic File", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
      } else {
        Button {
          viewModel.rebuildBundle()
        } label: {
          Label("Preparing Diagnostic File…", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: true))
        .disabled(true)
      }

      if dynamicTypeSize.isAccessibilitySize {
        VStack(spacing: Space.sm) {
          copyActionButtons
        }
      } else {
        HStack(spacing: Space.sm) {
          copyActionButtons
        }
      }

      if let supportWebURL = viewModel.supportHandoffURL {
        Button {
          viewModel.copySummaryToClipboard()
          openURL(supportWebURL)
        } label: {
          Label("Open Catbird Support", systemImage: "arrow.up.right.square")
        }
        .buttonStyle(.catbird(.outline, size: .md, fullWidth: true))
        .accessibilityHint("Copies summary and opens outside Catbird")
      }

      if let mailtoURL = viewModel.supportMailtoURL {
        Button {
          openURL(mailtoURL)
        } label: {
          Label("Email Catbird Support", systemImage: "envelope")
        }
        .buttonStyle(.catbird(.outline, size: .md, fullWidth: true))
        .accessibilityHint("Opens your mail app")
      }
    }
  }

  // MARK: - Helpers

  @ViewBuilder
  private var copyActionButtons: some View {
    Button {
      viewModel.copySummaryToClipboard()
    } label: {
      Label("Copy Summary", systemImage: "doc.on.doc")
    }
    .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))

    Button {
      viewModel.copyFullBundleToClipboard()
    } label: {
      Label("Copy Full Bundle", systemImage: "doc.plaintext")
    }
    .buttonStyle(.catbird(.muted, size: .md, fullWidth: true))
    .disabled(viewModel.bundle == nil)
  }

  private var previewSubtitle: String {
    if viewModel.isBuilding {
      return String(localized: "Refreshing redacted diagnostics…", comment: "Status subtitle while building diagnostic bundle.")
    }
    guard let bundle = viewModel.bundle else {
      return String(localized: "Ready to generate diagnostic bundle.", comment: "Status subtitle before bundle is built.")
    }
    if bundle.includedMLSDiagnostics {
      return String(
        localized: "\(bundle.appLogLineCount) redacted log lines plus encrypted chat trail.",
        comment: "Summary of included diagnostic bundle contents."
      )
    }
    return String(
      localized: "\(bundle.appLogLineCount) redacted log lines ready to share.",
      comment: "Summary of included diagnostic bundle contents."
    )
  }

  private func summaryRow(label: LocalizedStringKey, value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
      Text(label)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
      Spacer(minLength: Space.sm)
      Text(verbatim: value)
        .appFont(AppTextRole.subheadline.weight(.medium))
        .foregroundStyle(theme.text(.primary))
        .multilineTextAlignment(.trailing)
    }
    .accessibilityElement(children: .combine)
  }
}

private struct SupportReportSheetPlatformModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #elseif os(macOS)
    content.frame(minWidth: 520, minHeight: 560)
    #else
    content
    #endif
  }
}

#Preview("SupportReportSheet") {
  SupportReportSheet(mlsRuntimeAllowed: true)
}
