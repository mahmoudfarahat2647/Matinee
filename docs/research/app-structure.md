# How to split the code and where to keep the data

Checked on 2026-12-29 against the code at commit `3786dba`, Android's documentation and Android's own source (AOSP, GitHub mirror, Android 16 unless said otherwise). The database package was tried on a throwaway copy of the app on a computer. **Nothing here was run on a phone.** "Inferred" marks a conclusion of mine that no source states.

It covers what these decisions need: [preferred quality](https://github.com/mahmoudfarahat2647/downloader/issues/8), [downloads screen](https://github.com/mahmoudfarahat2647/downloader/issues/14), [player](https://github.com/mahmoudfarahat2647/downloader/issues/15) and [browser](https://github.com/mahmoudfarahat2647/downloader/issues/16).

## Answer

- **Data:** one SQLite database through the `sqflite` package. One row per video, from the moment it is shared until it is deleted. It replaces `pending_downloads.json` and is also the history.
- **Reading a link:** moves from `BrowserPage` into the download service. The reader needs no screen, so its own code can stay as it is.
- **Sharing without opening Matinee:** a small see-through screen receives the share in place of `MainActivity`, passes the link to the service, shows the message and closes. Android allows this.
- **Asking the user:** possible at once while that small screen is visible. After it closed, Android only lets Matinee appear when the user taps a notification.
- **Waiting for Wi-Fi:** the service stays on, with its notification, and listens for Wi-Fi. This starts downloads by itself on every Android version we support. If Android ends the app or the phone restarts, the download waits until Matinee is opened.
- **`BrowserPage`** (1131 lines) splits into six parts. Three domain interfaces change shape, one is removed, six are new.
- **Almost every step needs approval under `AGENTS.md`** (section 6): one new package, Kotlin, the manifest and domain interfaces.

## 1. Where the data lives

### Why the JSON file is not enough

`pending_job_store.dart` keeps bare jobs in one file and rewrites all of it. Two Flutter engines already use that file: the service writes it, and the screen reads and empties it (`i_download_queue.dart:28-30`). The new screens add more writers: delete, pause, undo, recent sites, settings. Two writers that each rewrite the whole file can erase each other's changes.

| Choice | For | Against |
|---|---|---|
| **`sqflite` (recommended)** | Small changes that cannot overwrite each other; made for several engines; tested with `flutter test` | A new dependency |
| JSON files | No dependency | Needs a rule for who may write when; whole file each time |
| Android's SQLite in our own Kotlin | No dependency; the player can use it too | More Kotlin, which only the emulator test can check |

### What was checked

- `sqflite` 2.4.8 fits: it needs Flutter 3.44 or newer ([pub.dev][sq-pub]) and compiles against Flutter's own SDK level, which is 36 in 3.47.7 ([source][fl-sdk]). So it does not bring back the "platform 37" problem of `receive_sharing_intent`.
- On Android all engines of one app share the open database, because the plugin keeps it in a static table ([source][sq-static]). While one engine is inside a transaction, commands from the other one wait in a line ([source][sq-queue]).
- The package's documentation covers this use, with two rules: no engine may close the shared database, and `rollbackActiveTransactionOnOpen` should be `false` ([source][sq-iso]). In debug builds its default is `true`, which could undo the other engine's change.
- **Test on a computer:** `flutter pub get`, `flutter analyze` and all 287 tests (286 of ours and one new) passed with the package added. Two isolates then wrote 300 changes each to one file at the same time. The first run failed with "database is locked". With `PRAGMA busy_timeout = 5000` no change was lost, 3 runs of 3. Android sets 2.5 seconds by itself ([source][a-busy]), so the setting matters mostly for tests.
- `sqflite_common_ffi`, needed only for tests, brings its own SQLite. Flutter leaves out such parts of test-only packages in release builds ([source][fl-dev]), so the APK should not grow from it (inferred).

### What is stored

| Table | Fields |
|---|---|
| `downloads` | id, state, place in the queue, page address, video identity, title, picture file, duration, quality name, the job itself (today's `DownloadJob.toJson`), progress, reason of a failure, "use mobile data this time", remove-at time, file address, file name, size, time finished |
| `sites` | host, address, title, last visit |
| `settings` | name, value |

- **Page address:** needed for *Open page*, *Download again* and *Change*. Direct downloads do not keep it today (`download_request.dart`).
- **Video identity:** yt-dlp names a video by site and id, the same pair it uses for its own list of finished downloads (`_make_archive_id`, `YoutubeDL.py:3863` in the bundled 2026.12.12). `ytdlp_info_parser.dart` does not read these two fields yet. For browser videos use the cleaned address that `VideoUrlMatcher` already makes. "Already downloaded" means: same identity, same quality, and the file still exists.
- **Picture:** save a small copy in the app's files. The site's picture address may stop working, and the wall must work offline.
- **Settings:** in the same database. `shared_preferences` warns about its cache when an app has several engines ([README][sp-warn]), and it would be a second dependency.
- **Last playback position:** the player is an Android screen and can float while no Flutter screen is listening. So it should write the position itself, into a small Android preferences file by download id, and Flutter reads it through the player's channel. One writer, no dependency.

### Files of unfinished downloads

- Job folders are in the cache today. Android may empty the cache, and the app deletes what has not changed there for 2 days (`ytdlp_media_extractor.dart:139-150`). Move job folders, with their info file, to the app's own files. Then clean by the database: a folder without a row is deleted.
- Keep the 2-day cleaning only for links that were read and never chosen.
- Android's backup would copy the history to a new installation that no longer owns the files ([saved-files.md](saved-files.md)). Recommended: `allowBackup="false"`.
- The final application id makes Matinee a new app for Android, so nothing has to be carried over from 1.0.x. Old jobs matter only if a version with the new id ships with the old JSON file first.

## 2. States of a download

| State | Takes a place | After a restart |
|---|---|---|
| Reading the link | No, but read at most 2 links at once (suggested) | Read again |
| Needs an answer (quality, which videos) | No | Stays |
| Waiting | No | Starts by itself |
| Waiting for Wi-Fi | No | Starts when there is Wi-Fi |
| Running (downloading, merging, saving) | **Yes** | Becomes *Waiting* and continues |
| Paused | No | Stays paused |
| Failed | No | Stays, with its reason |
| Saved | No | History |

Rules that keep two engines from disagreeing:

1. While the service runs, only the service changes unfinished rows. The screens send it commands.
2. While it is stopped, the screen may change a row itself.
3. Every change names the state it expects ("pause it *if it is waiting*") and checks that one row changed. The test confirmed that only the first of two such changes wins.
4. A new state is stored before the work starts, so a sudden stop never leaves a job nobody knows about.

**Undo for 5 seconds:** cancel means pause, plus a remove-at time. The place is free at once, and the pieces stay. When the time has passed, the row and the folder are deleted. If the app dies in between, the next start finishes the deletion.

**Continue by itself:** when Matinee opens it looks for waiting rows and starts the service. `takeInterrupted` is no longer needed.

Up to 3 at once and pausing a download are described in [parallel-downloads.md](parallel-downloads.md).

## 3. Sharing without opening Matinee

### Why reading can move

`YtDlpMediaExtractor` is plain Dart over the yt-dlp channel, and the service already connects that channel to its engine (`DownloadService.kt:108`). So moving it is wiring, not a rewrite. It also protects the reading: a screen that closes no longer ends it.

### The flow

1. `ShareActivity` receives the link. It is see-through, so the other app stays visible behind it. [Seal][seal-share] and [YTDLnis][ytdlnis-share] both do this.
2. It starts the service with the link. This is allowed because the screen is visible ([docs][a-fgs-start]).
3. The service reads the link, picks the quality, and puts the download in the queue.
4. The small screen shows the message and closes. The notification carries on.

`MainActivity` then no longer needs its share filter, its queue for early shares and its replay guard, and the app no longer needs `receive_sharing_intent` or the `compileSdk` workaround for it. The emulator test shares into `MainActivity`, so it must change too.

**What draws the small screen:** Flutter supports see-through screens ([docs][fl-translucent]). It can then reuse the quality sheet, the look and the widget tests. The cost is one more engine. Flutter gives about 180 kB for each further engine of one group ([docs][fl-group]), but the service's engine is created outside a group today. The time until the message appears is unknown and must be measured. If it is too slow, draw only the first message with plain Android views.

### What Android allows when Matinee must ask

| Moment | Allowed? |
|---|---|
| The small screen is still visible | Yes, Matinee can open at once ([docs][a-bal]) |
| Just after it closed | Do not rely on it. The source allows 10 seconds ([value][a-grace], [check][a-grace-use]), but the documentation does not promise it |
| Later | No. Only a tap on a notification opens Matinee ([docs][a-bal]) |

- "Ask every time" is known before reading, so Matinee can open or show the sheet immediately.
- "Several videos" and "Sound without sound" are known only after reading. If the small screen has closed by then, the user gets a notification such as "Choose a quality", and the row waits as *Needs an answer*.

### The message with the Change button

| Kind | Button | Limits |
|---|---|---|
| **Our small screen (recommended)** | Yes | While it is visible, taps outside it normally do not reach the other app: Android catches them ([source][a-sink]). So keep it short, about 3 seconds, and let any tap outside close it |
| Android's toast | No ([docs][a-toast]) | Works after the screen closed, but Android drops it when the user turned off the app's notifications ([source][a-toast-off]) |
| Notification | Yes | Needs the notification permission from Android 13. Our channel is quiet (`IMPORTANCE_LOW`), so it does not pop up |

This leaves one choice for the ticket [first run and messages](https://github.com/mahmoudfarahat2647/downloader/issues/22): does the message close after about 3 seconds and leave the result to the notification, or stay until the link is read? Staying shows errors and questions in place, but blocks the other app for as long as the reading takes. **Recommended: close early.**

Because the notification then carries errors and questions, a user who refuses notifications would miss them. For that user, keep the small screen open until the link is read. It is a normal screen, so it can also ask for the permission the first time.

## 4. Waiting for Wi-Fi with the app closed

| Choice | Starts by itself | Notes |
|---|---|---|
| **Keep the service on (recommended)** | Yes, on all versions | Its notification stays. It ends if Android kills the app or the phone restarts, because the service does not come back (`START_NOT_STICKY`) |
| User-initiated transfer job | Yes, on Android 14+ only | Must be scheduled while the app is visible ([docs][a-uidt]). Older versions need the first choice anyway, so it means two homes for the download engine |
| Ordinary background job | No, only a "Wi-Fi is back" notification | Jobs are not on the list of things that may start this kind of service ([docs][a-fgs-start]) |

How it works:

- Listen with `registerDefaultNetworkCallback`. The source marks it as needing `ACCESS_NETWORK_STATE` ([source][a-netperm]; one documentation page says no permission is needed). Android grants this permission at install, without asking the user ([source][a-normal]).
- "Wi-Fi" should mean that the phone's main connection is Wi-Fi, not that it is "unmetered". Android's ready-made job conditions know only "unmetered". The two differ, for example, for another phone's hotspot (inferred).
- While only waiting, close the Flutter engine and keep the listener in Kotlin. It then uses little memory. Release the wake lock too.
- When Wi-Fi drops during a download, stop the process, keep the pieces and store *Waiting for Wi-Fi*. When it returns, the row goes back to *Waiting*.
- Android counts a service as long-running after 20 hours in a day ([source][a-20h]). What the user then sees was not checked.

**If `targetSdk` rises to 35:** this kind of service gets 6 hours a day in the background, then `onTimeout` is called and it must stop ([docs][a-timeout]). It also may no longer start when the phone boots ([docs][a-boot]). Waiting overnight would then need the job of Android 14. We target 34, so neither applies now. `DownloadService.kt` has no `onTimeout` yet.

## 5. Splitting the code

### `BrowserPage`

| Today, in `browser_page.dart` | New place |
|---|---|
| App frame, one page (`:950`) | `app_shell.dart`: Home and Browser tabs, back button. The browser is built the first time its tab opens |
| Paste, options sheet, failures (`:298-465`, `:657-683`) | `home/home_page.dart`: paste field, cards, wall. It shows states from the database and sends commands |
| Reading a link (`:334-437`) | `lib/domain/read_link_use_case.dart`, run by the service |
| Which videos the page has (`:198-284`, seven maps, lists and sets) | `browser/page_videos.dart`: plain Dart, testable without a WebView |
| WebView, navigation, page scan (`:505-651`, `:950-1131`) | `browser/browser_tab.dart`, with the start page and recent sites |
| Download, retry, progress (`:814-910`) | `downloads/` widgets fed by the queue |

`share_flow_test.dart` and `media_link_flow_test.dart` build the page through its public constructor. Split first with the old look and keep these tests passing. Change the look afterwards.

### Domain interfaces

| Interface | Change |
|---|---|
| `IPendingJobStore` | **Removed**; `IDownloadStore` takes its place |
| `IDownloadQueue` | **Changes:** adds `addLink`, `answer`, `pause`, `resume`, `retry`, `undoCancel`, `startNow`; drops `takeInterrupted`; reports each download, not only the running one |
| `IStorageGateway` | **Changes:** `saveToDownloads` returns a `SavedFile` (address, name, size) |
| `IMediaDownloader` | **Changes:** "stop but keep the pieces" next to `cancel`. `IFileDownloader` and `IHlsDownloader` follow when they learn to pause |
| `IReceiveShareGateway` | Same shape, new implementation fed by `ShareActivity` |
| `IMediaExtractor`, `IVideoDetector`, `IEngineUpdater` | Same shape |
| New | `IDownloadStore`, `ISettingsStore`, `IRecentSites`, `ISavedFiles` (check, open, share, delete, picture), `INetworkState`, `IVideoPlayer` |

New plain Dart rules, each easy to test: the choice of Great/Good/Small/Sound from a list of qualities, the allowed state changes, and the "already downloaded" check.

One limit is still missing: `YtDlpArgs.extract` reads only the first video of a link (`--playlist-items 1`). Links with several videos need a higher number. Reading more videos takes longer, so this needs a measurement.

## 6. Approvals needed under `AGENTS.md`

| Change | Why |
|---|---|
| `sqflite`, and `sqflite_common_ffi` for tests | Database |
| Remove `receive_sharing_intent` and its workaround in `build.gradle.kts` | `ShareActivity` replaces it |
| Manifest: `ShareActivity`, share filter removed from `MainActivity`, `ACCESS_NETWORK_STATE`, `allowBackup="false"` | Sections 1, 3, 4 |
| Kotlin: `ShareActivity.kt`, `DownloadService.kt`, `DownloadHub.kt`, `DownloadNotification.kt`, `MainActivity.kt`, `MediaStoreChannel.kt` | Sections 2–4 |
| Domain interfaces of section 5 | New shapes |
| Unfinished files leave the cache folder | Storage path |
| `.github/scripts/share_smoke_test.py` | Shares into the new screen |

On 2026-12-29 the owner approved the principle of Kotlin and manifest changes for staying in the other app and for Wi-Fi, not these exact ones. The player and the saved files have their own lists in [video-player.md](video-player.md) and [saved-files.md](saved-files.md).

## 7. Suggested order

1. Split `BrowserPage` with the old look and unchanged behaviour.
2. Database, states and history; one download at a time as today.
3. Several downloads, pause and undo.
4. New Home and browser tab on top of it.
5. Reading in the service, then `ShareActivity`.
6. Waiting for Wi-Fi.

## Open risks

- **Not tried on a phone:** reading a link inside the service, the time until the small screen appears, a service that waits for hours, and phones whose maker ends background apps early.
- Two engines opening the database at the same moment can get two separate connections, because the plugin stores the first one only after it is open ([source][sq-open]). Android's 2.5-second wait should cover it (inferred). The emulator test should open both at once.
- How long a reading takes on the owner's phone. It decides how often the small screen has already closed when a question comes up.
- Whether taps outside the small screen are blocked for every sharing app. The source has exceptions, and older Android versions were not read.
- Sign-in cookies for the reader are open until the ticket about sign-in is settled.

[sq-pub]: https://pub.dev/packages/sqflite
[fl-sdk]: https://github.com/flutter/flutter/blob/3.47.7/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt#L23
[sq-static]: https://github.com/tekartik/sqflite/blob/53fcd924dfab3be87e861454b732c2b7a7b6795b/sqflite_android/android/src/main/java/com/tekartik/sqflite/SqflitePlugin.java#L60-L62
[sq-open]: https://github.com/tekartik/sqflite/blob/53fcd924dfab3be87e861454b732c2b7a7b6795b/sqflite_android/android/src/main/java/com/tekartik/sqflite/SqflitePlugin.java#L357-L442
[sq-queue]: https://github.com/tekartik/sqflite/blob/53fcd924dfab3be87e861454b732c2b7a7b6795b/sqflite_android/android/src/main/java/com/tekartik/sqflite/Database.java#L273-L287
[sq-iso]: https://github.com/tekartik/sqflite/blob/53fcd924dfab3be87e861454b732c2b7a7b6795b/sqflite_common/lib/sqlite_api.dart#L593-L612
[a-busy]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android-16.0.0_r1/core/jni/android_database_SQLiteConnection.cpp#L54
[fl-dev]: https://github.com/flutter/flutter/blob/3.47.7/packages/flutter_tools/lib/src/build_system/targets/native_assets.dart#L416
[sp-warn]: https://github.com/flutter/packages/blob/4e04e1c7bc18b165be7d0e7de8ae69375c854219/packages/shared_preferences/shared_preferences/README.md#L36-L40
[seal-share]: https://github.com/JunkFood02/Seal/blob/dc3ddca9115bb3ad86635d6fe1d58a41559670a6/app/src/main/AndroidManifest.xml#L47-L60
[ytdlnis-share]: https://github.com/deniscerri/ytdlnis/blob/1903dfd5e1dcb694b82b0623fc9d1ed6ae68bea3/app/src/main/AndroidManifest.xml#L74-L86
[a-fgs-start]: https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start
[fl-translucent]: https://github.com/flutter/website/blob/281d3d42c682b6320f4bffb13ef9075364d1b467/sites/docs/src/content/add-to-app/android/add-flutter-screen.md#L346-L384
[fl-group]: https://github.com/flutter/website/blob/281d3d42c682b6320f4bffb13ef9075364d1b467/sites/docs/src/content/add-to-app/multiple-flutters.md#L28-L47
[a-bal]: https://developer.android.com/guide/components/activities/background-starts
[a-grace]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android-16.0.0_r1/services/core/java/com/android/server/wm/ActivityTaskManagerService.java#L326
[a-grace-use]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android-16.0.0_r1/services/core/java/com/android/server/wm/BackgroundLaunchProcessController.java#L157-L175
[a-sink]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android-16.0.0_r1/services/core/java/com/android/server/wm/ActivityRecordInputSink.java#L108-L131
[a-toast]: https://developer.android.com/guide/topics/ui/notifiers/toasts
[a-toast-off]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android-16.0.0_r1/services/core/java/com/android/server/notification/NotificationManagerService.java#L4110-L4116
[a-uidt]: https://developer.android.com/develop/background-work/background-tasks/uidt
[a-netperm]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android11-release/core/java/android/net/ConnectivityManager.java#L4156-L4157
[a-normal]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android-16.0.0_r1/core/res/AndroidManifest.xml
[a-20h]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android-16.0.0_r1/services/core/java/com/android/server/am/AppFGSTracker.java#L829-L834
[a-timeout]: https://developer.android.com/develop/background-work/services/fgs/timeout
[a-boot]: https://developer.android.com/about/versions/15/behavior-changes-15#fgs-boot-completed
