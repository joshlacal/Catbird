import SwiftUI

struct OnboardingPrimerTwoRoomsCard: View {
  @Environment(\.catbirdTheme) private var catbirdTheme

  let glassUnionNamespace: Namespace.ID

  private var shieldGreen: Color { catbirdTheme.semantic(.encryptionShield) }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xl) {
      Spacer(minLength: 4)

      twoRoomsVisualMiniature

      VStack(alignment: .leading, spacing: Space.sm) {
        Text("One @handle, Two Rooms")
          .appFont(AppTextRole.display)
          .minimumScaleFactor(0.75)
          .lineLimit(2)

        Text(
          "Post openly to all of Bluesky in the Public Square—or step into shielded rooms that not even Catbird can read."
        )
        .appFont(AppTextRole.body)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .lineLimit(2)
        .minimumScaleFactor(0.85)
      }

      Spacer(minLength: 4)
    }
    .padding(.horizontal, Space.xxl)
    .accessibilityIdentifier("onboarding.primer.twoRooms")
  }

  @ViewBuilder
  private var twoRoomsVisualMiniature: some View {
    HStack(spacing: Space.md) {
      VStack(alignment: .leading, spacing: Space.md) {
        HStack(spacing: Space.sm) {
          Image(systemName: "globe")
            .appFont(AppTextRole.subheadline.weight(.bold))
            .foregroundStyle(catbirdTheme.accentText)
          Text("Public Square")
            .appFont(AppTextRole.caption.weight(.bold))
            .foregroundStyle(catbirdTheme.text(.primary))
        }
        Text("Open posts, quotes, and community scenes across Bluesky.")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(3)
        Spacer(minLength: 0)
        Label("Portable @handle", systemImage: "at")
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(catbirdTheme.accentText)
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity, minHeight: 148, alignment: .topLeading)
      .modifier(UnionGlassRoomCardModifier(unionID: "two-rooms", namespace: glassUnionNamespace, tint: nil))

      VStack(alignment: .leading, spacing: Space.md) {
        HStack(spacing: Space.sm) {
          Image(systemName: "checkmark.shield.fill")
            .appFont(AppTextRole.subheadline.weight(.bold))
            .foregroundStyle(shieldGreen)
          Text("Shielded Rooms")
            .appFont(AppTextRole.caption.weight(.bold))
            .foregroundStyle(catbirdTheme.text(.primary))
        }
        Text("End-to-end encrypted group chats & private circles.")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(3)
        Spacer(minLength: 0)
        Label("Locked on device", systemImage: "lock.fill")
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(shieldGreen)
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity, minHeight: 148, alignment: .topLeading)
      .modifier(UnionGlassRoomCardModifier(unionID: "two-rooms", namespace: glassUnionNamespace, tint: shieldGreen))
    }
  }
}

