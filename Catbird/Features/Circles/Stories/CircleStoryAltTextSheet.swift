import SwiftUI

/// Reads a story picture's description.
struct CircleStoryAltTextSheet: View {
  let altText: String

  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase

  private var isCovered: Bool {
    let manager = AppStateManager.shared
    return scenePhase != .active || manager.appLock.shouldWithholdContent(for: manager.lifecycle)
  }

  var body: some View {
    ZStack {
      NavigationStack {
        ScrollView {
          Text(verbatim: altText)
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(.primary))
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .padding(Space.screenMargin)
        }
        .navigationTitle(Text("Image Description", comment: "Title of the alt-text reader sheet in the story viewer."))
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button {
              dismiss()
            } label: {
              Text("Done", comment: "Closes the story image description sheet.")
            }
          }
        }
      }
      if isCovered {
        CircleStoryPrivacyCover()
      }
    }
    .environment(\.catbirdTheme, theme)
    .environment(\.colorScheme, .dark)
    .catbirdSheetChrome(detents: [.medium, .large])
  }
}
