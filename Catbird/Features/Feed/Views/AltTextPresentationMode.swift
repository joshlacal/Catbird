import SwiftUI

enum AltTextPresentationMode: Equatable, Sendable {
  case popover
  case sheet
}

struct AltTextPresentationModifier: ViewModifier {
  let mode: AltTextPresentationMode

  func body(content: Content) -> some View {
    switch mode {
    case .popover:
      content
        .frame(minWidth: 240, idealWidth: 320, maxWidth: 400, minHeight: 120, idealHeight: 180, maxHeight: 340)
        .modifier(PopoverCompactAdaptationModifier())
    case .sheet:
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }
}

private struct PopoverCompactAdaptationModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.presentationCompactAdaptation(.popover)
    #else
      content
    #endif
  }
}
