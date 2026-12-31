# AGENTS.md

## Project overview

- Flutter Android app: an in-app Chromium browser (`flutter_inappwebview`) with best-effort video URL detection (network interception + fetch/XHR hook + DOM scan) and one-tap download to the Android Downloads directory (MediaStore via platform channel). Shared and pasted page links are first read by a bundled yt-dlp (youtubedl-android), which offers qualities and audio-only and merges with FFmpeg; the browser is the fallback.
- Scope: any http(s) page link goes to yt-dlp, then to auto-open+detect when that finds nothing; in the browser, direct mp4/webm/mov/m4v + unencrypted HLS VOD supported; encrypted/DRM/live explicitly rejected with message. Out of scope: iOS, a backend, breaking DRM.
- License: GPL-3.0 (`LICENSE`), required by youtubedl-android and its FFmpeg build. Whoever gets an APK must be able to get its source.
- Primary users: Android users saving public direct-link videos. Main features: two-tab `BrowserPage` opening on a `Videos` tab (Matinee warm dark/light coral theme with bundled `Barlow`/`BarlowCondensed` fonts, before-the-first-video ticket poster, editable link box with `Paste`, active `DownloadBar`, and Settings icon opening the engine-update sheet) and a lazily created `Browser` tab (address bar, WebView, video picker bottom-sheet, download FAB/progress), phone Back returning through browser history then to `Videos`, background HEAD enrichment (size), quality/title labels, and `ACTION_SEND` share-intent receiving (cold start + hot resume).

## Tech stack

