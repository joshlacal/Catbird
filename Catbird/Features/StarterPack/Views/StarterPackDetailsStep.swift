//
//  StarterPackDetailsStep.swift
//  Catbird
//
//  Created for Bluesky social app parity (WS-H / G57).
//

import SwiftUI
import Petrel

struct StarterPackDetailsStep: View {
  @Binding var draft: StarterPackDraft
  @FocusState private var focusedField: Field?
  /// Becomes true on the first edit to the name, so a fresh form doesn't open on an error.
  @State private var hasEditedName = false

  private enum Field: Hashable {
    case name
    case description
  }

  var body: some View {
    Form {
      Section {
        ListFormTextField(
          title: Text("Name", comment: "Field label for starter pack name."),
          prompt: Text("e.g., iOS Developers, Artists, Friends", comment: "Placeholder for the starter pack name field."),
          text: $draft.name,
          characterLimit: StarterPackDraft.maxNameLength,
          validationMessage: hasEditedName && draft.trimmedName.isEmpty
            ? Text("A name is required.", comment: "Validation message when a starter pack name is empty.")
            : nil
        )
        .onChange(of: draft.name) {
          hasEditedName = true
        }
        .focused($focusedField, equals: .name)
        .autocorrectionDisabled()
        .platformTextInputCapitalization(.words)
        .submitLabel(.next)
        .onSubmit { focusedField = .description }

        ListFormTextField(
          title: Text("Description", comment: "Field label for starter pack description."),
          prompt: Text("Who’s in this pack, and why follow them? (optional)", comment: "Placeholder for the starter pack description field."),
          text: $draft.description,
          characterLimit: StarterPackDraft.maxDescriptionLength,
          axis: .vertical
        )
        .focused($focusedField, equals: .description)
      } footer: {
        Text(
          "Starter packs are public. Anyone can see the pack and the people in it, and new Bluesky users can follow everyone at once.",
          comment: "Footer explaining that starter packs are publicly visible."
        )
      }
    }
    .scrollDismissesKeyboard(.interactively)
    .onAppear {
      if draft.name.isEmpty {
        focusedField = .name
      }
    }
  }
}
