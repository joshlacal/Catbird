import Foundation
#if canImport(os)
import os
#endif

/// Shared `JSONEncoder` and `JSONDecoder` factories for App Group IPC payloads.
///
/// Writers encode dates using `.iso8601`. Readers accept ISO-8601 strings (with or
/// without fractional seconds) as well as legacy `.deferredToDate` numeric timestamps
/// so persisted payloads written by earlier app versions remain decodable.
public enum SharedIPCSerialization: Sendable {
  #if canImport(os)
  private static let logger = Logger(subsystem: "blue.catbird", category: "CatbirdShared")
  #endif

  /// Returns a `JSONEncoder` configured with the shared `.iso8601` date strategy.
  public static func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return encoder
  }

  /// Returns a `JSONDecoder` that decodes ISO-8601 date strings (with or without
  /// fractional seconds) and falls back to legacy reference-date numeric timestamps.
  public static func makeDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      let container = try decoder.singleValueContainer()
      if let string = try? container.decode(String.self) {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) {
          return date
        }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(string) {
          return date
        }
        throw DecodingError.dataCorruptedError(
          in: container,
          debugDescription: "Invalid ISO-8601 date string: \(string)"
        )
      }
      if let timeInterval = try? container.decode(Double.self) {
        return Date(timeIntervalSinceReferenceDate: timeInterval)
      }
      throw DecodingError.dataCorruptedError(
        in: container,
        debugDescription: "Expected ISO-8601 date string or reference-date timestamp"
      )
    }
    return decoder
  }

  /// Encodes `value` using `makeEncoder()`, logging any error instead of silently swallowing it.
  public static func encode<T: Encodable>(
    _ value: T,
    context: String
  ) -> Data? {
    do {
      return try makeEncoder().encode(value)
    } catch {
      logError("Failed to encode \(String(describing: T.self)) in \(context): \(error.localizedDescription)")
      return nil
    }
  }

  /// Decodes `type` from `data` using `makeDecoder()`, logging any error instead of silently swallowing it.
  public static func decode<T: Decodable>(
    _ type: T.Type,
    from data: Data,
    context: String
  ) -> T? {
    do {
      return try makeDecoder().decode(type, from: data)
    } catch {
      logError("Failed to decode \(String(describing: T.self)) in \(context): \(error.localizedDescription)")
      return nil
    }
  }

  private static func logError(_ message: String) {
    #if canImport(os)
    logger.error("\(message, privacy: .public)")
    #else
    fputs("[CatbirdShared] \(message)\n", stderr)
    #endif
  }
}
