# Communities on iPhone

Communities helps readers find conversations across public Bluesky posts. People can arrive from Search or during setup and read examples before deciding whether to change anything. A local shortcut gives a reader a way back even when a group has no suitable feed or starter pack. The first release shares one reading page and keeps each account change under the reader’s control.

## Reader journeys

1. **Find a conversation.** Open Search and choose Communities, or use a matching group next to post results. A submitted catalog search goes to Catbird. The directory accepts short names, category browsing and empty queries. A pasted link or handle gets guidance. When the catalog returns no match, the reader can explicitly switch to a post search. A failed post search must leave available community matches reachable.
2. **Explore.** The [directory](../../Catbird/Features/Communities/CommunityDirectoryModel.swift) requests 24 results at a time. Follow the service cursor through overlap and empty pages. On an interrupted continuation, retain existing rows and retry that page. A repeated cursor must end the loop. Treat the viewer, service, catalog version and community number together as the destination. A reused title does not identify the same group.
3. **Read.** Open [one page](../../Catbird/Features/Communities/CommunityReadingView.swift) from setup, Search or a saved shortcut. Resolve examples and resources against the active account before display. Open the original post to participate. Suppress a deleted example, including a quote that embeds it. Recheck suggestions after an account, content policy or age signal change. When a resource fails to load, keep the other verified sections usable.
4. **Return.** Save a shortcut, leave, reopen it and remove it. A changed catalog must provide a path back to browsing without silently opening a substitute. Hide an example locally, undo it or reset the hidden list in Settings. A delayed undo must respect newer choices in other windows.
5. **Choose.** Setup can use public follows to suggest groups. Skipping or backing out must leave the account unchanged. Selecting a group during setup is distinct from saving a shortcut. Open the [review](../../Catbird/Features/Communities/CommunityReviewSession.swift) with nothing preselected. Choose individuals or feeds, inspect the proposed changes, edit or cancel, then use **Apply Changes**. Already satisfied choices stay intact.
6. **Recover.** Recheck the account, catalog, source and eligibility before submitting. If only part of the review succeeds, preserve confirmed items. Retry an eligible failure individually. A timeout can hide a successful follow, so check service state first. Opening a confirmed pin must stop if another window changes the review or unpins during refresh.

## What stays on the device

| Choice | Stored locally | How the reader changes it |
| --- | --- | --- |
| [Save a shortcut](../../Catbird/Features/Communities/CommunityShortcutStore.swift) | Account and catalog identity, directory metadata and timestamps. Excludes sample posts, recommendations and follow signals. | Remove the shortcut in the directory or on the page. A background refresh cannot recreate it. |
| [Hide an example](../../Catbird/Features/Communities/CommunityExampleHideStore.swift) | Up to 256 scoped fingerprints of post identifiers. This affects Communities examples on this device. | Undo the latest hide or confirm a reset in Settings. |
| [Review a change](../../Catbird/Features/Communities/CommunityReviewReceiptStore.swift) | Account-scoped review identifiers, targets and outcomes. Records expire after 24 hours and are pruned when read. | Return to the same source to review unresolved changes. No background replay. |

Signing out the active account or choosing full local erasure clears these stores and unfinished Welcome selections. Switching accounts, clearing rebuildable caches or removing an inactive account while keeping its local history retains these choices for that same account. Following a person is public. Pinning a feed updates account preferences. Removing a shortcut does neither. The [decision log](../DECISIONS.md#communities-on-iphone) records these boundaries.

## Release checks

- Run the [Mac checks](../../scripts/ci/local_checks.sh) on the proposed commit and wait for all applicable hosted checks. The change introduces account-scoped local records. No service schema change or backfill is required.
- Run the Communities unit and interface suites in the `NightlyFullAndUITests` plan on an isolated signed-out simulator. The fixture supplies synthetic data and records simulated actions. The [Search tests](../../CatbirdUITests/CommunitySearchIntegrationTests.swift) cover empty, failed and populated post results. The [native example test](../../CatbirdUITests/CommunityNativeExampleUITests.swift) opens a local image and waits for the thread to finish loading before navigating back. The [directory traversal](../../CatbirdUITests/CommunityDirectoryTraversalUITests.swift) reaches the hundredth result. The [feed controller tests](../../CatbirdTests/FeedCommunityPaginationTests.swift) exercise filtered, duplicate and failed pages while preserving position.
- Inspect Light, Dim and True Black, a large accessibility text size, narrow and wide layouts, retry and empty states. Check spoken labels, focus order, contrast and motion with the corresponding accessibility settings before distribution. A fixture run cannot establish production account writes or physical-device performance.
- Stop rollout on a cross-account display, a change made without confirmation or a stale suggestion reaching a reader. Revert the affected route and use the existing feed library and profile controls while investigating. Preserve the account purge paths. Reverting a screen cannot reverse an already confirmed follow or pin.

## Further work

The current filters exclude your own posts from examples. A control to explain or remove your own post from a group needs a separate path for authors. Keep Global and Communities as distinct trend sources. A trend scoped to one group needs a verified source, a bounded lifetime and a continuation tied to the same publication. A regularly refreshed community timeline also needs deletion handling across pages. Until those contracts are available, use checked examples and existing feeds. Evaluate catch-up, related conversations and optional tuning separately on both sparse and active groups.
