#if os(iOS)
  import UIKit

  /// Mounted only for a hydrated and moderated feed preview. The avatar views use
  /// the same scaled requests, cache, and cancellation as the rest of the native cell.
  final class FeedKnownLikersControl: UIButton {
    private var avatars: [FeedPostAvatarView] = []
    private let summary = UILabel()
    private var preview: PostKnownLikers?
    private var openProfile: ((String) -> Void)?
    private var openLikes: (() -> Void)?
    private(set) var rowHeight = ControlHeight.minHitTarget

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(summary)
      isAccessibilityElement = true
      accessibilityIdentifier = "post.knownLikers"
      accessibilityHint = String(localized: "Shows who liked this post")
      addAction(UIAction { [weak self] _ in self?.openLikes?() }, for: .primaryActionTriggered)
      // Resolve the current cell's actors only when the profile menu opens.
      menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] complete in
          let items = self?.preview?.actors.map { actor in
            UIAction(title: String(localized: "View profile of \(actor.name)")) { [weak self] _ in
              self?.openProfile?(actor.id)
            }
          }
          complete(items ?? [])
        }
      ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(
      _ likers: PostKnownLikers, context: NativePostSectionConfigureContext,
      metadataColor: UIColor, uri: String
    ) {
      let typography = context.typography
      let actions = context.actions
      rowHeight = FeedRowLayoutEngine.knownLikersHeight(typography: typography)
      summary.font = typography.caption
      summary.textColor = metadataColor
      summary.text = likers.label()
      accessibilityLabel = summary.text
      openProfile = actions.openProfile
      openLikes = { [open = actions.openLikes] in open(uri) }
      preview = likers
      while avatars.count < likers.actors.count {
        let avatar = FeedPostAvatarView()
        avatar.isUserInteractionEnabled = false
        avatar.isAccessibilityElement = false
        addSubview(avatar)
        avatars.append(avatar)
      }
      for (index, avatar) in avatars.enumerated() {
        guard index < likers.actors.count else {
          avatar.prepareForReuse()
          avatar.isHidden = true
          continue
        }
        let actor = likers.actors[index]
        avatar.isHidden = false
        avatar.configure(
          url: actor.avatarURL, pointSize: AvatarSize.xs, scale: context.displayScale, accessibilityName: actor.name,
          identity: FeedPostAvatarView.Identity(
            did: actor.id, displayName: actor.name, handle: nil, font: typography.name))
      }
      isHidden = false
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let side = AvatarSize.xs
      var offset: CGFloat = 0
      for avatar in avatars where !avatar.isHidden {
        avatar.frame = CGRect(
          x: rtl ? bounds.width - offset - side : offset,
          y: (bounds.height - side) / 2, width: side, height: side
        )
        offset += side - Space.sm
      }
      offset += Space.sm * 2
      summary.frame = CGRect(x: rtl ? 0 : offset, y: 0, width: max(0, bounds.width - offset), height: bounds.height)
    }

    func clear() {
      guard !isHidden else { return }
      isHidden = true
      preview = nil
      openProfile = nil
      openLikes = nil
      summary.text = nil
      accessibilityLabel = nil
      for avatar in avatars { avatar.prepareForReuse() }
    }
  }
#endif
