//
//  CatbirdRootShellViewController+KeyCommands.swift
//  Catbird
//
//  Cmd+Shift+P keyboard shortcut support for pinning/unpinning the detail pane on iPadOS.
//

#if os(iOS)
  import UIKit

  extension CatbirdRootShellViewController {
    var isShellContentUnlocked: Bool {
      !self.appStateManager.appLock.shouldWithholdContent(for: self.appStateManager.lifecycle)
        && !self.appState.userDID.isEmpty
        && self.appState.ageAccess.allows(.generalContent)
    }

    func makePinDetailPaneKeyCommand() -> UIKeyCommand? {
      guard self.isShellContentUnlocked,
        let split = self.mainTabBarController.activeWideAdaptiveSplitController,
        split.canPinOrUnpinDetail
      else {
        return nil
      }
      let title =
        split.isDetailPanePinned
        ? String(
          localized: "Unpin Detail Pane",
          comment: "Keyboard shortcut command (Cmd+Shift+P) to unpin the detail pane."
        )
        : String(
          localized: "Pin Detail Pane",
          comment: "Keyboard shortcut command (Cmd+Shift+P) to pin the detail pane side-by-side."
        )
      return UIKeyCommand(
        title: title,
        action: #selector(self.handleTogglePinDetailPaneKeyCommand),
        input: "p",
        modifierFlags: [.command, .shift]
      )
    }

    @objc func handleTogglePinDetailPaneKeyCommand() {
      guard self.isShellContentUnlocked,
        let split = self.mainTabBarController.activeWideAdaptiveSplitController,
        split.canPinOrUnpinDetail
      else { return }
      PlatformHaptics.light()
      self.mainTabBarController.sceneContext.togglePinDetailPane()
    }
  }
#endif
