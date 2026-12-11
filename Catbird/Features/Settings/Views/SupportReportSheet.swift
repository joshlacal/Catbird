import SwiftUI

/// Cross-platform in-app support handoff sheet that assembles a redacted diagnostic bundle
/// (device metadata, optional OSLogStore logs, and optional MLS chat diagnostics) for sharing
/// with Catbird Support.
struct SupportReportSheet: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var viewModel: SupportDiagnosticsViewModel
  @State private var isPreviewExpanded: Bool = false

  @MainActor
  init(
    mlsRuntimeAllowed: Bool,
    initialCategory: SupportIssueCategory = .general,
    defaultIncludeMLSDiagnostics: Bool = false
  ) {
    self._viewModel = State(
      initialValue: SupportDiagnosticsViewModel(
        mlsRuntimeAllowed: mlsRuntimeAllowed,
        initialCategory: initialCategory,
        defaultIncludeMLSDiagnostics: defaultIncludeMLSDiagnostics
      )
    )
  }

  @MainActor
  init(viewModel: SupportDiagnosticsViewModel) {
    self._viewModel = State(initialValue: viewModel)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          privacyNoticeCard
          issueDetailsCard
          deviceSummaryCard
          attachmentsCard
          handoffActionsSection
        }
        .padding(Space.screenMargin)
      }
      .navigationTitle("Report a Problem")
      .modifier(SupportReportInlineTitleModifier())
      .catbirdSheetToolbar(cancelTitle: "Done", onCancel: { dismiss() })
    }
    .modifier(SupportReportMacFrameModifier())
    .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
    .task {
      viewModel.rebuildBundle()
    }
    .onChange(of: viewModel.selectedCategory) { _, _ in
      viewModel.rebuildBundle()
    }
    .onChange(of: viewModel.includeSystemLogs) { _, _ in
      viewModel.rebuildBundle()
    }
    .onChange(of: viewModel.includeMLSDiagnostics) { _, _ in
      viewModel.rebuildBundle()
    }
    .onChange(of: viewModel.logTimeRange) { _, _ in
      viewModel.rebuildBundle()
    }
    .onChange(of: viewModel.userNotes) { _, _ in
      viewModel.rebuildBundle()
    }
    .onDisappear {
      viewModel.cancelPendingWork()
    }
  }

  // MARK: - Sections

  private var privacyNoticeCard: some View {
    HStack(alignment: .top, spacing: Space.md) {
      Image(systemName: "lock.shield")
        .appFont(AppTextRole.headline)
        .foregroundStyle(catbirdTheme.semantic(.info))
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.xs) {
        Text("Prepared on This Device")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)

        Text("Nothing is uploaded automatically. Account DIDs, tokens, authorization headers, session cookies, and private message contents are redacted before you share.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.md)
    .catbirdCard(.notice(.info))
  }

  private var issueDetailsCard: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Text("What Went Wrong?")
        .appFont(AppTextRole.headline)
        .foregroundStyle(catbirdTheme.text(.primary))

      VStack(alignment: .leading, spacing: Space.xs) {
        Text("Category")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))

        Picker("Category", selection: $viewModel.selectedCategory) {
          ForEach(SupportIssueCategory.allCases) { category in
            Text(category.title).tag(category)
          }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
      }

      VStack(alignment: .leading, spacing: Space.xs) {
        Text("Details (Optional)")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))

        TextField(
          "Steps to reproduce or what you expected to happen",
          text: $viewModel.userNotes,
          axis: .vertical
        )
        .appFont(AppTextRole.body)
        .lineLimit(3...6)
        .padding(Space.sm)
        .background(catbirdTheme.surface(.card))
        .catbirdClip(.sm)
        .overlay {
          Radius.sm.shape
            .strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .catbirdCard(.panel)
  }

  private var deviceSummaryCard: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .center, spacing: Space.sm) {
        Text("Device & App Summary")
          .appFont(AppTextRole.headline)
          .foregroundStyle(catbirdTheme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)

        Spacer(minLength: Space.sm)

        Button {
          Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
            viewModel.copySummary()
          }
        } label: {
          Label(
            viewModel.didCopySummary ? "Copied" : "Copy Summary",
            systemImage: viewModel.didCopySummary ? "checkmark" : "doc.on.doc"
          )
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
        .accessibilityIdentifier("support.copySummary")
      }

      VStack(alignment: .leading, spacing: Space.sm) {
        summaryRow(label: "App Version", value: viewModel.environmentInfo.appVersion)
        summaryRow(label: "Platform", value: viewModel.environmentInfo.platform)
        summaryRow(label: "OS Version", value: viewModel.environmentInfo.osVersion)
        summaryRow(label: "Device Model", value: viewModel.environmentInfo.deviceModel)
        summaryRow(
          label: "Encrypted Chat",
          value: viewModel.environmentInfo.mlsRuntimeAllowed
            ? String(localized: "Enabled", comment: "MLS runtime enabled status in support summary.")
            : String(localized: "Disabled", comment: "MLS runtime disabled status in support summary.")
        )
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .catbirdCard(.panel)
  }

  private var attachmentsCard: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Text("Diagnostic Bundle")
        .appFont(AppTextRole.headline)
        .foregroundStyle(catbirdTheme.text(.primary))

      Toggle(isOn: $viewModel.includeSystemLogs) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text("Include Recent App Logs")
            .appFont(AppTextRole.body)
            .foregroundStyle(catbirdTheme.text(.primary))
          Text("Redacted OSLog entries from this session")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .accessibilityIdentifier("support.toggleSystemLogs")

      if viewModel.includeSystemLogs {
        HStack(spacing: Space.sm) {
          Text("Log Window")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))

          Spacer(minLength: Space.sm)

          Picker("Log Window", selection: $viewModel.logTimeRange) {
            ForEach(LogTimeRange.allCases, id: \.self) { range in
              Text(range.displayName).tag(range)
            }
          }
          .pickerStyle(.menu)
          .labelsHidden()
          .frame(minHeight: ControlHeight.minHitTarget)
        }
      }

      if viewModel.canIncludeMLSDiagnostics {
        Toggle(isOn: $viewModel.includeMLSDiagnostics) {
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text("Include Encrypted Chat Diagnostics")
              .appFont(AppTextRole.body)
              .foregroundStyle(catbirdTheme.text(.primary))
            Text("Recent encrypted chat errors and recovery events without message content")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(minHeight: ControlHeight.minHitTarget)
        .accessibilityIdentifier("support.toggleMLSDiagnostics")
      }

      bundleStatusRow
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .catbirdCard(.panel)
  }

  @ViewBuilder
  private var bundleStatusRow: some View {
    if viewModel.isBuilding && viewModel.bundleFile == nil {
      HStack(spacing: Space.sm) {
        ProgressView()
        Text("Preparing redacted diagnostic bundle…")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
      }
    } else if let bundle = viewModel.bundleFile {
      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(spacing: Space.sm) {
          Image(systemName: "doc.text.fill")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.accentText)
            .accessibilityHidden(true)

          Text(bundleStatusDescription(for: bundle))
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)

          Spacer(minLength: Space.xs)

          Button {
            Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
              isPreviewExpanded.toggle()
            }
          } label: {
            Text(isPreviewExpanded ? "Hide Preview" : "Preview")
          }
          .buttonStyle(.catbird(.quiet, size: .sm))
        }

        if isPreviewExpanded {
          ScrollView([.horizontal, .vertical]) {
            Text(verbatim: bundle.text)
              .appFont(AppTextRole.caption.monospaced())
              .foregroundStyle(catbirdTheme.text(.secondary))
              .textSelection(.enabled)
              .padding(Space.sm)
          }
          .frame(maxHeight: 220)
          .background(catbirdTheme.surface(.card))
          .catbirdClip(.sm)
          .overlay {
            Radius.sm.shape
              .strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1)
          }
        }
      }
    }
  }

  private var handoffActionsSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if let bundle = viewModel.bundleFile {
        ShareLink(
          item: bundle,
          preview: SharePreview(bundle.filename, image: Image(systemName: "doc.text"))
        ) {
          Label("Share Diagnostic Bundle (.txt)", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
        .accessibilityIdentifier("support.shareBundle")
      } else {
        Button {} label: {
          Label("Preparing Diagnostic Bundle…", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: true))
        .disabled(true)
      }

      if let supportURL = viewModel.supportWebURL {
        Button {
          openURL(supportURL)
        } label: {
          Label("Open Catbird Support", systemImage: "arrow.up.right.square")
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        .accessibilityIdentifier("support.openSupportURL")
      }

      if let mailtoURL = viewModel.supportMailtoURL {
        Button {
          openURL(mailtoURL)
        } label: {
          Label("Email Catbird Support", systemImage: "envelope")
        }
        .buttonStyle(.catbird(.outline, size: .md, fullWidth: true))
        .accessibilityIdentifier("support.emailSupport")
      }
    }
  }

  // MARK: - Helpers

  private func summaryRow(label: LocalizedStringKey, value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
      Text(label)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
      Spacer(minLength: Space.sm)
      Text(verbatim: value)
        .appFont(AppTextRole.footnote.weight(.medium))
        .foregroundStyle(catbirdTheme.text(.primary))
        .multilineTextAlignment(.trailing)
        .textSelection(.enabled)
    }
    .accessibilityElement(children: .combine)
  }

  private func bundleStatusDescription(for bundle: DiagnosticsBundleFile) -> String {
    var parts: [String] = []
    if viewModel.includeSystemLogs {
      parts.append(
        String(
          localized: "\(bundle.systemLogLineCount) redacted log entries",
          comment: "Count of redacted OSLog entries included in the diagnostic bundle."
        )
      )
    }
    if bundle.includedMLSDiagnostics {
      parts.append(
        String(
          localized: "encrypted chat trail",
          comment: "Label indicating MLS chat diagnostics are included in the bundle."
        )
      )
    }
    if parts.isEmpty {
      return String(
        localized: "Device summary ready to export.",
        comment: "Status text when diagnostic bundle contains device summary only."
      )
    }
    return String(
      localized: "Includes device summary and \(parts.joined(separator: ", ")).",
      comment: "Status text listing sections included in the diagnostic bundle."
    )
  }
}

// MARK: - Platform ViewModifiers

private struct SupportReportInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

private struct SupportReportMacFrameModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
    content.frame(minWidth: 480, minHeight: 560)
    #else
    content
    #endif
  }
}

#if DEBUG
#Preview("SupportReportSheet") {
  SupportReportSheet(mlsRuntimeAllowed: true)
}
#endif
