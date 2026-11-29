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
  
  // Validation
  var isValid: Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
    self.name = initialName
    self.description = initialDescription
    self.purpose = initialPurpose
    self.onCreated = onCreated
  }
  
  func setAvatar(_ image: PlatformImage) {
    avatarImage = image
    
    // Convert to JPEG data for upload using cross-platform method
    #if os(iOS)
    if let jpegData = image.jpegData(compressionQuality: 0.8) {
      avatarData = jpegData
      logger.debug("Avatar image set and converted to JPEG data")
    } else {
      logger.error("Failed to convert avatar image to JPEG data")
    }
    #elseif os(macOS)
    if let jpegData = image.jpegImageData(compressionQuality: 0.8) {
      avatarData = jpegData
      logger.debug("Avatar image set and converted to JPEG data")
    } else {
      logger.error("Failed to convert avatar image to JPEG data")
    }
    #endif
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
      errorMessage = error.localizedDescription
      showingError = true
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
  @State private var showingPhotoPicker = false
  @State private var photoPickerItem: PhotosPickerItem?
  @FocusState private var isNameFieldFocused: Bool
  
  // Initial values and callbacks
  private let initialName: String
  private let initialDescription: String
  private let initialPurpose: AppBskyGraphDefs.ListPurpose
  private let onCreated: ((AppBskyGraphDefs.ListView) async -> Void)?
  
  // Character limits
  private let maxNameLength = 64
  private let maxDescriptionLength = 300
  
  init(
    initialName: String = "",
    initialDescription: String = "",
    initialPurpose: AppBskyGraphDefs.ListPurpose = .appbskygraphdefscuratelist,
    onCreated: ((AppBskyGraphDefs.ListView) async -> Void)? = nil
  ) {
    self.initialName = initialName
    self.initialDescription = initialDescription
    self.initialPurpose = initialPurpose
    self.onCreated = onCreated
  }
  
  var body: some View {
    NavigationStack {
      Group {
        if let viewModel = viewModel {
          formContent(viewModel: viewModel)
        } else {
          ProgressView()
        }
      }
      .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
      .navigationTitle("Create List")
//      #if os(iOS)
//      .toolbarTitleDisplayMode(.inline)
//      #endif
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
        }
      }
      .onAppear {
        isNameFieldFocused = true
      }
      .alert("Couldn’t Create List", isPresented: Binding(
        get: { viewModel?.showingError ?? false },
        set: { if !$0 { viewModel?.showingError = false } }
      )) {
        errorAlertButton
      } message: {
        errorMessage
      }
      .photosPicker(
        isPresented: $showingPhotoPicker,
        selection: $photoPickerItem,
        matching: .images
      )
      .onChange(of: photoPickerItem) { _, newItem in
        handlePhotoSelection(newItem)
      }
    }
  }
  
  // MARK: - View Components
  
  @ViewBuilder
  private func formContent(viewModel: CreateListViewModel) -> some View {
    Form {
      basicInformationSection
      listTypeSection  
      avatarSection
    }
  }
  
  @ViewBuilder
  private var basicInformationSection: some View {
    Section {
      nameFieldSection
      descriptionFieldSection
    } header: {
      Text("Basic Information")
    }
  }
  
  @ViewBuilder
  private var listTypeSection: some View {
    if let viewModel = viewModel {
      Section {
        Picker("List Type", selection: Binding(
          get: { viewModel.purpose },
          set: { viewModel.purpose = $0 }
        )) {
          Text("People List").tag(AppBskyGraphDefs.ListPurpose.appbskygraphdefscuratelist)
          Text("Moderation List").tag(AppBskyGraphDefs.ListPurpose.appbskygraphdefsmodlist)
        }
        .pickerStyle(.menu)
        
        listTypeDescriptionSection(viewModel: viewModel)
      } header: {
        Text("List Type")
      }
    }
  }
  
  @ViewBuilder
  private var avatarSection: some View {
    if let viewModel = viewModel {
      Section {
        HStack {
          avatarPreview(viewModel: viewModel)
          avatarControls(viewModel: viewModel)
          Spacer()
        }
      } header: {
        Text("Avatar")
      }
    }
  }
  
  @ViewBuilder
  private func avatarPreview(viewModel: CreateListViewModel) -> some View {
    Group {
      if let avatarImage = viewModel.avatarImage {
        #if os(iOS)
        Image(uiImage: avatarImage)
          .resizable()
          .scaledToFill()
          .frame(width: 60, height: 60)
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        #elseif os(macOS)
        Image(nsImage: avatarImage)
          .resizable()
          .scaledToFill()
          .frame(width: 60, height: 60)
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        #endif
      } else {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(Color.gray.opacity(0.3))
          .frame(width: 60, height: 60)
          .overlay {
            Image(systemName: "photo")
              .foregroundStyle(.secondary)
          }
      }
    }
  }
  
  @ViewBuilder
  private func avatarControls(viewModel: CreateListViewModel) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("List Avatar")
        .appFont(AppTextRole.headline)
      Text("Choose an image to represent your list")
        .appFont(AppTextRole.caption)
        .foregroundStyle(.secondary)
      
      HStack {
        Button("Choose Photo") {
          showingPhotoPicker = true
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
        
        if viewModel.avatarImage != nil {
          Button("Remove") {
            viewModel.clearAvatar()
          }
          .buttonStyle(.catbird(.destructive, size: .sm))
        }
      }
    }
  }
  
  @ToolbarContentBuilder
  private var toolbarContent: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button("Cancel", systemImage: "xmark") {
        dismiss()
      }
    }
    
    ToolbarItem(placement: .primaryAction) {
      Button("Create") {
        Task {
          await viewModel?.createList()
          if viewModel?.showingError != true {
            dismiss()
          }
        }
      }
      .disabled(viewModel?.isValid != true || viewModel?.isCreating == true)
      .fontWeight(.semibold)
    }
  }
  
  @ViewBuilder
  private var loadingOverlay: some View {
    if viewModel?.isCreating == true {
      Color.black.opacity(0.3)
        .ignoresSafeArea()
        .overlay {
          VStack(spacing: 16) {
            ProgressView()
              .scaleEffect(1.5)
            Text("Creating list…")
              .appFont(AppTextRole.headline)
              .foregroundStyle(.primary)
          }
          .padding(24)
          .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
  }
  
  @ViewBuilder
  private var errorAlertButton: some View {
    Button("OK") {
      viewModel?.showingError = false
    }
  }
  
  @ViewBuilder
  private var errorMessage: some View {
    if let viewModel = viewModel, let errorMessage = viewModel.errorMessage {
      Text(errorMessage)
    }
  }
  
  // MARK: - Helper Methods
  
  private func setupView() {
    viewModel = CreateListViewModel(
      appState: appState,
      initialName: initialName,
      initialDescription: initialDescription,
      initialPurpose: initialPurpose,
      onCreated: onCreated
    )
    isNameFieldFocused = true
  }
  
  private func handlePhotoSelection(_ newItem: PhotosPickerItem?) {
    Task {
      if let newItem = newItem,
         let data = try? await newItem.loadTransferable(type: Data.self),
         let image = PlatformImage(data: data) {
        viewModel?.setAvatar(image)
      }
      photoPickerItem = nil
    }
  }

  // MARK: - Form Field Components
  
  @ViewBuilder
  private var nameFieldSection: some View {
    if let viewModel = viewModel {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          TextField("List name", text: Binding(
            get: { viewModel.name },
            set: { viewModel.name = $0 }
          ))
            .focused($isNameFieldFocused)
            .onChange(of: viewModel.name) { _, newValue in
              let trimmedValue = newValue.count > maxNameLength ? String(newValue.prefix(maxNameLength)) : newValue
              viewModel.name = trimmedValue
            }
          
          Spacer()
          
          Text(
            "\(viewModel.name.count)/\(maxNameLength)",
            comment: "Character count indicator for list name — %1$lld is the current character count, %2$lld is the maximum allowed."
          )
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
  }
  
  @ViewBuilder
  private var descriptionFieldSection: some View {
    if let viewModel = viewModel {
      VStack(alignment: .leading, spacing: 8) {
        HStack(alignment: .top) {
          TextField("Description (optional)", text: Binding(
            get: { viewModel.description },
            set: { viewModel.description = $0 }
          ), axis: .vertical)
            .lineLimit(3...6)
            .onChange(of: viewModel.description) { _, newValue in
              let trimmedValue = newValue.count > maxDescriptionLength ? String(newValue.prefix(maxDescriptionLength)) : newValue
              viewModel.description = trimmedValue
            }
          
          Spacer()
          
          VStack {
            Text(
              "\(viewModel.description.count)/\(maxDescriptionLength)",
              comment: "Character count indicator for list description — %1$lld is the current character count, %2$lld is the maximum allowed."
            )
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
            Spacer()
          }
        }
      }
    }
  }
  
  @ViewBuilder
  private func listTypeDescriptionSection(viewModel: CreateListViewModel) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      switch viewModel.purpose {
      case .appbskygraphdefscuratelist:
        listTypeDescription(
          title: LocalizedStringResource("People List", comment: "Title for curated people list purpose option."),
          subtitle: LocalizedStringResource("A list of accounts you find interesting or want to follow as a group", comment: "Description explaining a curated people list.")
        )
      case .appbskygraphdefsmodlist:
        listTypeDescription(
          title: LocalizedStringResource("Moderation List", comment: "Title for moderation list purpose option."),
          subtitle: LocalizedStringResource("A list used for blocking or muting multiple accounts at once", comment: "Description explaining a moderation list.")
        )
      default:
        EmptyView()
      }
    }
  }
  
  @ViewBuilder
  private func listTypeDescription(title: LocalizedStringResource, subtitle: LocalizedStringResource) -> some View {
    Text(title)
      .appFont(AppTextRole.caption)
      .fontWeight(.medium)
    Text(subtitle)
      .appFont(AppTextRole.caption2)
      .foregroundStyle(.secondary)
  }
}

#Preview("CreateListView") {
  NavigationStack {
    CreateListView()
  }
  .previewWithAuthenticatedState()
}
