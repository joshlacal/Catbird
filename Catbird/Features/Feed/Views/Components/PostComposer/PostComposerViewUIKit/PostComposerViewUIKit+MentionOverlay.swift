//
//  PostComposerViewUIKit+MentionOverlay.swift
//  Catbird
//

import SwiftUI
import Petrel
import os

private let pcMentionLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Catbird", category: "PostComposerMention")

extension PostComposerViewUIKit {

  /// The list rides on the keyboard, so it shows the top three matches and leaves the line
  /// being typed in view.
  static let maxMentionSuggestions = 3

  /// Shown on top of the composer's accessory bar, just above the keyboard.
  @ViewBuilder
  func mentionSuggestionsSection(vm: PostComposerViewModel) -> some View {
    let visibleSuggestions =
      Date.now >= mentionOverlayCooldownUntil
      ? Array(vm.mentionSuggestions.prefix(Self.maxMentionSuggestions))
      : []
    Group {
      if !visibleSuggestions.isEmpty {
        VStack(spacing: 0) {
          ForEach(Array(visibleSuggestions.enumerated()), id: \.element.did) { index, profile in
            Button {
              selectMention(profile, vm: vm)
            } label: {
              inlineMentionSuggestionRow(profile)
            }
            .buttonStyle(.plain)

            if index < visibleSuggestions.count - 1 {
              CatbirdHairline(
                extent: .leadingInset(Space.lg + ControlHeight.minHitTarget + Space.md)
              )
            }
          }
        }
        .background(catbirdTheme.surface(.elevated), in: Radius.md.shape)
        .overlay {
          Radius.md.shape
            .strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1)
        }
        .catbirdElevation(.raised)
        .padding(.horizontal, Space.sm)
        .padding(.bottom, Space.xs)
        .catbirdTransition(.opacity.combined(with: .move(edge: .bottom)))
        .accessibilityIdentifier("composer-mention-suggestions")
      }
    }
    .animation(
      Motion.resolved(.enter, reduceMotion: reduceMotion),
      value: visibleSuggestions.map(\.did)
    )
  }

  private func selectMention(_ profile: AppBskyActorDefs.ProfileViewBasic, vm: PostComposerViewModel) {
    pcMentionLogger.info("PostComposerMention: Mention selected - handle: \(profile.handle.description)")
    let newCursorPosition = vm.insertMention(profile)
    pendingSelectionRange = NSRange(location: newCursorPosition, length: 0)
    vm.mentionSearchTask?.cancel()
    vm.mentionSuggestions.removeAll()
    mentionOverlayCooldownUntil = Date.now.addingTimeInterval(0.6)
  }

  @ViewBuilder
  private func inlineMentionSuggestionRow(_ profile: AppBskyActorDefs.ProfileViewBasic) -> some View {
    HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: profile.finalAvatarURL(),
        displayName: profile.displayName,
        handle: profile.handle.description,
        size: ControlHeight.minHitTarget,
        did: profile.did.didString(),
        labels: profile.labels
      )

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(profile.displayName?.isEmpty == false ? profile.displayName! : profile.handle.description)
          .appFont(AppTextRole.body.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)

        Text(verbatim: "@\(profile.handle.description)")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(1)
      }

      Spacer(minLength: 0)
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.md)
    .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
    .contentShape(Rectangle())
  }
  
  private func detectMentionRange(in text: String, cursorPos: Int) -> NSRange? {
    guard cursorPos > 0 else { 
      pcMentionLogger.trace("PostComposerMention: detectMentionRange - cursor at start")
      return nil 
    }
    
    let nsText = text as NSString
    var start = cursorPos - 1
    
    while start >= 0 {
      let char = nsText.character(at: start)
      if char == UInt16(UnicodeScalar("@").value) {
        let range = NSRange(location: start, length: cursorPos - start)
        pcMentionLogger.debug("PostComposerMention: detectMentionRange - found @ at \(start), range: \(range)")
        return range
      }
      if let scalar = UnicodeScalar(char), CharacterSet.whitespacesAndNewlines.contains(scalar) {
        pcMentionLogger.trace("PostComposerMention: detectMentionRange - found whitespace, no mention")
        return nil
      }
      start -= 1
    }
    
    pcMentionLogger.trace("PostComposerMention: detectMentionRange - no @ found")
    return nil
  }
}
