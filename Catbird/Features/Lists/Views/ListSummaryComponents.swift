import Nuke
import NukeUI
import Petrel
import SwiftUI


// MARK: - Member Count Formatting

public enum MemberCountFormatter {
  private static let lock = NSLock()
  /// Safety invariant: Synchronized access is protected by `lock`.
  nonisolated(unsafe) private static var cache: [String: String] = [:]

  public static func format(count: Int, locale: Locale = .current) -> String {
    let key = "\(locale.identifier)|\(count)"
    lock.lock()
    if let cached = cache[key] {
      lock.unlock()
      return cached
    }
    lock.unlock()

    let formatted = String(
      localized: "\(count) members",
      locale: locale,
      comment: "Number of members on a user list — %1$lld is the member count."
    )
    lock.lock()
    cache[key] = formatted
    lock.unlock()
    return formatted
  }
}

// MARK: - ListView Extension

extension AppBskyGraphDefs.ListView {
  func updatingListItemCount(_ newCount: Int?) -> AppBskyGraphDefs.ListView {
    AppBskyGraphDefs.ListView(
      uri: uri,
      cid: cid,
      creator: creator,
      name: name,
      purpose: purpose,
      description: description,
      descriptionFacets: descriptionFacets,
      avatar: avatar,
      listItemCount: newCount,
      labels: labels,
      viewer: viewer,
      indexedAt: indexedAt
    )
  }
}
// MARK: - Purpose Styling

/// Shared icon, hue, and labels for each list purpose so every list surface reads the same.
extension AppBskyGraphDefs.ListPurpose {
  var symbolName: String {
    switch self {
    case .appbskygraphdefscuratelist:
      return "person.2.fill"
    case .appbskygraphdefsmodlist:
      return "shield.lefthalf.filled"
    case .appbskygraphdefsreferencelist:
      return "person.crop.rectangle.stack.fill"
    default:
      return "list.bullet"
    }
  }

  var hue: CatbirdHue {
    switch self {
    case .appbskygraphdefscuratelist:
      return .pond
    case .appbskygraphdefsmodlist:
      return .laurel
    case .appbskygraphdefsreferencelist:
      return .thistle
    default:
      return .slate
    }
  }

  /// Short label for badges, such as "Curated".
  var shortLabel: String {
    switch self {
    case .appbskygraphdefscuratelist:
      return String(localized: "Curated", comment: "Short badge label for a curated people list.")
    case .appbskygraphdefsmodlist:
      return String(localized: "Moderation", comment: "Short badge label for a moderation list used to mute or block accounts.")
    case .appbskygraphdefsreferencelist:
      return String(localized: "Reference", comment: "Short badge label for a starter-pack reference list.")
    default:
      return String(localized: "List", comment: "Generic short badge label for a user list.")
    }
  }

  /// Label for row subtitles, such as "Curated list".
  var listKindLabel: String {
    switch self {
    case .appbskygraphdefscuratelist:
      return String(localized: "Curated list", comment: "Row subtitle label for a curated people list.")
    case .appbskygraphdefsmodlist:
      return String(localized: "Moderation list", comment: "Row subtitle label for a moderation list used to mute or block accounts.")
    case .appbskygraphdefsreferencelist:
      return String(localized: "Starter pack list", comment: "Row subtitle label for a starter pack reference list.")
    default:
      return String(localized: "List", comment: "Generic row subtitle label for a user list.")
    }
  }
}

// MARK: - List Avatar

/// A list's avatar, or its purpose's symbol on a solid tile when it has none.
struct ListAvatarView: View {
  let list: AppBskyGraphDefs.ListView
  var size: CGFloat = AvatarSize.lg

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.displayScale) private var displayScale
  @Environment(\.moderationPolicy) private var moderationPolicy

  /// Grows with the avatar, so a list looks the same in a row and on its own page.
  private var radius: Radius {
    if size >= AvatarSize.xl { return .lg }
    return size >= AvatarSize.lg ? .md : .sm
  }

  var body: some View {
    Group {
      if moderationPolicy.concealsArtwork(labels: list.labels, creator: list.creator) {
        CatbirdAvatarConcealedFill(size: size)
      } else if let request = CatbirdAvatar.resizedRequest(
        for: list.finalAvatarURL(), sizeInPoints: size, displayScale: displayScale)
      {
        if let cached = ImageLoadingManager.cachedImage(for: request) {
          Image(platformImage: cached)
            .resizable()
            .scaledToFill()
        } else {
          LazyImage(request: request) { state in
            if let image = state.image {
              image
                .resizable()
                .scaledToFill()
            } else {
              placeholder
            }
          }
          .pipeline(ImageLoadingManager.shared.pipeline)
          .priority(.high)
        }
      } else {
        placeholder
      }
    }
    .frame(width: size, height: size)
    .catbirdClip(radius)
    .overlay {
      radius.shape
        .strokeBorder(theme.border(.subtle), lineWidth: 1 / max(displayScale, 1))
    }
    .accessibilityHidden(true)
  }

  private var placeholder: some View {
    ZStack {
      theme.hue(list.purpose.hue).fill
      Image(systemName: list.purpose.symbolName)
        .appFont(fixedSize: size * CatbirdKindMark.symbolScale, weight: .semibold)
        .foregroundStyle(CatbirdHue.onFill)
    }
  }
}

