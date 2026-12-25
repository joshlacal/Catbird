import SwiftUI

/// A form section whose rows, header and footer follow the app's text settings. Text that sets its
/// own font keeps it.
struct SettingsSection<Header: View, Content: View, Footer: View>: View {
  private let header: Header
  private let content: Content
  private let footer: Footer

  init(
    @ViewBuilder content: () -> Content,
    @ViewBuilder header: () -> Header,
    @ViewBuilder footer: () -> Footer
  ) {
    self.header = header()
    self.content = content()
    self.footer = footer()
  }

  var body: some View {
    SwiftUI.Section {
      content.modifier(SettingsFont(role: .body)).progressViewStyle(SettingsLoadingStyle())
    } header: {
      header.modifier(SettingsFont(role: headerRole))
    } footer: {
      footer.modifier(SettingsFont(role: .footnote))
    }
  }

  private var headerRole: AppTextRole { .formSectionHeading }
}

extension AppTextRole {
  /// Since iOS 26 a form's headers are as large as its rows; before, they were small capitals.
  static var formSectionHeading: AppTextRole {
    if #available(iOS 26.0, macOS 26.0, *) { .sectionHeading } else { .footnote }
  }
}

extension SettingsSection where Header == EmptyView, Footer == EmptyView {
  init(@ViewBuilder content: () -> Content) {
    self.init(content: content, header: EmptyView.init, footer: EmptyView.init)
  }
}

extension SettingsSection where Footer == EmptyView {
  init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
    self.init(content: content, header: header, footer: EmptyView.init)
  }
}

extension SettingsSection where Header == EmptyView {
  init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
    self.init(content: content, header: EmptyView.init, footer: footer)
  }

  init(footer: Footer, @ViewBuilder content: () -> Content) {
    self.init(content: content, footer: { footer })
  }
}

extension SettingsSection where Header == Text, Footer == EmptyView {
  init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) {
    self.init(content: content, header: { Text(titleKey) })
  }

  @_disfavoredOverload
  init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content) {
    self.init(content: content, header: { Text(title) })
  }
}

/// Puts a loading row's spinner beside its text instead of above it, on iPhone and iPad.
private struct SettingsLoadingStyle: ProgressViewStyle {
  func makeBody(configuration: Configuration) -> some View {
    #if os(iOS)
      if let label = configuration.label, configuration.fractionCompleted == nil {
        HStack(spacing: Space.sm) {
          ProgressView()
          label.foregroundStyle(.secondary)
        }
      } else {
        ProgressView(configuration)
      }
    #else
      ProgressView(configuration)
    #endif
  }
}

/// The app's font on iPhone and iPad. On the Mac, Settings keeps the system's smaller sizes.
private struct SettingsFont: ViewModifier {
  let role: AppTextRole

  func body(content: Content) -> some View {
    #if os(iOS)
      content.appFont(role)
    #else
      content
    #endif
  }
}
