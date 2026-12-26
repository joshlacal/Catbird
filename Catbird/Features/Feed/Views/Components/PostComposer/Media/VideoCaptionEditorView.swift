//
//  VideoCaptionEditorView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 8/24/26.
//

import Foundation
import Petrel
import OSLog
import SwiftUI
import UniformTypeIdentifiers

/// Sheet for importing, validating, previewing, and attaching a WebVTT caption file to a video.
public struct VideoCaptionEditorView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.locale) private var locale
  @Environment(\.catbirdTheme) private var theme

  public let initialCaption: VideoCaption?
  public let onSave: (VideoCaption) -> Void
  public let onRemove: () -> Void

  @State private var selectedLanguage: LanguageCodeContainer
  @State private var filename: String = ""
  @State private var vttContent: String = ""
  @State private var byteCount: Int = 0
  @State private var characterCount: Int = 0
  @State private var showingFileImporter: Bool = false
  @State private var errorMessage: String? = nil

  public init(
    caption: VideoCaption?,
    initialLanguage: LanguageCodeContainer? = nil,
    onSave: @escaping (VideoCaption) -> Void,
    onRemove: @escaping () -> Void
  ) {
    self.initialCaption = caption
    self.onSave = onSave
    self.onRemove = onRemove

    let defaultLang: LanguageCodeContainer
    if let captionLang = caption?.lang {
      defaultLang = captionLang
    } else if let initialLang = initialLanguage {
      defaultLang = initialLang
    } else {
      let code = Locale.current.language.languageCode?.identifier ?? "en"
      defaultLang = LanguageCodeContainer(languageCode: code)
    }

    self._selectedLanguage = State(initialValue: defaultLang)
    self._filename = State(initialValue: caption?.filename ?? "")
    self._vttContent = State(initialValue: caption?.content ?? "")
    let count = caption?.content.count ?? 0
    let bytes = caption?.content.utf8.count ?? 0
    self._characterCount = State(initialValue: count)
    self._byteCount = State(initialValue: bytes)
  }

  private var hasFile: Bool {
    !vttContent.isEmpty && !filename.isEmpty
  }

  public var body: some View {
    NavigationStack {
      Form {
        // MARK: - Language Section
        Section("Caption Language") {
          Picker("Language", selection: $selectedLanguage) {
            ForEach(getAvailableLanguages(in: locale), id: \.self) { lang in
              let langCode = lang.lang.languageCode?.identifier ?? lang.lang.minimalIdentifier
              let localized = locale.localizedString(forLanguageCode: langCode) ?? lang.lang.minimalIdentifier
              Text(verbatim: "\(localized) (\(lang.lang.minimalIdentifier))")
                .tag(lang)
            }
          }
          .pickerStyle(.menu)
        }

        // MARK: - File Attachment Section
        Section("WebVTT File (.vtt)") {
          if hasFile {
            let parsedCues = WebVTTCue.parse(from: vttContent)

            VStack(alignment: .leading, spacing: Space.sm) {
              HStack(spacing: Space.sm) {
                Image(systemName: "doc.text.fill")
                  .foregroundStyle(theme.accentChrome)
                Text(filename)
                  .appFont(AppTextRole.subheadline.weight(.medium))
                  .foregroundStyle(theme.text(.primary))
                  .lineLimit(1)
                  .truncationMode(.middle)
              }

              HStack(spacing: Space.md) {
                Text("\(byteCount) bytes / \(VideoCaption.maxByteSize) max", comment: "WebVTT caption file size vs maximum bytes; first variable is current bytes, second is max bytes")
                  .appFont(AppTextRole.caption.monospacedDigits())
                  .foregroundStyle(byteCount > VideoCaption.maxByteSize ? theme.semantic(.danger) : theme.text(.secondary))

                Text("\(characterCount) chars", comment: "Character count of imported WebVTT caption file")
                  .appFont(AppTextRole.caption.monospacedDigits())
                  .foregroundStyle(characterCount > VideoCaption.maxCharacterLength ? theme.semantic(.danger) : theme.text(.secondary))
              }

              if !vttContent.isEmpty {
                VStack(alignment: .leading, spacing: Space.sm) {
                  HStack {
                    Text("Caption Cues", comment: "Header above the scrollable list of parsed WebVTT caption cues")
                      .appFont(AppTextRole.caption.weight(.semibold))
                      .foregroundStyle(theme.text(.secondary))
                    Spacer(minLength: 0)
                    Text("\(parsedCues.count) cues", comment: "Count of parsed WebVTT caption cues")
                      .appFont(AppTextRole.caption2.monospacedDigits())
                      .foregroundStyle(theme.text(.tertiary))
                  }

                  if parsedCues.isEmpty {
                    Text("No timed cues found in this WebVTT file.", comment: "Empty state shown when a valid WebVTT file contains no cue blocks")
                      .appFont(AppTextRole.caption)
                      .foregroundStyle(theme.text(.secondary))
                      .frame(maxWidth: .infinity, alignment: .leading)
                      .padding(Space.sm)
                      .background(theme.surface(.card))
                      .catbirdClip(.sm)
                  } else {
                    ScrollView {
                      LazyVStack(alignment: .leading, spacing: Space.sm) {
                        ForEach(parsedCues) { cue in
                          VStack(alignment: .leading, spacing: Space.xs) {
                            Text(verbatim: "\(cue.startTime) → \(cue.endTime)")
                              .appFont(AppTextRole.caption2.monospaced().monospacedDigits())
                              .foregroundStyle(theme.accentText)
                            Text(verbatim: cue.text)
                              .appFont(AppTextRole.footnote)
                              .foregroundStyle(theme.text(.primary))
                              .fixedSize(horizontal: false, vertical: true)
                          }
                          .frame(maxWidth: .infinity, alignment: .leading)
                          .padding(Space.sm)
                          .background(theme.surface(.card))
                          .catbirdClip(.sm)
                        }
                      }
                    }
                    .frame(maxHeight: 220)
                  }
                }
              }
            }
            .padding(.vertical, Space.xs)

            Button(role: nil) {
              showingFileImporter = true
            } label: {
              Label("Replace .vtt File", systemImage: "arrow.triangle.2.circlepath")
            }
          } else {
            Button {
              showingFileImporter = true
            } label: {
              Label("Import .vtt File", systemImage: "plus.circle")
            }
          }
        }

        // MARK: - Error Message Section
        if let error = errorMessage {
          Section {
            HStack(spacing: Space.sm) {
              Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.semantic(.danger))
              Text(error)
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.semantic(.danger))
            }
          }
        }

        // MARK: - Remove Caption Section
        if initialCaption != nil || hasFile {
          Section {
            Button(role: .destructive) {
              onRemove()
              dismiss()
            } label: {
              Label("Remove Captions", systemImage: "trash")
                .foregroundStyle(theme.semantic(.danger))
            }
          }
        }
      }
      .navigationTitle("Video Captions")
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") {
            saveCaption()
          }
          .disabled(!hasFile)
        }
      }
      .fileImporter(
        isPresented: $showingFileImporter,
        allowedContentTypes: [
          UTType(filenameExtension: "vtt") ?? .plainText,
          UTType.plainText,
          UTType.text,
          UTType.item
        ],
        allowsMultipleSelection: false
      ) { result in
        handleFileImport(result)
      }
    }
  }

  private func handleFileImport(_ result: Result<[URL], Error>) {
    errorMessage = nil
    switch result {
    case .success(let urls):
      guard let url = urls.first else { return }
      let accessed = url.startAccessingSecurityScopedResource()
      defer {
        if accessed {
          url.stopAccessingSecurityScopedResource()
        }
      }

      do {
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
          throw VideoCaption.ValidationError.invalidEncoding
        }

        guard VideoCaption.isValidWebVTTHeader(text) else {
          throw VideoCaption.ValidationError.invalidHeader
        }

        guard data.count <= VideoCaption.maxByteSize else {
          throw VideoCaption.ValidationError.exceedsByteLimit(actualBytes: data.count)
        }

        guard text.count <= VideoCaption.maxCharacterLength else {
          throw VideoCaption.ValidationError.exceedsCharacterLimit(actualCharacters: text.count)
        }

        self.filename = url.lastPathComponent
        self.vttContent = text
        self.byteCount = data.count
        self.characterCount = text.count
        self.errorMessage = nil
      } catch {
        Logger(subsystem: "blue.catbird", category: "VideoCaptionEditor")
          .error("Failed to import video caption file: \(error.localizedDescription, privacy: .public)")
        self.errorMessage = UserFacingError.message(
          for: error,
          action: String(localized: "import this caption file", comment: "Action phrase when importing a video caption file fails")
        )
      }

    case .failure(let error):
      Logger(subsystem: "blue.catbird", category: "VideoCaptionEditor")
        .error("File importer failed for video captions: \(error.localizedDescription, privacy: .public)")
      self.errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "import this caption file", comment: "Action phrase when selecting a video caption file fails")
      )
    }
  }

  private func saveCaption() {
    errorMessage = nil
    do {
      let caption = try VideoCaption.validate(
        content: vttContent,
        filename: filename,
        lang: selectedLanguage
      )
      onSave(caption)
      dismiss()
    } catch {
      Logger(subsystem: "blue.catbird", category: "VideoCaptionEditor")
        .error("Failed to validate video caption: \(error.localizedDescription, privacy: .public)")
      self.errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "save these captions", comment: "Action phrase when saving video captions fails")
      )
    }
  }
}