// MARK: - Purpose Badge

/// A small capsule naming the list's purpose.
struct ListPurposeBadge: View {
  let purpose: AppBskyGraphDefs.ListPurpose
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    let hue = theme.hue(purpose.hue)
    HStack(spacing: Space.xs) {
      Image(systemName: purpose.symbolName)
        .imageScale(.small)
        .foregroundStyle(hue.ink)
        .accessibilityHidden(true)
      Text(purpose.shortLabel)
        .foregroundStyle(theme.text(.primary))
    }
    .appFont(AppTextRole.caption2.weight(.semibold))
    .padding(.horizontal, Space.sm)
    .padding(.vertical, Space.xs)
    .background(hue.wash, in: Capsule())
  }
}

// MARK: - List Summary Row

/// The standard row for a list: avatar, name, kind and size, and a short description.
struct ListSummaryRow: View {
  let list: AppBskyGraphDefs.ListView
  /// Shows "by @handle" in the subtitle, for lists that aren't the viewer's own.
  var showsCreator: Bool = false
  var showsDisclosureIndicator: Bool = true
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.locale) private var locale

  var body: some View {
    HStack(alignment: .center, spacing: Space.md) {
      ListAvatarView(list: list, size: AvatarSize.lg)

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(list.name)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)

        Text(subtitle)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)

        if let description = trimmedDescription {
          Text(description)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)
            .padding(.top, Space.hairline)
        }
      }

      Spacer(minLength: Space.sm)

      if showsDisclosureIndicator {
        Image(systemName: "chevron.forward")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)
      }
    }
    .padding(.vertical, Space.xs)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private var subtitle: String {
    let count = list.listItemCount ?? 0
    let members = MemberCountFormatter.format(count: count, locale: locale)
    var parts = [list.purpose.listKindLabel, members]
    if showsCreator {
      parts.append(String(
        localized: "by @\(list.creator.handle.description)",
        locale: locale,
        comment: "List creator attribution in list summary subtitle — %1$@ is the creator's handle (without @)."
      ))
    }
    return parts.joined(separator: " · ")
  }

  private var trimmedDescription: String? {
    guard let description = list.description?.trimmingCharacters(in: .whitespacesAndNewlines),
          !description.isEmpty
    else { return nil }
    return description
  }
}

// MARK: - Preview

private func previewList(
  name: String,
  purpose: AppBskyGraphDefs.ListPurpose,
  description: String?,
  count: Int
) -> AppBskyGraphDefs.ListView? {
  let did = #did("did:plc:previewcreator")
  let handle = #handle("alice.bsky.social")
  guard let uri = try? ATProtocolURI(uriString: "at://did:plc:previewcreator/app.bsky.graph.list/\(name.count)")
  else { return nil }
  return AppBskyGraphDefs.ListView(
    uri: uri,
    cid: CIDString(CID.fromDAGCBOR(Data(name.utf8))),
    creator: AppBskyActorDefs.ProfileView(did: did, handle: handle),
    name: name,
    purpose: purpose,
    description: description,
    listItemCount: count,
    indexedAt: ATProtocolDate(date: Date())
  )
}

#if os(iOS)
#if DEBUG
#Preview("List rows") {
  let lists = [
    previewList(name: "Science Writers", purpose: .appbskygraphdefscuratelist, description: "Journalists and researchers who write about space, climate, and biology.", count: 42),
    previewList(name: "Spam Accounts", purpose: .appbskygraphdefsmodlist, description: nil, count: 1),
    previewList(name: "Swift Developers Starter Pack", purpose: .appbskygraphdefsreferencelist, description: "People building apps with Swift and SwiftUI.", count: 18),
  ].compactMap { $0 }

  List {
    if let first = lists.first {
      Section {
        HStack(spacing: 14) {
          ListAvatarView(list: first, size: 64)
          VStack(alignment: .leading, spacing: 6) {
            Text(first.name).appFont(AppTextRole.title3).fontWeight(.bold)
            ListPurposeBadge(purpose: first.purpose)
          }
        }
      }
    }
    Section("People Lists") {
      ForEach(lists, id: \.uri) { list in
        ListSummaryRow(list: list, showsCreator: true)
      }
    }
  }
  .listStyle(.insetGrouped)
  .previewWithMockEnvironment()
}
#endif
#endif
