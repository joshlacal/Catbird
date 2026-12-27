#if DEBUG && os(iOS) && targetEnvironment(simulator)
  import SwiftUI

  /// Hosts the shipping banner above a local navigation stack. No authenticated
  /// shell, account adoption, shared outbox, or draft editor runs in this fixture.
  @MainActor
  struct OutboxUIFixture: View {
    nonisolated static var isRequested: Bool {
      ProcessInfo.processInfo.arguments.contains("--outbox-ui-fixture")
    }

    private struct Session {
      let queued: AppState
      let empty: AppState
      let outbox: ComposerOutbox
    }

    @State private var session: Session?
    @State private var failed = false
    @State private var showAccounts = false
    @State private var showEmptyAccount = false
    @State private var showReview = false

    var body: some View {
      Group {
        if let session {
          let account = showEmptyAccount ? session.empty : session.queued
          NavigationStack {
            Text(verbatim: "Local outbox preview")
              .appFont(AppTextRole.body)
              .navigationTitle(Text(verbatim: "Home"))
              .navigationBarTitleDisplayMode(.inline)
              .navigationDestination(isPresented: $showAccounts) { accountPicker }
              .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                  Button {
                    showAccounts = true
                  } label: {
                    Text(verbatim: "Accounts").catbirdMinHitTarget()
                  }
                  .accessibilityIdentifier("outbox.fixture.navigate")
                }
              }
          }
          .modifier(ComposerOutboxBannerModifier(outbox: session.outbox) { showReview = true })
          .environment(account)
          .sheet(isPresented: $showReview) {
            NavigationStack {
              List(session.outbox.items(for: account.userDID)) { item in
                Text(verbatim: item.previewText).appFont(AppTextRole.body)
              }
              .navigationTitle(Text(verbatim: "Outbox"))
              .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                  Button {
                    showReview = false
                  } label: {
                    Text(verbatim: "Done").catbirdMinHitTarget()
                  }
                  .accessibilityIdentifier("outbox.fixture.close")
                }
              }
            }
          }
        } else if failed {
          Text(verbatim: "Could not prepare the local outbox").appFont(AppTextRole.body)
        } else {
          ProgressView().task { await prepare() }
        }
      }
    }

    private var accountPicker: some View {
      VStack(spacing: Space.md) {
        Text(verbatim: showEmptyAccount ? "Empty account" : "Queued account")
          .appFont(AppTextRole.headline)
        Button {
          showEmptyAccount.toggle()
        } label: {
          Text(verbatim: showEmptyAccount ? "Show queued account" : "Show empty account")
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
        .catbirdMinHitTarget()
        .accessibilityIdentifier("outbox.fixture.account")
      }
      .navigationTitle(Text(verbatim: "Accounts"))
    }

    private func prepare() async {
      do {
        let (queued, empty) = try await OfflineFixtureURLProtocol.withNetworkTestHook(strict: true) {
          let queued = await SceneRuntimeFixture.makeAccount(did: "did:plc:outboxfixtureaccountaaaa")
          let empty = await SceneRuntimeFixture.makeAccount(did: "did:plc:outboxfixtureaccountbbbb")
          return (queued, empty)
        }
        let url = FileManager.default.temporaryDirectory
          .appendingPathComponent("fixture-outbox-\(UUID().uuidString).json")
        let items = ["Checking the bird feeders", "Watching the heron"].enumerated().map { index, text in
          ComposerOutboxItem(
            accountDID: queued.userDID, draft: SceneRuntimeFixture.makeDraft(text),
            recordKeys: ["fixture-\(index)"], status: .paused, lastErrorMessage: "Check your connection."
          )
        }
        let store = ComposerOutboxStore(queueURL: url)
        guard await store.save(items, revision: 1) else {
          failed = true
          return
        }
        let outbox = ComposerOutbox(
          queueURL: url, isConnectedProvider: { false },
          publishHandler: { _, _ in throw URLError(.notConnectedToInternet) },
          feedbackHandler: {}
        )
        await outbox.ensureLoaded()
        // Leave only in-memory state after hydrating the real queue model.
        guard await store.save([], revision: 2),
          outbox.pausedItemCount(for: queued.userDID) == items.count,
          !outbox.hasPendingItems(for: empty.userDID)
        else {
          failed = true
          return
        }
        session = Session(queued: queued, empty: empty, outbox: outbox)
      } catch {
        failed = true
      }
    }
  }
#endif
