#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  /// The picker in a real navigation bar, next to the buttons it shares the bar with.
  @MainActor
  @Suite("Bar picker", .serialized, .timeLimit(.minutes(1)))
  struct CatbirdBarPickerTests {
    /// Where the picker is shown.
    enum Place: CustomTestStringConvertible {
      /// The first of two columns on an iPad, with an action and the account button at the trailing edge.
      case column(width: CGFloat)
      /// A page on an iPad, with an action at the trailing edge.
      case page(width: CGFloat)
      /// A page that was pushed on an iPhone, with an action at the trailing edge.
      case phone(width: CGFloat)

      var testDescription: String {
        switch self {
        case .column(let width): "iPad column, \(Int(width)) points"
        case .page(let width): "iPad page, \(Int(width)) points"
        case .phone(let width): "iPhone, \(Int(width)) points"
        }
      }
    }

    @Test(
      "The picker gives way to the buttons beside it",
      arguments: [Place.column(width: 400), .column(width: 410), .phone(width: 320)])
    func keepsClearOfButtons(place: Place) async throws {
      let bar = try await PickerBar(place)
      defer { bar.close() }

      let picker = try bar.pickerFrame()
      for button in bar.buttonFrames {
        let gap = max(button.minX - picker.maxX, picker.minX - button.maxX)
        #expect(gap >= Space.md, "The picker at \(picker) is \(gap) points from a button at \(button)")
      }
    }

    @Test(
      "With room to spare, the picker has its full width",
      arguments: [(Place.phone(width: 402), CGFloat(220)), (Place.page(width: 402), CGFloat(280))])
    func fullWidth(place: Place, width: CGFloat) async throws {
      let bar = try await PickerBar(place)
      defer { bar.close() }

      #expect(try bar.pickerFrame().width.rounded() == width)
    }
  }

  @MainActor
  private final class PickerBar {
    private static let options = ["Feed", "My Circles"]

    private let window: UIWindow
    private let navigation = UINavigationController(rootViewController: UIViewController())
    private let restoreAccessibility: @MainActor () -> Void

    init(_ place: CatbirdBarPickerTests.Place) async throws {
      self.restoreAccessibility = AppAccessibility.enable()
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      self.window = UIWindow(windowScene: scene)
      let buttonCount: Int
      switch place {
      case .column(let width):
        self.window.frame.size = CGSize(width: width, height: 800)
        self.navigation.traitOverrides.horizontalSizeClass = .regular
        self.navigation.viewControllers = [Self.page(showsAccount: true)]
        buttonCount = 2
      case .page(let width):
        self.window.frame.size = CGSize(width: width, height: 800)
        self.navigation.traitOverrides.horizontalSizeClass = .regular
        self.navigation.viewControllers = [Self.page(showsAccount: false)]
        buttonCount = 1
      case .phone(let width):
        self.window.frame.size = CGSize(width: width, height: 800)
        self.navigation.traitOverrides.horizontalSizeClass = .compact
        self.navigation.pushViewController(Self.page(showsAccount: false), animated: false)
        buttonCount = 2
      }
      self.window.rootViewController = self.navigation
      self.window.makeKeyAndVisible()
      try await PostListTestSupport.waitUntil(window: self.window, timeout: .seconds(15)) {
        self.elements.filter { Self.options.contains($0.label ?? "") }.count == Self.options.count
          && self.buttonFrames.count == buttonCount
      }
    }

    func close() {
      self.window.isHidden = true
      self.window.rootViewController = nil
      self.restoreAccessibility()
    }

    func pickerFrame() throws -> CGRect {
      let options = self.elements.filter { Self.options.contains($0.label ?? "") }.map(\.frame)
      let first = try #require(options.first)
      return options.dropFirst().reduce(first) { $0.union($1) }
    }

    var buttonFrames: [CGRect] {
      self.elements.filter { $0.traits.contains(.button) && !Self.options.contains($0.label ?? "") }.map(\.frame)
    }

    private var elements: [AppAccessibility.Element] {
      AppAccessibility.elements(in: self.navigation.navigationBar)
    }

    private static func page(showsAccount: Bool) -> UIViewController {
      UIHostingController(rootView: PickerPage(showsAccount: showsAccount))
    }
  }

  private struct PickerPage: View {
    let showsAccount: Bool
    @State private var showsSecond = false

    var body: some View {
      Color.clear
        .navigationTitle(Text(verbatim: "Page"))
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .principal) {
            CatbirdBarPicker("View", selection: $showsSecond) {
              Text(verbatim: "Feed").tag(false)
              Text(verbatim: "My Circles").tag(true)
            }
          }
          ToolbarItem(placement: .primaryAction) {
            Button {
            } label: {
              Image(systemName: "plus")
            }
            .accessibilityLabel(Text(verbatim: "Create"))
          }
          if showsAccount {
            ToolbarItem(placement: .primaryAction) {
              Button {
              } label: {
                Circle().frame(width: AvatarSize.sm, height: AvatarSize.sm)
              }
              .accessibilityLabel(Text(verbatim: "Account"))
            }
          }
        }
    }
  }
#endif
