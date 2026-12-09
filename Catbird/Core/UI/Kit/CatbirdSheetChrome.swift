//
//  CatbirdSheetChrome.swift
//  Catbird
//
//  Standardized sheet chrome and Cancel/Done toolbar conventions so modal sheets share
//  themed surfaces, detents, drag indicators, corner radius, and toolbar placements.
//

import SwiftUI

private struct CatbirdSheetChromeModifier: ViewModifier {
  let detents: Set<PresentationDetent>
  let dragIndicator: Visibility
  let cornerRadius: Radius
  let usesGroupedBackground: Bool
  let prefersLiquidGlass: Bool

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var backgroundColor: Color {
    theme.surface(usesGroupedBackground ? .grouped : .canvas)
  }

  private var usesNativeLiquidGlass: Bool {
    guard prefersLiquidGlass, !theme.isTrueBlack, !reduceTransparency else { return false }
    if #available(iOS 26.0, macOS 26.0, *) {
      return true
    }
    return false
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    if usesNativeLiquidGlass {
      content
        .presentationDetents(detents)
        .presentationDragIndicator(dragIndicator)
        .presentationCornerRadius(cornerRadius.value)
    } else {
      content
        .background(backgroundColor)
        .presentationDetents(detents)
        .presentationDragIndicator(dragIndicator)
        .presentationCornerRadius(cornerRadius.value)
        .presentationBackground(backgroundColor)
    }
  }
}

private struct CatbirdSheetToolbarModifier: ViewModifier {
  let cancelTitle: LocalizedStringKey
  let onCancel: () -> Void
  let confirmTitle: LocalizedStringKey?
  let confirmDisabled: Bool
  let confirmLoading: Bool
  let onConfirm: (() -> Void)?

  func body(content: Content) -> some View {
    content.toolbar {
      ToolbarItem(placement: .cancellationAction) {
        Button(cancelTitle, role: .cancel, action: onCancel)
      }
      if let confirmTitle, let onConfirm {
        ToolbarItem(placement: .confirmationAction) {
          if confirmLoading {
            ProgressView()
          } else {
            Button(confirmTitle, action: onConfirm)
              .disabled(confirmDisabled)
          }
        }
      }
    }
  }
}

extension View {
  /// Apply standardized Catbird sheet presentation chrome (theme-aware background, detents,
  /// drag indicator, and continuous corner radius). Set `prefersLiquidGlass` to preserve iOS/macOS 26
  /// native Liquid Glass sheets in Light/Dim while automatically falling back to opaque `catbirdTheme`
  /// surfaces in True Black, Reduce Transparency, or pre-26 OS versions.
  func catbirdSheetChrome(
    detents: Set<PresentationDetent> = [.large],
    dragIndicator: Visibility = .visible,
    cornerRadius: Radius = .xl,
    usesGroupedBackground: Bool = false,
    prefersLiquidGlass: Bool = false
  ) -> some View {
    modifier(
      CatbirdSheetChromeModifier(
        detents: detents,
        dragIndicator: dragIndicator,
        cornerRadius: cornerRadius,
        usesGroupedBackground: usesGroupedBackground,
        prefersLiquidGlass: prefersLiquidGlass
      )
    )
  }

  /// Install canonical `.cancellationAction` (Cancel) and optional `.confirmationAction` (Done/Save)
  /// toolbar buttons on a modal sheet's navigation stack.
  func catbirdSheetToolbar(
    cancelTitle: LocalizedStringKey = "Cancel",
    onCancel: @escaping () -> Void,
    confirmTitle: LocalizedStringKey? = nil,
    confirmDisabled: Bool = false,
    confirmLoading: Bool = false,
    onConfirm: (() -> Void)? = nil
  ) -> some View {
    modifier(
      CatbirdSheetToolbarModifier(
        cancelTitle: cancelTitle,
        onCancel: onCancel,
        confirmTitle: confirmTitle,
        confirmDisabled: confirmDisabled,
        confirmLoading: confirmLoading,
        onConfirm: onConfirm
      )
    )
  }
}

#Preview("Sheet chrome") {
  NavigationStack {
    VStack(spacing: Space.md) {
      Text(verbatim: "Standardized Catbird Sheet")
        .appFont(AppTextRole.headline)
    }
    .padding(Space.screenMargin)
    .navigationTitle(Text(verbatim: "Sheet"))
    .catbirdSheetToolbar(onCancel: {}, confirmTitle: "Done", onConfirm: {})
  }
  .catbirdSheetChrome(detents: [.medium, .large])
}
