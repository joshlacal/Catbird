//
//  AltTextEditorView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 3/24/25.
//

import OSLog
import SwiftUI
import Vision
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
public typealias UIImage = NSImage
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A view for editing the alt text of an image or video
struct AltTextEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let image: Image
    let imageId: UUID
    let imageData: Data?
    private let initialAltText: String
    @State private var editedText: String
  let maxLength: Int
    let onSave: (String, UUID) -> Void

    @State private var remainingChars: Int
    @State private var showingOCRSelection = false
    @State private var isGeneratingAltText = false
    @State private var altTextError: String?
    @State private var showingErrorAlert = false
    @State private var showingOverwriteConfirmation = false
    @State private var showingDiscardConfirmation = false
    @FocusState private var isTextEditorFocused: Bool

    private enum GenerationMergeMode {
        case replace
        case append
    }

  init(
    altText: String,
    image: Image,
    imageId: UUID,
    imageData: Data? = nil,
    maxLength: Int = PostComposerViewModel.maxAltTextLength,
    onSave: @escaping (String, UUID) -> Void
  ) {
        self.image = image
        self.imageId = imageId
        self.imageData = imageData
        self.initialAltText = altText
        self._editedText = State(initialValue: altText)
    self.maxLength = maxLength
        self.onSave = onSave
    self._remainingChars = State(initialValue: max(0, maxLength - altText.count))
    }

    private var hasUnsavedChanges: Bool {
        editedText != initialAltText
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.lg) {
                    // Image preview (compacts while keyboard is open so text editor stays unobstructed)
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: isTextEditorFocused ? 112 : 220)
                        .catbirdClip(.md)
                        .padding(.horizontal, Space.lg)
                        .catbirdAnimation(Motion.enter, value: isTextEditorFocused)

                    // Alt text guidance and actions
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("Add a description for people who can't see this content")
                            .appFont(AppTextRole.headline)
                            .foregroundStyle(theme.text(.primary))

                        Text("Good descriptions are concise, accurate, and focus on what’s important in the image or video.")
                            .appFont(AppTextRole.subheadline)
                            .foregroundStyle(theme.text(.secondary))

                        // Action buttons (only show if we have image data)
                        if imageData != nil {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: Space.sm) {
                                    #if canImport(FoundationModels)
                                    if #available(iOS 26.0, macOS 26.0, *) {
                                      if isAltTextModelAvailable {
                                        Button(action: {
                                            requestAltTextGeneration()
                                        }) {
                                            HStack(spacing: Space.xs) {
                                                Image(systemName: "sparkles")
                                                Text(isGeneratingAltText ? "Generating…" : "Generate Alt Text")
                                            }
                                        }
                                        .buttonStyle(.catbird(.tonal, size: .sm, isLoading: isGeneratingAltText))
                                        .disabled(isGeneratingAltText)
                                        .accessibilityLabel("Generate Alt Text with Apple Intelligence")
                                      }
                                    }
                                    #endif
                                    Button(action: {
                                        isTextEditorFocused = false
                                        showingOCRSelection = true
                                    }) {
                                        HStack(spacing: Space.xs) {
                                            Image(systemName: "doc.text.viewfinder")
                                            Text("Select Text from Image")
                                        }
                                    }
                                    .buttonStyle(.catbird(.tonal, size: .sm))
                                    .disabled(isGeneratingAltText)
                                    .accessibilityLabel("Select text from image using OCR")
                                }
                            }
                            .padding(.top, Space.xs)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.lg)

                    // Text editor
                    VStack(alignment: .trailing, spacing: Space.xs) {
                        TextField("Describe this content…", text: $editedText, axis: .vertical)
                            .appFont(AppTextRole.body)
                            .focused($isTextEditorFocused)
                            .padding(Space.lg)
                            .background(theme.surface(.elevated), in: Radius.md.shape)
                            .frame(minHeight: 120, alignment: .topLeading)
                            .onChange(of: editedText) { _, newValue in
                                if newValue.count > maxLength {
                                    editedText = String(newValue.prefix(maxLength))
                                }
                                remainingChars = maxLength - editedText.count
                            }

                        // Character count
                        Text("\(remainingChars) characters remaining", comment: "Remaining character count in media alt text editor")
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(remainingChars < 50 ? theme.semantic(.warning) : theme.text(.secondary))
                            .padding(.trailing, Space.xs)
                    }
                    .padding(.horizontal, Space.lg)
                }
                .padding(.vertical, Space.lg)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Edit Description")
            .modifier(AltTextInlineTitleModifier())
            .interactiveDismissDisabled(hasUnsavedChanges || isGeneratingAltText)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") {
                        if hasUnsavedChanges {
                            showingDiscardConfirmation = true
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(isGeneratingAltText)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onSave(editedText, imageId)
                        dismiss()
                    } label: {
                        Text("Save", comment: "Button to save media alt text description")
                    }
                    .disabled(isGeneratingAltText)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Description editor")
            .navigationDestination(isPresented: $showingOCRSelection) {
                if let imageData {
                    OCRTextSelectionView(
                        image: image,
                        imageData: imageData,
                        isPushedInNavigationStack: true,
                        onTextSelected: { selectedText in
                            insertOCRText(selectedText)
                        }
                    )
                }
            }
            .confirmationDialog(
                "Replace Existing Description?",
                isPresented: $showingOverwriteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Replace Description", role: .destructive) {
                    generateAltTextAction(mode: .replace)
                }
                Button("Append to Description") {
                    generateAltTextAction(mode: .append)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You already have alt text entered. Choose whether to replace it or append the generated description.")
            }
            .confirmationDialog(
                "Discard Description Changes?",
                isPresented: $showingDiscardConfirmation,
                titleVisibility: .visible
            ) {
                Button("Discard Changes", role: .destructive) {
                    dismiss()
                }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("Your unsaved changes to this description will be lost.")
            }
            .alert("Couldn’t Generate Alt Text", isPresented: $showingErrorAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                if let altTextError {
                    Text(altTextError)
                } else {
                    Text("Failed to generate alt text.")
                }
            }
        }
    }

    private func requestAltTextGeneration() {
        if !editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            showingOverwriteConfirmation = true
        } else {
            generateAltTextAction(mode: .replace)
        }
    }

    private func insertOCRText(_ text: String) {
        // Append with a space if there's existing text
        let separator = editedText.isEmpty ? "" : " "
        let newText = editedText + separator + text

        // Truncate if over limit
        if newText.count > maxLength {
            editedText = String(newText.prefix(maxLength))
        } else {
            editedText = newText
        }

        // Update remaining chars
        remainingChars = maxLength - editedText.count
    }

    // MARK: - AI Alt Text Generation

    #if canImport(FoundationModels)
    /// Only offer generation when Apple Intelligence can actually run on this device.
    @available(iOS 26.0, macOS 26.0, *)
    private var isAltTextModelAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }
    #endif

    private func generateAltTextAction(mode: GenerationMergeMode = .replace) {
        guard let imageData = imageData else { return }
        #if canImport(UIKit)
        guard let uiImage = UIImage(data: imageData) else { return }
        #elseif canImport(AppKit)
        guard let uiImage = NSImage(data: imageData) else { return }
        #endif

        isGeneratingAltText = true
        altTextError = nil

        Task {
            do {
                let generated = try await generateAltText(for: uiImage)
                await MainActor.run {
                    let combined: String
                    switch mode {
                    case .replace:
                        combined = generated
                    case .append:
                        let trimmed = self.editedText.trimmingCharacters(in: .whitespacesAndNewlines)
                        combined = trimmed.isEmpty ? generated : "\(trimmed) \(generated)"
                    }
                    if combined.count > maxLength {
                        self.editedText = String(combined.prefix(maxLength))
                    } else {
                        self.editedText = combined
                    }
                    self.remainingChars = maxLength - self.editedText.count
                    self.isGeneratingAltText = false
                }
            } catch {
                Logger(subsystem: "blue.catbird", category: "AltTextEditor")
                    .error("Failed to generate alt text: \(error.localizedDescription, privacy: .public)")
                await MainActor.run {
                    if let message = UserFacingError.message(
                        for: error,
                        action: String(localized: "generate alt text", comment: "Action phrase when generating alt text fails")
                    ) {
                        self.altTextError = message
                        self.showingErrorAlert = true
                    }
                    self.isGeneratingAltText = false
                }
            }
        }
    }

    /// Generates accessible alt text for the provided image using on-device Apple Intelligence.
    func generateAltText(for image: UIImage) async throws -> String {
        try await AltTextGeneratorService.shared.generateAltText(for: image)
    }
}

