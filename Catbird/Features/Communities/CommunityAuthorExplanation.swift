import Petrel
import SwiftUI

/// Short-lived proof for an explanation, never a copy of the post or its media.
struct CommunityAuthorExplanation: Identifiable, Equatable {
  let id: String
  let checkedAt: Date
  // periphery:ignore - read only through the synthesized Equatable conformance.
  private let page: CommunityIdentity
  // periphery:ignore - read only through the synthesized Equatable conformance.
  private let key: CommunityReadingState.Key

  static let recommendations = SettingsTarget(
    screen: .visibility, control: .init(rawValue: "privacy.algorithmicVisibility"))

  init?(
    post: HydratedSamplePost, content: CommunityVisibility.Resolved,
    page: CommunityIdentity, key: CommunityReadingState.Key, checkedAt: Date
  ) {
    guard page.isValid, key.revision.account == page.viewerDID, !key.revision.suspended,
      post.authorDID == page.viewerDID, content.posts.contains(post), let record = content.view(for: post),
      record.uri.authority == page.viewerDID,
      CommunityVisibility.record(record.uri, collection: "app.bsky.feed.post")
    else { return nil }
    id = post.uri
    self.page = page
    self.key = key
    self.checkedAt = checkedAt
  }
}

struct CommunityAuthorSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  let community: String
  let checkedAt: Date
  let visitedSettings: () -> Void

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.md) {
          Text("Why is my post here?")
            .appFont(AppTextRole.title2)
            .accessibilityAddTraits(.isHeader)
          Text(
            "Catbird grouped your public Bluesky post with conversations about “\(community)”. Appearing here doesn’t mean you joined or endorsed a group."
          )
          Text("Post checked \(checkedAt.formatted(date: .abbreviated, time: .shortened))")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
          Text(
            "“Hide example” hides this post in Communities for this account on this device. Other people can still see it."
          )
          CatbirdSectionHeader("Recommendations")
          Text(
            "You can ask apps to exclude your posts from recommendations. This applies to your account. Apps may handle the request differently."
          )
          NavigationLink {
            SettingsDestinationView(target: CommunityAuthorExplanation.recommendations)
              .onAppear(perform: visitedSettings)
          } label: {
            Text("Recommendation settings")
          }
          .buttonStyle(.catbird(.tonal, fullWidth: true))
          .accessibilityIdentifier("community.author.recommendations")
          if let url = LegalConfig.supportURL {
            CatbirdSectionHeader("Wrong community?")
            Text(
              "Ask Catbird Support to correct a misleading grouping. You choose what to share. A correction request doesn’t report your post for abuse."
            )
            Link(destination: url) {
              Label("Contact Catbird Support", systemImage: "arrow.up.right")
            }
            .buttonStyle(.catbird(.outline, fullWidth: true))
            .accessibilityHint("Opens the support page without sending your post")
            .accessibilityIdentifier("community.author.correction")
          }
        }
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.primary))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.screenMargin)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Your post")
      .platformInlineNavigationTitle()
      .catbirdSheetToolbar(cancelTitle: "Done", onCancel: { dismiss() })
    }
  }
}
