import SwiftUI

/// Switches between two views of a page from the middle of its navigation bar: the system's glass tabs, or its
/// segmented control before iOS 27 and macOS 27.
///
/// Place it in `ToolbarItem(placement: .principal)` and keep the page's `navigationTitle`. The bar shows the picker
/// instead of the title, but VoiceOver, the back button's menu and the Mac's window still name the page by it.
struct CatbirdBarPicker<Selection: Hashable, Options: View>: View {
  private let title: LocalizedStringKey
  private let options: Options
  @Binding private var selection: Selection
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  /// - Parameters:
  ///   - title: Names the picker for VoiceOver. It is not shown.
  ///   - options: One `Text` with a `tag` for each view.
  init(_ title: LocalizedStringKey, selection: Binding<Selection>, @ViewBuilder options: () -> Options) {
    self.title = title
    self._selection = selection
    self.options = options()
  }

  var body: some View {
    let fullWidth: CGFloat = horizontalSizeClass == .compact ? 220 : 280
    styledPicker
      .labelsHidden()
      // The bar offers the room that its buttons leave. In the narrow column of an iPad and on a zoomed iPhone that is
      // less than the full width.
      .frame(idealWidth: fullWidth, maxWidth: fullWidth)
      .frame(height: ControlHeight.sm)
  }

  @ViewBuilder
  private var styledPicker: some View {
    let picker = Picker(title, selection: $selection) { options }
    #if compiler(>=6.4)
      if #available(anyAppleOS 27.0, *) {
        picker
          .buttonBorderShape(.capsule)
          .pickerStyle(.tabs)
      } else {
        picker.pickerStyle(.segmented)
      }
    #else
      picker.pickerStyle(.segmented)
    #endif
  }
}
