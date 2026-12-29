import Foundation

extension ProfileMenuDescriptor {
  static var previewLoggedOutItem: ProfileMenuItem {
    .action(
      ProfileMenuAction(
        id: .previewLoggedOut,
        title: String(
          localized: "Preview as Logged Out",
          comment: "Profile menu action to preview how this profile appears when signed out."
        ),
        image: .system("eye")
      )
    )
  }
}
