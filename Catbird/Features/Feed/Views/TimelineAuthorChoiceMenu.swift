import SwiftUI

#if os(iOS)
  import UIKit
#endif

// MARK: - Actions

/// "Hide from timeline" and "Slow down" for one account: private, on-device alternatives to a mute.
///
/// Both apply to Following, custom feeds and lists only. The account's posts still show in
/// threads, notifications, search and on their profile, and nothing is written to Bluesky.
@MainActor
enum TimelineAuthorChoices {
  static let hideSymbol = "eye.slash.circle"
  static let slowSymbol = "tortoise"

  static func setHidden(_ hidden: Bool, did: String, handle: String, appState: AppState) {
    let settings = appState.feedFilterSettings
    let previousPace = settings.timelinePace(for: did)
    settings.setHiddenFromTimeline(hidden, for: did)
    let message =
      hidden
      ? String(
        localized: "Posts from @\(handle) won’t show in your timelines",
        comment: "Toast after hiding an account from Following, feeds and lists — %1$@ is the handle (without @)."
      )
      : String(
        localized: "Posts from @\(handle) will show in your timelines again",
        comment: "Toast after showing a hidden account in timelines again — %1$@ is the handle (without @)."
      )
    appState.toastManager.show(
      ToastItem(
        message: message,
        icon: hidden ? hideSymbol : "eye",
        actionTitle: String(localized: "Undo", comment: "Toast action that reverses the last timeline change."),
        action: {
          if hidden {
            settings.setHiddenFromTimeline(false, for: did)
            if let previousPace { settings.setTimelinePace(previousPace, for: did) }
          } else {
            settings.setHiddenFromTimeline(true, for: did)
          }
        }
      ))
  }

  static func setPace(_ pace: TimelinePace?, did: String, handle: String, appState: AppState) {
    let settings = appState.feedFilterSettings
    let wasHidden = settings.isHiddenFromTimeline(did)
    let previousPace = settings.timelinePace(for: did)
    settings.setTimelinePace(pace, for: did)
    let message: String
    if let pace {
      message = String(
        localized: "You’ll see up to \(pace.rawValue) posts a day from @\(handle) in your timelines",
        comment:
          "Toast after slowing an account down — %1$lld is the daily number of posts, %2$@ the handle (without @)."
      )
    } else {
      message = String(
        localized: "You’ll see every post from @\(handle) again",
        comment: "Toast after no longer slowing an account down — %1$@ is the handle (without @)."
      )
    }
    appState.toastManager.show(
      ToastItem(
        message: message,
        icon: slowSymbol,
        actionTitle: String(localized: "Undo", comment: "Toast action that reverses the last timeline change."),
        action: {
          settings.setTimelinePace(previousPace, for: did)
          if wasHidden { settings.setHiddenFromTimeline(true, for: did) }
        }
      ))
  }

  #if os(iOS)
    /// The same items as `TimelineAuthorChoiceMenuItems`, for UIKit menus.
    static func menuElements(did: String, handle: String, appState: AppState) -> [UIMenuElement] {
      let settings = appState.feedFilterSettings
      let isHidden = settings.isHiddenFromTimeline(did)
      let currentPace = settings.timelinePace(for: did)

      let hide = UIAction(
        title: isHidden
          ? String(
            localized: "Show in Timeline",
            comment: "Menu item to show a hidden account in Following, feeds and lists again.")
          : String(
            localized: "Hide from Timeline",
            comment: "Menu item to keep an account out of Following, feeds and lists without muting."),
        image: UIImage(systemName: isHidden ? "eye" : hideSymbol)
      ) { _ in
        setHidden(!isHidden, did: did, handle: handle, appState: appState)
      }
      hide.accessibilityIdentifier = "post.options.hideFromTimeline"

      var paceItems: [UIMenuElement] = TimelinePace.allCases.map { pace in
        UIAction(title: pace.title, state: currentPace == pace ? .on : .off) { _ in
          setPace(pace, did: did, handle: handle, appState: appState)
        }
      }
      if currentPace != nil {
        paceItems.append(
          UIMenu(
            options: .displayInline,
            children: [
              UIAction(
                title: String(localized: "Show Every Post", comment: "Menu item to stop slowing an account down."),
                image: UIImage(systemName: "arrow.uturn.backward")
              ) { _ in
                setPace(nil, did: did, handle: handle, appState: appState)
              }
            ]))
      }
      let slow = UIMenu(
        title: String(
          localized: "Slow Down", comment: "Menu that limits how many posts a day an account shows in timelines."),
        subtitle: currentPace?.title,
        image: UIImage(systemName: slowSymbol),
        children: paceItems
      )
      return [hide, slow]
    }
  #endif
}

// MARK: - SwiftUI Menu Items

/// "Hide from Timeline" and the "Slow Down" submenu, for SwiftUI menus.
struct TimelineAuthorChoiceMenuItems: View {
  @Environment(AppState.self) private var appState
  let did: String
  let handle: String

  var body: some View {
    let settings = appState.feedFilterSettings
    let isHidden = settings.isHiddenFromTimeline(did)
    let currentPace = settings.timelinePace(for: did)

    Button {
      TimelineAuthorChoices.setHidden(!isHidden, did: did, handle: handle, appState: appState)
    } label: {
      if isHidden {
        Label("Show in Timeline", systemImage: "eye")
      } else {
        Label("Hide from Timeline", systemImage: TimelineAuthorChoices.hideSymbol)
      }
    }
    .accessibilityIdentifier("timelineChoice.hide")

    Menu {
      Picker(
        selection: Binding(
          get: { currentPace },
          set: { TimelineAuthorChoices.setPace($0, did: did, handle: handle, appState: appState) }
        )
      ) {
        ForEach(TimelinePace.allCases) { pace in
          Text(pace.title).tag(Optional(pace))
        }
      } label: {
        Text("Posts a day", comment: "Accessibility label for the slow-down daily post limit picker.")
      }
      .pickerStyle(.inline)

      if currentPace != nil {
        Button {
          TimelineAuthorChoices.setPace(nil, did: did, handle: handle, appState: appState)
        } label: {
          Label("Show Every Post", systemImage: "arrow.uturn.backward")
        }
      }
    } label: {
      Label("Slow Down", systemImage: TimelineAuthorChoices.slowSymbol)
      if let currentPace {
        Text(currentPace.title)
      }
    }
    .accessibilityIdentifier("timelineChoice.slowDown")
  }
}
