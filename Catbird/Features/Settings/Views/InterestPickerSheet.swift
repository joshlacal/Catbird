//
//  InterestPickerSheet.swift
//  Catbird
//
//  Extracted from SmartFeedDiscoveryView for reuse across settings, discovery, and onboarding.
//

import SwiftUI

struct InterestPickerSheet: View {
  let currentInterests: [String]
  /// Returns nil when the save succeeded, or a message to show inside the sheet.
  let onSaveResult: ([String]) async -> String?

  @Environment(\.dismiss) private var dismiss
  @State private var selectedInterests: Set<String>
  @State private var isSaving = false
  @State private var saveError: String?

  // Bluesky's canonical interest tags; selections store the tag, not the display name
  private let availableInterests = BlueskyInterest.allCases.sorted { $0.displayName < $1.displayName }

  /// Saves and always closes the sheet afterwards.
  init(currentInterests: [String], onSave: @escaping ([String]) async -> Void) {
    self.init(currentInterests: currentInterests, onSaveResult: { interests in
      await onSave(interests)
      return nil
    })
  }

  /// Closes the sheet only when `onSaveResult` returns nil; otherwise shows the message.
  init(currentInterests: [String], onSaveResult: @escaping ([String]) async -> String?) {
    self.currentInterests = currentInterests
    self.onSaveResult = onSaveResult
    // Older Catbird builds saved display words; keep the ones Bluesky recognizes as canonical tags
    self._selectedInterests = State(initialValue: Set(currentInterests.compactMap { BlueskyInterest.normalize($0)?.rawValue }))
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: Space.lg) {
          if let saveError {
            CatbirdNotice(tone: .danger, title: Text("Couldn’t Save Interests"), message: Text(saveError))
          }
          Text("Choose topics you’re interested in to get better feed recommendations.")
            .appFont(AppTextRole.body)
            .foregroundStyle(.secondary)

          FlowLayout(horizontalSpacing: Space.sm, verticalSpacing: Space.sm) {
            ForEach(availableInterests) { interest in
              InterestTag(
                interest: interest.displayName,
                isSelected: selectedInterests.contains(interest.rawValue),
                onTap: {
                  if selectedInterests.contains(interest.rawValue) {
                    selectedInterests.remove(interest.rawValue)
                  } else {
                    selectedInterests.insert(interest.rawValue)
                  }
                }
              )
            }
          }
        }
        .padding()
      }
      .navigationTitle("Your Interests")
      #if os(iOS)
      .toolbarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", systemImage: "xmark") {
            dismiss()
          }
        }

        ToolbarItem(placement: .primaryAction) {
          Button("Save") {
            Task {
              isSaving = true
              saveError = nil
              let message = await onSaveResult(Array(selectedInterests))
              isSaving = false
              if let message {
                saveError = message
              } else {
                dismiss()
              }
            }
          }
          .disabled(isSaving)
        }
      }
    }
    .catbirdSheetChrome()
  }
}

struct InterestTag: View {
  let interest: String
  let isSelected: Bool
  let onTap: () -> Void

  var body: some View {
    CatbirdChip(title: Text(verbatim: interest), isSelected: isSelected, action: onTap)
  }
}
