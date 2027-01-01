# Video on Screen Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

> **Status:** waiting for the owner. Do not start until the owner says so.

**Goal:** On a feed, the Browser tab offers the video in front of the user instead of every video the page loaded.

**Architecture:** A small script lists the players on screen about once a second. `PageVideos` (plain Dart) chooses one and looks for its address among the detected videos; when it cannot, the full list is shown as today. The sniffer asks for the size of a URL named like a video only once that video is opened or shown.

**Tech Stack:** Flutter 3.47.7, Dart `^3.13.5`, `flutter_inappwebview`. No new packages.

**Spec:** the owner's request, repeated under "Requirements".

## Cause (confirmed in the code)

- `browser_tab.dart` reports every URL from interception, resources, the fetch/XHR hook and a DOM scan every 5 seconds.
- `PageVideos` empties its list only in `onPageStarted` and `beginLink`. Scrolling a feed calls neither.
- `videoScanJs` does not say which video is on screen.
- Nothing downloads by itself; the sniffer only sends HEAD requests.

## Requirements

1. The button and the sheet offer the video on screen: the playing `<video>` with the largest visible area; if none plays, the largest that is at least half visible.
2. The choice follows scrolling within about 1 second and is checked again on a tap. The check is light and is not the full DOM scan.
3. Between two videos the last one stays. A new page clears it.
4. The sheet has a small `All videos on this page` option with today's full list.
5. Never guess: a `blob:` source or a player in another frame brings the full list.
6. A pasted or shared direct link works as now, including on `Videos`.
7. A URL with a video extension gets a HEAD request only when it is on screen or its list is opened. Extensionless URLs are still probed at once.

## Global Constraints

- No changes to Kotlin, the manifest, `pubspec.yaml`, `InAppWebViewSettings` or CI.
- No change to `IVideoDetector`. Lazy probes use its existing `handleUrl(url, source: 'shown')`. If that proves not to be enough, stop and ask the owner.
- The stale-page, web-page-link and cookie rules in `AGENTS.md` stay.
- Out of scope: sign-in, pop-up windows, the "Open app" button.
- Scripts are ES5, because old WebViews reject newer syntax and the error would be silent.
- The owner's computer only writes code. "Run" below means: push, then read the `Android` run on GitHub Actions.
- No pull request and no merge until the owner asks.

## Existing draft

`feature/on-screen-video` (`68990ce`) holds a first version, written before this plan and not reviewed. Its quick check had 789 passes and 2 failures. Both failures are the cookie tests in `test/download_services_test.dart`, which expect a probe on the first report; Task 1 covers them. Take its code task by task where it matches this plan: `git show origin/feature/on-screen-video:<file>`. Do not change or delete that branch.

## Review Focus

1. The player's address is detected after the player was seen: it is offered then, without another scroll. (Task 2)
2. The player's address ends in `#t=5`, but the request did not: it is still found. (Task 2)
3. The page is busy and does not answer on a tap: the sheet still opens after 400 ms. (Task 4)
4. An answer from the previous page arrives after the new page started: it is ignored. (Task 3)
5. The size arrives while the sheet is open: it appears without reopening, and no video moves. (Task 4)

## Files

| File | Responsibility |
|---|---|
| `lib/infrastructure/webview_video_sniffer.dart` | When a URL gets its HEAD request |
| `lib/presentation/browser/page_videos.dart` | `PagePlayer`, choosing the video on screen |
| `lib/presentation/browser/browser_tab.dart` | `kPagePlayersJs`, the timer, the check on a tap |
| `lib/presentation/widgets/video_picker_sheet.dart` (new) | The sheet, moved out of `browser_page.dart` |
| `lib/presentation/browser_page.dart` | Connects the above to the button |

---

### Task 1: Probe only when needed

**Files:** modify `webview_video_sniffer.dart`; test `test/webview_video_sniffer_test.dart`, `test/download_services_test.dart`

**Interfaces:** Produces: `handleUrl(url, source: 'shown')` asks for the details of a known video, at most once.

- [ ] **Step 1: Write the failing tests**, listing the probed URLs with the recording Dio adapter:

| Reported | Probed |
|---|---|
| extensionless URL | at once |
| `movie.mp4` from `intercept`, `dom-scan`; `live.m3u8` from `js` | nothing |
| `movie.mp4`, `other.mp4`, then `movie.mp4` as `shown` twice | `movie.mp4` once |
| `movie.mp4` as `manual` or `main-frame` | at once |
| `movie.mp4` from `intercept`, then `manual` or `main-frame` | once |

- [ ] **Step 2: Update the two cookie tests.** In `download_services_test.dart`, the page's own videos are reported first and then again as `shown`. The expected cookies stay exactly as they are: none for another site or an unknown page, `login=secret` for the same host, `manual` and `main-frame`.
- [ ] **Step 3: Run.** Expected: the new probe tests fail.
- [ ] **Step 4: Implement.** Keep a set of keys not probed yet. Use the headers stored for the video, so a `Referer` learned later counts. `shown` must never count as opened by the user, or it would send cookies to another site.
- [ ] **Step 5: Run.** Expected: both files pass.
- [ ] **Step 6: Commit** `feat: ask for a video's size only when it is shown or opened`

### Task 2: Choose the video on screen

**Files:** modify `page_videos.dart`; test `test/page_videos_test.dart`

**Interfaces:** Produces:

