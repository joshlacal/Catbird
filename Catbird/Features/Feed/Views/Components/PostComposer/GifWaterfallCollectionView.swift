#if os(iOS)
  import SwiftUI
  import UIKit
  import Petrel

  // MARK: - Waterfall Layout

  final class WaterfallLayout: UICollectionViewLayout {
    private let numberOfColumns: Int
    private let cellPadding: CGFloat
    private var cache: [UICollectionViewLayoutAttributes] = []
    private var contentHeight: CGFloat = 0
    private var contentWidth: CGFloat {
      guard let collectionView = collectionView else { return 0 }
      let insets = collectionView.contentInset
      return collectionView.bounds.width - (insets.left + insets.right)
    }

    weak var delegate: WaterfallLayoutDelegate?

    init(numberOfColumns: Int = 2, cellPadding: CGFloat = Space.sm) {
      self.numberOfColumns = numberOfColumns
      self.cellPadding = cellPadding
      super.init()
    }

    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override var collectionViewContentSize: CGSize {
      CGSize(width: contentWidth, height: contentHeight)
    }

    override func prepare() {
      guard let collectionView = collectionView, cache.isEmpty else { return }

      let columnWidth = contentWidth / CGFloat(numberOfColumns)
      var xOffset: [CGFloat] = []
      for column in 0..<numberOfColumns {
        xOffset.append(CGFloat(column) * columnWidth)
      }
      var column = 0
      var yOffset: [CGFloat] = .init(repeating: 0, count: numberOfColumns)

      for item in 0..<collectionView.numberOfItems(inSection: 0) {
        let indexPath = IndexPath(item: item, section: 0)

        let aspectRatio = delegate?.collectionView(collectionView, aspectRatioForItemAt: indexPath) ?? 1.0
        let photoWidth = columnWidth - cellPadding * 2
        let photoHeight = photoWidth / aspectRatio
        let height = cellPadding * 2 + photoHeight

        let frame = CGRect(
          x: xOffset[column],
          y: yOffset[column],
          width: columnWidth,
          height: height
        )
        let insetFrame = frame.insetBy(dx: cellPadding, dy: cellPadding)

        let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = insetFrame
        cache.append(attributes)

        contentHeight = max(contentHeight, frame.maxY)
        yOffset[column] += height

        column = column < (numberOfColumns - 1) ? (column + 1) : 0
      }
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
      cache.filter { $0.frame.intersects(rect) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
      guard indexPath.item < cache.count else { return nil }
      return cache[indexPath.item]
    }

    override func invalidateLayout() {
      super.invalidateLayout()
      cache.removeAll()
      contentHeight = 0
    }
  }

  protocol WaterfallLayoutDelegate: AnyObject {
    func collectionView(_ collectionView: UICollectionView, aspectRatioForItemAt indexPath: IndexPath) -> CGFloat
  }

  // MARK: - Collection View Wrapper

  struct GifWaterfallCollectionView: UIViewRepresentable {
    let gifs: [TenorGif]
    let isLoadingMore: Bool
    let selectedGifID: String?
    let onInspectGif: (TenorGif, Double?) -> Void
    let onScrubFractionChanged: (Double) -> Void
    let onLoadMore: () -> Void

    func makeUIView(context: Context) -> UICollectionView {
      let layout = WaterfallLayout(numberOfColumns: 2, cellPadding: Space.sm)
      layout.delegate = context.coordinator

      let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
      collectionView.backgroundColor = .clear
      collectionView.delegate = context.coordinator
      collectionView.dataSource = context.coordinator
      collectionView.register(
        GifCollectionViewCell.self,
        forCellWithReuseIdentifier: GifCollectionViewCell.reuseIdentifier
      )
      collectionView.contentInset = UIEdgeInsets(
        top: Space.sm,
        left: Space.sm,
        bottom: Space.sm,
        right: Space.sm
      )

      let holdToScrub = UILongPressGestureRecognizer(
        target: context.coordinator,
        action: #selector(Coordinator.handleHoldToScrub(_:))
      )
      holdToScrub.minimumPressDuration = 0.25
      holdToScrub.cancelsTouchesInView = false
      collectionView.addGestureRecognizer(holdToScrub)

      return collectionView
    }

    func updateUIView(_ uiView: UICollectionView, context: Context) {
      let oldGifs = context.coordinator.gifs
      let oldCount = oldGifs.count
      let newCount = gifs.count

      let dataChanged = oldGifs != gifs
      let selectionChanged = context.coordinator.selectedGifID != selectedGifID

      context.coordinator.isLoadingMore = isLoadingMore
      context.coordinator.selectedGifID = selectedGifID
      context.coordinator.onInspectGif = onInspectGif
      context.coordinator.onScrubFractionChanged = onScrubFractionChanged
      context.coordinator.onLoadMore = onLoadMore

      if selectionChanged && !dataChanged && oldCount == newCount {
        for cell in uiView.visibleCells {
          guard let gifCell = cell as? GifCollectionViewCell,
            let indexPath = uiView.indexPath(for: gifCell),
            indexPath.item < gifs.count
          else { continue }
          gifCell.setSelectedState(gifs[indexPath.item].id == selectedGifID)
        }
        return
      }

      guard dataChanged || oldCount != newCount else {
        return
      }

      let isAppendOperation =
        newCount > oldCount
        && oldCount > 0
        && Array(gifs.prefix(oldCount)) == oldGifs

      if isAppendOperation {
        context.coordinator.gifs = gifs

        if let layout = uiView.collectionViewLayout as? WaterfallLayout {
          layout.invalidateLayout()
        }

        let newIndexPaths = (oldCount..<newCount).map { IndexPath(item: $0, section: 0) }

        uiView.performBatchUpdates(
          {
            uiView.insertItems(at: newIndexPaths)
          },
          completion: nil
        )
      } else {
        context.coordinator.gifs = gifs

        if let layout = uiView.collectionViewLayout as? WaterfallLayout {
          layout.invalidateLayout()
        }

        uiView.reloadData()
      }
    }

    func makeCoordinator() -> Coordinator {
      Coordinator(
        gifs: gifs,
        isLoadingMore: isLoadingMore,
        selectedGifID: selectedGifID,
        onInspectGif: onInspectGif,
        onScrubFractionChanged: onScrubFractionChanged,
        onLoadMore: onLoadMore
      )
    }

    class Coordinator: NSObject, UICollectionViewDelegate, UICollectionViewDataSource, WaterfallLayoutDelegate {
      var gifs: [TenorGif]
      var isLoadingMore: Bool
      var selectedGifID: String?
      var onInspectGif: (TenorGif, Double?) -> Void
      var onScrubFractionChanged: (Double) -> Void
      var onLoadMore: () -> Void
      private var scrubbingCellFrame: CGRect?

      init(
        gifs: [TenorGif],
        isLoadingMore: Bool,
        selectedGifID: String?,
        onInspectGif: @escaping (TenorGif, Double?) -> Void,
        onScrubFractionChanged: @escaping (Double) -> Void,
        onLoadMore: @escaping () -> Void
      ) {
        self.gifs = gifs
        self.isLoadingMore = isLoadingMore
        self.selectedGifID = selectedGifID
        self.onInspectGif = onInspectGif
        self.onScrubFractionChanged = onScrubFractionChanged
        self.onLoadMore = onLoadMore
      }

      @objc func handleHoldToScrub(_ gesture: UILongPressGestureRecognizer) {
        guard let collectionView = gesture.view as? UICollectionView else { return }
        let location = gesture.location(in: collectionView)

        switch gesture.state {
        case .began:
          guard let indexPath = collectionView.indexPathForItem(at: location),
            indexPath.item < gifs.count,
            let attributes = collectionView.layoutAttributesForItem(at: indexPath)
          else { return }
          scrubbingCellFrame = attributes.frame
          let fraction = Self.clampedFraction(locationX: location.x, in: attributes.frame)
          onInspectGif(gifs[indexPath.item], fraction)
        case .changed:
          guard let frame = scrubbingCellFrame else { return }
          onScrubFractionChanged(Self.clampedFraction(locationX: location.x, in: frame))
        case .ended, .cancelled, .failed:
          scrubbingCellFrame = nil
        default:
          break
        }
      }

      private static func clampedFraction(locationX: CGFloat, in frame: CGRect) -> Double {
        guard frame.width > 0 else { return 0 }
        return Double(min(max((locationX - frame.minX) / frame.width, 0), 1))
      }

      func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        gifs.count
      }

      func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath)
        -> UICollectionViewCell
      {
        guard
          let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: GifCollectionViewCell.reuseIdentifier, for: indexPath
          ) as? GifCollectionViewCell
        else { return UICollectionViewCell() }

        let gif = gifs[indexPath.item]
        let tileWidth =
          collectionView.layoutAttributesForItem(at: indexPath)?.size.width ?? collectionView.bounds.width / 2
        cell.configure(
          with: gif,
          tilePixelWidth: tileWidth * collectionView.traitCollection.displayScale,
          isSelectedTile: gif.id == selectedGifID
        )
        return cell
      }

      func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard indexPath.item < gifs.count else { return }
        onInspectGif(gifs[indexPath.item], nil)
      }

      func collectionView(
        _ collectionView: UICollectionView,
        willDisplay cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
      ) {
        if indexPath.item >= gifs.count - 5 && !isLoadingMore {
          onLoadMore()
        }
      }

      func collectionView(
        _ collectionView: UICollectionView,
        aspectRatioForItemAt indexPath: IndexPath
      ) -> CGFloat {
        let gif = gifs[indexPath.item]

        if let nanoGif = gif.media_formats.nanogif {
          let dims = nanoGif.dims
          if dims.count == 2, dims[1] > 0 {
            return CGFloat(dims[0]) / CGFloat(dims[1])
          }
        } else if let gifFormat = gif.media_formats.gif {
          let dims = gifFormat.dims
          if dims.count == 2, dims[1] > 0 {
            return CGFloat(dims[0]) / CGFloat(dims[1])
          }
        }

        return 1.0
      }
    }
  }

  // MARK: - Collection View Cell

  final class GifCollectionViewCell: UICollectionViewCell {
    static let reuseIdentifier = "GifCollectionViewCell"

    private let hostingController = UIHostingController(rootView: AnyView(EmptyView()))
    private var currentGifId: String?

    override init(frame: CGRect) {
      super.init(frame: frame)
      setupHostingController()
    }

    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    private func setupHostingController() {
      contentView.applyCatbirdCornerRadius(.sm)
      contentView.clipsToBounds = true
      hostingController.view.backgroundColor = .clear
      hostingController.view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(hostingController.view)

      NSLayoutConstraint.activate([
        hostingController.view.topAnchor.constraint(equalTo: contentView.topAnchor),
        hostingController.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
        hostingController.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        hostingController.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
      ])
    }

    func configure(with gif: TenorGif, tilePixelWidth: CGFloat, isSelectedTile: Bool) {
      setSelectedState(isSelectedTile)
      guard currentGifId != gif.id else { return }

      currentGifId = gif.id

      isAccessibilityElement = true
      accessibilityLabel =
        gif.content_description.isEmpty
        ? String(localized: "GIF", comment: "Accessibility label for GIF cell without description")
        : gif.content_description

      let gifView = GifVideoView(
        gif: gif,
        onTap: {},
        rendition: .tile(pixelWidth: tilePixelWidth),
        showsBadge: false
      )
      .allowsHitTesting(false)
      .id(gif.id)

      hostingController.rootView = AnyView(gifView)

      contentView.alpha = 1.0
      alpha = 1.0
    }

    func setSelectedState(_ isSelectedTile: Bool) {
      contentView.layer.borderWidth = isSelectedTile ? Space.hairline : 0
      contentView.layer.borderColor = isSelectedTile ? tintColor.cgColor : nil
      accessibilityTraits = isSelectedTile ? [.button, .selected] : .button
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      currentGifId = nil
      setSelectedState(false)
      hostingController.rootView = AnyView(EmptyView())

      contentView.alpha = 1.0
      alpha = 1.0
    }
  }

#endif
