# Profile the Mac timeline

The Mac shell can render a long timeline from the bundled sample posts without a signed-in account. It uses the app's split view, feed model, row views, menus, and scrolling surface. The sample and its launch arguments exist only in a Debug build.

## Run a sample

Use the sibling packages in the [build guide](../../README.md#build-the-apple-app). From the Catbird checkout, after reserving a workspace, build the Mac scheme. Use a private Derived Data directory. This example keeps the Debug fixture and turns on Swift optimization for timing comparisons.

```sh
export CATBIRD_MLS_LOCAL_INTEGRATION=1
run=$(mktemp -d "${TMPDIR%/}/catbird-feed.XXXXXX")
mkdir -p "$run/home"
ctl run --slot xcode -- xcodebuild build -project Catbird.xcodeproj \
  -scheme Catbird -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$run/dd" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=incremental ENABLE_PREVIEWS=NO
app="$run/dd/Build/Products/Debug/Catbird.app"
```

Open one new window for each run. Keep the same window size, display, and refresh rate. Keep it visible throughout the run. Quit the sample instance before starting the next one.

```sh
open -n --stdout "$run/scroll.log" --stderr "$run/scroll.stderr" \
  --env HOME="$run/home" --env CFFIXED_USER_HOME="$run/home" --env NSUnbufferedIO=YES \
  "$app" --args -ApplePersistenceIgnoreState YES -NSQuitAlwaysKeepsWindows NO \
  --macos-shell-qa --feed-perf-count=400 --feed-perf-autoscroll
```

The sample waits two seconds for the window to settle. If the timeline is still being laid out or the window is fully obscured, it checks again every 100 milliseconds for up to eight more seconds. The result includes the number of extra checks in `layout_retries`. The scroll timer starts on the first display callback. Closing or completely covering the window during the scroll invalidates the run.

After the scroll finishes, read the two lines with `grep '^MAC_FEED_' "$run/scroll.log"`. The first gives the number of posts left after normal filtering. The second is a JSON summary of a four-second downward pass over 9,600 points and a four-second return. A `MAC_FEED_FAILED` line, a short trip, or a missing result makes that run invalid.

- Use 1 to 5,000 input posts. Each repetition has a unique post URI. A small count can leave the document too short to scroll. Autoscroll defaults to 400 posts.
- The seeded timeline pauses automatic refresh so the normal one-minute check cannot replace it with the short catalog page. An explicit Refresh still requests the catalog page. Start a new process to restore the long sample.
- Omit `--feed-perf-autoscroll` to scroll manually. Try opening Search and returning to the timeline, then resizing the window. Use `--macos-shell-tab=notifications` by itself with `--macos-shell-qa` for a like and a follow.
- `median_ms`, `p95_ms`, `worst_ms`, and `over_25_ms` describe main-loop display-link callbacks. They cannot establish presented frame rates. Check `elapsed_s`, `samples`, `max_offset`, `end_offset`, and the viewport dimensions before comparing runs.
- For a baseline, copy `MacOSShellQASurface.swift` and `MacOSFeedFixture.swift` from `Catbird/Core/UI/Catalog/`. Also include the Debug-only check for `MacOSFeedFixture.fixedTimeline` in `FeedStateStore.swift`. Leave the original row caching and pagination intact. Match build flags and packages. Alternate which build goes first, collect multiple pairs, and report the medians. Run Time Profiler and Animation Hitches separately from timing trials.
- This fixture excludes account startup, production network traffic, live paging, and remote media performance. Verify those separately on an authorized test account.

## Check memory when changing destinations

Launch a fresh sample with 400 posts and omit `--feed-perf-autoscroll`. In Activity Monitor, identify that sample by its executable path in the private build directory. Set `sample_pid` to its numeric process ID. Run these checks at the top of Timeline, after one trip to Search and back, then after four and eight trips.

```sh
heap --noContent "$sample_pid" | awk '$4 == "PostContextMenuViewModel" && $6 == "Catbird" { print $1, $4 }'
leaks --noContent --nostacks --groupByType "$sample_pid"
```

Allow the app to settle after each return. The number of menu models depends on visible rows and prefetching. It should stabilize at the same scroll position. Watch for a cycle from a menu callback back to the view that owns the menu. Repeat after opening a thread and using Back. Keep these heap inspections separate from scroll timing runs.

## Check the window

1. At both 900 and 1,200 points wide, open a post partway down Timeline. The thread and reply field should be centered beside the sidebar. Back should preserve the original post and its position.
2. Switch to Search, then return to Timeline. The first visible post should return at the top. Scroll to the start, visit Bookmarks and return. The timeline should stay at the start.
3. In Accessibility Inspector, check that the post menu, reply, repost, like and share controls each occupy at least 44 by 44 points. Open the menus without selecting an action.
4. Open Quick Filters from the account menu. Verify Done closes it and the window stays on Timeline. Check Search and Notifications again at the minimum width and a large text size.

## Check a mirrored window

To exercise right-to-left layout and Arabic localization together, quit the previous sample and open the same Debug build with these arguments.

```sh
open -n --env HOME="$run/home" --env CFFIXED_USER_HOME="$run/home" \
  "$app" --args -ApplePersistenceIgnoreState YES -NSQuitAlwaysKeepsWindows NO \
  --macos-shell-qa --catbird-profile=resizability-wide-rtl \
  -AppleLanguages '(ar)' -AppleLocale ar --macos-shell-tab=search
```

Resize the window to 900 points wide and then to 1,350. Drag the sidebar to its narrowest width. Refresh, New Post, the account menu, Search options and the magnifying glass should each be visible. Open Search options and dismiss it. Activate the magnifying glass and verify the search field receives focus. Switch to Timeline and Notifications and check that the account menu appears once on each screen.

Hide the sidebar and check that Search options and the search field still fit inside the window. Open both controls, then show the sidebar again. Toolbar items can remain in the accessibility tree even when they are outside the visible window, so check their frames against the window bounds. Repeat the sidebar toggle partway down Timeline. The same post should stay at the same height. Repeat both checks with an English window.

Test both Mac title bar directions. On an English Mac the command above keeps the window buttons on the left while the page reads right to left. Repeat with `-AppleTextDirection YES -NSForceRightToLeftWritingDirection YES` immediately after `--args` to put the buttons and sidebar on the right for this process. Confirm the sidebar follows the window buttons, the page and sidebar labels retain their reading direction, and Search works after reopening the window with its sidebar hidden. Leave system preferences unchanged.
