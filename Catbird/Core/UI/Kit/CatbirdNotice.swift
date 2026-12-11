//
//  CatbirdNotice.swift
//  Catbird
//
//  Tinted inline banner: icon, optional title, message, optional action.
//  Colors resolve from `@Environment(\.catbirdTheme)` via `CatbirdTone`.
//

import SwiftUI

struct CatbirdNoticeAction: Identifiable {
  let id = UUID()
  let title: Text
  let isDestructive: Bool
  let handler: () -> Void

  init(title: LocalizedStringKey, isDestructive: Bool = false, handler: @escaping () -> Void) {
    self.title = Text(title)
    self.isDestructive = isDestructive
    self.handler = handler
  }

  init(title: Text, isDestructive: Bool = false, handler: @escaping () -> Void) {
    self.title = title
    self.isDestructive = isDestructive
    self.handler = handler
  }
}

struct CatbirdNotice: View {
  var tone: CatbirdTone
  let title: Text?
  let message: Text
  let actions: [CatbirdNoticeAction]

  @Environment(\.catbirdTheme) private var theme

  init(
    tone: CatbirdTone = .info, title: LocalizedStringKey? = nil, message: LocalizedStringKey,
    actionTitle: LocalizedStringKey? = nil, action: (() -> Void)? = nil
  ) {
    self.init(
      tone: tone, title: title.map { Text($0) }, message: Text(message),
      actionTitle: actionTitle.map { Text($0) }, action: action)
  }

  init(
    tone: CatbirdTone = .info, title: Text? = nil, message: Text, actionTitle: Text? = nil,
    action: (() -> Void)? = nil
  ) {
    let resolvedActions: [CatbirdNoticeAction]
    if let actionTitle, let action {
      resolvedActions = [CatbirdNoticeAction(title: actionTitle, handler: action)]
    } else {
      resolvedActions = []
    }
    self.init(tone: tone, title: title, message: message, actions: resolvedActions)
  }

  init(
    tone: CatbirdTone = .info,
    title: Text? = nil,
    message: Text,
    actions: [CatbirdNoticeAction]
  ) {
    self.tone = tone
    self.title = title
    self.message = message
    self.actions = actions
  }

  var body: some View {
    let toneColor = tone.color(in: theme)
    HStack(alignment: .top, spacing: Space.md) {
      Image(systemName: tone.systemImage)
        .catbirdSymbol(.row, weight: .semibold)
        .foregroundStyle(toneColor)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Space.xs) {
        if let title {
          title
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
        }
        message
          .appFont(AppTextRole.footnote)
          .foregroundStyle(title == nil ? theme.text(.primary) : theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
        if actions.count == 1, let single = actions.first {
          actionButton(for: single, toneColor: toneColor)
            .padding(.leading, -Space.md)
        } else if actions.count > 1 {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.xs) {
              ForEach(actions) { item in
                actionButton(for: item, toneColor: toneColor)
              }
            }
            VStack(alignment: .leading, spacing: Space.xs) {
              ForEach(actions) { item in
                actionButton(for: item, toneColor: toneColor)
              }
            }
          }
          .padding(.top, Space.xs)
          .padding(.leading, -Space.md)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.notice(tone))
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder
  private func actionButton(for item: CatbirdNoticeAction, toneColor: Color) -> some View {
    if item.isDestructive {
      Button(role: .destructive, action: item.handler) { item.title }
        .buttonStyle(.catbird(.destructive, size: .sm))
    } else {
      Button(action: item.handler) { item.title }
        .buttonStyle(.catbird(.quiet, size: .sm))
        .tint(toneColor)
    }
  }
}

#Preview("Notices") {
  VStack(spacing: Space.md) {
    CatbirdNotice(
      tone: .info, title: Text(verbatim: "Heads up"), message: Text(verbatim: "This is informational."))
    CatbirdNotice(
      tone: .warning, message: Text(verbatim: "Careful with this."),
      actionTitle: Text(verbatim: "Review"), action: {})
    CatbirdNotice(
      tone: .error, title: Text(verbatim: "Something failed"), message: Text(verbatim: "Try again."))
    CatbirdNotice(tone: .success, message: Text(verbatim: "Saved."))
  }
  .padding(Space.screenMargin)
}
