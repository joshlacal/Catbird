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
- Retrying an encrypted send with the same message repeats the first try exactly, ID and encoded body, so a send that did arrive isn't repeated. The chat library refuses an ID it has seen with a different body, and encoding the post again would change its like and reply counts. That holds even from a new sheet, for ten minutes. Editing the message makes a new ID. A retry catches the chat up first.
- Locked, blocked and unanswered chats, and encrypted chats this account was removed from, stay out of the grid. Search shows most of them, disabled, with the reason.
- Never send into a chat request the other person made: that would accept it. The person has to answer it in Chats first.
- If encrypted requests can't be read, list no encrypted chats. Any of them could be a pending one.
- "Couldn't load" and "no chats" are different states, and the sheet says which.
- A post in a private space has no public link (`PostSharePolicy.publicLink`), and sending one to a chat is refused.

## Checking it

`--social-actions-ui-fixture` opens a page with a share button and no network. Add `--share-no-chats`, `--share-encrypted-closed` or `--share-chats-failed` for those states; a message containing "fail" fails to send. `ShareSheetUITests` covers these paths.

The time from tap to first list is logged in the `PostShareSheet` category.