```dart
class PagePlayer {
  const PagePlayer({required List<String> urls, required double visibleArea,
      required double visibleFraction, bool isPlaying = false});
}
// In PageVideos:
bool updatePlayers(List<PagePlayer> players); // true when onScreen changed
DownloadRequest? get onScreen;
List<DownloadRequest> get suggested;          // [onScreen], or offered
DownloadRequest latest(DownloadRequest req);
```

`offered`, `count` and `hasOpenedLink` keep meaning the full list.

- [ ] **Step 1: Write the failing tests**
  - one of three videos on screen: `suggested` is that one, `offered` still has three
  - a small playing video wins over a large paused one; of two playing, the larger wins
  - none plays: fraction 0.49 is skipped, 0.5 counts
  - scrolling from one to two; with nothing on screen the first stays
  - a video preloaded later does not change the choice
  - a larger `blob:` player, or one without addresses, next to a known video: `onScreen` is null and `suggested` is the full list
  - Review Focus 1 and 2
  - `onPageStarted` and `beginLink` clear it; while a new page is awaited, `updatePlayers` changes nothing
- [ ] **Step 2: Run.** Expected: fails, `PagePlayer` is not defined.
- [ ] **Step 3: Implement.** Choose the player first, then look for its address. Looking first would offer a neighbour's video, which is a guess. Store the player's addresses and work out `onScreen` in the getter.
- [ ] **Step 4: Run.** Expected: pass.
- [ ] **Step 5: Commit** `feat: choose the video on screen among those of the page`

### Task 3: See what is on screen

**Files:** modify `browser_tab.dart`, `browser_page.dart`, `test/support/fake_browser.dart` (answers per script, and a gate that holds them back); create `test/page_players_js_test.dart`; test `test/browser_page_test.dart`

**Interfaces:**
- Consumes: `PagePlayer`, `updatePlayers`, `suggested`
- Produces: `const String kPagePlayersJs`, returning JSON `[{urls, playing, area, fraction}]`; `BrowserTab.onPlayersChecked` (`ValueChanged<List<PagePlayer>>`); `Future<void> BrowserTabController.checkPlayers()`

- [ ] **Step 1: Write the failing script tests.** Run `kPagePlayersJs` with `Process.run('node', ...)` on a fake page, skipped when Node.js is missing. Otherwise a mistake in the script would only bring the full list back, and no test would notice.
  - a half-visible video has fraction 0.5; videos below the screen, hidden or empty are left out
  - `urls` is `currentSrc`, else `src`, else the `<source>` addresses
  - an ended video is not playing
  - a visible frame that holds a video, or allows fullscreen or autoplay, is listed with no addresses; an advert frame that allows neither is not
- [ ] **Step 2: Write the failing widget tests**
  - three videos loaded: `3 videos`; with a player on screen, `1 video` within 1 second
  - a `blob:` player: `3 videos`
  - Review Focus 4
  - on `Videos`, the script does not run
- [ ] **Step 3: Run.** Expected: fails, `kPagePlayersJs` is not defined.
- [ ] **Step 4: Implement.** A timer every 800 ms, stopped in `dispose`, skipped on `Videos`, on the start page and while the app is in the background. Redraw only when `updatePlayers` returns true. The button counts `suggested` on `Browser` and `count` on `Videos`.
- [ ] **Step 5: Run.** Expected: pass, and the log shows that the Node.js tests ran.
- [ ] **Step 6: Commit** `feat: follow the video on screen in the browser`

### Task 4: The sheet

**Files:** create `video_picker_sheet.dart`; modify `browser_page.dart`; test `test/browser_page_test.dart`

**Interfaces:** Consumes: everything above. Produces: `VideoPickerSheet({onScreen, allVideos, latest, changes, onShown, onDownload})`.

- [ ] **Step 1: Write the failing tests**
  - the sheet says `Video on screen` and lists that one; `All videos on this page` changes it to `Videos found (3)` with all three, and disappears
  - a tap right after scrolling lists the new video
  - a `blob:` player: `Videos found (3)`, without the option
  - only the listed videos are reported as `shown`; all three after the option is used
  - Review Focus 3 and 5
- [ ] **Step 2: Run.** Expected: fails, `Video on screen` is not found.
- [ ] **Step 3: Implement.** Move the sheet as it is, then add the option as the last row, only when the page has more than one video. The list is fixed when it opens; details refresh through `latest`. A tap awaits `checkPlayers()` for at most 400 ms, and does nothing if a link was opened or the tab changed meanwhile. On `Videos` nothing changes: full list, no check.
- [ ] **Step 4: Run.** Expected: pass, including the untouched direct-link tests in `share_flow_test.dart` and `media_link_flow_test.dart`.
- [ ] **Step 5: Commit** `feat: offer the video on screen first, and all on request`

### Task 5: Document and prove

**Files:** modify `AGENTS.md`

- [ ] **Step 1:** Describe the video on screen, the lazy probes and the new tests in `AGENTS.md`.
- [ ] **Step 2: Commit** `docs: describe the video on screen`, push, and fix until the quick check is green.
- [ ] **Step 3:** Start the full check: `gh api -X POST repos/mahmoudfarahat2647/Matinee/actions/workflows/android.yml/dispatches -f ref=feature/on-screen-video-v2`. `share_smoke_test.py` looks for `\d+ videos?` and `Save`; if it fails, fix the app, not the script.
- [ ] **Step 4:** Report to the owner: what changed, both results, what is unproven, and steps to try Facebook on the phone.

**Cannot be proven before the owner's phone test:** Facebook may give its players only `blob:` addresses; then the full list shows, as today. Players inside a page's own components (shadow DOM) are not seen either.
