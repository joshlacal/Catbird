import Foundation
import NaturalLanguage
import os
import Petrel

/// Only changes that can alter visible posts require a feed refresh.
struct ReadingLanguageFilterSignature: Equatable, Sendable {
  let hidesOtherLanguages: Bool
  let preferredBaseCodes: [String]

  init(hideOtherLanguages: Bool, preferredLanguages: [String]) {
    let codes = Set(preferredLanguages.compactMap(ReadingLanguagePolicy.supportedBaseCode)).sorted()
    hidesOtherLanguages = hideOtherLanguages && !codes.isEmpty
    preferredBaseCodes = hidesOtherLanguages ? codes : []
  }
}

/// Reusable pool of NLLanguageRecognizer instances to avoid repeated allocations.
final class LanguageRecognizerPool: @unchecked Sendable {
  static let shared = LanguageRecognizerPool()
  private let lock = NSLock()
  private var pool: [NLLanguageRecognizer] = []
  private let maxPoolSize = 8

  func withRecognizer<T>(_ body: (NLLanguageRecognizer) -> T) -> T {
    lock.lock()
    let recognizer = pool.popLast() ?? NLLanguageRecognizer()
    lock.unlock()

    defer {
      recognizer.reset()
      lock.lock()
      if pool.count < maxPoolSize {
        pool.append(recognizer)
      }
      lock.unlock()
    }

    return body(recognizer)
  }
}

/// Thread-safe LRU cache for detected languages of undeclared posts, keyed by uri and cid.
final class DetectedLanguageCache: @unchecked Sendable {
  static let shared = DetectedLanguageCache()

  private struct Key: Hashable {
    let uri: String
    let cid: String
  }

  private struct State {
    var storage: [Key: String?]
    var ring: [Key?]
    var ringIndex: Int
  }

  private let capacity: Int
  private let lock: OSAllocatedUnfairLock<State>

  init(capacity: Int = 2048) {
    self.capacity = capacity
    self.lock = OSAllocatedUnfairLock(
      initialState: State(
        storage: Dictionary(minimumCapacity: min(capacity, 512)),
        ring: Array(repeating: nil, count: capacity),
        ringIndex: 0
      )
    )
  }

  func get(uri: String, cid: String) -> (found: Bool, language: String?) {
    let key = Key(uri: uri, cid: cid)
    return lock.withLock { state in
      if let value = state.storage[key] {
        return (true, value)
      }
      return (false, nil)
    }
  }

  func set(_ language: String?, uri: String, cid: String) {
    let key = Key(uri: uri, cid: cid)
    lock.withLock { state in
      if state.storage[key] == nil {
        if let evicted = state.ring[state.ringIndex] {
          state.storage.removeValue(forKey: evicted)
        }
        state.ring[state.ringIndex] = key
        state.ringIndex = (state.ringIndex + 1) % capacity
      }
      state.storage[key] = language
    }
  }

  func clear() {
    lock.withLock { state in
      state.storage.removeAll(keepingCapacity: true)
      for i in 0..<capacity { state.ring[i] = nil }
      state.ringIndex = 0
    }
  }
}

/// Reading-language filtering compares supported base codes and retains undecidable posts.
enum ReadingLanguagePolicy {
  private static let supportedCodes = Set(Locale.LanguageCode.isoLanguageCodes.map(\.identifier))
  private static let indeterminateCodes: Set<String> = ["und", "mul", "zxx", "mis"]

  static func supportedBaseCode(_ raw: String) -> String? {
    // Fast path for canonical 2- or 3-letter lowercase ASCII tags ("en", "ja", "es", "en-US", etc.)
    if let fast = fastASCIIBaseCode(raw) {
      guard supportedCodes.contains(fast), !indeterminateCodes.contains(fast) else { return nil }
      return fast
    }
    let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-").first.map(String.init) ?? ""
    guard supportedCodes.contains(code), !indeterminateCodes.contains(code) else { return nil }
    return code
  }

