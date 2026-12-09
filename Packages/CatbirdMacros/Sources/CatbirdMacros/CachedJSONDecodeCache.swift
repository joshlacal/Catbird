import Foundation
import os

/// Thread-safe bounded raw-JSON-string decode cache backed by `OSAllocatedUnfairLock`.
///
/// Designed for SwiftData `@Model` types where JSON-encoded `String` columns are read
/// repeatedly during feed and UI rendering. Decoding runs only when the raw JSON string
/// is not present in the cache.
public final class CachedJSONDecodeCache<Value: Sendable>: Sendable {
  private struct State: Sendable {
    var entries: [(raw: String, value: Value)] = []
    var missCount: Int = 0
  }

  private let state = OSAllocatedUnfairLock<State>(initialState: State())
  private let capacity: Int

  public init(capacity: Int = 4) {
    self.capacity = max(1, capacity)
  }

  /// Number of decode misses performed by this cache (useful for performance assertions and tests).
  public var missCount: Int {
    state.withLock { $0.missCount }
  }

  /// Returns the cached decoded value for `raw`, or decodes and caches it on a miss.
  public func value(for raw: String, decode: (String) -> Value) -> Value {
    if let hit = state.withLock({ state -> Value? in
      for idx in state.entries.indices.reversed() {
        if state.entries[idx].raw == raw {
          let value = state.entries[idx].value
          if idx != state.entries.count - 1 {
            let entry = state.entries.remove(at: idx)
            state.entries.append(entry)
          }
          return value
        }
      }
      return nil
    }) {
      return hit
    }

    let decoded = decode(raw)
    state.withLock { state in
      state.missCount += 1
      if let idx = state.entries.firstIndex(where: { $0.raw == raw }) {
        state.entries.remove(at: idx)
      } else if state.entries.count >= capacity {
        state.entries.removeFirst()
      }
      state.entries.append((raw, decoded))
    }
    return decoded
  }

  /// Stores a freshly encoded value under its serialized JSON string so subsequent reads hit immediately.
  public func store(_ value: Value, for raw: String) {
    state.withLock { state in
      if let idx = state.entries.firstIndex(where: { $0.raw == raw }) {
        state.entries.remove(at: idx)
      } else if state.entries.count >= capacity {
        state.entries.removeFirst()
      }
      state.entries.append((raw, value))
    }
  }

  /// Clears all cached entries.
  public func clear() {
    state.withLock { state in
      state.entries.removeAll(keepingCapacity: false)
    }
  }
}

private struct _UncheckedFoundationCoderBox<T>: @unchecked Sendable {
  let value: T
}

/// Thread-safe shared Foundation JSON coders used when `@CachedJSON(..., coder: .foundation)` is selected.
public enum CachedJSONFoundationCoders: Sendable {
  private static let decoder = OSAllocatedUnfairLock(
    initialState: _UncheckedFoundationCoderBox(value: JSONDecoder())
  )
  private static let encoder = OSAllocatedUnfairLock(
    initialState: _UncheckedFoundationCoderBox(value: JSONEncoder())
  )

  public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    try decoder.withLockUnchecked { box in
      try box.value.decode(type, from: data)
    }
  }

  public static func encode<T: Encodable>(_ value: T) throws -> Data {
    try encoder.withLockUnchecked { box in
      try box.value.encode(value)
    }
  }
}
