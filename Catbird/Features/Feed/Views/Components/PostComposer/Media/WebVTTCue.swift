//
//  WebVTTCue.swift
//  Catbird
//

import Foundation

struct WebVTTCue: Identifiable, Hashable, Sendable {
  let id: Int
  let startTime: String
  let endTime: String
  let text: String

  static func parse(from rawContent: String) -> [WebVTTCue] {
    let lines = normalizedLines(from: rawContent)
    var cues: [WebVTTCue] = []
    var index = 0

    while index < lines.count {
      let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty || trimmed.hasPrefix("WEBVTT") {
        index += 1
        continue
      }
      if isMetadataBlockHeader(trimmed) {
        index = advancePastBlock(in: lines, from: index + 1)
        continue
      }
      guard let timing = parseTimingLine(trimmed) else {
        index += 1
        continue
      }
      let payload = collectCuePayload(in: lines, from: index + 1)
      index = payload.nextIndex
      if !payload.text.isEmpty {
        cues.append(
          WebVTTCue(
            id: cues.count,
            startTime: timing.start,
            endTime: timing.end,
            text: payload.text
          )
        )
      }
    }

    return cues
  }

  private static func normalizedLines(from rawContent: String) -> [String] {
    var content = rawContent
    if content.hasPrefix("\u{FEFF}") {
      content.removeFirst()
    }
    return
      content
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .components(separatedBy: "\n")
  }

  private static func isMetadataBlockHeader(_ line: String) -> Bool {
    line.hasPrefix("NOTE") || line.hasPrefix("STYLE") || line.hasPrefix("REGION")
  }

  private static func advancePastBlock(in lines: [String], from startIndex: Int) -> Int {
    var index = startIndex
    while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
      index += 1
    }
    return index
  }

  private static func collectCuePayload(
    in lines: [String],
    from startIndex: Int
  ) -> (text: String, nextIndex: Int) {
    var index = startIndex
    var payloadLines: [String] = []
    while index < lines.count {
      let line = lines[index]
      if line.trimmingCharacters(in: .whitespaces).isEmpty {
        break
      }
      payloadLines.append(line)
      index += 1
    }
    let cueText = payloadLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return (text: cueText, nextIndex: index)
  }

  private static func parseTimingLine(_ line: String) -> (start: String, end: String)? {
    guard let arrowRange = line.range(of: "-->") else { return nil }
    let startPart = line[..<arrowRange.lowerBound].trimmingCharacters(in: .whitespaces)
    let afterArrow = line[arrowRange.upperBound...].trimmingCharacters(in: .whitespaces)
    let endPart = afterArrow.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
    guard !startPart.isEmpty, !endPart.isEmpty else { return nil }
    return (start: startPart, end: endPart)
  }
}