private struct AltTextInlineTitleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbarTitleDisplayMode(.inline)
        #else
        content
        #endif
    }
}

// MARK: - Alt Text Generator Service

/// Errors that can occur during AI alt text generation
enum AltTextGeneratorError: LocalizedError {
    case invalidImage
    case modelUnavailable(String)
    case unsupportedPlatform
    case generationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return String(localized: "This image can’t be described automatically.", comment: "Error when an image cannot be processed for automatic alt text generation")
        case .modelUnavailable(let reason):
            return reason
        case .unsupportedPlatform:
            return String(localized: "Generating descriptions requires iOS 26 or later.", comment: "Error when device OS does not support on-device alt text generation")
        case .generationFailed:
            return String(localized: "Couldn’t generate a description. Try again or write one yourself.", comment: "Error when automatic alt text generation fails")
        }
    }
}

/// Service providing on-device AI accessibility description generation
public final class AltTextGeneratorService: Sendable {
    public static let shared = AltTextGeneratorService()

    private init() {}

    /// Generates concise, accessibility-focused alt text for an image
    public func generateAltText(for image: UIImage) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            return try await generateOnDeviceAltText(for: image)
        } else {
            throw AltTextGeneratorError.unsupportedPlatform
        }
        #else
        throw AltTextGeneratorError.unsupportedPlatform
        #endif
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    private func generateOnDeviceAltText(for image: UIImage) async throws -> String {
        #if canImport(UIKit)
        guard let cgImage = image.cgImage ?? image.ciImage.flatMap({ ci in
            CIContext().createCGImage(ci, from: ci.extent)
        }) else {
            throw AltTextGeneratorError.invalidImage
        }
        #elseif canImport(AppKit)
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw AltTextGeneratorError.invalidImage
        }
        #endif

        let model = SystemLanguageModel(useCase: .general)
        guard case .available = model.availability else {
            switch model.availability {
            case .unavailable(.appleIntelligenceNotEnabled):
                throw AltTextGeneratorError.modelUnavailable(
                    String(localized: "Turn on Apple Intelligence in Settings to generate descriptions.", comment: "Error when Apple Intelligence is turned off in system Settings")
                )
            case .unavailable(.deviceNotEligible):
                throw AltTextGeneratorError.modelUnavailable(
                    String(localized: "This device doesn’t support Apple Intelligence.", comment: "Error when device hardware does not support Apple Intelligence")
                )
            case .unavailable(.modelNotReady):
                throw AltTextGeneratorError.modelUnavailable(
                    String(localized: "Apple Intelligence is still getting ready. Try again later.", comment: "Error when on-device Apple Intelligence model is still downloading or preparing")
                )
            default:
                throw AltTextGeneratorError.modelUnavailable(
                    String(localized: "Apple Intelligence isn’t available right now.", comment: "Fallback error when Apple Intelligence is unavailable")
                )
            }
        }

        let instructions = """
        You are an accessibility expert generating concise image alt-text for blind and visually impaired users.
        Follow accessibility best practices:
        - Be concise, natural, and descriptive.
        - Focus on the main subject, setting, and notable actions or context.
        - If text is present, include the key words.
        - Never start with "Image of", "Photo of", "Picture of", or similar redundant phrasing.
        - Keep the description under 250 characters.
        - Return only the description text without quotation marks, bullet points, or conversational filler.
        """

        let session = LanguageModelSession(model: model, instructions: instructions)
        let options = GenerationOptions(temperature: 0.2, maximumResponseTokens: 100)

        #if os(iOS) || os(macOS)
        if #available(iOS 27.0, macOS 27.0, *) {
            do {
                let attachment = Attachment(cgImage)
                let prompt = Prompt {
                    attachment
                    "Provide a concise accessibility alt-text description for this image under 250 characters. Do not include 'Image of' or 'Photo of'."
                }
                let response = try await session.respond(to: prompt, options: options)
                let cleaned = Self.cleanAltText(response.content)
                if !cleaned.isEmpty {
                    return cleaned
                }
            } catch {
                // Fall back to Vision extraction + SLM synthesis
            }
        }
        #endif

        let visualFeatures = await VisionFeatureExtractor.shared.extractSummary(from: cgImage)
        let promptText = buildPrompt(from: visualFeatures)
        let response = try await session.respond(to: Prompt(promptText), options: options)
        let cleaned = Self.cleanAltText(response.content)
        guard !cleaned.isEmpty else {
            throw AltTextGeneratorError.generationFailed(
                String(localized: "No description was generated.", comment: "Error when AI alt text model returned an empty response")
            )
        }
        return cleaned
    }

    private func buildPrompt(from features: VisionFeatureExtractor.VisualSummary) -> String {
        var parts: [String] = []
        if !features.classifications.isEmpty {
            parts.append("Visual elements and scene: " + features.classifications.joined(separator: ", "))
        }
        if !features.recognizedText.isEmpty {
            parts.append("Visible text in image: " + features.recognizedText.map { "\"\($0)\"" }.joined(separator: ", "))
        }
        if features.faceCount > 0 {
            parts.append("People detected: \(features.faceCount)")
        }

        if parts.isEmpty {
            return "Write a concise accessibility alt-text description under 250 characters for this image."
        } else {
            return """
            Synthesize the following detected visual elements into a concise, natural accessibility alt-text description under 250 characters:
            \(parts.joined(separator: "\n"))
            """
        }
    }
    #endif

    public static func cleanAltText(_ rawText: String) -> String {
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

        // Remove surrounding quotes
        if (text.hasPrefix("\"") && text.hasSuffix("\"")) ||
           (text.hasPrefix("“") && text.hasSuffix("”")) {
            text.removeFirst()
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Remove redundant prefixes
        let redundantPrefixes = [
            "A photo of ", "Photo of ",
            "An image of ", "Image of ",
            "A picture of ", "Picture of ",
            "A shot of ", "Shot of ",
            "A close-up of ", "Close-up of "
        ]
        for prefix in redundantPrefixes {
            if text.range(of: prefix, options: [.caseInsensitive, .anchored]) != nil {
                text = String(text.dropFirst(prefix.count))
                if let first = text.first {
                    text = first.uppercased() + text.dropFirst()
                }
                break
            }
        }

        // Enforce under 250 characters limit
        if text.count > 250 {
            let truncated = String(text.prefix(250))
            if let lastSentenceEnd = truncated.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" }) {
                text = String(truncated[...lastSentenceEnd])
            } else if let lastSpace = truncated.lastIndex(of: " ") {
                text = String(truncated[..<lastSpace]) + "."
            } else {
                text = truncated
            }
        }

        return text
    }
}

