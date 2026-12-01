import NukeUI
import Petrel
import SwiftUI

// MARK: - Profile Tab Selector

struct ProfileTabSelector: View {
  @Binding var path: NavigationPath
  @Binding var selectedTab: ProfileTab
  var onTabChange: ((ProfileTab) -> Void)?
  let isLabeler: Bool

  // Define the picker sections based on profile type
  private var sections: [ProfileTab] {
    isLabeler ? ProfileTab.labelerTabs : ProfileTab.userTabs
  }

  private static func segmentTitle(for section: ProfileTab) -> String {
    if section == .more {
      return String(
        localized: "More",
        comment: "Profile tab title for additional profile sections (Likes, Lists, Starter Packs, Feeds)."
      )
    }
    return section.title
  }

  private static var pickerAccessibilityLabel: String {
    String(localized: "Profile sections", comment: "Accessibility label for the profile section switcher.")
  }

  var body: some View {
    pickerContent
      .onChange(of: selectedTab) { _, newValue in
        if newValue != .more {
          onTabChange?(newValue)
        }
      }
  }

  @ViewBuilder
  private var pickerContent: some View {
    #if os(iOS) && compiler(>=6.2)
    if #available(iOS 26.0, *) {
      FloatingGlassSegmentedControl(
        segments: sections.map { section in
          FloatingGlassSegmentedControl.Segment(
            value: section,
            title: Self.segmentTitle(for: section)
          )
        },
        selection: $selectedTab,
        accessibilityIdentifier: "profileTabPicker",
        accessibilityLabel: Self.pickerAccessibilityLabel
      )
    } else {
      legacySegmentedPicker
    }
    #else
    legacySegmentedPicker
    #endif
  }

  private var legacySegmentedPicker: some View {
    // Named for VoiceOver; the segments are the visible labels.
    Picker("Profile sections", selection: $selectedTab) {
      ForEach(sections, id: \.self) { section in
        if section == .more {
          Text("More", comment: "Profile tab title for additional profile sections (Likes, Lists, Starter Packs, Feeds).")
            .tag(ProfileTab.more)
        } else {
          Text(section.title).tag(section)
        }
      }
    }
    .labelsHidden()
    // labelsHidden() also takes the name off the segmented control's accessibility element.
    .accessibilityLabel("Profile sections")
    .pickerStyle(.segmented)
    .accessibilityIdentifier("profileTabPicker")
  }
}

// MARK: - List Row

struct ListRow: View {
  let list: AppBskyGraphDefs.ListView

  var body: some View {
    ListSummaryRow(list: list)
  }
}

#Preview("ProfileTabSelector") {
  @Previewable @State var tab = ProfileTab.posts
  ProfileTabSelector(
    path: .constant(NavigationPath()),
    selectedTab: $tab,
    isLabeler: false
  )
}
