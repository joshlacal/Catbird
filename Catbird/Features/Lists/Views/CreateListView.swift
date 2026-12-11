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
final class CreateListViewModel {
  // MARK: - Properties
  
  private let appState: AppState
  private let logger = Logger(subsystem: "blue.catbird", category: "CreateListView")
  
  // Form fields
  var name: String = ""
  var description: String = ""
  var purpose: AppBskyGraphDefs.ListPurpose = .appbskygraphdefscuratelist
  var avatarImage: PlatformImage?
  var avatarData: Data?
  
  // State
  var isCreating = false
  var errorMessage: String?
  var showingError = false
  var onCreated: ((AppBskyGraphDefs.ListView) async -> Void)?

  // Values the form opened with, for change tracking
  private let initialName: String
  private let initialDescription: String

  // Validation
  var isValid: Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// True once the person has typed or picked anything that cancelling would throw away.
  var hasUnsavedChanges: Bool {
    avatarData != nil || name != initialName || description != initialDescription
  }

  // MARK: - Initialization
  
  init(
    appState: AppState,
    initialName: String = "",
    initialDescription: String = "",
    initialPurpose: AppBskyGraphDefs.ListPurpose = .appbskygraphdefscuratelist,
    onCreated: ((AppBskyGraphDefs.ListView) async -> Void)? = nil
  ) {
    self.appState = appState
    self.initialName = initialName
    self.initialDescription = initialDescription
    self.name = initialName
    self.description = initialDescription
    self.purpose = initialPurpose
    self.onCreated = onCreated
  }
  
  func setAvatar(_ image: PlatformImage, data: Data) {
    avatarImage = image
    avatarData = data
    logger.debug("Avatar image set")
  }
  
  func clearAvatar() {
    avatarImage = nil
    avatarData = nil
    logger.debug("Avatar cleared")
  }
  
  // MARK: - List Creation
  
  @MainActor
  @discardableResult
  func createList() async -> AppBskyGraphDefs.ListView? {
    guard isValid else {
      errorMessage = String(localized: "Enter a name for your list.", comment: "Validation error when creating a list without a name.")
      showingError = true
      return nil
    }
    
    isCreating = true
    errorMessage = nil
    
    do {
      let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
      let trimmedDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
      
      logger.info("Creating list: \(trimmedName)")
      
      let createdList = try await appState.listManager.createList(
        name: trimmedName,
        description: trimmedDescription.isEmpty ? nil : trimmedDescription,
        purpose: purpose,
        avatar: avatarData
      )
      
      logger.info("Successfully created list: \(trimmedName)")
      
      if let onCreated = onCreated {
        await onCreated(createdList)
      }
      
      // Reset form
      resetForm()
      isCreating = false
      return createdList
      
    } catch {
      logger.error("Failed to create list: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "create this list", comment: "Action phrase when creating a list fails")
      ) {
        errorMessage = message
        showingError = true
      }
      isCreating = false
      return nil
    }
  }
  
  private func resetForm() {
    name = ""
    description = ""
    purpose = .appbskygraphdefscuratelist
    clearAvatar()
  }
}