// MARK: - Vision Feature Extractor

actor VisionFeatureExtractor {
    static let shared = VisionFeatureExtractor()

    struct VisualSummary: Sendable {
        var classifications: [String] = []
        var recognizedText: [String] = []
        var faceCount: Int = 0
    }

    func extractSummary(from cgImage: CGImage) async -> VisualSummary {
        var summary = VisualSummary()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let classifyRequest = VNClassifyImageRequest()
        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel = .accurate
        let faceRequest = VNDetectFaceRectanglesRequest()

        do {
            try handler.perform([classifyRequest, textRequest, faceRequest])

            if let results = classifyRequest.results {
                let labels = results
                    .filter { $0.confidence > 0.15 }
                    .prefix(8)
                    .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
                summary.classifications = Array(labels)
            }

            if let textResults = textRequest.results {
                let texts = textResults
                    .compactMap { $0.topCandidates(1).first?.string }
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    .prefix(5)
                summary.recognizedText = Array(texts)
            }

            if let faceResults = faceRequest.results {
                summary.faceCount = faceResults.count
            }
        } catch {}

        return summary
    }
}

#if DEBUG
#Preview(traits: .catbirdEnvironment) {
    AltTextEditorView(
        altText: "A sample alt text",
        image: Image(systemName: "photo"),
        imageId: UUID(),
        onSave: { _, _ in }
    )
}
#endif
