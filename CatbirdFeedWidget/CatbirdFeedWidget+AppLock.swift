#if os(iOS)
  import CatbirdShared
  import Foundation

  let lockedFeedHeaderTitle = LocalizedStringResource(
    "Catbird",
    comment: "Generic header title in the Catbird Feed widget when App Lock is enabled."
  )

  let lockedFeedEmptyStateMessage: (title: LocalizedStringResource, detail: LocalizedStringResource) = (
    LocalizedStringResource(
      "Catbird is Locked",
      comment: "Empty-state title in the Catbird Feed widget when App Lock is enabled."
    ),
    LocalizedStringResource(
      "Open Catbird to view your feed.",
      comment: "Empty-state prompt in the Catbird Feed widget when App Lock is enabled."
    )
  )

  extension FeedWidgetEntry {
    static func locked(date: Date = Date(), configuration: ConfigurationAppIntent) -> FeedWidgetEntry {
      FeedWidgetEntry(
        date: date,
        posts: [],
        configuration: configuration,
        isLocked: true,
        handoffURL: AppLockFeedWidgetPrivacy.lockedURL
      )
    }
  }
#endif