struct CreateListView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @State private var viewModel: CreateListViewModel?
  @State private var photoPickerItem: PhotosPickerItem?
  @State private var showingImageError = false
  @State private var showingDiscardAlert = false
  @FocusState private var focusedField: Field?

  private enum Field: Hashable {
    case name
    case description
  }

  // Initial values and callbacks
  private let initialName: String
  private let initialDescription: String
  private let initialPurpose: AppBskyGraphDefs.ListPurpose
  private let isPresentedAsSheet: Bool
  private let onCreated: ((AppBskyGraphDefs.ListView) async -> Void)?

  // Character limits from the app.bsky.graph.list lexicon
  static let maxNameLength = 64
  static let maxDescriptionLength = 300

  init(
    initialName: String = "",
    initialDescription: String = "",
    initialPurpose: AppBskyGraphDefs.ListPurpose = .appbskygraphdefscuratelist,
    isPresentedAsSheet: Bool = false,
    onCreated: ((AppBskyGraphDefs.ListView) async -> Void)? = nil
  ) {
    self.initialName = initialName
    self.initialDescription = initialDescription
    self.initialPurpose = initialPurpose
    self.isPresentedAsSheet = isPresentedAsSheet
    self.onCreated = onCreated
  }

  var body: some View {
    if isPresentedAsSheet {
      NavigationStack {
        screenContent
      }
    } else {
      screenContent
    }
  }

  private var screenContent: some View {
    Group {
      if let viewModel {
        formContent(viewModel: viewModel)
      } else {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
    .navigationTitle(navigationTitle)
    .modifier(CreateListTitleDisplayModifier())
    .toolbar {
      toolbarContent
    }
    .task {
      if viewModel == nil {
        viewModel = CreateListViewModel(
          appState: appState,
          initialName: initialName,
          initialDescription: initialDescription,
          initialPurpose: initialPurpose,
          onCreated: onCreated
        )
        focusedField = .name
      }
    }
    .alert("Couldn’t Create List", isPresented: Binding(
      get: { viewModel?.showingError ?? false },
      set: { if !$0 { viewModel?.showingError = false } }
    )) {
      Button("OK") {
        viewModel?.showingError = false
      }
    } message: {
      if let errorMessage = viewModel?.errorMessage {
        Text(errorMessage)
      }
    }
    .interactiveDismissDisabled(viewModel?.hasUnsavedChanges == true)
    .alert(
      Text("Discard This List?", comment: "Alert title when cancelling a new list that has unsaved input."),
      isPresented: $showingDiscardAlert
    ) {
      Button(role: .destructive) {
        dismiss()
      } label: {
        Text("Discard", comment: "Button that throws away a new list's unsaved input.")
      }
      Button(role: .cancel) {} label: {
        Text("Keep Editing", comment: "Button that returns to the new list form.")
      }
    } message: {
      Text("What you’ve entered won’t be saved.", comment: "Message when cancelling a new list that has unsaved input.")
    }
    .alert("Couldn’t Use Image", isPresented: $showingImageError) {
      Button("OK", role: .cancel) {}
    } message: {
      Text("Try a different image.", comment: "Recovery message when a selected list avatar image fails processing.")
    }
    .onChange(of: photoPickerItem) { _, newItem in
      handlePhotoSelection(newItem)
    }
  }

  private var navigationTitle: Text {
    if viewModel?.purpose == .appbskygraphdefsmodlist {
      return Text("New Moderation List", comment: "Navigation title when creating a moderation list.")
    }
    return Text("New List", comment: "Navigation title when creating a people list.")
  }

  // MARK: - Form

  private func formContent(viewModel: CreateListViewModel) -> some View {
    @Bindable var viewModel = viewModel
    return Form {
      Section {
        ListAvatarEditor(
          localImage: viewModel.avatarImage,
          remoteURL: nil,
          purpose: viewModel.purpose,
          selection: $photoPickerItem,
          onRemove: { viewModel.clearAvatar() }
        )
      }

      Section {
        ListFormTextField(
          title: Text("Name", comment: "Field label for the name of a user list."),
          prompt: Text("List name", comment: "Placeholder for the list name field."),
          text: $viewModel.name,
          characterLimit: Self.maxNameLength
        )
        .focused($focusedField, equals: .name)
        .submitLabel(.next)
        .onSubmit { focusedField = .description }

        ListFormTextField(
          title: Text("Description", comment: "Field label for the description of a user list."),
          prompt: Text("What’s this list about? (optional)", comment: "Placeholder for the list description field."),
          text: $viewModel.description,
          characterLimit: Self.maxDescriptionLength,
          axis: .vertical
        )
        .focused($focusedField, equals: .description)
      }

      Section {
        Picker(selection: $viewModel.purpose) {
          Text("People List", comment: "Picker option for a curated people list.")
            .tag(AppBskyGraphDefs.ListPurpose.appbskygraphdefscuratelist)
          Text("Moderation List", comment: "Picker option for a moderation list.")
            .tag(AppBskyGraphDefs.ListPurpose.appbskygraphdefsmodlist)
        } label: {
          Text("List Type", comment: "Label for the list purpose picker.")
        }
        .pickerStyle(.menu)
      } footer: {
        VStack(alignment: .leading, spacing: Space.sm) {
          purposeDescription(for: viewModel.purpose)
          ListVisibilityFooter(purpose: viewModel.purpose)
        }
      }
    }
    .scrollContentBackground(.hidden)
    .scrollDismissesKeyboard(.interactively)
  }

  @ViewBuilder
  private func purposeDescription(for purpose: AppBskyGraphDefs.ListPurpose) -> some View {
    switch purpose {
    case .appbskygraphdefsmodlist:
      Text("Mute or block everyone on the list at once. Others can subscribe to it too.", comment: "Description explaining a moderation list.")
    default:
      Text("A group of accounts you can browse as a feed or pin as a tab.", comment: "Description explaining a curated people list.")
    }
  }

  @ToolbarContentBuilder
  private var toolbarContent: some ToolbarContent {
    if isPresentedAsSheet {
      ToolbarItem(placement: .cancellationAction) {
        Button("Cancel", systemImage: "xmark") {
          if viewModel?.hasUnsavedChanges == true {
            showingDiscardAlert = true
          } else {
            dismiss()
          }
        }
        .disabled(viewModel?.isCreating == true)
      }
    }

    ToolbarItem(placement: .confirmationAction) {
      if viewModel?.isCreating == true {
        ProgressView()
      } else {
        Button("Create") {
          Task {
            if await viewModel?.createList() != nil {
              dismiss()
            }
          }
        }
        .disabled(viewModel?.isValid != true)
      }
    }
  }

  // MARK: - Helper Methods

  private func handlePhotoSelection(_ newItem: PhotosPickerItem?) {
    guard let newItem else { return }
    Task {
      defer { photoPickerItem = nil }
      do {
        guard let loaded = try await ListAvatarImageLoader.load(newItem) else {
          showingImageError = true
          return
        }
        viewModel?.setAvatar(loaded.image, data: loaded.data)
      } catch {
        showingImageError = true
      }
    }
  }
}

private struct CreateListTitleDisplayModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

#if DEBUG
#Preview("CreateListView") {
  CreateListView(isPresentedAsSheet: true)
    .previewWithAuthenticatedState()
}
#endif
