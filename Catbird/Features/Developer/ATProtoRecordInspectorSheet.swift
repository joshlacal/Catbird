//
//  ATProtoRecordInspectorSheet.swift
//  Catbird
//
//  100% native in-app ATProto Record & DID Document Inspector powered by Petrel.
//  Zero outbound links to third-party web inspectors: every `at://`, `did:*`, and
//  `strongRef` traverses natively inside this sheet's own `NavigationStack`.
//

import OSLog
import Petrel
import SwiftUI

// MARK: - View Mode

private enum ATProtoInspectorDisplayMode: String, CaseIterable, Hashable {
  case tree
  case json

  var title: LocalizedStringKey {
    switch self {
    case .tree: "Tree"
    case .json: "JSON"
    }
  }
}

// MARK: - Root Sheet

struct ATProtoRecordInspectorSheet: View {
  let initialTarget: ATProtoInspectorTarget

  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.dismiss) private var dismiss

  @State private var inspectorPath: [ATProtoInspectorTarget] = []

  init(target: ATProtoInspectorTarget) {
    self.initialTarget = target
  }

  var body: some View {
    NavigationStack(path: $inspectorPath) {
      ATProtoInspectorDestinationView(
        target: initialTarget,
        isRoot: true,
        onDismissSheet: { dismiss() },
        onPushTarget: { inspectorPath.append($0) },
        onOpenInCatbird: openInCatbird
      )
      .navigationDestination(for: ATProtoInspectorTarget.self) { target in
        ATProtoInspectorDestinationView(
          target: target,
          isRoot: false,
          onDismissSheet: { dismiss() },
          onPushTarget: { inspectorPath.append($0) },
          onOpenInCatbird: openInCatbird
        )
      }
    }
    .catbirdSheetChrome(detents: [.large])
    .modifier(InspectorSheetFrameModifier())
  }

  private func openInCatbird(_ destination: NavigationDestination) {
    dismiss()
    sceneContext?.navigationManager.navigate(to: destination)
  }
}

// MARK: - Destination Page

private struct ATProtoInspectorDestinationView: View {
  let target: ATProtoInspectorTarget
  let isRoot: Bool
  let onDismissSheet: () -> Void
  let onPushTarget: (ATProtoInspectorTarget) -> Void
  let onOpenInCatbird: (NavigationDestination) -> Void

  static let logger = Logger(subsystem: "blue.catbird", category: "ATProtoRecordInspectorSheet")

  @Environment(AppState.self) var appState
  @Environment(\.catbirdTheme) var theme

  @State var displayMode: ATProtoInspectorDisplayMode = .tree
  @State var filterQuery = ""
  @State var expandedIDs: Set<String> = []
  @State var loadState: LoadState = .loading
  @State var loadAttempt = 0
  @State var copiedFieldID: String?
  @State var revisionHistoryRequest: PostRevisionHistoryRequest?

  enum LoadState {
    case loading
    case record(ATProtoInspectedRecord)
    case didDocument(ATProtoInspectedDIDDocument)
    case failed(String)
  }

  var currentPrettyJSON: String? {
    switch loadState {
    case .record(let inspected): return inspected.prettyJSON
    case .didDocument(let inspected): return inspected.prettyJSON
    default: return nil
    }
  }

