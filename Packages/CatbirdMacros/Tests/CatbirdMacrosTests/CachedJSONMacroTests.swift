import CatbirdMacros
import CatbirdMacrosPlugin
import Foundation
import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import XCTest
import os

private let cachedJSONMacros: [String: Macro.Type] = [
  "CachedJSON": CachedJSONMacro.self
]

final class CachedJSONMacroTests: XCTestCase {
  func testNonOptionalExpansionWithDefaultAndCustomEmptyJSON() {
    assertMacroExpansion(
      """
      final class Preferences {
          @CachedJSON([String].self, default: ["en"], emptyJSON: "[\\"en\\"]")
          private var contentLanguagesData: String = "[\\"en\\"]"
      }
      """,
      expandedSource: """
        final class Preferences {
            private var contentLanguagesData: String = "[\\"en\\"]"

            static let __contentLanguagesCache = CachedJSONDecodeCache<[String]>()

            var contentLanguages: [String] {
                get {
                    Self.__contentLanguagesCache.value(for: contentLanguagesData) { raw in
                        (try? JSONCoders.decode([String].self, from: Data(raw.utf8))) ?? ["en"]
                    }
                }
                set {
                    if let data = try? JSONCoders.encode(newValue) {
                        if let encoded = String(data: data, encoding: .utf8) {
                            contentLanguagesData = encoded
                            Self.__contentLanguagesCache.store(newValue, for: encoded)
                        } else {
                            contentLanguagesData = "[\\"en\\"]"
                        }
                    }
                }
            }
        }
        """,
      macros: cachedJSONMacros
    )
  }

  func testOptionalExpansionWithExplicitName() {
    assertMacroExpansion(
      """
      final class Preferences {
          @CachedJSON(AppBskyActorDefs.PostInteractionSettingsPref?.self, as: "postInteractionSettingsPref")
          private var postInteractionSettingsData: String = "{}"
      }
      """,
      expandedSource: """
        final class Preferences {
            private var postInteractionSettingsData: String = "{}"

            static let __postInteractionSettingsPrefCache = CachedJSONDecodeCache<AppBskyActorDefs.PostInteractionSettingsPref?>()

            var postInteractionSettingsPref: AppBskyActorDefs.PostInteractionSettingsPref? {
                get {
                    let raw = postInteractionSettingsData
                    guard !raw.isEmpty, raw != "{}" else {
                        return nil
                    }
                    return Self.__postInteractionSettingsPrefCache.value(for: raw) { raw in
                        try? JSONCoders.decode(AppBskyActorDefs.PostInteractionSettingsPref.self, from: Data(raw.utf8))
                    }
                }
                set {
                    if let value = newValue,
                       let data = try? JSONCoders.encode(value),
                       let encoded = String(data: data, encoding: .utf8)
                    {
                        postInteractionSettingsData = encoded
                        Self.__postInteractionSettingsPrefCache.store(value, for: encoded)
                    } else {
                        postInteractionSettingsData = "{}"
                    }
                }
            }
        }
        """,
      macros: cachedJSONMacros
    )
  }

