//
//  SupportReportSheet+Handoff.swift
//  Catbird
//
//  Share, copy, and support handoff action controls for SupportReportSheet.
//

import SwiftUI

extension SupportReportSheet {
  var handoffActionsSection: some View {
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
}
