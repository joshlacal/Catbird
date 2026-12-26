//
//  CircleBackupSetupSheet.swift
//  Catbird
//

import SwiftUI

extension View {
  /// Presents the Labyrinth encrypted backup setup sheet shared by
  /// `CircleManagementView` and `CreateCircleView`.
  func circleBackupSetupSheet(
    isPresented: Binding<Bool>,
    onDismiss: @escaping () -> Void
  ) -> some View {
    modifier(CircleBackupSetupSheetModifier(isPresented: isPresented, onDismiss: onDismiss))
  }
}

private struct CircleBackupSetupSheetModifier: ViewModifier {
  @Binding var isPresented: Bool
  let onDismiss: () -> Void

  @Environment(AppState.self) private var appState

  func body(content: Content) -> some View {
    content.sheet(
      isPresented: $isPresented,
      onDismiss: onDismiss,
      content: {
        NavigationStack {
          LabyrinthSettingsAndRestoreView(
            coordinator: appState.mlsCoordinator,
            currentDeviceId: appState.resolvedMLSDeviceID()
          )
          .id(appState.mlsCoordinator?.accountDidHash)
          .task {
            if appState.mlsCoordinator == nil, appState.isMLSRuntimeAllowed {
              _ = await appState.getOrOpenMLSCoordinator()
            }
          }
          .catbirdSheetToolbar(
            cancelTitle: "Done",
            onCancel: {
              isPresented = false
            }
          )
        }
        .environment(appState)
        .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
      }
    )
  }
}