  var body: some View {
    Group {
      switch loadState {
      case .loading:
        loadingView
      case .failed(let message):
        ErrorStateView(
          message: message,
          title: String(
            localized: "Couldn’t Load ATProto Data",
            comment: "Error title when the native ATProto record inspector fails to fetch data."
          ),
          style: .overlay,
          retryAction: { loadAttempt += 1 }
        )
      case .record(let inspected):
        recordContentView(inspected)
      case .didDocument(let inspected):
        didDocumentContentView(inspected)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.surface(.canvas))
    .navigationTitle(target.displayTitle)
    .modifier(InspectorInlineTitleModifier())
    .toolbar { toolbarContent }
    .sheet(item: $revisionHistoryRequest) { request in
      PostRevisionHistory(uri: request.uri)
    }
    .task(id: "\(target.id)#\(loadAttempt)") {
      await loadTarget()
    }
  }

  @ToolbarContentBuilder
  private var toolbarContent: some ToolbarContent {
    if isRoot {
      ToolbarItem(placement: .cancellationAction) {
        Button {
          PlatformHaptics.selection()
          onDismissSheet()
        } label: {
          Image(systemName: "xmark")
            .appFont(AppTextRole.body.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .catbirdGlass(.regular, in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close Inspector")
        .accessibilityIdentifier("recordInspector.close")
      }
    }

    ToolbarItem(placement: .principal) {
      CatbirdBarPicker("Inspector View", selection: $displayMode) {
        ForEach(ATProtoInspectorDisplayMode.allCases, id: \.self) { mode in
          Text(mode.title).tag(mode)
        }
      }
    }

    if let json = currentPrettyJSON {
      ToolbarItem(placement: .primaryAction) {
        Button {
          copyValue(
            json,
            fieldID: "toolbar.json",
            label: String(localized: "JSON", comment: "Short label for copied raw JSON.")
          )
        } label: {
          Image(systemName: copiedFieldID == "toolbar.json" ? "checkmark" : "doc.on.doc")
            .appFont(AppTextRole.body.weight(.semibold))
            .foregroundStyle(copiedFieldID == "toolbar.json" ? theme.semantic(.success) : theme.text(.primary))
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .catbirdGlass(.regular, in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copy JSON")
        .accessibilityIdentifier("recordInspector.copyJSON")
      }
    }
  }

  private var loadingView: some View {
    VStack(spacing: Space.md) {
      ProgressView()
      Text("Resolving via Petrel…")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.surface(.canvas))
  }
}

// MARK: - Content & Loading Extension

extension ATProtoInspectorDestinationView {
  func recordContentView(_ inspected: ATProtoInspectedRecord) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.lg) {
        if inspected.hasCIDMismatch,
          let pinnedCID = inspected.pinnedCID,
          let liveCID = inspected.liveCID
        {
          ATProtoCIDMismatchBanner(
            pinnedCID: pinnedCID,
            liveCID: liveCID,
            uri: inspected.resolvedURI,
            isFeedPost: inspected.collection == AppBskyFeedPost.typeIdentifier,
            copiedFieldID: copiedFieldID,
            onCopy: copyValue,
            onOpenRevisionHistory: { revisionHistoryRequest = PostRevisionHistoryRequest(uri: $0) }
          )
        }

        ATProtoRecordEnvelopeCard(
          inspected: inspected,
          copiedFieldID: copiedFieldID,
          onCopy: copyValue,
          onInspectDID: { onPushTarget(.didDocument(did: $0)) }
        )

        if !inspected.extensionFieldKeys.isEmpty || inspected.viaClient != nil {
          ATProtoExtensionSummaryNotice(
            viaClient: inspected.viaClient,
            extensionKeys: inspected.extensionFieldKeys
          )
        }

        payloadSection(allNodes: inspected.treeNodes, prettyJSON: inspected.prettyJSON)

        if let nativeRoute = nativeDestination(for: inspected.resolvedURI) {
          Button {
            PlatformHaptics.selection()
            onOpenInCatbird(nativeRoute)
          } label: {
            Label("Open in Catbird", systemImage: "arrow.up.right.square")
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.catbird(.tonal, size: .md))
        }
      }
      .padding(Space.screenMargin)
    }
    .background(theme.surface(.canvas))
  }

  func didDocumentContentView(_ inspected: ATProtoInspectedDIDDocument) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.lg) {
        ATProtoDIDIdentityCard(inspected: inspected, copiedFieldID: copiedFieldID, onCopy: copyValue)
        payloadSection(allNodes: inspected.treeNodes, prettyJSON: inspected.prettyJSON)
        Button {
          PlatformHaptics.selection()
          onOpenInCatbird(.profile(inspected.did))
        } label: {
          Label("Open Profile in Catbird", systemImage: "person.crop.circle").frame(maxWidth: .infinity)
        }
        .buttonStyle(.catbird(.tonal, size: .md))
      }
      .padding(Space.screenMargin)
    }
    .background(theme.surface(.canvas))
  }

