import CatbirdMLSCore
import SwiftUI

/// Who can post in a channel and which category lists it, in the edit sheet.
struct WorkspaceChannelEditPolicySection: View {
  let categories: [CategoryRecordDto]
  @Binding var postPolicy: ChannelPostPolicy
  @Binding var categoryRkey: String

  var body: some View {
    Section {
      Picker(selection: $postPolicy) {
        Text("Everyone", comment: "Posting rule: every member can post.")
          .tag(ChannelPostPolicy.allMembers)
        Text("Moderators & Admins", comment: "Posting rule: only moderators and admins can post.")
          .tag(ChannelPostPolicy.moderatorsAndAdmins)
        Text("Admins only", comment: "Posting rule: only admins can post.")
          .tag(ChannelPostPolicy.adminsOnly)
      } label: {
        Text("Who can post", comment: "Picker choosing who can post in a channel.")
      }
      .accessibilityIdentifier("workspaces.channelEdit.postPolicy")

      if !categories.isEmpty {
        Picker(selection: $categoryRkey) {
          Text("No category", comment: "Choice leaving a channel out of every category.").tag("")
          ForEach(categories, id: \.rkey) { category in
            Text(verbatim: category.name).tag(category.rkey)
          }
        } label: {
          Text("Category", comment: "Picker choosing a channel's category.")
        }
        .accessibilityIdentifier("workspaces.channelEdit.category")
      }
    }
  }
}
