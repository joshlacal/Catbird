#if os(iOS)
  import CatbirdMLSCore
  import SwiftUI

  extension MLSConversationInfoSheet {
    var actionsSection: some View {
      Section {
        if let onSearchInChat {
          Button(action: onSearchInChat) {
            Label {
              Text("Search in Chat", comment: "Opens inline search for an encrypted chat")
            } icon: {
              Image(systemName: "magnifyingglass")
            }
          }
          .accessibilityIdentifier("chatInfo.searchInChat")
        }
        if let onOpenSharedGallery {
          Button(action: onOpenSharedGallery) {
            Label {
              Text("Shared Media & Links", comment: "Opens shared media, links, and posts gallery")
            } icon: {
              Image(systemName: "photo.on.rectangle.angled")
            }
          }
          .accessibilityIdentifier("chatInfo.sharedMediaAndLinks")
        }
        Toggle(isOn: Binding(get: { isMuted }, set: { _ in onToggleMute() })) {
          Label {
            Text("Mute Notifications", comment: "Toggle that mutes an encrypted chat")
          } icon: {
            Image(systemName: "bell.slash")
          }
        }
        .accessibilityIdentifier("chatInfo.mute")
        if members.count == 1, let peer = members.first {
          Button {
            onStartGroup(peer)
          } label: {
            Label {
              Text(
                "Start Group with \(Self.name(of: peer))…",
                comment: "Starts an encrypted group with the other person. %@ is their name."
              )
            } icon: {
              Image(systemName: "person.2.fill")
            }
          }
          .accessibilityIdentifier("chatInfo.startGroupWithPeer")
        }
        Button(role: .destructive) {
          confirmingLeave = true
        } label: {
          Label {
            Text("Leave Chat", comment: "Leaves an encrypted chat")
          } icon: {
            Image(systemName: "rectangle.portrait.and.arrow.right")
          }
          .foregroundStyle(theme.semantic(.danger))
        }
        .accessibilityIdentifier("chatInfo.leave")
      }
    }

    @ViewBuilder
    var detailsSection: some View {
      if canManageGroup {
        editableDetailsSection
      } else if !(title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        || !groupDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        readOnlyDetailsSection
      }
    }

    private var editableDetailsSection: some View {
      Section {
        TextField(
          text: Binding(
            get: { title ?? "" },
            set: {
              title = $0.isEmpty ? nil : $0
              didSaveDetails = false
            }
          )
        ) {
          Text("Group Name", comment: "Placeholder for an encrypted group's name")
        }
        TextField(
          text: Binding(
            get: { groupDescription },
            set: {
              groupDescription = $0
              didSaveDetails = false
            }
          ),
          axis: .vertical
        ) {
          Text("Description", comment: "Placeholder for an encrypted group's description")
        }
        .lineLimit(2...5)
        Button {
          saveDetails()
        } label: {
          HStack(spacing: Space.sm) {
            if isSavingDetails {
              ProgressView()
                .controlSize(.small)
              Text("Saving…", comment: "Progress label while saving group name and description")
            } else if didSaveDetails {
              Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(theme.semantic(.success))
              Text("Saved", comment: "Confirmation label after saving group name and description")
                .foregroundStyle(theme.semantic(.success))
            } else {
              Text("Save Name and Description", comment: "Saves an encrypted group's name and description")
            }
          }
        }
        .disabled(isSavingDetails)
        .accessibilityIdentifier("chatInfo.saveDetails")
      } header: {
        Text("Group Details", comment: "Section header for an encrypted group's name and description")
      }
    }

    private var readOnlyDetailsSection: some View {
      Section {
        if let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedTitle.isEmpty {
          LabeledContent("Group Name", value: trimmedTitle)
        }
        let trimmedDescription = groupDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDescription.isEmpty {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text("Description")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
            Text(verbatim: trimmedDescription)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
          }
        }
      } header: {
        Text("Group Details", comment: "Section header for read-only encrypted group details")
      } footer: {
        Text("Only group admins can edit the group name and description.")
      }
    }

    private func saveDetails() {
      guard !isSavingDetails else { return }
      isSavingDetails = true
      didSaveDetails = false
      savedFeedbackTask?.cancel()
      Task { @MainActor in
        let succeeded = await onSaveDetails()
        isSavingDetails = false
        if succeeded {
          didSaveDetails = true
          savedFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            didSaveDetails = false
          }
        }
      }
    }

    var technicalSection: some View {
      Section {
        DisclosureGroup {
          technicalValue(
            Text("Conversation ID", comment: "Label for an encrypted chat's identifier"),
            conversationID
          )
          if let spaceURI {
            technicalValue(
              Text(
                "Storage Location",
                comment: "Label for an encrypted chat's Space URI in technical details"
              ),
              spaceURI
            )
          }
          ForEach(members) { member in
            technicalValue(Text(verbatim: Self.name(of: member)), member.id)
          }
        } label: {
          Text("Technical Details", comment: "Disclosure holding identifiers of an encrypted chat")
        }
        .accessibilityIdentifier("chatInfo.technicalDetails")
      }
    }

    private func technicalValue(_ label: Text, _ value: String) -> some View {
      VStack(alignment: .leading, spacing: Space.xs) {
        label
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
        Text(verbatim: value)
          .appFont(AppTextRole.caption.monospaced())
          .foregroundStyle(theme.text(.primary))
          .textSelection(.enabled)
      }
      .accessibilityElement(children: .combine)
    }
  }
#endif
