#if os(iOS)
  import Petrel
  import SwiftUI

  // MARK: - HomeFeedInfoSheet

  struct HomeFeedInfoSheet: View {
    private struct CreatorInfo {
      let did: String
      let handle: String
    }

    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var catbirdTheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let fetchType: FetchType
    let feedTitle: String
    let model: HomeFeedContextModel
    let onOpenProfile: (String) -> Void
    let onOpenFullPage: (NavigationDestination) -> Void

    var body: some View {
      NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: Space.lg) {
              header

              if let description = resolvedDescription, !description.isEmpty {
                Text(description)
                  .appFont(AppTextRole.body)
                  .foregroundStyle(catbirdTheme.text(.primary))
                  .fixedSize(horizontal: false, vertical: true)
              }

              actionButtons
            }

            manageSection
          }
          .padding(Space.screenMargin)
        }
        .background(catbirdTheme.surface(.canvas))
        .navigationTitle(isList ? "List Info" : "Feed Info")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
          }
        }
      }
      .catbirdSheetChrome(detents: [.medium, .large])
    }

    private var isList: Bool {
      if case .list = fetchType { return true }
      return false
    }

    private var resolvedTitle: String {
      if let name = model.generator?.displayName, !name.isEmpty { return name }
      if let name = model.listDetails?.name, !name.isEmpty { return name }
      return feedTitle
    }

    private var resolvedDescription: String? {
      model.generator?.description ?? model.listDetails?.description
    }

    /// How many people like the feed or are in the list, once that is known.
    private var resolvedCount: CollectionCount? {
      if let list = model.listDetails {
        return list.listItemCount.map { .members($0, hue: list.purpose.hue) }
      }
      return model.displayedLikeCount > 0 ? .likes(model.displayedLikeCount) : nil
    }

    private var creatorInfo: CreatorInfo? {
      if let creator = model.generator?.creator {
        return CreatorInfo(
          did: creator.did.didString(),
          handle: creator.handle.description
        )
      }
      if let creator = model.listDetails?.creator {
        return CreatorInfo(
          did: creator.did.didString(),
          handle: creator.handle.description
        )
      }
      return nil
    }

    private var header: some View {
      HStack(alignment: .center, spacing: Space.lg) {
        artwork

        VStack(alignment: .leading, spacing: 0) {
          Text(resolvedTitle)
            .appFont(AppTextRole.prominentHeading)
            .foregroundStyle(catbirdTheme.text(.primary))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)

          if let creator = creatorInfo {
            Button {
              onOpenProfile(creator.did)
            } label: {
              Text(verbatim: "@\(creator.handle)")
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(catbirdTheme.accentText)
                .lineLimit(1)
                .frame(minHeight: ControlHeight.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }

          if let resolvedCount {
            CollectionCountLabel(count: resolvedCount)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }

    @ViewBuilder
    private var artwork: some View {
      if let generator = model.generator {
        FeedArtwork(feed: generator, size: AvatarSize.xl)
      } else if let list = model.listDetails {
        ListAvatarView(list: list, size: AvatarSize.xl)
      } else {
        CatbirdSymbolTile.monogram(for: feedTitle, radius: .lg)
          .frame(width: AvatarSize.xl, height: AvatarSize.xl)
      }
    }

    @ViewBuilder
    private var actionButtons: some View {
      VStack(spacing: Space.sm) {
        switch fetchType {
        case .feed(let uri):
          Button {
            onOpenFullPage(.feed(uri))
          } label: {
            Text("Open Feed Page")
          }
          .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))

        case .list(let uri):
          Button {
            onOpenFullPage(.listMembers(uri))
          } label: {
            Text("View List Members")
          }
          .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

          Button {
            onOpenFullPage(.list(uri))
          } label: {
            Text("Open List Details")
          }
          .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))

        default:
          EmptyView()
        }
      }
    }

    // MARK: - Manage

    private var manageColumns: [GridItem] {
      let count = dynamicTypeSize.isAccessibilitySize ? 1 : 2
      return Array(repeating: GridItem(.flexible(), spacing: Space.sm), count: count)
    }

    @ViewBuilder
    private var manageSection: some View {
      switch fetchType {
      case .feed(let uri), .list(let uri):
        VStack(alignment: .leading, spacing: Space.sm) {
          CatbirdSectionHeader(isList ? "Manage List" : "Manage Feed")

          LazyVGrid(columns: manageColumns, spacing: Space.sm) {
            pinButton(uri: uri)
            defaultButton(uri: uri)
            if !isList, model.generator != nil {
              likeButton(uri: uri)
            }
            if let shareURL = model.shareURL(for: fetchType) {
              ShareLink(item: shareURL) {
                Label(isList ? "Share List" : "Share Feed", systemImage: "square.and.arrow.up")
              }
              .buttonStyle(.catbird(.muted, size: .lg, fullWidth: true))
            }
          }

          if !isList, CopilotAvailability.isAvailable {
            Button {
              requestFollowUp(.askCatbird)
            } label: {
              Label("Ask Catbird", systemImage: "sparkles")
            }
            .buttonStyle(.catbird(.muted, size: .lg, fullWidth: true))
            .accessibilityIdentifier("feedInfo.askCatbird")
          }

          if canReport {
            Button(role: .destructive) {
              PlatformHaptics.light()
              requestFollowUp(.report)
            } label: {
              Label(isList ? "Report List" : "Report Feed", systemImage: "exclamationmark.circle")
            }
            .buttonStyle(.catbird(.destructive, size: .lg, fullWidth: true))
            .accessibilityIdentifier("feedInfo.report")
          }
        }

      default:
        EmptyView()
      }
    }

    private func requestFollowUp(_ followUp: HomeFeedContextModel.InfoFollowUp) {
      model.pendingInfoFollowUp = followUp
      dismiss()
    }

    private var canReport: Bool {
      isList ? model.listDetails != nil : model.generator != nil
    }

    private func pinButton(uri: ATProtocolURI) -> some View {
      let isPinned = appState.feedLibraryActions.membership(for: uri) == .pinned
      return Button {
        Task { await model.togglePin(uri: uri, appState: appState) }
      } label: {
        Label(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin")
      }
      .buttonStyle(.catbird(.muted, size: .lg, fullWidth: true))
      .disabled(model.isUpdatingMembership)
      .accessibilityIdentifier("feedInfo.pin")
    }

    private func defaultButton(uri: ATProtocolURI) -> some View {
      let isDefault = model.isDefaultFeed(uri, appState: appState)
      return Button {
        Task { await model.makeDefault(uri: uri, appState: appState) }
      } label: {
        Label(isDefault ? "Default" : "Make Default", systemImage: isDefault ? "star.fill" : "star")
      }
      .buttonStyle(.catbird(.muted, size: .lg, fullWidth: true))
      .disabled(isDefault || model.isUpdatingMembership)
      .accessibilityIdentifier("feedInfo.makeDefault")
    }

    private func likeButton(uri: ATProtocolURI) -> some View {
      Button {
        Task { await model.toggleLike(uri: uri, appState: appState) }
      } label: {
        Label(
          model.isLiked
            ? String(
              localized: "Liked",
              comment: "Feed Info button title when the viewer already likes the custom feed."
            )
            : String(localized: "Like", comment: "Feed Info button title to like a custom feed."),
          systemImage: model.isLiked ? "heart.fill" : "heart"
        )
      }
      .buttonStyle(.catbird(.muted, size: .lg, fullWidth: true))
      .disabled(model.isLiking)
      .accessibilityLabel(
        model.isLiked
          ? String(
            localized: "Unlike feed",
            comment: "Accessibility label for the Feed Info button that removes the viewer's like from a custom feed."
          )
          : String(
            localized: "Like feed",
            comment: "Accessibility label for the Feed Info button that likes a custom feed."
          )
      )
      .accessibilityIdentifier("feedInfo.like")
    }
  }
#endif
