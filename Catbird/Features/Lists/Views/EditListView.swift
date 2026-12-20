import SwiftUI
import Petrel
import OSLog
import PhotosUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
@Observable
final class EditListViewModel {
  // MARK: - Properties

  static let maxNameLength = 64
  static let maxDescriptionLength = 300

  private let appState: AppState
  private let listURI: String
  private let logger = Logger(subsystem: "blue.catbird", category: "EditListView")

  // Core data
  var listDetails: AppBskyGraphDefs.ListView?

  // Form data
  var name: String = ""
  var description: String = ""
  var selectedImage: PhotosPickerItem?
  var avatarImage: PlatformImage?
  var avatarData: Data?

  // Values as loaded, for change tracking
  private var originalName = ""
  private var originalDescription = ""

  // State
  var isLoading = false
  var isSaving = false
  var errorTitle = String(localized: "Couldn’t Load List", comment: "Alert title when loading a list for editing fails.")
  var errorMessage: String?
  var showingError = false

  // MARK: - Computed Properties

  var trimmedName: String {
    name.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var isFormValid: Bool {
    !trimmedName.isEmpty
      && trimmedName.count <= Self.maxNameLength
      && description.count <= Self.maxDescriptionLength
  }

  var hasUnsavedChanges: Bool {
    avatarData != nil || name != originalName || description != originalDescription
  }

  var purpose: AppBskyGraphDefs.ListPurpose {
    listDetails?.purpose ?? .appbskygraphdefscuratelist
  }

  var remoteAvatarURL: URL? {
    listDetails?.finalAvatarURL()
  }

  // MARK: - Initialization

  init(listURI: String, appState: AppState) {
    self.listURI = listURI
    self.appState = appState
  }

  // MARK: - Data Loading

  func loadListData() async {
    guard !isLoading else { return }

    isLoading = true
    errorMessage = nil

    do {
      let list = try await appState.listManager.getListDetails(listURI)
      listDetails = list
      name = list.name
      description = list.description ?? ""
      originalName = name
      originalDescription = description
      logger.info("Loaded list data for editing: \(self.name)")
    } catch {
      logger.error("Failed to load list data: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "load this list", comment: "Action phrase when loading a list for editing fails")
      ) {
        errorTitle = String(localized: "Couldn’t Load List", comment: "Alert title when loading a list for editing fails.")
        errorMessage = message
        showingError = true
      }
    }

    isLoading = false
  }

  // MARK: - Image Handling

  func processSelectedImage() async {
    guard let selectedImage else { return }
    defer { self.selectedImage = nil }

    do {
      guard let loaded = try await ListAvatarImageLoader.load(selectedImage) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      avatarImage = loaded.image
      avatarData = loaded.data
      logger.debug("List avatar image processed")
    } catch {
      logger.error("Failed to process selected image: \(error.localizedDescription)")
      errorTitle = String(localized: "Couldn’t Use Image", comment: "Alert title when a selected list avatar image fails processing.")
      errorMessage = String(localized: "Try a different image.", comment: "Recovery message when a selected list avatar image fails processing.")
      showingError = true
    }
  }

  func clearPickedAvatar() {
    avatarImage = nil
    avatarData = nil
  }

  // MARK: - List Management

  /// Saves the form. Returns true when the list was updated.
  func saveChanges() async -> Bool {
    guard isFormValid && !isSaving else { return false }

    isSaving = true
    errorMessage = nil
    defer { isSaving = false }

    do {
      let updated = try await appState.listManager.updateList(
        listURI: listURI,
        name: trimmedName,
        description: description.trimmingCharacters(in: .whitespacesAndNewlines),
        avatar: avatarData
      )
      listDetails = updated
      originalName = name
      originalDescription = description
      clearPickedAvatar()
      logger.info("Successfully updated list: \(self.name)")
      return true
    } catch {
      logger.error("Failed to update list: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "save list changes", comment: "Action phrase when saving changes to a list fails")
      ) {
        errorTitle = String(localized: "Couldn’t Save List", comment: "Alert title when saving changes to a list fails.")
        errorMessage = message
        showingError = true
      }
      return false
    }
  }
}

struct EditListView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @State private var viewModel: EditListViewModel?
  @State private var showingDiscardAlert = false
  @FocusState private var focusedField: Field?

  private enum Field: Hashable {
    case name
    case description
  }

  let listURI: String

  init(listURI: String) {
    self.listURI = listURI
  }