// MARK: - WebVTT Cue Parser

struct WebVTTCue: Identifiable, Hashable, Sendable {
  let id: Int
  let startTime: String
  let endTime: String
  let text: String

  static func parse(from rawContent: String) -> [WebVTTCue] {
    var content = rawContent
    if content.hasPrefix("\u{FEFF}") {
      content.removeFirst()
    }
    let normalized = content
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")

    let lines = normalized.components(separatedBy: "\n")
    var cues: [WebVTTCue] = []
    var index = 0

    while index < lines.count {
      let trimmed = lines[index].trimmingCharacters(in: .whitespaces)

      if trimmed.isEmpty
        || trimmed.hasPrefix("WEBVTT")
        || trimmed.hasPrefix("NOTE")
        || trimmed.hasPrefix("STYLE")
        || trimmed.hasPrefix("REGION")
      {
        if trimmed.hasPrefix("NOTE") || trimmed.hasPrefix("STYLE") || trimmed.hasPrefix("REGION") {
          index += 1
          while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
            index += 1
          }
        } else {
          index += 1
        }
        continue
      }

      if let timing = parseTimingLine(trimmed) {
        index += 1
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
        if !cueText.isEmpty {
          cues.append(
            WebVTTCue(
              id: cues.count,
              startTime: timing.start,
              endTime: timing.end,
              text: cueText
            )
          )
        }
      } else {
        index += 1
      }
    }

    return cues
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