struct OnboardingPrimerLensCard: View {
  private struct SampleMiniRow: Identifiable {
    let id: String
    let handle: String
    let snippet: String
    let badge: String
    let isOriginal: Bool
  }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdTheme) private var catbirdTheme

  @Binding var focusSliderDetent: Int

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xl) {
      Spacer(minLength: 4)

      interactiveLensMiniature

      VStack(alignment: .leading, spacing: Space.sm) {
        Text("Your Lens, Not a Slot Machine")
          .appFont(AppTextRole.display)
          .minimumScaleFactor(0.75)
          .lineLimit(2)

        Text(
          "Catbird Intelligence sorts topics and cuts down on reposts right on your device. You choose how much, and nothing is sold."
        )
        .appFont(AppTextRole.body)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .lineLimit(2)
        .minimumScaleFactor(0.85)
      }

      Spacer(minLength: 4)
    }
    .padding(.horizontal, Space.xxl)
    .accessibilityIdentifier("onboarding.primer.yourLens")
  }

  private var interactiveLensMiniature: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack {
        Label("Try Optical Focus", systemImage: "camera.aperture")
          .appFont(AppTextRole.caption.weight(.bold))
          .foregroundStyle(catbirdTheme.accentText)
        Spacer()
        Text(focusDetentLabel)
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.secondary))
      }

      HStack(spacing: Space.sm) {
        ForEach(0..<3, id: \.self) { level in
          CatbirdChip(
            title: Text(level == 0 ? "Unfiltered" : (level == 1 ? "Balanced" : "Crisp Originals")),
            isSelected: focusSliderDetent == level,
            size: .sm,
            haptic: false
          ) {
            guard focusSliderDetent != level else { return }
            OnboardingHaptics.selection()
            Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
              focusSliderDetent = level
            }
          }
          .frame(maxWidth: .infinity)
        }
      }

      VStack(spacing: Space.sm) {
        ForEach(sampleLensMiniRows) { row in
          HStack(spacing: Space.sm) {
            Circle()
              .fill(row.isOriginal ? catbirdTheme.accentChrome : catbirdTheme.semantic(.warning))
              .frame(width: 8, height: 8)
            Text(row.handle)
              .appFont(AppTextRole.caption2.weight(.bold))
            Text(row.snippet)
              .appFont(AppTextRole.caption2)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .lineLimit(1)
            Spacer()
            Text(row.badge)
              .appFont(AppTextRole.caption2.weight(.semibold))
              .foregroundStyle(row.isOriginal ? catbirdTheme.accentText : catbirdTheme.text(.secondary))
          }
          .padding(.horizontal, Space.md)
          .padding(.vertical, Space.sm)
          .background(catbirdTheme.surface(.grouped), in: Radius.md.shape)
        }
      }
    }
    .padding(Space.md)
    .catbirdGlass(.regular, in: Radius.xl.shape)
  }

  private var focusDetentLabel: String {
    switch focusSliderDetent {
    case 0: "Repost floods visible"
    case 1: "Loud reposts softened"
    default: "100% original craft"
    }
  }

  private var sampleLensMiniRows: [SampleMiniRow] {
    switch focusSliderDetent {
    case 0:
      return [
        .init(
          id: "r1", handle: "@loud.aggregator", snippet: "Reposted 19 hot-take threads in 10m",
          badge: "Repost ×19", isOriginal: false
        ),
        .init(
          id: "o1", handle: "@mira.shaders", snippet: "Metal cloud raymarcher at 120Hz",
          badge: "Original", isOriginal: true
        ),
        .init(
          id: "r2", handle: "@viral.dunks", snippet: "Quote-pile argument from cable news",
          badge: "High Heat", isOriginal: false
        )
      ]
    case 1:
      return [
        .init(
          id: "o1", handle: "@mira.shaders", snippet: "Metal cloud raymarcher at 120Hz",
          badge: "Original", isOriginal: true
        ),
        .init(
          id: "o2", handle: "@kenji.bakes", snippet: "78% hydration country loaf crumb test",
          badge: "Original", isOriginal: true
        ),
        .init(
          id: "r1", handle: "@loud.aggregator", snippet: "Reposts tamed to Originals-Only",
          badge: "Tamed", isOriginal: true
        )
      ]
    default:
      return [
        .init(
          id: "o1", handle: "@mira.shaders", snippet: "Metal cloud raymarcher at 120Hz",
          badge: "Maker", isOriginal: true
        ),
        .init(
          id: "o2", handle: "@kenji.bakes", snippet: "78% hydration country loaf crumb test",
          badge: "Anchor", isOriginal: true
        ),
        .init(
          id: "o3", handle: "@ava.transit", snippet: "Night-train clockface transfer map",
          badge: "Maker", isOriginal: true
        )
      ]
    }
  }
}

struct OnboardingPrimerPocketKeysCard: View {
  @Environment(\.catbirdTheme) private var catbirdTheme

  private var shieldGreen: Color { catbirdTheme.semantic(.encryptionShield) }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xl) {
      Spacer(minLength: 4)

      HStack(spacing: Space.lg) {
        ZStack {
          Radius.lg.shape
            .fill(catbirdTheme.surface(.elevated))
            .frame(width: AvatarSize.xl, height: AvatarSize.xl)
          Image(systemName: "key.horizontal.fill")
            .appFont(AppTextRole.title2.weight(.bold))
            .foregroundStyle(shieldGreen)
        }

        VStack(alignment: .leading, spacing: Space.xs) {
          Label("Zero Setup Homework Today", systemImage: "checkmark.shield.fill")
            .appFont(AppTextRole.caption.weight(.bold))
            .foregroundStyle(shieldGreen)
          Text(
            "Set up Encrypted Chat Backups anytime in Settings to protect your private history—only if you use private chat."
          )
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(3)
        }
      }
      .padding(Space.lg)
      .frame(maxWidth: .infinity, alignment: .leading)
      .catbirdGlass(.regular, in: Radius.xl.shape)

      VStack(alignment: .leading, spacing: Space.sm) {
        Text("Your Keys Stay With You")
          .appFont(AppTextRole.display)
          .minimumScaleFactor(0.75)
          .lineLimit(2)

        Text(
          "Private rooms lock on your device. When you start using private chat, Encrypted Chat Backups keeps your history safe across devices."
        )
        .appFont(AppTextRole.body)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .lineLimit(2)
        .minimumScaleFactor(0.85)
      }

      Spacer(minLength: 4)
    }
    .padding(.horizontal, Space.xxl)
    .accessibilityIdentifier("onboarding.primer.pocketKeys")
  }
}

struct UnionGlassRoomCardModifier: ViewModifier {
  let unionID: String
  let namespace: Namespace.ID
  let tint: Color?

  func body(content: Content) -> some View {
    content
      .catbirdGlass(
        .regular,
        in: Radius.xl.shape,
        tint: tint,
        glassEffectUnion: (id: unionID, namespace: namespace)
      )
  }
}
