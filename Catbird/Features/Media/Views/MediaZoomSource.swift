#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - SwiftUI Thumbnail Source Wrapper

  /// Wraps a feed thumbnail in its own isolated UIView so UIKit snapshots and hides
  /// ONLY that clipped thumbnail (never the surrounding post row) during zoom flight.
  struct MediaZoomSource<Content: View>: UIViewRepresentable {
    private let id: String
    private let clipShape: MediaZoomSourceClipShape
    private let coordinator: MediaZoomCoordinator
    private let content: Content

    init(
      id: String,
      clipShape: MediaZoomSourceClipShape = .radius(.md),
      coordinator: MediaZoomCoordinator,
      @ViewBuilder content: () -> Content
    ) {
      self.id = id
      self.clipShape = clipShape
      self.coordinator = coordinator
      self.content = content()
    }

    func makeUIView(context: Context) -> SourceHostingContainerView<Content> {
      let container = SourceHostingContainerView(rootView: content)
      container.applyClipShape(clipShape)
      container.registeredID = id
      container.onDismantle = { [weak coordinator, weak container] in
        guard let coordinator, let container, let currentID = container.registeredID else { return }
        coordinator.unregisterSourceView(container, for: currentID)
      }
      coordinator.registerSourceView(container, for: id)
      return container
    }

    func updateUIView(_ uiView: SourceHostingContainerView<Content>, context: Context) {
      if uiView.registeredID != id {
        if let oldID = uiView.registeredID {
          coordinator.unregisterSourceView(uiView, for: oldID)
        }
        uiView.registeredID = id
      }
      uiView.onDismantle = { [weak coordinator, weak uiView] in
        guard let coordinator, let uiView, let currentID = uiView.registeredID else { return }
        coordinator.unregisterSourceView(uiView, for: currentID)
      }
      uiView.update(rootView: content, clipShape: clipShape)
      coordinator.registerSourceView(uiView, for: id)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize,
      uiView: SourceHostingContainerView<Content>,
      context: Context
    ) -> CGSize {
      if let width = proposal.width, let height = proposal.height {
        return CGSize(width: width, height: height)
      }
      let target = CGSize(
        width: proposal.width ?? .greatestFiniteMagnitude,
        height: proposal.height ?? .greatestFiniteMagnitude
      )
      return uiView.hostingController.sizeThatFits(in: target)
    }

    static func dismantleUIView(_ uiView: SourceHostingContainerView<Content>, coordinator: ()) {
      uiView.onDismantle?()
      uiView.onDismantle = nil
    }
  }

  @MainActor
  final class SourceHostingContainerView<Content: View>: UIView {
    let hostingController: UIHostingController<Content>
    var registeredID: String?
    var onDismantle: (() -> Void)?
    private var clipShape: MediaZoomSourceClipShape = .radius(.md)

    init(rootView: Content) {
      self.hostingController = UIHostingController(rootView: rootView)
      super.init(frame: .zero)
      // Pass touches straight through to SwiftUI's outer Button / onTapGesture & ScrollView.
      isUserInteractionEnabled = false
      backgroundColor = .clear
      clipsToBounds = true

      hostingController.safeAreaRegions = []
      hostingController.view.backgroundColor = .clear
      hostingController.view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(hostingController.view)
      NSLayoutConstraint.activate([
        hostingController.view.leadingAnchor.constraint(equalTo: leadingAnchor),
        hostingController.view.trailingAnchor.constraint(equalTo: trailingAnchor),
        hostingController.view.topAnchor.constraint(equalTo: topAnchor),
        hostingController.view.bottomAnchor.constraint(equalTo: bottomAnchor)
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
      super.layoutSubviews()
      if clipShape == .capsule {
        applyCatbirdCapsuleRadius()
      }
    }

    func applyClipShape(_ shape: MediaZoomSourceClipShape) {
      clipShape = shape
      switch shape {
      case .radius(let radius): applyCatbirdCornerRadius(radius)
      case .square: layer.cornerRadius = 0
      case .capsule: applyCatbirdCapsuleRadius()
      }
    }

    func update(rootView: Content, clipShape: MediaZoomSourceClipShape) {
      hostingController.rootView = rootView
      applyClipShape(clipShape)
    }
  }

  extension View {
    func mediaZoomSource(
      id: String,
      cornerRadius: Radius = .md,
      coordinator: MediaZoomCoordinator
    ) -> some View {
      mediaZoomSource(id: id, clipShape: .radius(cornerRadius), coordinator: coordinator)
    }

    @ViewBuilder
    func mediaZoomSource(
      id: String,
      clipShape: MediaZoomSourceClipShape,
      coordinator: MediaZoomCoordinator
    ) -> some View {
      // SourceHostingContainerView sets `isUserInteractionEnabled = false` so UIKit never
      // intercepts ScrollView drags; adding a transparent SwiftUI hit surface ensures outer
      // `.onTapGesture` / `.contextMenu` modifiers always receive touches.
      let source = MediaZoomSource(id: id, clipShape: clipShape, coordinator: coordinator) { self }
      switch clipShape {
      case .radius(let radius):
        source
          .overlay { Color.clear.contentShape(radius.shape) }
          .contentShape(radius.shape)
      case .square:
        source
          .overlay { Color.clear.contentShape(Rectangle()) }
          .contentShape(Rectangle())
      case .capsule:
        source
          .overlay { Color.clear.contentShape(Radius.capsule) }
          .contentShape(Radius.capsule)
      }
    }
  }
#endif
