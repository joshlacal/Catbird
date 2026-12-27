#if os(iOS)
  import SwiftUI
  import UIKit

  final class DarkAltTextHostingController<Content: View>: UIHostingController<Content> {
    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      // Ensure UIKit's sheet/popover chrome (including the drag grabber) uses dark mode
      // even when the underlying app window is in Light Mode.
      overrideUserInterfaceStyle = .dark
      presentationController?.traitOverrides.userInterfaceStyle = .dark
      presentationController?.containerView?.overrideUserInterfaceStyle = .dark
    }
  }

  struct DarkAltTextSheetView: View {
    let altText: String
    let isPad: Bool

    @Environment(\.catbirdTheme) private var theme
    @State private var didCopy = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
      if isPad {
        AltTextPreviewView(altText: altText, presentationMode: .popover)
          .foregroundStyle(theme.text(.primary))
          .background(theme.surface(.elevated))
      } else {
        VStack(alignment: .leading, spacing: 0) {
          sheetHeader
          CatbirdHairline(extent: .fullWidth)
          AltTextPreviewView(altText: altText, presentationMode: .sheet, showsCopyAction: false)
            .foregroundStyle(theme.text(.primary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.surface(.elevated))
        .onDisappear {
          copyResetTask?.cancel()
        }
      }
    }

    private var sheetHeader: some View {
      HStack(alignment: .center, spacing: Space.sm) {
        Text(
          String(
            localized: "Image Description",
            comment: "Section heading in the fullscreen viewer's alt-text sheet"
          )
        )
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))

        Spacer(minLength: Space.sm)

        Button {
          performCopy()
        } label: {
          HStack(spacing: Space.xs) {
            Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
            Text(copyButtonTitle)
          }
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.accentText)
          .frame(minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copyButtonAccessibilityLabel)
        .accessibilityIdentifier("mediaViewer.altTextCopyButton")
      }
      .padding(.horizontal, Space.lg)
      .padding(.top, Space.lg)
      .padding(.bottom, Space.xs)
    }

    private var copyButtonTitle: String {
      if didCopy {
        return String(
          localized: "Copied",
          comment: "Confirmation label shown briefly after copying image alt text"
        )
      }
      return String(
        localized: "Copy",
        comment: "Button label to copy image alt text to the clipboard"
      )
    }

    private var copyButtonAccessibilityLabel: String {
      if didCopy {
        return String(
          localized: "Copied image description",
          comment: "Accessibility label after copying image alt text"
        )
      }
      return String(
        localized: "Copy image description",
        comment: "Accessibility label for button that copies image alt text"
      )
    }

    private func performCopy() {
      Self.copyAltTextToPasteboard(altText)
      didCopy = true
      copyResetTask?.cancel()
      copyResetTask = Task {
        try? await Task.sleep(for: .seconds(1.8))
        guard !Task.isCancelled else { return }
        didCopy = false
      }
    }

    @MainActor
    static func copyAltTextToPasteboard(_ text: String) {
      UIPasteboard.general.string = text
    }
  }
#endif