  func testDiagnosesMissingDataSuffixWithoutExplicitName() {
    assertMacroExpansion(
      """
      final class BadPrefs {
          @CachedJSON([String].self, default: [])
          private var feeds: String = "[]"
      }
      """,
      expandedSource: """
        final class BadPrefs {
            private var feeds: String = "[]"
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: """
            Cannot derive computed property name from 'feeds'. \
            Suffix the stored property with 'Data' or pass 'as: "..."'.
            """,
          line: 3,
          column: 17
        )
      ],
      macros: cachedJSONMacros
    )
  }

  func testDiagnosesNonOptionalMissingDefault() {
    assertMacroExpansion(
      """
      final class BadPrefs {
          @CachedJSON([String].self)
          private var pinnedFeedsData: String = "[]"
      }
      """,
      expandedSource: """
        final class BadPrefs {
            private var pinnedFeedsData: String = "[]"
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "Non-optional @CachedJSON property 'pinnedFeeds' requires a 'default:' fallback expression.",
          line: 2,
          column: 5
        )
      ],
      macros: cachedJSONMacros
    )
  }

  func testRuntimeCacheHitsOnRepeatedReadsAndUpdatesOnWrite() {
    CountingPayload.resetDecodeCount()
    let store = RuntimeCachedStore(
      itemsRaw: #"[{"name":"alpha"},{"name":"beta"}]"#,
      optRaw: #"{"name":"solo"}"#
    )

    // First read decodes once; subsequent 50 reads hit the cache.
    let first = store.items
    XCTAssertEqual(first.map(\.name), ["alpha", "beta"])
    XCTAssertEqual(CountingPayload.decodeCount, 2)

    for _ in 0..<50 {
      XCTAssertEqual(store.items.map(\.name), ["alpha", "beta"])
    }
    XCTAssertEqual(CountingPayload.decodeCount, 2)

    // Writing updates backing JSON and primes cache (no extra decode on read).
    store.items = [CountingPayload(name: "gamma")]
    XCTAssertEqual(store.items.map(\.name), ["gamma"])
    XCTAssertEqual(CountingPayload.decodeCount, 2)

    // Direct raw mutation invalidates cache and triggers a fresh decode once.
    store.replaceItemsRaw(#"[{"name":"delta"}]"#)
    XCTAssertEqual(store.items.map(\.name), ["delta"])
    XCTAssertEqual(CountingPayload.decodeCount, 3)
    XCTAssertEqual(store.items.map(\.name), ["delta"])
    XCTAssertEqual(CountingPayload.decodeCount, 3)

    // Optional property decodes once on initial read, returns nil for "{}" without decoding.
    XCTAssertEqual(store.opt?.name, "solo")
    XCTAssertEqual(CountingPayload.decodeCount, 4)
    for _ in 0..<20 {
      XCTAssertEqual(store.opt?.name, "solo")
    }
    XCTAssertEqual(CountingPayload.decodeCount, 4)

    store.opt = nil
    XCTAssertNil(store.opt)
    XCTAssertEqual(CountingPayload.decodeCount, 4)
  }

  func testCachedJSONDecodeCacheBoundedLRUAndClear() {
    let cache = CachedJSONDecodeCache<Int>(capacity: 2)
    var misses = 0
    func decodeReturning(_ value: Int) -> (String) -> Int {
      { _ in
        misses += 1
        return value
      }
    }

    XCTAssertEqual(cache.value(for: "a", decode: decodeReturning(1)), 1)
    XCTAssertEqual(cache.value(for: "b", decode: decodeReturning(2)), 2)
    // Touch "a" so "b" becomes least recently used.
    XCTAssertEqual(cache.value(for: "a", decode: decodeReturning(99)), 1)
    XCTAssertEqual(misses, 2)
    // Inserting "c" evicts "b", keeping "a" hot.
    XCTAssertEqual(cache.value(for: "c", decode: decodeReturning(3)), 3)
    XCTAssertEqual(cache.value(for: "a", decode: decodeReturning(99)), 1)
    XCTAssertEqual(misses, 3)
    // "b" was evicted so it decodes again.
    XCTAssertEqual(cache.value(for: "b", decode: decodeReturning(2)), 2)
    XCTAssertEqual(misses, 4)

    cache.clear()
    XCTAssertEqual(cache.value(for: "b", decode: decodeReturning(2)), 2)
    XCTAssertEqual(misses, 5)
  }
}

// MARK: - Runtime Fixture

private struct CountingPayload: Codable, Equatable, Sendable {
  private static let counter = OSAllocatedUnfairLock(initialState: 0)

  static var decodeCount: Int {
    counter.withLock { $0 }
  }

  static func resetDecodeCount() {
    counter.withLock { $0 = 0 }
  }

  let name: String

  init(name: String) {
    self.name = name
  }

  init(from decoder: Decoder) throws {
    Self.counter.withLock { $0 += 1 }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.name = try container.decode(String.self, forKey: .name)
  }
}

private final class RuntimeCachedStore {
  @CachedJSON([CountingPayload].self, default: [], coder: .foundation)
  private var itemsData: String

  @CachedJSON(CountingPayload?.self, as: "opt", coder: .foundation)
  private var optPayloadData: String

  init(itemsRaw: String, optRaw: String) {
    self.itemsData = itemsRaw
    self.optPayloadData = optRaw
  }

  func replaceItemsRaw(_ raw: String) {
    self.itemsData = raw
  }
}
