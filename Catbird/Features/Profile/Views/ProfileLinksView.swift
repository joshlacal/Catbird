import Petrel
import SwiftUI

struct ProfileLinksView: View {
  let profile: AppBskyActorDefs.ProfileViewDetailed
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.moderationPolicy) private var policy
  @Environment(\.catbirdTheme) private var theme
  @State private var expanded = false
  @State private var checking: ProfileLinkPolicy.Visible?
  @State private var reporting: ProfileLinkPolicy.Visible?
  @State private var confirmation: ProfileLinkPolicy.Visible?
  @State private var safety: ProfileLinkPolicy.Safety = .none

  private var links: [ProfileLinkPolicy.Visible] {
    guard appState.ageAccess.allows(.generalContent) else { return [] }
    let effective = policy.restrictingMatureContent(appState.ageAccess.restrictsMatureContent)
    let moderation = effective.decide(profile: profile).ui(.profileView)
    guard !moderation.blur, !moderation.filter else { return [] }
    return ProfileLinkPolicy.visible(profile.links ?? [], owner: profile.did.didString(), policy: effective)
  }

  var body: some View {
    let visible = links
    if !visible.isEmpty {
      VStack(alignment: .leading, spacing: Space.xs) {
        ForEach(visible.prefix(expanded ? visible.count : 2)) { link in
          linkButton(link)
        }
        if visible.count > 2 {
          Button {
            expanded.toggle()
          } label: {
            if expanded {
              Label("Show fewer links", systemImage: "chevron.up")
            } else {
              Label("Show \(visible.count - 2) more links", systemImage: "chevron.down")
            }
          }
          .buttonStyle(.catbird(.quiet))
        }
      }
      .task(id: checking?.url) {
        guard let link = checking else { return }
        let result = await ProfileLinkPolicy.check(link.url)
        guard !Task.isCancelled else { return }
        checking = nil
        guard contains(link) else { return }
        safety = result
        confirmation = link
      }
      .alert(
        alertTitle,
        isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
        presenting: confirmation
      ) { link in
        if safety != .block {
          Button("Open Link") { open(link) }
          Button("Copy Link") { PlatformApplication.copyToClipboard(link.url) }
        }
        Button("Cancel", role: .cancel) {}
      } message: { link in
        Text(verbatim: link.url.absoluteString)
      }
      .sheet(item: $reporting) { link in
        if let client = appState.atProtoClient {
          let service = ReportingService(client: client)
          ReportFormView(
            reportingService: service,
            subject: service.createRecordSubject(uri: link.record.uri, cid: link.record.cid),
            contentDescription: link.url.absoluteString
          )
        }
      }
    }
  }

  private var alertTitle: LocalizedStringKey {
    switch safety {
    case .block: "Bluesky blocked this link"
    case .warn: "This link may be unsafe"
    case .none, .trusted: "Open this link?"
    }
  }

  private func contains(_ link: ProfileLinkPolicy.Visible) -> Bool {
    links.contains { $0.id == link.id && $0.record.cid == link.record.cid && $0.url == link.url }
  }

  private func open(_ link: ProfileLinkPolicy.Visible) {
    guard safety != .block, contains(link) else { return }
    switch sceneContext.urlHandler.outcome(for: link.url) {
    case .openInSystem: PlatformApplication.open(link.url)
    case .handled, .discarded: break
    }
  }

  private func linkButton(_ link: ProfileLinkPolicy.Visible) -> some View {
    let title = link.record.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return Button {
      checking = link
    } label: {
      HStack(spacing: Space.sm) {
        if checking?.id == link.id {
          ProgressView().controlSize(.small)
        } else if ProfileLinkPolicy.isSupportPage(link.url) {
          Image(systemName: "heart.fill")
            .accessibilityLabel("Creator support")
        } else {
          Image(systemName: "link")
        }
        if !title.isEmpty {
          Text(verbatim: String(title.prefix(ProfileLinkPolicy.maxTitle)))
            .lineLimit(1)
        }
        Text(verbatim: link.url.host ?? link.url.absoluteString)
          .foregroundStyle(title.isEmpty ? theme.accentText : theme.text(.secondary))
          .lineLimit(1)
          .truncationMode(.middle)
          .layoutPriority(1)
      }
      .appFont(AppTextRole.subheadline)
    }
    .buttonStyle(.catbird(.tonal))
    .contextMenu {
      if appState.userDID != profile.did.didString(), appState.atProtoClient != nil {
        Button(role: .destructive) {
          reporting = link
        } label: {
          Label("Report Link", systemImage: "exclamationmark.bubble")
        }
      }
      Button {
        PlatformApplication.copyToClipboard(link.url)
      } label: {
        Label("Copy Link", systemImage: "doc.on.doc")
      }
    }
  }
}

