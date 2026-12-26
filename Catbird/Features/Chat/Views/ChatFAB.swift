//
//  ChatFAB.swift
//  Catbird
//
//  Created by Claude on 5/10/25.
//

import SwiftUI

#if os(iOS)

struct ChatFAB: View {
  let newMessageAction: () -> Void
  var matchedSourceID: String = "compose"
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.composerTransitionNamespace) private var composerNamespace

  private let circleSize: CGFloat = 62

  var body: some View {
    Button {
      PlatformHaptics.light()
      self.newMessageAction()
    } label: {
      ZStack {
        Image(systemName: "plus")
          .resizable()
          .scaledToFit()
          .frame(width: 30, height: 30)
          .foregroundStyle(theme.onAccent)
      }
      .frame(width: circleSize, height: circleSize)
      .contentShape(Circle())
      .modifier(ChatFABMatchedSourceModifier(namespace: composerNamespace, id: matchedSourceID))
    }
    .buttonStyle(.plain)
    .clipShape(Circle())
      .catbirdGlass(.regular, in: Circle(), interactive: true, tinted: true)
    .catbirdElevation(.floating)
    .accessibilityLabel("New message")
    .accessibilityHint("Starts a new conversation")
  }
}

private struct ChatFABMatchedSourceModifier: ViewModifier {
  let namespace: Namespace.ID?
  let id: String

  @ViewBuilder func body(content: Content) -> some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      content.composerMatchedSource(namespace: namespace, id: id)
    } else {
      content
    }
  }
}

#Preview("ChatFAB") {
  ZStack {
    Color.systemGroupedBackground.ignoresSafeArea()
    ChatFAB(newMessageAction: {})
  }
}

#endif
