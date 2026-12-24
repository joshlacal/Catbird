# Share sheet

Tapping share on a post opens one sheet that lists chats first and sends in place, so the feed stays where it was. It replaces the share menu, the Bluesky and encrypted chat pickers and the per-app links described in [sharing](sharing.md) and [scene sharing](scene-sharing.md).

## Where things live

- `PostShareMenu` in `ActionButtonsView.swift` and `FeedActionBar.swift`: a tap opens the sheet; touch and hold offers Copy Link, Share as Image and More. A signed-out tap opens the system sheet.
- `PostShareSheet.swift` and `PostShareSheetParts.swift`: the interface, with no live services. `PostShareUIFixture` runs it with fixed chats.
- `LivePostShareSheet.swift`: connects the sheet to the account and window it was opened from.
- `PostShareDirectory`: Bluesky and encrypted chats in one list, newest first.
- `PostShareModel`: the picked chat, the message and the send. The model owns the send, so closing the sheet doesn't stop it.
- `PostSharePolicy`: which posts have a public link and which chats can receive one.

## Rules to keep

- Opening the sheet never opens an encrypted session. It lists encrypted chats from a session that is already open. Otherwise one "Encrypted chats" tile opens the session when it is tapped.
- Every step checks that the window and account that opened the sheet are still current before it looks up, creates or sends anything.
- A Bluesky chat with someone new is looked up or created on Send, never on selection.
- Retrying an encrypted send with the same message reuses its message ID, so a send that did arrive isn't repeated. Editing the message makes a new ID.
- Locked, blocked and unanswered chats stay out of the grid. Search shows locked and blocked Bluesky chats, disabled, with the reason.

## Checking it

`--social-actions-ui-fixture` opens a page with a share button and no network. Add `--share-no-chats` or `--share-encrypted-closed` for those states; a message containing "fail" fails to send. `ShareSheetUITests` covers these paths.

The time from tap to first list is logged in the `PostShareSheet` category.
