import Foundation

// MARK: - TileSizeLimits

/// A host context's size bounds for a running tile, in CSS pixels.
/// A `nil` maximum means unbounded in that direction.
struct TileSizeLimits: Equatable, Sendable {
  var minWidth: Int?
  var minHeight: Int?
  var maxWidth: Int?
  var maxHeight: Int?

  init(
    minWidth: Int? = nil,
    minHeight: Int? = nil,
    maxWidth: Int? = nil,
    maxHeight: Int? = nil
  ) {
    self.minWidth = minWidth
    self.minHeight = minHeight
    self.maxWidth = maxWidth
    self.maxHeight = maxHeight
  }
}

// MARK: - TileEffectiveLimits

/// Effective host limits after applying the 48px floor and ensuring `max >= min`.
struct TileEffectiveLimits: Equatable, Sendable {
  let minWidth: Int
  let minHeight: Int
  let maxWidth: Int?
  let maxHeight: Int?
}

// MARK: - TileSize

/// A settled tile width and height in whole CSS pixels.
struct TileSize: Equatable, Sendable {
  let width: Int
  let height: Int
}

// MARK: - TileSizeGrant

/// Result emitted by `TileSizeNegotiator` after coalescing and settling size requests.
struct TileSizeGrant: Equatable, Sendable {
  let size: TileSize
  let limits: TileEffectiveLimits
  let answeredIDs: [String]
  let isThrottled: Bool
}

// MARK: - TileSizeResolver

/// Swift port of `@dasl/tile-lexicon/src/size.ts` (`tp-size` settlement rules).
/// See: https://dasl.ing/tp-size.html
enum TileSizeResolver {
  /// Hard minimum dimension in CSS pixels so a running tile can never hide itself.
  static let sizeFloor: Int = 48
  /// Hard finite ceiling in CSS pixels to prevent integer-overflow traps from hostile JS payloads.
  static let maxSafeDimension: Int = 1_000_000

  /// Returns the effective host limits with `sizeFloor` enforced and no max below its min.
  static func effectiveLimits(_ limits: TileSizeLimits = TileSizeLimits()) -> TileEffectiveLimits {
    let minWidth = min(maxSafeDimension, max(sizeFloor, positiveInt(limits.minWidth) ?? 0))
    let minHeight = min(maxSafeDimension, max(sizeFloor, positiveInt(limits.minHeight) ?? 0))
    let maxWidth = positiveInt(limits.maxWidth).map { min(maxSafeDimension, max(minWidth, $0)) }
    let maxHeight = positiveInt(limits.maxHeight).map { min(maxSafeDimension, max(minHeight, $0)) }

    return TileEffectiveLimits(
      minWidth: minWidth,
      minHeight: minHeight,
      maxWidth: maxWidth,
      maxHeight: maxHeight
    )
  }

  /// Settles a tile's width and height according to `tp-size` precedence:
  /// 1. `want` (finite tile request) ?? manifest `sizing` ?? `fallback`
  /// 2. Clamp to manifest `[min, max]` (`min` wins over contradicting `max`)
  /// 3. Clamp to host `limits` (host wins over manifest)
  /// 4. Round to integer CSS pixels and enforce `>= sizeFloor` (48)
  static func resolveSize(
    wantWidth: Double? = nil,
    wantHeight: Double? = nil,
    sizing: TileSizing?,
    limits: TileSizeLimits,
    fallback: TileSize
  ) -> TileSize {
    let effective = effectiveLimits(limits)

    let targetWidth = finiteDouble(wantWidth)
      ?? positiveInt(sizing?.width).map(Double.init)
      ?? Double(fallback.width)
    let targetHeight = finiteDouble(wantHeight)
      ?? positiveInt(sizing?.height).map(Double.init)
      ?? Double(fallback.height)

    let settledWidth = settle(
      want: targetWidth,
      tileMin: positiveInt(sizing?.minWidth),
      tileMax: positiveInt(sizing?.maxWidth),
      hostMin: effective.minWidth,
      hostMax: effective.maxWidth
    )

    let settledHeight = settle(
      want: targetHeight,
      tileMin: positiveInt(sizing?.minHeight),
      tileMax: positiveInt(sizing?.maxHeight),
      hostMin: effective.minHeight,
      hostMax: effective.maxHeight
    )

    return TileSize(width: settledWidth, height: settledHeight)
  }

  /// Returns which dimensions follow the tile's content per `sizing.fit`.
  static func fitDimensions(_ sizing: TileSizing?) -> (width: Bool, height: Bool) {
    switch sizing?.fit ?? .none {
    case .width:
      return (width: true, height: false)
    case .height:
      return (width: false, height: true)
    case .both:
      return (width: true, height: true)
    case .none:
      return (width: false, height: false)
    }
  }

  // MARK: - Helpers

  private static func positiveInt(_ value: Int?) -> Int? {
    guard let value, value > 0 else { return nil }
    return value
  }

  private static func finiteDouble(_ value: Double?) -> Double? {
    guard let value, value.isFinite else { return nil }
    return value
  }

  private static func settle(
    want: Double,
    tileMin: Int?,
    tileMax: Int?,
    hostMin: Int,
    hostMax: Int?
  ) -> Int {
    var value = want
    if let tileMax {
      value = min(value, Double(tileMax))
    }
    if let tileMin {
      value = max(value, Double(tileMin))
    }
    if let hostMax {
      value = min(value, Double(hostMax))
    }
    value = min(max(value, Double(hostMin)), Double(maxSafeDimension))
    return min(maxSafeDimension, max(sizeFloor, Int(value.rounded())))
  }
}

