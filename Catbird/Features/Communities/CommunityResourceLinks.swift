import Petrel
import SwiftUI

/// These rows open the publisher's existing surface. Pinning a feed or
/// following a suggested account is a separate, explicitly reviewed action.
struct CommunityResourceLinks: View {
  @Environment(\.catbirdTheme) private var theme
  let content: CommunityVisibility.Resolved
  let path: Binding<CatbirdNavigationPath>?
  let openProfile: ((HydratedRecommendedProfile) -> Void)?
  let checkingProfile: String?
  let retry: () -> Void

  var body: some View {
    if let path {
      if !content.feeds.isEmpty {
        VStack(alignment: .leading, spacing: Space.md) {
          CatbirdSectionHeader("Feeds to explore")
          ForEach(content.feeds) { feed in
            if let uri = try? ATProtocolURI(uriString: feed.uri) {
              resource(
                name: feed.displayName, subtitle: feed.description, creator: feed.creatorHandle,
                mark: CatbirdKindMark(systemImage: "rectangle.stack", hue: .goldenrod),
                open: { path.wrappedValue.append(NavigationDestination.feed(uri)) }
              )
            }
          }
        }
        .padding(.horizontal, Space.screenMargin)
      }

      if !content.starterPacks.isEmpty {
        VStack(alignment: .leading, spacing: Space.md) {
          CatbirdSectionHeader("Starter packs")
          ForEach(content.starterPacks) { pack in
            if let uri = try? ATProtocolURI(uriString: pack.uri) {
              resource(
                name: pack.name, subtitle: nil, creator: pack.creatorHandle,
                mark: CatbirdKindMark(systemImage: "person.2.crop.square.stack", hue: .thistle),
                open: { path.wrappedValue.append(NavigationDestination.starterPack(uri)) }
              )
            }
          }
        }
        .padding(.horizontal, Space.screenMargin)
      }

      if let openProfile, !content.people.isEmpty {
        VStack(alignment: .leading, spacing: Space.md) {
          CatbirdSectionHeader("People to explore")
          ForEach(content.people.prefix(3)) { profile in
            Button {
              openProfile(profile)
            } label: {
              HStack(spacing: Space.md) {
                CatbirdAvatar(
                  url: profile.avatarURL, displayName: profile.displayName,
                  handle: profile.handle, size: AvatarSize.md, did: profile.did)
                VStack(alignment: .leading, spacing: Space.xs) {
                  Text(verbatim: profile.displayName)
                    .appFont(AppTextRole.headline)
                    .foregroundStyle(theme.text(.primary))
                  Text(verbatim: "@\(profile.handle)")
                    .appFont(AppTextRole.footnote)
                    .foregroundStyle(theme.text(.secondary))
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: Space.xs)
                if checkingProfile == profile.did {
                  ProgressView("Checking profile…")
                    .labelsHidden()
                } else {
                  Image(systemName: "chevron.forward")
                    .appFont(AppTextRole.footnote)
                    .foregroundStyle(theme.text(.secondary))
                    .accessibilityHidden(true)
                }
              }
              .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens profile")
            .accessibilityIdentifier("community.people.profile")
            CatbirdHairline()
          }
        }
        .padding(.horizontal, Space.screenMargin)
      }
    }

    if content.peopleFailed || content.feedsFailed || content.starterPacksFailed {
      CatbirdNotice(
        tone: .warning, message: "Some suggestions couldn’t load.",
        actionTitle: "Retry suggestions", action: retry
      )
      .padding(.horizontal, Space.screenMargin)
    }
  }

  @ViewBuilder
  private func resource(
    name: String, subtitle: String?, creator: String,
    mark: CatbirdKindMark, open: @escaping () -> Void
  ) -> some View {
    Button(action: open) {
      CollectionSummary(name: Text(verbatim: name), description: subtitle, count: nil) {
        mark
      } byline: {
        Text("By @\(creator)")
      }
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text("\(name) by @\(creator)"))
    CatbirdHairline()
  }
}