  @ViewBuilder
  func payloadSection(allNodes: [ATProtoRecordTreeNode], prettyJSON: String) -> some View {
    let filteredNodes = ATProtoRecordTreeBuilder.filter(allNodes, query: filterQuery)
    ATProtoInspectorControlsSection(
      filterQuery: $filterQuery,
      showsTreeControls: displayMode == .tree,
      copiedFieldID: copiedFieldID,
      onExpandAll: {
        PlatformHaptics.selection()
        expandedIDs = ATProtoInspectorTreeExpansion.allExpandableIDs(in: allNodes)
      },
      onCollapseAll: {
        PlatformHaptics.selection()
        expandedIDs.removeAll()
      },
      onCopyJSON: {
        copyValue(prettyJSON, fieldID: "controls.json", label: String(localized: "JSON"))
      }
    )

    if displayMode == .tree {
      ATProtoRecordTreeView(
        nodes: filteredNodes,
        expandedIDs: $expandedIDs,
        onNavigate: onPushTarget,
        onCopyValue: { value, label in copyValue(value, fieldID: "tree.\(label)", label: label) }
      )
    } else {
      ATProtoPrettyJSONView(
        jsonString: prettyJSON,
        filterQuery: filterQuery,
        onCopyJSON: { copyValue(prettyJSON, fieldID: "inline.json", label: String(localized: "JSON")) }
      )
    }
  }

  func copyValue(_ value: String, fieldID: String, label: String) {
    ATProtoDeveloperClipboard.copy(value, label: label, toastManager: appState.toastManager)
    copiedFieldID = fieldID
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.5))
      if copiedFieldID == fieldID { copiedFieldID = nil }
    }
  }

  func loadTarget() async {
    loadState = .loading
    let service = ATProtoRecordInspectorService.shared
    let client = appState.atProtoClient
    do {
      switch target {
      case .record(let uri, let pinnedCID, let liveCID):
        let inspected = try await service.fetchRecord(
          uri: uri,
          pinnedCID: pinnedCID,
          fallbackLiveCID: liveCID,
          authenticatedClient: client
        )
        guard !Task.isCancelled else { return }
        expandedIDs = ATProtoInspectorTreeExpansion.defaultExpandedIDs(in: inspected.treeNodes)
        loadState = .record(inspected)

      case .didDocument(let identifier), .handle(let identifier):
        let inspected = try await service.fetchDIDDocument(identifier: identifier, authenticatedClient: client)
        guard !Task.isCancelled else { return }
        expandedIDs = ATProtoInspectorTreeExpansion.defaultExpandedIDs(in: inspected.treeNodes)
        loadState = .didDocument(inspected)
      }
    } catch is CancellationError {
      return
    } catch {
      guard !Task.isCancelled else { return }
      Self.logger.error("Inspector load failed: \(error.localizedDescription)")
      loadState = .failed(userFacingFailureMessage(for: error))
    }
  }

  private func userFacingFailureMessage(for error: Error) -> String {
    if let inspectorError = error as? ATProtoRecordInspectorError, let description = inspectorError.errorDescription {
      return description
    }
    return UserFacingError.message(for: error, action: "inspect this ATProto record")
      ?? LoadFailureCopy.suggestion(for: .other)
  }

  private func nativeDestination(for uri: ATProtocolURI) -> NavigationDestination? {
    if case .navigation(let destination) = ATProtoURIResolver.route(for: .atURI(uri)) { return destination }
    return nil
  }
}