- Language: Dart (SDK constraint `^3.13.5`; verified `3.13.5`); UI: Flutter (verified `3.47.7`, stable).
- Key packages (`pubspec.yaml`): `flutter_inappwebview ^6.1.5`, `dio ^5.7.0`, `path_provider ^2.1.4`, `permission_handler ^11.3.1`, `receive_sharing_intent ^1.8.0`, `sqflite 2.4.8`, `cupertino_icons ^1.0.8`; dev: `flutter_test`, `flutter_lints ^6.0.0`, `sqflite_common_ffi 2.4.8`.
- Bundled fonts (`assets/fonts/`, registered in `pubspec.yaml`): 5 static TTF files from `google/fonts` (`Barlow` 400/500/600, `BarlowCondensed` 600/700, ~532 KB total) with their `OFL.txt` license, which is also an asset so that the APK carries it.
- Version-sensitive: `dependency_overrides: path_provider_android: 2.2.15` — do not bump without testing. Android: app name `Matinee`, `applicationId` `io.github.mahmoudfarahat2647.matinee` (distinct from `namespace` and Kotlin packages, which stay `com.example.downloader`, so the activity component is `io.github.mahmoudfarahat2647.matinee/com.example.downloader.MainActivity`), `compileSdk 36`, `targetSdk 34`, Java/Kotlin JVM 17 (`android/app/build.gradle.kts`); SDK platform `android-36` must be installed (see build workaround below). HTTPS-only (no cleartext override); yt-dlp runs as its own process, which Android's policy does not cover, so `YtDlpMediaExtractor` tries `https://` first and reads an `http://` link as shared only when the site has no working HTTPS.
- Android libraries (`android/app/build.gradle.kts`): `io.github.junkfood02.youtubedl-android:library` and `:ffmpeg` 0.18.1 (Python 3.12, FFmpeg, QuickJS). They run executables from `nativeLibraryDir`, so `useLegacyPackaging = true` and the rules in `android/app/proguard-rules.pro` must stay. They add about 45 MB per APK.
- Bundled yt-dlp: `android/app/src/main/res/raw/ytdlp`, the official `yt-dlp` release asset, replacing the library's older copy. `YtDlpBridge.kt` unpacks it, and every update, into a folder that Python runs under the file's name; run as the packed file, it starts about twice as slowly. To raise it: replace the file, its line in `android/ytdlp.sha256` (from the release's `SHA2-256SUMS`), `BUNDLED` in `YtDlpBridge.kt` and `YTDLP_VERSION` in the smoke test.
- Package manager: `flutter pub` (pub.dev). No backend; local SQLite database (`downloads.db` via `sqflite`) shared across the screen and service engines. Native bridge: method channels `com.example.downloader/{mediastore,ytdlp,downloads,download_worker}` and event channel `com.example.downloader/download_events`. CI: GitHub Actions (`.github/workflows/android.yml`).

## Repository structure

- `lib/main.dart` — composition root only: constructs concrete infrastructure (sharing one `DownloadsDatabase` across `SqfliteDownloadStore` and `SqfliteSettingsStore`), injects abstractions into `VideoDownloaderApp`/`BrowserPage`. `VideoDownloaderApp` starts dark (`ThemeMode.dark`) and follows the stored `AppTheme` via `ISettingsStore`; the first frame waits for that value for at most 500 ms, so a wrong theme never flashes. Until then Android shows `@color/launch_background`, which must equal `MatineeTheme.darkBackground`. `VideoDownloaderApp.detector` must stay typed as `IVideoDetector`, never concrete. `MaterialApp.title` is `'Matinee'` (used by Android recent apps).
- `lib/download_service_main.dart` — composition root of the second Flutter engine, which has no screen and runs every download (see "Background downloads").
- `lib/domain/` — pure Dart, zero Flutter/infrastructure imports. Entities (`download_request.dart`, `saved_file.dart`), pure helpers (`video_url_matcher.dart` including `extractFirstUrl`, `browser_user_agent.dart`, `preferred_quality.dart`, `existing_download_check.dart`), interfaces (`i_video_detector.dart`, `i_file_downloader.dart`, `i_hls_downloader.dart`, `i_storage_gateway.dart`, `i_receive_share_gateway.dart`, `i_settings_store.dart`), use cases (`detect_video_use_case.dart`, `download_video_use_case.dart`, `read_link_use_case.dart`), and the yt-dlp side: `media_info.dart`, `i_media_extractor.dart` (with `MediaFailure`), `i_media_downloader.dart`, `i_engine_updater.dart`, `download_job.dart`, `download_record.dart`, `download_worker.dart` (the queue), `download_snapshot.dart`, `i_download_queue.dart`, `i_download_store.dart`, `media_file_name.dart`. Agents: prefer working here for business rules.
- `lib/infrastructure/` — implements domain interfaces: `webview_video_sniffer.dart` (detection, `fetchHookJs`/`videoScanJs`, HEAD enrichment), `download_dio.dart`, `dio_download_service.dart`, `hls_download_service.dart`, `hls_playlist_parser.dart`, `media_store_gateway.dart`, `webview_cookie_bridge.dart`, `receive_share_gateway.dart`, `service_download_queue.dart`, `downloads_database.dart` (shared schema v2 opener/migration), `sqflite_download_store.dart`, `sqflite_settings_store.dart`, `download_files_cleanup.dart`, and `ytdlp_*.dart`: `process` (channel), `args` (every command line), `info_parser` (JSON → qualities), `error_classifier`, `media_extractor`, `download_service`, `updater`.
- `lib/presentation/` — `theme/matinee_theme.dart` (dark/light palettes, `Barlow`/`BarlowCondensed` text theme, `cardRadius` 22, `minTapTarget` 44, `themeModeFor`), `browser_page.dart` (two-tab frame with `PopScope` back handling, opens links, shows notices, sheets and messages), `videos/videos_tab.dart` ("before the first video" poster and link notice; the link box, active `DownloadBar` and FAB belong to `browser_page.dart`), `browser/browser_tab.dart` (address bar, WebView, navigation, `goBackIfPossible`, page scan; created only when first opened), `browser/page_videos.dart` (which videos the page has; plain Dart), `downloads/` (`download_controller.dart`: progress, retry, cancel; `download_bar.dart`), and `widgets/` (`matinee_top_bar.dart`, `matinee_ticket.dart`, `link_input_bar.dart`, `address_bar.dart`, `animated_download_fab.dart`, `download_progress_bar.dart`, `video_picker_tile.dart`, `media_options_sheet.dart`, `link_notice_banner.dart`, `downloader_settings_sheet.dart`). Depends only on domain abstractions.
- `android/app/src/main/` — `AndroidManifest.xml` (`android:label="Matinee"`, INTERNET, `ACTION_SEND` text/plain intent-filter, `singleTask` so a share reaches the running instance, the `dataSync` service, `allowBackup="false"`, `fullBackupContent="false"`, `dataExtractionRules="@xml/data_extraction_rules"`), `res/xml/data_extraction_rules.xml` (excludes all domains from cloud backup and Android 12+ device transfer), `kotlin/.../`: `MainActivity.kt`, `MediaStoreHelper.kt`, `MediaStoreChannel.kt`, `YtDlpBridge.kt`, `DownloadService.kt`, `DownloadHub.kt`, `DownloadNotification.kt`; launcher icon in `res/mipmap-*` (adaptive from Android 8: transparent lossless `ic_launcher_foreground.webp` over `@color/ic_launcher_background` `#1b1719`; plain `ic_launcher.png` below; SVG source in `android/icon/matinee.svg`). Tests in `test/` (`widget_test.dart`, `video_url_matcher_test.dart`, `webview_video_sniffer_test.dart`, `download_video_use_case_test.dart`, `hls_parser_test.dart`, `page_load_fallback_test.dart`, `share_flow_test.dart`, `browser_page_test.dart`, `matinee_home_test.dart`, `page_videos_test.dart`, `read_link_use_case_test.dart`, `download_services_test.dart`, `download_files_cleanup_test.dart`, `media_link_flow_test.dart`, `download_worker_test.dart`, `service_download_queue_test.dart`, `sqflite_download_store_test.dart`, `sqflite_settings_store_test.dart`, `preferred_quality_test.dart`, `existing_download_check_test.dart`, `media_store_gateway_test.dart`, `ytdlp_*_test.dart`, ...), shared fakes in `test/support/`, yt-dlp JSON samples in `test/fixtures/ytdlp/`. Docs: `docs/agents/`, `docs/research/`, `docs/superpowers/`. `setup_android_minimal.ps1` — Windows Android SDK/JDK bootstrap.

## Setup and commands

### Builds and checks run on GitHub Actions

The owner's computer is weak and hangs under heavy tools, so on it agents only write code. Unless the owner asks, do not install or run there: the JDK, Android SDK, Gradle, an emulator, `flutter build`, `flutter run`, `flutter analyze`, `flutter test` or `setup_android_minimal.ps1`. This holds for every agent.

To check a change, push the branch: `.github/workflows/android.yml` runs analyze and the tests, builds the APKs, runs the emulator tests and uploads the `downloader-apk` artifact. A change is complete only when that run passes (a push of `.md` files alone starts no run). When it fails, read its job logs, fix and push again.

### Keep checks fast, with the same coverage

The owner wants every check, in CI and in cloud sessions, to take as little time as possible at the same quality. This applies to every new or changed test and CI step:

- Run independent work side by side: a job of its own, or a matrix leg, as `smoke` and `compare` do. A new emulator check goes into the `--part` of `share_smoke_test.py` that currently finishes first.
- Wait for the condition (`wait_for`); keep a fixed sleep only to show that something does not happen.
- Prove behaviour at the cheapest level that can: a Dart or script test before an emulator step.
- A change to `android.yml` or to a script it runs reports the run time before and after.
- Coverage stays whole: every check, assertion and measured sample survives a speed-up, unless the owner approves removing it.

The commands below are for cloud sessions, CI, and the owner's computer when the owner asks:

```powershell
flutter pub get
```

Static analysis, format check, tests (all verified working):

```powershell
flutter analyze
dart format --output=none --set-exit-if-changed lib test  # note: currently reports diffs; do not reformat unrelated files without approval
flutter test
flutter test -v                      # verbose per-test output
flutter test test/widget_test.dart   # single file
```

Build workaround (do not remove): `receive_sharing_intent` declares `compileSdk 37`, but Google only publishes a broken `37.0` platform package AGP can't resolve, so `android/app/build.gradle.kts` pins that module to `compileSdk 36` (safe: the plugin uses no API above 33) and the app compiles against 36 (`targetSdk` stays 34). `android/gradle.properties` sets `kotlin.incremental=false` because the Kotlin 2.x incremental compiler crashes when the project (e.g. `D:`) and pub-cache (e.g. `C:`) are on different drives. It also sets `android.r8.proguardAndroidTxt.disallowed=false` because `flutter_inappwebview_android` 1.1.3 uses a ProGuard default that AGP 9 rejects. If the build fails after SDK updates, run `flutter clean`, kill stale `GradleDaemon`/`KotlinCompileDaemon` processes, and retry.

Local Android build, only when the owner asks (Windows, per `setup_android_minimal.ps1`): JDK 17 (`JAVA_HOME=C:\Android\jdk-17`), Android SDK (`ANDROID_HOME`/`ANDROID_SDK_ROOT=C:\Android\Sdk`, platform-tools + build-tools 34 + `platforms;android-34` and `platforms;android-36`), then `flutter build apk --split-per-abi` (always split per ABI).

Environment variables: none required by the app (no `.env`, no `--dart-define`). Only the Android toolchain vars (`JAVA_HOME`, `ANDROID_HOME`, `ANDROID_SDK_ROOT`), and `ANDROID_KEYSTORE_PATH`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` for a release build with the fixed key (all four or none).

## Coding conventions

- Authoritative configs: `analysis_options.yaml` (`include: package:flutter_lints/flutter.yaml`; excludes `build/`, `android/`, `web/`) and `dart format` defaults. No custom lint overrides — do not add any without approval.
- Architecture (Clean Architecture): dependency rule **Presentation → Domain ← Infrastructure**. Domain defines interfaces; infrastructure implements them; presentation calls use cases/abstractions only. Never import `lib/infrastructure/*` from `lib/domain/*`; never type a widget field with a concrete infrastructure class.
- Imports: package imports across layers (`package:downloader/domain/...`); relative imports within the same directory (e.g. `import 'download_request.dart';` in `lib/domain/`). Keep existing order: dart → flutter → package → relative.
- Style observed: `///` doc comments on all public types/members, `final` fields, `const` constructors where possible, single quotes, trailing commas, `lowerCamelCase` members, `UpperCamelCase` types. Match it.
- Error handling: detection/enrichment is best-effort — infrastructure swallows expected failures with `catch (_) {}` and never throws to the UI; downloads surface errors via `onError` callbacks → `SnackBar` with Retry; temp files cleaned up on failure. Use `unawaited()` for fire-and-forget futures. Do not add `print`/debug logging; no logger package in use.
- Share/paste flow: both go through `BrowserPage._openLink`; a share first returns to the `Videos` tab. Links can arrive before the UI subscribes (buffered in `ReceiveShareGateway`) and before the WebView exists (`_pendingUrl` in `browser_tab.dart`, opened in `onWebViewCreated`) — keep both, a share that launches the app depends on them. App-scheme navigations (`intent://`, `fb://`) are cancelled in `_navigationPolicy`; `http://` page links are upgraded to `https://`. An intent fallback is followed once until a page loads, because it may redirect straight back.
- yt-dlp: page links in `_openLink` go to `ReadLinkUseCase`, which reads them with `IMediaExtractor`; its `_linkCount` makes answers about an earlier link harmless, and it says what each `MediaFailure` leads to. Typing in the address bar only browses. Links are read with `--no-js-runtimes` first, because YouTube's JavaScript challenge kept the bundled QuickJS version busy for 30–50 s on a computer; YouTube errors that JavaScript may solve are followed by a run with it. Error texts are matched in `ytdlp_error_classifier.dart`; take new phrases from the yt-dlp source, not from memory. yt-dlp updates come only from its GitHub releases and are installed only when the SHA-256 matches.
- Background downloads: `DownloadService` hosts its own Flutter engine, so nothing a download needs may live in `BrowserPage` or `MainActivity`; the page only hands over a `DownloadJob` and follows `DownloadSnapshot`s. That engine has no activity: ask for permissions before enqueueing. Jobs run one at a time and are stored in `downloads.db` (`DownloadsDatabase` schema v2, opened with `PRAGMA busy_timeout = 5000` and `rollbackActiveTransactionOnOpen: false`, never closed by either engine). `SqfliteDownloadStore` and `SqfliteSettingsStore` both open it through `DownloadsDatabase`; v2 adds the `settings` table (`name`, `value`) via `onCreate` and `onUpgrade` without touching `downloads`. Upgrade steps must work on a database that already had them: an earlier version of the app sets the version back and leaves the tables. `SqfliteSettingsStore` reads and writes without transactions, starts at `PreferredQuality.ask` and `AppTheme.dark`, and treats unknown stored values as those defaults. State rules: while the service runs only it changes unfinished rows (the screen sends commands); while stopped the screen may change them; every change names the expected state and checks one row changed; each new state is stored before work starts. Interrupted `running` and `waiting` rows continue by themselves on the next app open (`resumeUnfinished` → `DownloadWorker.recover` → `ready(recovered)`); cancelled rows are deleted before the work is stopped; a job whose row cannot be written is reported as failed; unseen failures stay `failed` with `failure_unseen = 1` and are offered for retry once. The screen must not open a transaction: it can close at any moment, both engines share one connection on Android, and an open transaction blocks the other engine for good. The service writes finished history metadata (`page_url`, `video_key`, `thumbnail_path`, `duration_ms`, `quality_label`, `file_uri`, `file_name`, `size_bytes`, `finished_at_ms`): yt-dlp uses `extractor_key`/`ie_key` + `id` (lowercased archive format); browser videos record their page address via `PageVideos` sidecar state and use `VideoUrlMatcher.normalizeForDedup` as `video_key`. Missing/unreadable picture, duration, quality, name or size are stored as `null` without failing a saved download; only real qualities such as `720p` count as one (`MediaOption.quality`). The row becomes `saved` before its picture is made, which may need the network, and the picture's path is added afterwards; the next job and the idle report wait for it. Unfinished download files live in app files (`getApplicationSupportDirectory()` / `filesDir`), not cache: yt-dlp job folders and extracted `info_*.json` files in `filesDir/media/`, direct and HLS temp files in `filesDir/downloads/` (while yt-dlp's own `--cache-dir` stays in `cacheDir/yt-dlp`). `DownloadFilesCleanup.cleanUpAtStart` runs when the service starts, before `recover()`: if `downloads.db` cannot be read it deletes nothing; it deletes all leftovers in `filesDir/downloads/`, keeps `waiting`/`running` folders and info files however old, keeps `failed` ones for 2 days, deletes orphan/saved folders and saved info files immediately, deletes unchosen info files after 2 days, and never touches `filesDir/thumbnails`. It also deletes what versions up to 1.0.1 left in the cache (`cacheDir/media/` job folders, `vd_*`, `hls_*`), keeping info files there by the same rules. `YtDlpMediaExtractor._deleteOldFiles` delegates to `DownloadFilesCleanup.deleteOldInfoFiles`, skipping all download folders and active info files (and deleting nothing if the store cannot be read). `YtDlpDownloadService.discard` deletes both `media/<jobId>` and the job's `infoFilePath` when inside `media/`; after a full disk only the folder goes, because Retry needs the info file; `DownloadWorker` also discards cancelled waiting/adding/unstarted `MediaDownloadJob`s. Before starting yt-dlp, `YtDlpDownloadService` deletes any damaged `.ytdl` file and its `.part`/`.part-Frag*` files (the `.ytdl` last), and a `media.m4a` whose conversion was cut.
- Stale pages: the old page keeps reporting URLs after a link is opened. `_staleKeys`/`_awaitingPage` in `page_videos.dart` hold those back until the new page starts (`onLoadStart`) or reports them itself.
- Links named like a video can be web pages (Dropbox, GitHub). A shared one is opened as a page once the probe or the download returns `text/html`, and the download that fails after that stays silent; an address the WebView opened is offered only when its content type or the page itself shows it is a video.
- Share intents (`MainActivity`): Android recreates a killed app with its original intent, so a SEND intent is dropped when restored; intents that arrive before the first Flutter frame are queued, because the share plugin drops them.
- Platform channel: `saveToDownloads` copies into `Download/Matinee` on a background executor (for all Android versions, calling `MediaScannerConnection.scanFile` on Android 7–9) and answers on the main thread with a `SavedFile` map (`uri`, real `fileName` and `sizeBytes` read back after the save, `mimeType`). `saveThumbnail` runs on the same executor to write a small JPEG (max 480px) under `filesDir/thumbnails/<jobId>.jpg` from the site's picture or a frame from the saved media (using the video/audio URI on Android 10 because `loadThumbnail` rejects `downloads` URIs there); the site's picture is asked for over HTTPS and given up after 10 seconds in all; failures return `null`. Never do file I/O in the channel handler itself. The copy cannot be interrupted, so the UI hides Cancel while saving (`onSaving`).
- Request headers: `User-Agent`/`Referer`/`Origin` seen by `shouldInterceptRequest` are replayed on probes and downloads and win over `WebViewCookieBridge` defaults; never replay `Range`.
- Cookies: pages choose the URLs that are probed and the segments of a stream. Probes carry cookies only for video URLs that were opened themselves or are on the page's own host; HLS requests to another origin carry only the cookies shared with the playlist's site.
- Dart/JS boundary: `videoScanJs` quality regex intentionally mirrors `qualityLabelFromUrl` (documented in code). JS emits `{url, title, ql, tSrc}`; `tSrc` provenance (`video-attr`/`anchor` = specific, `doc` = generic) drives title-upgrade rules — keep all three layers (JS → `browser_tab.dart` → sniffer) in sync.

## Testing requirements

- Runner: `flutter test` (i.e. `package:flutter_test`). Location: `test/`; naming: `*_test.dart`.
- What to test: `VideoUrlMatcher` pure cases (extension before query, case-insensitive path, blob/data rejection, false-positive blocklist, dedup normalization, filename suggestion, manifest→`.mp4` mapping, `alignFileNameWithContainer`, `shouldProbeMetadata` gating), `DownloadRequest` invariants (original URL preserved exactly), sniffer dedup/merge behavior and HEAD-probe gating (fake Dio adapter), `DetectVideoUseCase` filtering, `DownloadVideoUseCase` routing (HLS container naming, direct, blob fail-fast, save failure, `onSaved` `SavedFile` delivery), `HlsPlaylist` parsing/rejection signals, cold-start share delivery (`share_flow_test.dart`, fake `InAppWebViewPlatform`), `ReceiveShareGateway.extractFirstUrl` (bare URL, `"Title https://..."`, trailing punctuation, no-URL → null), title generic→specific upgrade and no-downgrade, every `MediaFailure` with a real yt-dlp message, exact yt-dlp command lines, cleanup of damaged `.ytdl` files and cut sound conversions, `DownloadFilesCleanup` (unreadable store fails closed, waiting/running kept forever, failed kept 2 days, orphans/saved/direct/HLS leftovers removed, `thumbnails/` untouched), `SqfliteDownloadStore` state checks, `thumbnailPath` persistence, and two-isolate concurrent writes, `SqfliteSettingsStore` (defaults, persistence across reopen, unknown values, no transactions, identical open options with `SqfliteDownloadStore`, v1→v2 upgrade keeping rows and matching fresh v2 schema), `pickPreferredOption` (Ask/Great/Good/Small/Sound, nearest lower/higher fallback, 60fps tie-break, known vs unknown, no sound), `checkExistingDownload` (same quality + file exists, different quality, missing file, waiting/running precedence, empty/null `videoKey`), `MediaStoreGateway` `SavedFile`/Android 7–9/thumbnail channel behavior, `PageVideos` source page URL tracking, `YtDlpInfoParser` `videoKey` parsing, and `DownloadWorker` ordering/recovery/cancel/idle/failed writes/history persistence (including unreadable metadata and thumbnail errors).
- Mocks/fakes: construct `WebViewVideoSniffer()` directly (optionally `dio:` injection); no mockito/mocktail in repo — hand-rolled fakes over new test dependencies.
- Gate: `flutter analyze` clean + `flutter test` all-pass before a change is complete. Coverage: no threshold configured (see TODO). New/updated tests are required for every behavior change and bug fix.

## Git and PR workflow

- Branches: `main` + `feature/<short-slug>` (observed: `feature/video-metadata-and-share-intent`). Branch from and target `main` unless told otherwise.
- Commits: Conventional Commits style as observed (`feat: ...`, `fix: ...`). Keep messages imperative, scope to the diff; do not amend pushed commits.
- PRs: title mirrors the head commit summary; description links the task/spec and lists verification (`flutter analyze`, `flutter test`). No PR template, signed commits, or labels observed — follow maintainer direction when opening.
- Release signing: only builds of `main` use the owner's fixed key, from GitHub Secrets (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`), and the workflow publishes nothing when the secrets are missing or an APK's certificate differs from the `ANDROID_CERT_SHA256` variable. Other branches build with a debug key, so their APKs do not install over a release; `Test release signing` proves the signing path there (and on `main` when `ANDROID_CERT_SHA256` is unset) with a throwaway key. The owner makes the key once, either by running the `Create signing key` workflow (`.github/scripts/create_signing_key.py`) or with `setup_release_signing.ps1` on their own computer: never ask for the key or its passwords, and never put them in a log or an artifact.
- Required checks: `.github/workflows/android.yml` runs on every push that changes more than `.md` files (analyze + test, a release APK uploaded as the `downloader-apk` artifact after moving the first build to `release-apks/` and building a separate test-only x86_64 APK with `buildNumber + 1` signed with the same key before removing the temporary keystore and uploaded separately as `update-test-apk`, verifying `allowBackup="false"`, `fullBackupContent="false"`, `data_extraction_rules.xml` excludes all domains for cloud backup and device transfer, the arm64 APK is at most `70,000,000` bytes via `.github/scripts/compare_speed_and_size.py check-size`, and the built APK has id `io.github.mahmoudfarahat2647.matinee`, label `Matinee`, and unchanged `com.example.downloader.{MainActivity,DownloadService}` class names, and `.github/scripts/share_smoke_test.py`, run by the `smoke` job as two parts on two emulators (`--part sharing`, `--part downloads`), which updates in-place from the latest published release when its package id and signing key match (logging why it skipped otherwise) and checks that a video saved by the release keeps its history row and file, which is the only check that sees a database upgrade (matching both the new `Videos` tab and legacy `v1.1.0` opening screen), installs the released `v1.0.1` x86_64 APK first and then Matinee and verifies both stay installed, checks the launcher activity and recent-apps label `Matinee`, shares links into that APK on an emulator, verifies the `Videos` tab poster, invalid link box error, lazy `Browser` tab open and phone Back returning to `Videos`, and `Settings` opening the yt-dlp update sheet, saves to `Download/Matinee` while leaving existing `Download` files untouched, checks duplicate renaming and saved history rows/thumbnails/audio-without-picture in `downloads.db`, empties the app cache mid-download for yt-dlp, direct and HLS, verifies finished/cancelled downloads leave nothing behind in `files/media` or `files/downloads`, verifies startup cleanup removes orphan/leftover files while keeping `files/thumbnails`, downloads with the app closed, cancels from the notification, continues an interrupted download without a tap after `am force-stop`, merges a local DASH video with yt-dlp, and downloads a video before installing `update-test-apk` in-place with a higher `versionCode` and no uninstall, asserting `firstInstallTime`, the history row, the saved file, and kept thumbnail survive). In the `compare` job, one emulator per speed beside `smoke` (`--metric launch`, `--metric qualities`), `.github/scripts/compare_speed_and_size.py` downloads the latest published release (`fetch-latest`; HTTP 404 means no release and reports this build alone, any other API/download error fails), recognizes both the new `Videos` tab and the legacy `v1.1.0` opening screen, uninstalls before installing when package id matches with a different signing key, measures the two builds in turns, because the speed of a CI machine drifts (release, this build, this build, release, release, this build; never all runs of one build first), runs 1 uncounted warm-up after every install (unpacks yt-dlp and captures raw-`screencap` UI anchor references for usable launch screen and qualities sheet), then records the median and polling error of 9 runs for launch-to-usable-screen and 6 for share-to-qualities-visible (confirmed via `uiautomator dump` after the timer stops) plus arm64 APK size in the job summary; >20% slower emits a warning only, while arm64 APK over `70,000,000` bytes fails the build. The emulator image is `default`, not `google_apis`: Play services restart after boot and take the app down with them. Running the workflow by hand also tries a real link (`site` job), which sites may refuse from GitHub. It also runs the tests in `.github/scripts/`, the one for `setup_release_signing.ps1` on Windows PowerShell 5.1. Android code does not compile without the Android SDK, so Kotlin changes are proven there. Keep its `FLUTTER_VERSION` in step with the version above. On `main` it then verifies the three split APKs against `ANDROID_CERT_SHA256` and publishes them as GitHub release `v<version>` titled `Matinee <version>`; raise `version` in `pubspec.yaml` (with approval) to publish a new one, since an already released version is skipped. Also run analyze + tests before pushing, except on the owner's computer (see "Builds and checks run on GitHub Actions"). Stage only intended files (`git status`/`git diff` first); never commit `build/`, `.dart_tool/`, or IDE output.

## Safety and boundaries

- Do not modify without explicit approval: `android/` manifest intent-filters/permissions, Kotlin code, `pubspec.yaml`/`pubspec.lock` versions and `dependency_overrides`, `analysis_options.yaml` lint set, `android/app/build.gradle.kts` SDK/Java levels.
- Ask first before: installing/adding any dependency, changing a public API or domain interface signature, altering storage/download paths or WebView security settings (`InAppWebViewSettings`), touching CI/CD, or generating migrations (the only one is `downloads.db` v1→v2, in `downloads_database.dart`).
- Never commit secrets, credentials, tokens, or private keys. None exist in the repo; keep it that way. Do not add `.env` files or hardcode keys/URLs with auth material.
- Generated/ignored: `build/`, `.dart_tool/`, `.flutter-plugins-dependencies`, `/android/app/{debug,profile,release}`, `coverage/` — never stage these.

## Common tasks

Adding a feature (example: new picker metadata):

1. Add pure logic + interface change in `lib/domain/` first.
2. Implement in `lib/infrastructure/`, consume via use case in `lib/presentation/`.
3. Update `test/widget_test.dart` (or new `test/*_test.dart`) with positive/negative cases.
4. Run `flutter analyze` and `flutter test`; update `AGENTS.md` if architecture/scope changed.

Fixing a bug:

1. Reproduce with a failing test in `test/` before editing.
2. Fix at the correct layer (domain rule vs infrastructure adapter vs presentation wiring).
3. Re-run `flutter test` + `flutter analyze`; confirm the new test passes and nothing regressed.

Adding tests:

```powershell
flutter test test/widget_test.dart
flutter test -v
```

- Group by class/method (`group('VideoUrlMatcher.isVideoUrl', ...)`), one behavior per `test(...)`, use `expect(..., isTrue/isFalse/equals(...))`.

Updating documentation:

- Small scope change → edit the relevant section of `AGENTS.md`. Do not create new top-level docs unless asked; keep README changes minimal (it is still the default Flutter stub).

Refactoring safely:

- Keep public signatures stable; prefer sidecar state (e.g. `_titleIsGeneric`) over entity changes. After each step run `flutter analyze`; finish with full `flutter test`.

Debugging failures:

1. `flutter analyze` for static errors; `flutter test -v` for the failing case.
2. Detection issues: check `shouldInterceptRequest`/`onLoadResource`/`videoHit`/`_runDomScan` wiring in `browser_tab.dart`, then what `page_videos.dart` holds back, then `handleUrl` merge rules in the sniffer. Share-intent issues: check manifest intent-filter + `extractFirstUrl` + `incomingUrls` subscription.

## Agent skills

### Issue tracker

Tickets are GitHub issues, in English; specs are files in `docs/superpowers/specs/`. Read `docs/agents/issue-tracker.md` before reading or writing an issue: `gh issue` and `gh pr` fail in cloud sessions.

### Triage labels

The five default labels, unchanged. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context. See `docs/agents/domain.md` before naming a concept or exploring the code.

## Definition of done

- Code builds successfully in GitHub Actions for the pushed commit.
- Lint, format, type-check, and tests pass.
- Documentation and relevant tests are updated.
- No secrets or unintended files are committed.
- Changes are minimal, focused, and consistent with existing patterns.

## TODO (genuinely unknown — do not guess)

- TODO: No coverage threshold or coverage tooling configured; confirm whether one is wanted.
- TODO: `README.md` is the default Flutter stub; confirm whether a real setup/usage section should be written.