  var body: some View {
    contentView
      .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
      .toolbar {
        toolbarContent
      }
      // Edit List is pushed onto a navigation stack. Cancel is the only way back, so leaving
      // with unsaved changes always goes through the discard prompt; hiding the system back
      // button also turns off the edge-swipe back gesture.
      .navigationBarBackButtonHidden(true)
      .interactiveDismissDisabled(viewModel?.hasUnsavedChanges == true)
      .task {
        guard viewModel == nil else { return }
        let model = EditListViewModel(listURI: listURI, appState: appState)
        viewModel = model
        await model.loadListData()
      }
      .alert("Discard Changes?", isPresented: $showingDiscardAlert) {
        Button("Discard", role: .destructive) {
          dismiss()
        }
        Button("Keep Editing", role: .cancel) {}
      } message: {
        Text("You have unsaved changes. Are you sure you want to discard them?")
      }
      .alert(
        viewModel?.errorTitle ?? String(localized: "Couldn’t Save List", comment: "Alert title when saving changes to a list fails."),
        isPresented: errorAlertBinding
      ) {
        Button("OK") {
          viewModel?.showingError = false
        }
      } message: {
        if let errorMessage = viewModel?.errorMessage {
          Text(errorMessage)
        }
      }
  }

  @ViewBuilder
  private var contentView: some View {
    if let viewModel, !viewModel.isLoading {
      formView(viewModel: viewModel)
    } else {
      ProgressView()
        .controlSize(.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  @ToolbarContentBuilder
  private var toolbarContent: some ToolbarContent {
    if let viewModel {
      ToolbarItem(placement: .cancellationAction) {
        Button("Cancel", systemImage: "xmark") {
          if viewModel.hasUnsavedChanges {
            showingDiscardAlert = true
          } else {
            dismiss()
          }
        }
        .disabled(viewModel.isSaving)
      }

      ToolbarItem(placement: .confirmationAction) {
        if viewModel.isSaving {
          ProgressView()
        } else {
          Button("Save") {
            Task {
              if await viewModel.saveChanges() {
                dismiss()
              }
            }
          }
          .disabled(!viewModel.isFormValid || !viewModel.hasUnsavedChanges)
        }
      }
    }
  }

  private var errorAlertBinding: Binding<Bool> {
    Binding(
      get: { viewModel?.showingError ?? false },
      set: { newValue in viewModel?.showingError = newValue }
    )
  }

  // MARK: - Form

  private func formView(viewModel: EditListViewModel) -> some View {
    @Bindable var viewModel = viewModel
    return Form {
      Section {
        ListAvatarEditor(
          localImage: viewModel.avatarImage,
          remoteURL: viewModel.remoteAvatarURL,
          purpose: viewModel.purpose,
          selection: $viewModel.selectedImage,
          onRemove: { viewModel.clearPickedAvatar() }
        )
      }

      Section {
        ListFormTextField(
          title: Text("Name", comment: "Field label for the name of a user list."),
          prompt: Text("List name", comment: "Placeholder for the list name field."),
          text: $viewModel.name,
          characterLimit: EditListViewModel.maxNameLength,
          validationMessage: viewModel.trimmedName.isEmpty
            ? Text("A name is required.", comment: "Validation message when a list name is empty.")
            : nil
        )
        .focused($focusedField, equals: .name)
        .submitLabel(.next)
        .onSubmit { focusedField = .description }

        ListFormTextField(
          title: Text("Description", comment: "Field label for the description of a user list."),
          prompt: Text("What’s this list about? (optional)", comment: "Placeholder for the list description field."),
          text: $viewModel.description,
          characterLimit: EditListViewModel.maxDescriptionLength,
          axis: .vertical
        )
        .focused($focusedField, equals: .description)
      } footer: {
        ListVisibilityFooter(purpose: viewModel.purpose)
      }
    }
    .scrollContentBackground(.hidden)
    .scrollDismissesKeyboard(.interactively)
    .onChange(of: viewModel.selectedImage) { _, newItem in
      guard newItem != nil else { return }
      Task {
        await viewModel.processSelectedImage()
      }
    }
  }
}

// MARK: - Image Processing Helper

actor ImageProcessor {
  static func resizeImageData(_ data: Data, maxSize: CGFloat) async -> Data? {
    guard let image = PlatformImage(data: data) else { return nil }
    
    let size = image.size
    let aspectRatio = size.width / size.height
    
    // Calculate new size
    let newSize: CGSize
    if size.width > size.height {
      newSize = CGSize(width: maxSize, height: maxSize / aspectRatio)
    } else {
      newSize = CGSize(width: maxSize * aspectRatio, height: maxSize)
    }
    
    // Only resize if image is larger than target
    guard size.width > maxSize || size.height > maxSize else { return data }
    
    // Resize image
    #if os(iOS)
    let renderer = UIGraphicsImageRenderer(size: newSize)
    let resizedImage = renderer.image { _ in
      image.draw(in: CGRect(origin: .zero, size: newSize))
    }
    return resizedImage.jpegData(compressionQuality: 0.8)
    #elseif os(macOS)
    let resizedImage = NSImage(size: newSize, flipped: false) { rect in
      image.draw(in: rect)
      return true
    }
    
    guard let tiffData = resizedImage.tiffRepresentation,
          let bitmapRep = NSBitmapImageRep(data: tiffData) else {
      return nil
    }
    return bitmapRep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    #endif
  }
}

#if DEBUG
#Preview("EditListView") {
  NavigationStack {
    EditListView(listURI: "at://did:plc:example/app.bsky.graph.list/example")
  }
  .previewWithAuthenticatedState()
}
#endif
