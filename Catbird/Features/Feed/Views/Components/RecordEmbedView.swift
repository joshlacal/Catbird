import SwiftUI
import Petrel

/// A quoted record. A quoted post decides its own moderation (`decide(quotedPost:)`):
/// its `contentList` blur covers the quote body, its `contentMedia` blur gates
/// the quote's media and its author's `avatar` blur hides the avatar. The parent
/// post never adds a second gate for these causes.
struct RecordEmbedView: View {
    let record: AppBskyEmbedRecord.ViewRecordUnion
  @Binding var path: CatbirdNavigationPath
    @Environment(\.postID) var postID
    @Environment(\.invalidateFeedRowHeight) private var invalidateFeedRowHeight
    @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
    @Environment(\.isReadOnlyPostPreview) private var isReadOnlyPreview
    @Environment(\.moderationPolicy) private var moderationPolicy
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.embedCornerRadius) private var embedCornerRadius
  @Environment(\.catbirdTheme) private var theme
    // When true, render full post styling for quoted posts (used in thread main post view)
    var useFullPostStyle: Bool = false

    private var quoteCardRadius: Radius {
        ConcentricCornerRadius.quoteContainerRadius(enclosing: embedCornerRadius)
    }

    private var nestedEmbedRadius: Radius {
        ConcentricCornerRadius.inner(
            outer: quoteCardRadius,
            inset: ConcentricCornerRadius.quoteCardPadding
        )
    }
    /// DID of the post author enclosing this record embed, used for cross-author tile moderation.
    var enclosingAuthorDID: String? = nil
  /// Enclosing parent post record used for stale-quote strongRef CID verification.
  var parentRecord: ATProtocolUnknown?
    /// Quotes from muted accounts stay collapsed until the viewer asks to see them.
    @State private var revealedMutedQuote: [String]?
    @State private var mutedQuoteMeasurement: MutedQuoteMeasurement?
    @State private var quoteWidth: CGFloat = 0
  @State private var staleQuoteRevisionRequest: PostRevisionHistoryRequest?
  @State private var localInspectorTarget: ATProtoInspectorTarget?

    private struct MutedQuoteMeasurement: Equatable {
        let identity: [String]
        let size: CGSize
        let dynamicTypeSize: DynamicTypeSize
        let fontGeneration: Int
    }

    /// Extracts a `TileReference` (and optional preloaded `TileRecord`) when a quoted
    /// record embed points to an `ing.dasl.masl` Web Tile.
    static func tileReference(
        for record: AppBskyEmbedRecord.ViewRecordUnion
    ) -> (TileReference, TileRecord?)? {
        switch record {
        case .appBskyEmbedRecordViewNotFound(let notFound):
            guard notFound.uri.collection == TileReference.collection,
                  let ref = TileReference.detect(atURI: notFound.uri.uriString())
            else { return nil }
            return (ref, nil)

        case .appBskyEmbedRecordViewRecord(let viewRecord):
            guard viewRecord.uri.collection == TileReference.collection,
                  let baseRef = TileReference.detect(atURI: viewRecord.uri.uriString())
            else { return nil }
            let decoded: TileRecord? = {
                guard let data = try? JSONEncoder().encode(viewRecord.value) else { return nil }
                return try? JSONDecoder().decode(TileRecord.self, from: data)
            }()
            if let decoded {
                let enriched = TileReference(
                    authority: baseRef.authority,
                    rkey: baseRef.rkey,
                    sourceURL: baseRef.sourceURL,
                    previewTitle: decoded.tile.name,
                    previewDescription: decoded.tile.description,
                    previewThumbnailURL: baseRef.previewThumbnailURL
                )
                return (enriched, decoded)
            }
            return (baseRef, nil)

        default:
            return nil
        }
    }

    /// Returns the quoted-record moderation presentation for an `ing.dasl.masl` `ViewRecord`
    /// so tile previews and interactive embeds honor record-level content and media labels.
    static func quotedTileModerationPresentation(
        for record: AppBskyEmbedRecord.ViewRecordUnion,
        policy: ModerationPolicy
    ) -> PostModerationPresentation? {
        guard case .appBskyEmbedRecordViewRecord(let viewRecord) = record,
              tileReference(for: record) != nil
        else { return nil }
        return PostModerationPresentation.make(quoted: viewRecord, policy: policy)
    }

    /// A quoted record carries its own labels, which the policy reads from the
    /// record; callers pass none.
    init(
    record: AppBskyEmbedRecord.ViewRecordUnion,
    path: Binding<CatbirdNavigationPath>,
    useFullPostStyle: Bool = false,
    enclosingAuthorDID: String? = nil,
    parentRecord: ATProtocolUnknown? = nil
  ) {
        self.record = record
        self._path = path
        self.useFullPostStyle = useFullPostStyle
        self.enclosingAuthorDID = enclosingAuthorDID
    self.parentRecord = parentRecord
    }

    var body: some View {
        standardRecordBody
      .sheet(item: $staleQuoteRevisionRequest) { request in
        PostRevisionHistory(uri: request.uri)
      }
      .sheet(item: $localInspectorTarget) { target in
        ATProtoRecordInspectorSheet(target: target)
          .toastContainer(using: appState.toastManager)
      }
    }

    @ViewBuilder
    private var standardRecordBody: some View {
        switch record {
        case .appBskyEmbedRecordViewRecord(let post):
            if post.author.viewer?.muted == true {
                postView(post)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
                        if abs(quoteWidth - newWidth) > 0.5 { quoteWidth = newWidth }
                    }
            } else {
                postView(post)
            }
        case .appBskyEmbedRecordViewNotFound:
            if let (tileRef, _) = Self.tileReference(for: record) {
                tileEmbedContent(reference: tileRef, preloadedRecord: nil)
            } else {
                notFoundView
            }
        case .appBskyEmbedRecordViewBlocked(let blocked):
            blockedView(blocked)
        case .appBskyEmbedRecordViewDetached(let detached):
            detachedView(detached)
        case .appBskyFeedDefsGeneratorView(let generator):
            generatorView(generator)
        case .appBskyGraphDefsListView(let list):
            listView(list)
        case .appBskyLabelerDefsLabelerView(let labeler):
            LabelerEmbedContainerView(
                labeler: labeler,
                isReadOnlyPreview: isReadOnlyPreview,
                onOpenProfile: {
                    path.append(NavigationDestination.profile(labeler.creator.did.didString()))
                }
            )
            .modifier(ReadOnlyPostMediaModifier())
        case .appBskyGraphDefsStarterPackViewBasic(let starterPack):
      StarterPackCardView(starterPack: starterPack, path: $path)
        .modifier(ReadOnlyPostMediaModifier())
        case .unexpected:
            unsupportedView
        }
    }

    @ViewBuilder
    private func postView(_ post: AppBskyEmbedRecord.ViewRecord) -> some View {
        Group {
            if isReadOnlyPreview && BlockRelationship(viewer: post.author.viewer).direction != .unknown {
                BlockedContentCard(
                    relationship: BlockRelationship(viewer: post.author.viewer),
                    authorDid: post.author.did.didString(),
                    postUri: post.uri,
                    variant: .embedCompact,
                    path: $path
                )
            } else if post.author.viewer?.muted == true && !showsMutedQuote(post) {
                mutedQuoteView(for: post)
            } else {
                let moderation = PostModerationPresentation.make(quoted: post, policy: moderationPolicy)
                ModerationContentGate(ui: moderation.body) {
                    if let (tileRef, preloadedRecord) = Self.tileReference(for: record) {
                        quotedTileView(
                            reference: tileRef,
                            preloadedRecord: preloadedRecord,
                            moderation: moderation
                        )
                        .postRevealFade(isEnabled: showsMutedQuote(post))
                    } else {
                        quotedPostView(post, moderation: moderation)
                            .postRevealFade(isEnabled: showsMutedQuote(post))
                    }
                }
                // The quote's body and media gates remember reveals for the quoted
                // post, so showing the parent never opens the quote's own warning.
                .environment(\.moderationRevealSubject, post.uri.uriString())
                // A nested label warning can be shorter than the wrapping mute notice.
                // Keep that reveal from shrinking the row and clamping a feed at its end.
                .frame(minHeight: mutedQuoteMinimumHeight(post), alignment: .top)
            }
        }
        .onChange(of: postID) { _, _ in
            revealedMutedQuote = nil
            mutedQuoteMeasurement = nil
        }
    }

    @ViewBuilder
    private func quotedTileView(
        reference: TileReference,
        preloadedRecord: TileRecord?,
        moderation: PostModerationPresentation
    ) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            if !moderation.chips.isEmpty {
                ContentLabelView(causes: moderation.chips)
            }
            ModerationMediaGate(ui: moderation.media) {
                tileEmbedContent(reference: reference, preloadedRecord: preloadedRecord)
            }
        }
    }

    @ViewBuilder
    private func tileEmbedContent(
        reference: TileReference,
        preloadedRecord: TileRecord?
    ) -> some View {
        if isReadOnlyPreview {
            TileCardView(reference: reference, onActivate: nil)
        } else {
            TileEmbedView(
                reference: reference,
                postID: postID,
                enclosingAuthorDID: enclosingAuthorDID,
                presentationMode: .inlineWithSheetExpand,
                preloadedRecord: preloadedRecord
            )
        }
    }

    private func mutedQuoteIdentity(_ post: AppBskyEmbedRecord.ViewRecord) -> [String] {
        [appState.userDID, post.uri.uriString(), post.cid.description]
    }

    private func showsMutedQuote(_ post: AppBskyEmbedRecord.ViewRecord) -> Bool {
        revealedMutedQuote == mutedQuoteIdentity(post)
    }

    private func mutedQuoteMinimumHeight(_ post: AppBskyEmbedRecord.ViewRecord) -> CGFloat? {
        guard showsMutedQuote(post),
              let measurement = mutedQuoteMeasurement,
              measurement.identity == mutedQuoteIdentity(post),
              measurement.dynamicTypeSize == dynamicTypeSize,
              measurement.fontGeneration == appState.fontManager.generation,
              abs(measurement.size.width - quoteWidth) < 0.5
        else { return nil }
        return measurement.size.height
    }

    private func mutedQuoteView(for post: AppBskyEmbedRecord.ViewRecord) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.slash")
                .foregroundStyle(Color.secondary)
                .accessibilityHidden(true)
            Text("Post from an account you muted")
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(Color.secondary)
            Spacer(minLength: 0)
            Button("Show") {
                withoutRevealAnimation {
                    revealedMutedQuote = mutedQuoteIdentity(post)
                }
                invalidateFeedRowHeight?()
            }
            .appFont(AppTextRole.subheadline)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("moderation.mutedQuote.show")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .feedEmbedCardStyle()
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: MutedQuoteMeasurement.self) { geometry in
            MutedQuoteMeasurement(
                identity: mutedQuoteIdentity(post), size: geometry.size,
                dynamicTypeSize: dynamicTypeSize, fontGeneration: appState.fontManager.generation)
        } action: { mutedQuoteMeasurement = $0 }
    }

    @ViewBuilder
    private func quotedAvatar(_ post: AppBskyEmbedRecord.ViewRecord, size: CGFloat, concealed: Bool) -> some View {
        if concealed {
            ModeratedAvatarPlaceholder(size: size)
        } else {
      CatbirdAvatar(
        url: post.author.finalAvatarURL(),
        displayName: post.author.displayName,
        handle: post.author.handle.description,
        size: size,
        did: post.author.did.didString()
      )
        }
    }

    @ViewBuilder
    private func quotedPostView(_ post: AppBskyEmbedRecord.ViewRecord, moderation: PostModerationPresentation) -> some View {
    let staleQuote = StaleQuoteChecker.check(parentRecord: parentRecord, recordView: post)
        Group {
            if useFullPostStyle || isReadOnlyPreview {
                // Render a fuller post style with standard card background and let tap navigate
                VStack(alignment: .leading, spacing: Space.sm) {
                    // Author row
                    HStack(spacing: Space.sm) {
                        quotedAvatar(post, size: 36, concealed: moderation.concealsAvatar)
                        VStack(alignment: .leading, spacing: Space.hairline) {
                            EmbeddedAuthorNameView(
                                name: post.author.displayName ?? post.author.handle.description,
                                verification: post.author.verification,
                                isAutomated: AutomationBadge.isSelfDeclared(labels: post.author.labels, authorDID: post.author.did)
                            )
                                .appFont(AppTextRole.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(verbatim: "@\(post.author.handle.description)")
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    ContentLabelView(causes: moderation.chips)
                    // Text
                    if let feedPost = post.value.decoded(AppBskyFeedPost.self),
                       !feedPost.text.isEmpty {
                        Text(feedPost.text)
                            .appFont(AppTextRole.body)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, Space.xs)
                    }
                    // Embeds
                    embeddedContent(for: post, media: moderation.media)

          if let staleQuote {
            StaleQuoteStatusChip(
              state: staleQuote,
              isDeveloperMode: appState.appSettings.atprotoDeveloperMode
            ) {
              handleStaleQuoteTap(staleQuote)
            }
          }
                }
        .catbirdAccessibleContainerAction(
          CatbirdAccessibilityCopy.openQuotedPost,
          isEnabled: !isReadOnlyPreview
        ) {
                    path.append(NavigationDestination.post(post.uri))
                }
                .padding(quotedPostPadding(for: post))
                .frame(maxWidth: .infinity, alignment: .leading)
                .concentricEmbedCard(
                    .embed,
                    radius: quoteCardRadius,
                    contentInset: quotedPostPadding(for: post)
                )
                .fixedSize(horizontal: false, vertical: true)
      } else if Self.containsTileEmbed(in: post) || staleQuote != nil {
        compactQuotedPostContent(post, moderation: moderation, staleQuote: staleQuote)
          .catbirdAccessibleContainerAction(
            CatbirdAccessibilityCopy.openQuotedPost,
            isEnabled: !isReadOnlyPreview
          ) {
                        path.append(NavigationDestination.post(post.uri))
                    }
                    // Use fixed sizing to prevent layout jumps
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Button {
                    path.append(NavigationDestination.post(post.uri))
                } label: {
          compactQuotedPostContent(post, moderation: moderation, staleQuote: nil)
                }
                .buttonStyle(.plain)
                // Use fixed sizing to prevent layout jumps
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

  private func handleStaleQuoteTap(_ staleQuote: StaleQuoteState) {
    if staleQuote.hasRevisionHistory && !appState.appSettings.atprotoDeveloperMode {
      staleQuoteRevisionRequest = PostRevisionHistoryRequest(uri: staleQuote.quotedURI)
      return
    }
    let target: ATProtoInspectorTarget = .record(
      uri: staleQuote.quotedURI,
      pinnedCID: staleQuote.pinnedCID,
      liveCID: staleQuote.liveCID
    )
    if let sceneContext {
      sceneContext.presentRecordInspector(target)
    } else {
      localInspectorTarget = target
    }
  }

  private func compactQuotedPostContent(
    _ post: AppBskyEmbedRecord.ViewRecord,
    moderation: PostModerationPresentation,
    staleQuote: StaleQuoteState?
  ) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            // Author info
            HStack(spacing: Space.sm) {
                quotedAvatar(post, size: 20, concealed: moderation.concealsAvatar)

                PostHeaderView(
                    displayName: post.author.displayName ?? post.author.handle.description,
                    handle: post.author.handle.description,
                    timeAgo: post.indexedAt.date,
                    verificationKind: VerificationBadge.metadataKind(for: post.author.verification),
                    isAutomated: AutomationBadge.isSelfDeclared(labels: post.author.labels, authorDID: post.author.did)
                )
                    .textScale(.secondary)
                    .foregroundStyle(.primary)

                Spacer()
            }

            ContentLabelView(causes: moderation.chips)

            // Post content
            if let feedPost = post.value.decoded(AppBskyFeedPost.self) {
                if !feedPost.text.isEmpty {
                    Text(feedPost.text)
                        .appFont(AppTextRole.body)
                        .foregroundStyle(.primary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Add embed content if present
                embeddedContent(for: post, media: moderation.media)
            }

      if let staleQuote {
        StaleQuoteStatusChip(
          state: staleQuote,
          isDeveloperMode: appState.appSettings.atprotoDeveloperMode
        ) {
          handleStaleQuoteTap(staleQuote)
        }
      }
        }
        .padding(quotedPostPadding(for: post))
        .frame(maxWidth: .infinity, alignment: .leading)
        .concentricEmbedCard(
            .embed,
            radius: quoteCardRadius,
            contentInset: quotedPostPadding(for: post)
        )
    }

    private func quotedPostPadding(for post: AppBskyEmbedRecord.ViewRecord) -> CGFloat {
        let hasNestedEmbeds = !(post.embeds?.isEmpty ?? true)
        return hasNestedEmbeds
            ? ConcentricCornerRadius.quoteCardPadding
            : ConcentricCornerRadius.textOnlyQuoteCardPadding
    }

    private static func containsTileEmbed(in post: AppBskyEmbedRecord.ViewRecord) -> Bool {
        guard let embeds = post.embeds else { return false }
        return embeds.contains { embed in
            switch embed {
            case .appBskyEmbedExternalView(let external):
                return TileReference.detect(external: external.external) != nil
            case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
                if case .appBskyEmbedExternalView(let external) = recordWithMedia.media {
                    return TileReference.detect(external: external.external) != nil
                }
                return false
            default:
                return false
            }
        }
    }

    // MARK: - Embedded Content

    /// Displays embedded content within a quoted post behind the quote's own
    /// `contentMedia` gate.
    ///
    /// - Parameters:
    ///   - post: The record containing embeds to display
    ///   - media: The quoted post's `ui(.contentMedia)`
    @ViewBuilder
    private func embeddedContent(for post: AppBskyEmbedRecord.ViewRecord, media: ModerationUI) -> some View {
        if let embeds = post.embeds, !embeds.isEmpty {
            ForEach(embeds.indices, id: \.self) { index in
                switch embeds[index] {
                case .appBskyEmbedImagesView(let imageView):
                    ModerationMediaGate(
                        ui: media,
                        reservedAspectRatio: ViewImageGridView.layoutAspectRatio(for: imageView.images)
                    ) {
                        ViewImageGridView(viewImages: imageView.images, shouldBlur: false)
                            .modifier(ReadOnlyPostMediaModifier())
                    }
                    .catbirdClip(nestedEmbedRadius)
                    .padding(.top, Space.xs)

                case .appBskyEmbedGalleryView(let galleryView):
                    ModerationMediaGate(ui: media) {
                        GalleryEmbedView(gallery: galleryView, shouldBlur: false)
                            .modifier(ReadOnlyPostMediaModifier())
                    }
                    .catbirdClip(nestedEmbedRadius)
                    .padding(.top, Space.xs)

                case .appBskyEmbedExternalView(let external):
                    ModerationMediaGate(ui: media) {
                        PostExternalEmbedContent(
                            external: external.external,
              atmosphereData: external.data,
                            postID: postID,
                            enclosingAuthorDID: post.author.did.didString(),
                            presentationMode: useFullPostStyle ? .inlineWithSheetExpand : .sheetOnly
                        )
                    }
                    .padding(.top, Space.xs)

                case .appBskyEmbedVideoView(let video):
                    ModerationMediaGate(ui: media) {
                        PostVideoEmbedContent(video: video, postID: postID)
                    }
                    .catbirdClip(nestedEmbedRadius)
                    .padding(.top, Space.xs)

                case .appBskyEmbedRecordView(let record):
                    // For a record within a record, we'll just show a minimal reference
                    // without creating another nested embed
                    if let (tileRef, _) = Self.tileReference(for: record.record) {
                        let label = tileRef.previewTitle.map { "Quoting Web Tile: \($0)" } ?? "Quoting a Web Tile"
                        Text(label)
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, Space.xs)
                    } else {
                        switch record.record {
                        case .appBskyEmbedRecordViewRecord(let viewRecord):
                            VStack(alignment: .leading, spacing: Space.xs) {
                                HStack {
                                    Image(systemName: "chevron.forward.circle")
                                        .appFont(AppTextRole.caption)
                                        .foregroundStyle(.secondary)

                                    EmbeddedAuthorNameView(
                                        name: String(
                                            localized: "Quoting @\(viewRecord.author.handle.description)",
                                            comment: "Nested quote attribution inside an embedded post — variable is the quoted author's handle"
                                        ),
                                        verification: viewRecord.author.verification,
                                        isAutomated: AutomationBadge.isSelfDeclared(labels: viewRecord.author.labels, authorDID: viewRecord.author.did)
                                    )
                                        .appFont(AppTextRole.caption)
                                        .fontWeight(.medium)
                                        .foregroundStyle(.secondary)

                                    Image(systemName: "quote.bubble")
                                        .appFont(AppTextRole.caption)
                                        .foregroundStyle(.secondary)
                                        .textScale(.secondary)
                                }
                            }
                            .padding(.top, Space.xs)
                        case .appBskyEmbedRecordViewNotFound:
                            Text("Quoting a deleted post")
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(.secondary)
                                .padding(.top, Space.xs)
                        case .appBskyEmbedRecordViewBlocked(let nestedBlocked):
                            blockedView(nestedBlocked)
                                .padding(.top, Space.xs)
                        case .appBskyFeedDefsGeneratorView(let generator):
                            Text("Quoting feed: \(generator.displayName)")
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(.secondary)
                                .padding(.top, Space.xs)
                        case .appBskyGraphDefsListView(let list):
                            Text("Quoting list: \(list.name)")
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(.secondary)
                                .padding(.top, Space.xs)
                        default:
                            Text("Quoting a post")
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(.secondary)
                                .padding(.top, Space.xs)
                        }
                    }
                case .appBskyEmbedRecordWithMediaView(let recordWithMediaView):
                    // For record with media, we prioritize showing the media
                    VStack(spacing: Space.sm) {
                        switch recordWithMediaView.media {
                        case .appBskyEmbedImagesView(let imagesView):
                            ModerationMediaGate(
                                ui: media,
                                reservedAspectRatio: ViewImageGridView.layoutAspectRatio(for: imagesView.images)
                            ) {
                                ViewImageGridView(viewImages: imagesView.images, shouldBlur: false)
                                    .modifier(ReadOnlyPostMediaModifier())
                            }
                            .catbirdClip(nestedEmbedRadius)
                            .padding(.top, Space.xs)

                        case .appBskyEmbedGalleryView(let galleryView):
                            ModerationMediaGate(ui: media) {
                                GalleryEmbedView(gallery: galleryView, shouldBlur: false)
                                    .modifier(ReadOnlyPostMediaModifier())
                            }
                            .catbirdClip(nestedEmbedRadius)
                            .padding(.top, Space.xs)

                        case .appBskyEmbedExternalView(let externalView):
                            ModerationMediaGate(ui: media) {
                                PostExternalEmbedContent(
                                    external: externalView.external,
                  atmosphereData: externalView.data,
                                    postID: "\(postID)-embedded",
                                    enclosingAuthorDID: post.author.did.didString(),
                                    presentationMode: useFullPostStyle ? .inlineWithSheetExpand : .sheetOnly
                                )
                            }
                            .padding(.top, Space.xs)

                        case .appBskyEmbedVideoView(let videoView):
                            ModerationMediaGate(ui: media) {
                                PostVideoEmbedContent(video: videoView, postID: "\(postID)-embedded-\(videoView.cid)")
                            }
                            .catbirdClip(nestedEmbedRadius)
                            .padding(.top, Space.xs)

                        case .unexpected:
                            EmptyView()
                        }
                    }

                case .unexpected:
                    // Simple fallback for unexpected content
                    Text("This content can’t be shown")
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, Space.xs)

                }
            }
        }
    }
  private var notFoundView: some View {
    placeholder("Deleted post", systemImage: "trash")
  }

  /// Stands in for something the post shares that can't be shown, and says why.
  private func placeholder(_ message: LocalizedStringKey, systemImage: String) -> some View {
    HStack(spacing: Space.sm) {
      Image(systemName: systemImage)
        .accessibilityHidden(true)
      Text(message)
    }
    .appFont(AppTextRole.subheadline)
    .foregroundStyle(theme.text(.secondary))
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .feedEmbedCardStyle()
    // Use fixed sizing to prevent layout jumps
    .fixedSize(horizontal: false, vertical: true)
  }

    @ViewBuilder
    private func blockedView(_ blocked: AppBskyEmbedRecord.ViewBlocked) -> some View {
        BlockedContentCard(
            relationship: BlockRelationship(viewBlocked: blocked),
            authorDid: blocked.author.did.didString(),
            postUri: blocked.uri,
            variant: .embedCompact,
            path: $path
        )
    }

  private func detachedView(_ detached: AppBskyEmbedRecord.ViewDetached) -> some View {
    placeholder("Removed by author", systemImage: "eye.slash")
  }

  private func generatorView(_ generator: AppBskyFeedDefs.GeneratorView) -> some View {
    CollectionEmbedCard(item: .feed(generator))
      .catbirdAccessibleCardButton(
        hint: CatbirdAccessibilityCopy.openFeedHint,
        isEnabled: !isReadOnlyPreview
      ) {
        appState.feedGeneratorInfoCache.store(generator)
        path.append(NavigationDestination.feed(generator.uri))
      }
      // Use fixed sizing to prevent layout jumps
      .fixedSize(horizontal: false, vertical: true)
  }

  private func listView(_ list: AppBskyGraphDefs.ListView) -> some View {
    CollectionEmbedCard(item: .list(list))
      .catbirdAccessibleCardButton(
        hint: CatbirdAccessibilityCopy.openListHint,
        isEnabled: !isReadOnlyPreview
      ) {
        path.append(NavigationDestination.list(list.uri))
      }
      // Use fixed sizing to prevent layout jumps
      .fixedSize(horizontal: false, vertical: true)
  }

  private var unsupportedView: some View {
    placeholder("This content can’t be shown", systemImage: "questionmark.circle")
  }
}

// MARK: - Embedded Labeler Container

private struct LabelerEmbedContainerView: View {
    let labeler: AppBskyLabelerDefs.LabelerView
    let isReadOnlyPreview: Bool
    let onOpenProfile: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.moderationPolicy) private var moderationPolicy

    @State private var likeRecordURI: ATProtocolURI?
    @State private var likeCount: Int
    @State private var isLikeBusy = false
    @State private var isSubscriptionBusy = false

    init(
        labeler: AppBskyLabelerDefs.LabelerView,
        isReadOnlyPreview: Bool,
        onOpenProfile: @escaping () -> Void
    ) {
        self.labeler = labeler
        self.isReadOnlyPreview = isReadOnlyPreview
        self.onOpenProfile = onOpenProfile
        self._likeRecordURI = State(initialValue: labeler.viewer?.like)
        self._likeCount = State(initialValue: labeler.likeCount ?? 0)
    }

    private var labelerDID: String { labeler.creator.did.didString() }
    private var canSubscribe: Bool { labelerDID != ModerationPrefs.blueskyModerationDID }

    private var isSubscribed: Bool {
        guard moderationPolicy.accountDID == appState.userDID else {
            return !canSubscribe
        }
        return LabelerLabelSettings.isSubscribed(labelerDID, prefs: moderationPolicy.prefs)
    }

    var body: some View {
        LabelerView(
            labeler: labeler,
            isLiked: likeRecordURI != nil,
            likeCount: likeCount,
            isLikeBusy: isLikeBusy,
            isSubscribed: isSubscribed,
            isSubscriptionBusy: isSubscriptionBusy,
            canSubscribe: canSubscribe,
            onLikeTapped: isReadOnlyPreview ? nil : { toggleLike(shouldLike: $0) },
            onSubscribeTapped: isReadOnlyPreview ? nil : { toggleSubscription(shouldSubscribe: $0) }
        )
        .catbirdAccessibleContainerAction(
            String(
                localized: "Open moderation service",
                comment: "VoiceOver action to open an embedded moderation labeler profile."
            ),
            isEnabled: !isReadOnlyPreview,
            action: onOpenProfile
        )
        .onChange(of: labeler.uri) { _, _ in
            likeRecordURI = labeler.viewer?.like
            likeCount = labeler.likeCount ?? 0
        }
    }

    private func toggleLike(shouldLike: Bool) {
        guard !isLikeBusy, let client = appState.atProtoClient else { return }
        let account = appState.userDID
        let previousLikeURI = likeRecordURI
        let previousCount = likeCount

        if shouldLike {
            guard previousLikeURI == nil else { return }
            likeCount = previousCount + 1
        } else {
            guard previousLikeURI != nil else { return }
            likeCount = max(0, previousCount - 1)
        }
        isLikeBusy = true

        Task { @MainActor in
            defer {
                if appState.userDID == account {
                    isLikeBusy = false
                }
            }
            do {
                let did = try await client.getDid()
                guard appState.userDID == account else { return }
                if shouldLike {
                    let likeRecord = AppBskyFeedLike(
                        subject: ComAtprotoRepoStrongRef(uri: labeler.uri, cid: labeler.cid),
                        createdAt: ATProtocolDate(date: Date()),
                        via: nil
                    )
                    let input = ComAtprotoRepoCreateRecord.Input(
                        repo: try ATIdentifier(string: did),
                        collection: AppBskyFeedLike.typeNSID,
                        record: .record(likeRecord)
                    )
                    let (code, data) = try await client.com.atproto.repo.createRecord(input: input)
                    guard appState.userDID == account else { return }
                    if (200..<300).contains(code), let uri = data?.uri {
                        likeRecordURI = uri
                    } else {
                        likeRecordURI = previousLikeURI
                        likeCount = previousCount
                        showFailureToast(
                            String(
                                localized: "Couldn’t like this moderation service. Try again.",
                                comment: "Error toast when liking a moderation labeler fails."
                            )
                        )
                    }
                } else {
                    guard let existingURI = previousLikeURI, let rkey = existingURI.recordKey else {
                        likeRecordURI = previousLikeURI
                        likeCount = previousCount
                        return
                    }
                    let input = ComAtprotoRepoDeleteRecord.Input(
                        repo: try ATIdentifier(string: did),
                        collection: AppBskyFeedLike.typeNSID,
                        rkey: try RecordKey(keyString: rkey)
                    )
                    let (code, _) = try await client.com.atproto.repo.deleteRecord(input: input)
                    guard appState.userDID == account else { return }
                    if (200..<300).contains(code) {
                        likeRecordURI = nil
                    } else {
                        likeRecordURI = previousLikeURI
                        likeCount = previousCount
                        showFailureToast(
                            String(
                                localized: "Couldn’t unlike this moderation service. Try again.",
                                comment: "Error toast when unliking a moderation labeler fails."
                            )
                        )
                    }
                }
            } catch {
                guard appState.userDID == account else { return }
                likeRecordURI = previousLikeURI
                likeCount = previousCount
                showFailureToast(
                    String(
                        localized: "Couldn’t update your like. Try again.",
                        comment: "Error toast when updating a moderation labeler like fails."
                    )
                )
            }
        }
    }

    private func toggleSubscription(shouldSubscribe: Bool) {
        guard canSubscribe, !isSubscriptionBusy else { return }
        let account = appState.userDID
        let manager = appState.preferencesManager
        let did = labeler.creator.did
        isSubscriptionBusy = true

        Task { @MainActor in
            defer {
                if appState.userDID == account, manager.accountDID == account {
                    isSubscriptionBusy = false
                }
            }
            do {
                if !appState.moderationPolicy.isConfirmed || appState.moderationPolicy.accountDID != account {
                    _ = try await manager.refreshSettingsPreferences(expectedAccountDID: account)
                    guard appState.userDID == account, manager.accountDID == account else { return }
                }
                if shouldSubscribe {
                    try await manager.addLabeler(did, expectedAccountDID: account)
                } else {
                    try await manager.removeLabeler(did, expectedAccountDID: account)
                }
            } catch {
                guard appState.userDID == account, manager.accountDID == account else { return }
                showFailureToast(
                    String(
                        localized: "Couldn’t update your subscription. Try again.",
                        comment: "Error toast when subscribing or unsubscribing from a moderation labeler fails."
                    )
                )
            }
        }
    }

    private func showFailureToast(_ message: String) {
        appState.toastManager.show(
            ToastItem(
                message: message,
                icon: "exclamationmark.triangle.fill",
                duration: 3.0
            )
        )
    }
}

// MARK: - Embed Card Style

extension View {
    /// Shared chrome for quote, link and site cards so sibling embeds share one
    /// continuous radius, fill and hairline, and propagate concentric inner radii.
    func feedEmbedCardStyle(contentInset: CGFloat = 0) -> some View {
        concentricEmbedCard(.embed, contentInset: contentInset)
    }
}