  @inline(__always)
  private static func fastASCIIBaseCode(_ raw: String) -> String? {
    let utf8 = raw.utf8
    guard !utf8.isEmpty else { return "" }
    var bytes: [UInt8] = []
    var allLowercasePrefix = true
    var prefixCount = 0
    for byte in utf8 {
      if byte >= 0x80 || byte <= 0x20 { return nil }
      if byte == 0x2D || byte == 0x5F { // '-' or '_'
        break
      }
      if byte >= 0x41 && byte <= 0x5A {
        allLowercasePrefix = false
      }
      prefixCount += 1
      if prefixCount > 8 { return nil }
    }
    guard prefixCount > 0 else { return "" }
    if allLowercasePrefix && prefixCount == utf8.count {
      return raw
    }
    bytes.reserveCapacity(prefixCount)
    for byte in utf8.prefix(prefixCount) {
      bytes.append((byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte)
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  static func detectLanguage(text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return LanguageRecognizerPool.shared.withRecognizer { recognizer in
      recognizer.processString(trimmed)
      if let language = recognizer.dominantLanguage,
         let confidence = recognizer.languageHypotheses(withMaximum: 3)[language], confidence >= 0.5 {
        return language.rawValue
      }
      return nil
    }
  }

  static func detectedLanguage(uri: String, cid: String, text: String) -> String? {
    let cached = DetectedLanguageCache.shared.get(uri: uri, cid: cid)
    if cached.found {
      return cached.language
    }
    let detected = detectLanguage(text: text)
    DetectedLanguageCache.shared.set(detected, uri: uri, cid: cid)
    return detected
  }

  /// Zero-allocation fast path directly over `LanguageCodeContainer` slices without allocating `[String]`.
  static func allows(
    declaredLanguageContainers: [LanguageCodeContainer]?,
    preferredBaseCodes: Set<String>,
    uri: String,
    cid: String,
    text: String
  ) -> Bool {
    guard !preferredBaseCodes.isEmpty else { return true }
    if let containers = declaredLanguageContainers, !containers.isEmpty {
      var anyMatched = false
      for container in containers {
        guard let base = supportedBaseCode(container.languageTag) else {
          // An unknown declaration cannot establish that every language is unwanted.
          return true
        }
        if !anyMatched && preferredBaseCodes.contains(base) {
          anyMatched = true
        }
      }
      return anyMatched
    }
    guard let detected = detectedLanguage(uri: uri, cid: cid, text: text),
          let base = supportedBaseCode(detected)
    else { return true }
    return preferredBaseCodes.contains(base)
  }

  static func allows(declaredLanguages: [String], preferredBaseCodes: Set<String>, detectedLanguage: String?) -> Bool {
    guard !preferredBaseCodes.isEmpty else { return true }
    if !declaredLanguages.isEmpty {
      var anyMatched = false
      for lang in declaredLanguages {
        guard let base = supportedBaseCode(lang) else { return true }
        if !anyMatched && preferredBaseCodes.contains(base) {
          anyMatched = true
        }
      }
      return anyMatched
    }
    guard let detectedLanguage, let detected = supportedBaseCode(detectedLanguage) else { return true }
    return preferredBaseCodes.contains(detected)
  }

  static func allows(
    declaredLanguages: [String],
    preferredBaseCodes: Set<String>,
    uri: String,
    cid: String,
    text: String
  ) -> Bool {
    guard !preferredBaseCodes.isEmpty else { return true }
    if !declaredLanguages.isEmpty {
      var anyMatched = false
      for lang in declaredLanguages {
        guard let base = supportedBaseCode(lang) else { return true }
        if !anyMatched && preferredBaseCodes.contains(base) {
          anyMatched = true
        }
      }
      return anyMatched
    }
    guard let detected = detectedLanguage(uri: uri, cid: cid, text: text),
          let base = supportedBaseCode(detected)
    else { return true }
    return preferredBaseCodes.contains(base)
  }

  static func allows(declaredLanguages: [String], preferredLanguages: [String], detectedLanguage: String?) -> Bool {
    let preferred = Set(preferredLanguages.compactMap(supportedBaseCode))
    return allows(declaredLanguages: declaredLanguages, preferredBaseCodes: preferred, detectedLanguage: detectedLanguage)
  }

  static func allows(declaredLanguages: [String], preferredLanguages: [String], text: String) -> Bool {
    let preferred = Set(preferredLanguages.compactMap(supportedBaseCode))
    guard !preferred.isEmpty else { return true }
    if !declaredLanguages.isEmpty {
      var anyMatched = false
      for lang in declaredLanguages {
        guard let base = supportedBaseCode(lang) else { return true }
        if !anyMatched && preferred.contains(base) {
          anyMatched = true
        }
      }
      return anyMatched
    }
    let detected = detectLanguage(text: text)
    return allows(declaredLanguages: declaredLanguages, preferredBaseCodes: preferred, detectedLanguage: detected)
  }
}