struct ProfileLinksEditor: View {
  let viewModel: ProfileViewModel
  @Binding var changes: ProfileLinkChanges?
  @Environment(\.catbirdTheme) private var theme
  @State private var failed = false
  @State private var attempt = 0

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text("Profile links")
        .appFont(AppTextRole.subheadline.weight(.medium))
        .foregroundStyle(theme.text(.secondary))

      if let links = Binding($changes) {
        ForEach(links.items) { $item in
          row($item, links: links)
        }
        if links.wrappedValue.items.count < ProfileLinkPolicy.maxLinks {
          Button {
            links.wrappedValue.items.append(ProfileLinkDraft())
          } label: {
            Label("Add Link", systemImage: "plus")
          }
          .buttonStyle(.catbird(.tonal))
        }
        if links.wrappedValue.hasChanges && !links.wrappedValue.isValid {
          Text("Use unique, direct HTTPS links with titles of up to 30 characters.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.semantic(.danger))
        }
      } else if failed {
        Text("Couldn’t load your links. You can still edit the rest of your profile.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
        Button("Try Again") { attempt += 1 }
          .buttonStyle(.catbird(.tonal))
      } else {
        ProgressView("Loading links…")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .task(id: attempt) {
      guard changes == nil else { return }
      failed = false
      do {
        let value = try await viewModel.loadProfileLinks()
        if !Task.isCancelled { changes = value }
      } catch {
        if !Task.isCancelled { failed = true }
      }
    }
  }

  private func row(_ item: Binding<ProfileLinkDraft>, links: Binding<ProfileLinkChanges>) -> some View {
    let id = item.wrappedValue.id
    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        ProfileAddressField(text: item.url, label: String(localized: "Link address"))
        CatbirdIconButton(systemImage: "trash", label: "Remove link") {
          links.wrappedValue.items.removeAll { $0.id == id }
        }
      }
      HStack(spacing: Space.sm) {
        CatbirdTextField(text: item.title, prompt: String(localized: "Title (optional)"))
        if links.wrappedValue.items.count > 1 {
          CatbirdIconButton(systemImage: "arrow.up", label: "Move link up") {
            move(id, offset: -1)
          }
          .disabled(links.wrappedValue.items.first?.id == id)
          CatbirdIconButton(systemImage: "arrow.down", label: "Move link down") {
            move(id, offset: 1)
          }
          .disabled(links.wrappedValue.items.last?.id == id)
        }
      }
    }
    .padding(.bottom, Space.sm)
  }

  private func move(_ id: UUID, offset: Int) {
    guard var updated = changes,
      let index = updated.items.firstIndex(where: { $0.id == id }),
      updated.items.indices.contains(index + offset)
    else { return }
    updated.items.swapAt(index, index + offset)
    changes = updated
  }
}

/// A web address on the profile being edited.
struct ProfileAddressField: View {
  @Binding var text: String
  /// VoiceOver's name for the field.
  let label: String
  var validationError: String?

  var body: some View {
    #if os(iOS)
      CatbirdTextField(
        text: $text, prompt: "https://example.com", label: label, validationError: validationError,
        autocorrectionDisabled: true, keyboardType: .URL, autocapitalization: .never
      )
    #else
      CatbirdTextField(
        text: $text, prompt: "https://example.com", label: label, validationError: validationError,
        autocorrectionDisabled: true
      )
    #endif
  }
}