// MARK: - TileSizeNegotiator

/// Coalesces rapid `tp-size` requests within a burst window (default 150ms),
/// answers every coalesced request ID with the single settled outcome, and
/// throttles runaway thrashing (>20 updates within a 5-second rolling window).
@MainActor
final class TileSizeNegotiator {
  private(set) var currentSize: TileSize
  private(set) var limits: TileSizeLimits
  private(set) var isThrottled: Bool = false

  private let sizing: TileSizing?
  private let coalesceDuration: Duration
  private let thrashWindow: TimeInterval
  private let maxUpdatesPerWindow: Int
  private let now: () -> Date

  var onGrant: ((TileSizeGrant) -> Void)?

  private var pendingWidth: Double?
  private var pendingHeight: Double?
  private var pendingIDs: [String] = []
  private var hasPendingRequest: Bool = false

  private var lastRequestedWidth: Double?
  private var lastRequestedHeight: Double?
  private var coalesceTask: Task<Void, Never>?
  private var updateTimestamps: [Date] = []

  init(
    sizing: TileSizing?,
    limits: TileSizeLimits,
    initialFallback: TileSize,
    coalesceDuration: Duration = .milliseconds(150),
    thrashWindow: TimeInterval = 5.0,
    maxUpdatesPerWindow: Int = 20,
    now: @escaping () -> Date = { Date() },
    onGrant: ((TileSizeGrant) -> Void)? = nil
  ) {
    self.sizing = sizing
    self.limits = limits
    self.coalesceDuration = coalesceDuration
    self.thrashWindow = thrashWindow
    self.maxUpdatesPerWindow = maxUpdatesPerWindow
    self.now = now
    self.onGrant = onGrant
    self.currentSize = TileSizeResolver.resolveSize(
      sizing: sizing,
      limits: limits,
      fallback: initialFallback
    )
  }

  /// Submits a tile size request to be coalesced and settled.
  func submitRequest(id: String? = nil, width: Double? = nil, height: Double? = nil) {
    if let id {
      pendingIDs.append(id)
    }
    if let width, width.isFinite {
      pendingWidth = width
    }
    if let height, height.isFinite {
      pendingHeight = height
    }
    hasPendingRequest = true

    if coalesceDuration <= .zero {
      flushPending()
      return
    }

    guard coalesceTask == nil else { return }
    let delay = coalesceDuration
    coalesceTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      self?.flushPending()
    }
  }

  /// Immediately settles and dispatches any queued requests.
  func flushPending() {
    coalesceTask?.cancel()
    coalesceTask = nil

    guard hasPendingRequest else { return }

    let answeredIDs = pendingIDs
    let requestedWidth = pendingWidth
    let requestedHeight = pendingHeight

    pendingIDs.removeAll(keepingCapacity: true)
    pendingWidth = nil
    pendingHeight = nil
    hasPendingRequest = false

    let timestamp = now()
    let cutoff = timestamp.addingTimeInterval(-thrashWindow)
    updateTimestamps.removeAll { $0 < cutoff }

    let effective = TileSizeResolver.effectiveLimits(limits)

    if updateTimestamps.count >= maxUpdatesPerWindow {
      isThrottled = true
      let grant = TileSizeGrant(
        size: currentSize,
        limits: effective,
        answeredIDs: answeredIDs,
        isThrottled: true
      )
      onGrant?(grant)
      return
    }

    isThrottled = false
    if let requestedWidth {
      lastRequestedWidth = requestedWidth
    }
    if let requestedHeight {
      lastRequestedHeight = requestedHeight
    }

    let settled = TileSizeResolver.resolveSize(
      wantWidth: requestedWidth ?? lastRequestedWidth,
      wantHeight: requestedHeight ?? lastRequestedHeight,
      sizing: sizing,
      limits: limits,
      fallback: currentSize
    )

    updateTimestamps.append(timestamp)
    currentSize = settled

    let grant = TileSizeGrant(
      size: settled,
      limits: effective,
      answeredIDs: answeredIDs,
      isThrottled: false
    )
    onGrant?(grant)
  }

  /// Updates host limits (e.g. viewport resize or sheet transition) and re-settles immediately
  /// against what the tile last asked for, bypassing tile thrash throttling.
  @discardableResult
  func updateLimits(_ newLimits: TileSizeLimits) -> TileSizeGrant {
    limits = newLimits
    let settled = TileSizeResolver.resolveSize(
      wantWidth: lastRequestedWidth,
      wantHeight: lastRequestedHeight,
      sizing: sizing,
      limits: newLimits,
      fallback: currentSize
    )
    currentSize = settled
    let grant = TileSizeGrant(
      size: settled,
      limits: TileSizeResolver.effectiveLimits(newLimits),
      answeredIDs: [],
      isThrottled: false
    )
    onGrant?(grant)
    return grant
  }

  /// Cancels any pending coalescing timer and clears queued requests.
  func cancel() {
    coalesceTask?.cancel()
    coalesceTask = nil
    pendingIDs.removeAll()
    pendingWidth = nil
    pendingHeight = nil
    hasPendingRequest = false
  }
}
