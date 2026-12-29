# yt-dlp Engine Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Sharing or pasting a link shows its title, thumbnail, qualities and sizes through yt-dlp, and the chosen file reaches Downloads even if the app is closed meanwhile.

**Architecture:** Kotlin stays thin: it runs yt-dlp processes (youtubedl-android), hosts a foreground service, and draws the notification. All decisions live in Dart. The service runs a second, headless Flutter engine whose Dart worker executes every download (existing Dio/HLS code plus yt-dlp), so nothing depends on the activity.

**Tech Stack:** Flutter 3.47.7 / Dart ^3.13.5, Kotlin 2.4.0, AGP 9.1.0, youtubedl-android 0.18.1 (`library`, `ffmpeg`), yt-dlp 2026.12.12.

**Spec:** `docs/superpowers/specs/2026-12-27-ytdlp-engine-design.md`

## Global Constraints

- **Gate:** Task 2 onward needs the owner's explicit yes to GPL-3.0. Task 1 does not.
- `minSdk` 24, `targetSdk` 34, `compileSdk` 36, JVM 17 stay unchanged.
- New dependencies: only `io.github.junkfood02.youtubedl-android:library:0.18.1` and `:ffmpeg:0.18.1`. No aria2c. No new pub packages.
- Bundled yt-dlp: 2026.12.12, SHA-256 `64dc23fcd1838b1c085d20b4e60c63add7d8847f93348f58f28dc91ddf9a07cf`.
- Dependency rule: Presentation → Domain ← Infrastructure. `lib/domain/` has no Flutter imports.
- UI copy is English, exactly as quoted here. Cookies and headers are never logged.
- `InAppWebViewSettings`, `pubspec.yaml` `version` and `dependency_overrides` stay unchanged.
- Every task ends with `flutter analyze` clean and `flutter test` all passing.
- Android code only compiles in GitHub Actions (`dl.google.com` is blocked in the cloud session). A task with Kotlin is done when the `Android` workflow is green on the pushed branch: `gh api "repos/mahmoudfarahat2647/downloader/actions/runs?branch=<branch>&per_page=1"`.
- Local Flutter: unpack `https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_3.47.7-stable.tar.xz` outside the repo.
- Never merge the pull request.

## Review Focus

1. A long Arabic or emoji title exceeds the 255-byte file name limit: the file still saves, under a shortened name. (Task 6)
2. A YouTube video with auto-dubbed tracks: the original language is downloaded, not a dub. (Task 4)
3. A second link is shared while the first is extracting or downloading: the running download continues, the new one waits its turn, and stale extraction results never open a sheet. (Tasks 7, 9)
4. Storage fills up mid-download: a clear message appears and the partial files are removed. (Task 6)
5. Retry the next day, when saved stream links have expired or Android cleared the cache: yt-dlp reads the page again. (Task 6)

## File Structure

| File | Responsibility |
|---|---|
| `lib/domain/media_info.dart` | `MediaInfo`, `MediaOption`, `MediaOptionKind` |
| `lib/domain/i_media_extractor.dart` | `IMediaExtractor`, `MediaFailure`, `MediaExtractionException` |
| `lib/domain/i_media_downloader.dart` | `IMediaDownloader`, `MediaProgress` |
| `lib/domain/download_job.dart` | `DownloadJob` and its two kinds, JSON round trip |
| `lib/domain/download_snapshot.dart` | `DownloadSnapshot`, `DownloadPhase`, JSON round trip |
| `lib/domain/i_download_queue.dart` | `IDownloadQueue`, `IPendingJobStore` |
| `lib/domain/download_worker.dart` | Runs jobs one at a time |
| `lib/domain/media_file_name.dart` | Title → safe file name |
| `lib/domain/media_site.dart` | Link → site whose cookies may be used |
| `lib/infrastructure/ytdlp_process.dart` | `YtDlpProcess` and its channel implementation |
| `lib/infrastructure/ytdlp_args.dart` | Every yt-dlp command line |
| `lib/infrastructure/ytdlp_info_parser.dart` | yt-dlp JSON → `MediaInfo` |
| `lib/infrastructure/ytdlp_error_classifier.dart` | yt-dlp stderr → `MediaFailure` |
| `lib/infrastructure/ytdlp_media_extractor.dart` | `IMediaExtractor` |
| `lib/infrastructure/ytdlp_download_service.dart` | `IMediaDownloader` and progress parsing |
| `lib/infrastructure/ytdlp_updater.dart` | Official release check, download, install |
| `lib/infrastructure/service_download_queue.dart` | `IDownloadQueue` over the Android service |
| `lib/infrastructure/pending_job_store.dart` | Unfinished jobs on disk |
| `lib/infrastructure/site_cookies.dart` | Netscape cookie file and allowed-site list |
| `lib/download_service_main.dart` | Composition root of the headless engine |
| `lib/presentation/widgets/media_options_sheet.dart` | Title, thumbnail, qualities |
| `lib/presentation/widgets/link_notice_banner.dart` | Progress and failure banner with one action |
| `lib/presentation/widgets/downloader_settings_sheet.dart` | Engine version, update, accounts |
| `android/.../YtDlpBridge.kt` | Runs, cancels and installs yt-dlp |
| `android/.../MediaStoreChannel.kt` | Existing save channel, attachable to both engines |
| `android/.../DownloadService.kt`, `DownloadHub.kt`, `DownloadNotification.kt` | Service, UI↔worker relay, notification |

`android/...` is `android/app/src/main/kotlin/com/example/downloader/`.

---

## Stage A — Foundation

### Task 1: Make the share test on the emulator reliable

Run 52078940537 failed on `main` at "the shared video is offered" with the launcher on screen; the identical tree (`1d48ac3`) passed minutes earlier. The cause is unknown. REQUIRED SUB-SKILL: superpowers:systematic-debugging.

**Files:** Modify `.github/scripts/share_smoke_test.py`, `.github/workflows/android.yml`

- [ ] **Step 1:** On failure, print to the job log (artifacts cannot be downloaded from the cloud session): `adb logcat -d -b crash`, the last 200 lines of `adb logcat -d`, and `adb shell dumpsys activity activities | grep -E "ResumedActivity|topResumedActivity"`. Log every coordinate `tap()` presses, with the label under it.
- [ ] **Step 2:** Temporarily run the `smoke` job as a matrix of 6 attempts with `fail-fast: false`. Push. Expected: at least one attempt fails with evidence. If all pass, push the matrix once more; if 12 pass, record that in the commit message and keep only Step 1.
- [ ] **Step 3:** Write the root cause in the commit message and fix it where it is: in the app with a failing Dart test first, or in the script if the test itself taps wrongly. No retries or longer timeouts as a fix.
- [ ] **Step 4:** Push with the matrix still on. Expected: 6 of 6 pass. Remove the matrix, keep the diagnostics.
- [ ] **Step 5:** Commit `fix: make the emulator share test reliable`.

### Task 2: yt-dlp runs inside the app

**Files:**
- Create: `LICENSE` (GPL-3.0 text from gnu.org or the library's `LICENSE`), `android/app/proguard-rules.pro`, `android/app/src/main/res/raw/ytdlp`, `android/ytdlp.sha256`, `YtDlpBridge.kt`, `lib/infrastructure/ytdlp_process.dart`, `lib/presentation/widgets/downloader_settings_sheet.dart`
- Modify: `android/app/build.gradle.kts`, `MainActivity.kt`, `lib/main.dart`, `lib/presentation/browser_page.dart`, `lib/presentation/widgets/address_bar.dart`, `.github/workflows/android.yml`, `.github/scripts/share_smoke_test.py`
- Test: `test/ytdlp_process_test.dart`

**Interfaces — Produces:**
```dart
class YtDlpResult { const YtDlpResult({required this.exitCode, required this.stdout, required this.stderr}); }
abstract class YtDlpProcess {
  Future<YtDlpResult> run(List<String> args, {void Function(String line)? onLine});
  Future<void> cancel();              // stops the run this object started
  Future<String> version();           // real `yt-dlp --version` output, trimmed
  Future<void> install(String path, {required String sha256, required String version});
}
class ChannelYtDlpProcess implements YtDlpProcess { ChannelYtDlpProcess(); }
```
Channel `com.example.downloader/ytdlp`: `run {id, args, streamLines}` → `{exitCode, stdout, stderr}`; native→Dart `onLine {id, line}`; `cancel {id}`; `install {path, sha256, version}`. Install error codes: `CHECKSUM_MISMATCH`, `BUSY`.

- [ ] **Step 1: Failing tests** (mock the method channel):
  - `run returns exit code, output and errors`
  - `lines reach only the run that produced them` — two concurrent runs, `onLine` for id 2 never calls run 1's callback
  - `cancel sends the id of its own run`
  - `a channel failure becomes exit code 1 with its message in stderr`
- [ ] **Step 2:** `flutter test test/ytdlp_process_test.dart` — FAIL, file missing.
- [ ] **Step 3:** Implement `ChannelYtDlpProcess`.
- [ ] **Step 4:** Gradle: add the two dependencies; `packaging { jniLibs { useLegacyPackaging = true; keepDebugSymbols += "**/*.zip.so" } }` (the library executes files from `nativeLibraryDir`). ProGuard:
```
-keep class com.yausername.** { *; }
-keep class com.fasterxml.jackson.** { *; }
-dontwarn java.beans.**
-dontwarn org.w3c.dom.bootstrap.**
```
- [ ] **Step 5:** Commit the official `yt-dlp` 2026.12.12 asset as `res/raw/ytdlp`; the app's resource replaces the library's 2025.11.12 copy. Add `sha256sum -c` against `android/ytdlp.sha256` to the `build` job, before Gradle.
- [ ] **Step 6: `YtDlpBridge`** — `class YtDlpBridge(context: Context, messenger: BinaryMessenger) : MethodCallHandler`, with `fun detach()`. Rules:
  - Calls `YoutubeDL.init` and `FFmpeg.init` once per process, on a background thread, before the first run.
  - Runs `YoutubeDL.execute(YoutubeDLRequest(emptyList()).addCommands(args), id, callback)`; a `YoutubeDLException` becomes `exitCode` 1 with its message as `stderr`; `CanceledException` becomes `exitCode` 130.
  - `BUNDLED = "2026.12.12"`; before `init`, when the version saved in `SharedPreferences` is missing or lower (string compare), delete `noBackupFilesDir/youtubedl-android/yt-dlp` so the bundled copy is unpacked.
  - `install` refuses with `BUSY` while any run is active, verifies SHA-256, then renames over the installed file in one step and saves the version.
  - All channel replies are posted to the main thread.
- [ ] **Step 7:** Address bar gets an `Icons.settings` button, tooltip `Downloader settings`, opening the sheet, which shows `yt-dlp <version>` (or `yt-dlp is not available on this device` on failure).
- [ ] **Step 8:** Smoke test: open the settings and wait for `yt-dlp 2026.12.12`. This proves Python runs on Android. Print the three APK sizes in the build job.
- [ ] **Step 9:** Push; workflow green; record the sizes for the report. Commit `feat: bundle yt-dlp and FFmpeg`.

### Task 3: Update yt-dlp from its official releases

**Files:** Create `lib/infrastructure/ytdlp_updater.dart`, `lib/domain/i_engine_updater.dart`; modify the settings sheet, `lib/main.dart`; test `test/ytdlp_updater_test.dart`

**Interfaces — Consumes** `YtDlpProcess`. **Produces:**
```dart
enum EngineUpdate { updated, alreadyLatest }
abstract class IEngineUpdater { Future<String> version(); Future<EngineUpdate> update(); }
class YtDlpUpdater implements IEngineUpdater { YtDlpUpdater(YtDlpProcess process, {Dio? dio}); }
```
Sources: `https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest` (`tag_name`), then `https://github.com/yt-dlp/yt-dlp/releases/download/<tag>/yt-dlp` and `/SHA2-256SUMS`.

- [ ] **Step 1: Failing tests** (fake Dio adapter as in `test/download_services_test.dart`, fake process):
  - `installs the asset with the checksum of the line ending in "  yt-dlp"` — the sums file also lists `yt-dlp.exe` and `yt-dlp_linux`
  - `the installed version is not downloaded again` → `alreadyLatest`, no asset request
  - `a tag that is not YYYY.MM.DD or YYYY.MM.DD.N is refused`
  - `a missing checksum installs nothing`
  - `the temp file is deleted after success and after failure`
- [ ] **Step 2:** Run — FAIL. **Step 3:** Implement. **Step 4:** Run — PASS.
- [ ] **Step 5:** Sheet button `Update yt-dlp`; results `yt-dlp updated to <version>`, `yt-dlp is up to date`, `Update failed. Check your internet and try again.`, and for `BUSY` `Wait for the current download to finish, then update.` Widget test for each.
- [ ] **Step 6:** Commit `feat: update yt-dlp from its official releases`.

---

## Stage B — YouTube complete

### Task 4: Turn yt-dlp's answer into qualities

**Files:** Create `lib/domain/media_info.dart`, `lib/infrastructure/ytdlp_info_parser.dart`; test `test/ytdlp_info_parser_test.dart`, fixtures `test/fixtures/ytdlp/*.json`

**Interfaces — Produces:**
```dart
enum MediaOptionKind { video, audio }
class MediaOption { const MediaOption({required this.kind, required this.label, required this.container, required this.formatSelector, this.sizeBytes}); }
class MediaInfo { const MediaInfo({required this.title, required this.pageUrl, required this.infoFilePath, required this.options, this.thumbnailUrl, this.duration}); }
class YtDlpInfoParser { static MediaInfo? parseEntry(Map<String, dynamic> entry, {required String infoFilePath}); } // null: nothing downloadable
```

Rules:
- Skip formats that have DRM (`has_drm`), or neither video nor audio (`vcodec` and `acodec` both `none`), or a container other than mp4, m4v, mov, webm, mkv, m4a, mp3, opus, ogg.
- One video option per quality, best first. Quality is the shorter side: 1080×1920 is `1080p`. Append `60` above 30 fps. Without dimensions, use `format_note`, else `format_id`, upper-cased (`HD`, `SD`).
- Within a quality prefer `avc1` video, then higher `tbr`.
- Video without sound is paired with audio chosen by: highest `language_preference`, then m4a, then higher `abr`.
- Selector: `<video>+<audio>/bv*[height<=H]+ba/b[height<=H]/b`; a format that already has sound is `<id>/b[height<=H]/b`. Omit the height parts when the height is unknown.
- Size adds `filesize ?? filesize_approx` of the chosen streams; null when any is missing.
- One audio option when any format has sound: label `Audio only`, container `M4A`, selector `<audio>/ba[ext=m4a]/ba/b`.

- [ ] **Step 1: Fixtures**, hand-written with only the fields above: `youtube.json` (storyboard, 137/248 at 1080, 136 at 720, 140 original with `language_preference` 10, 140-1 dub with -1, 18 progressive), `vertical.json`, `facebook.json` (`sd`, `hd`, no sizes), `drm.json`, `image.json` (`direct`, `jpg`).
- [ ] **Step 2: Failing tests**, one per rule. Exact values: `youtube.json` labels `['1080p', '720p', '360p', 'Audio only']`; first selector `137+140/bv*[height<=1080]+ba/b[height<=1080]/b`; its size is 137's plus 140's; the dub's id appears in no selector; `vertical.json` first label `1080p`; `facebook.json` labels `['HD', 'SD', 'Audio only']` with null sizes; `drm.json` and `image.json` return null.
- [ ] **Step 3:** Run — FAIL. **Step 4:** Implement. **Step 5:** Run — PASS.
- [ ] **Step 6:** Commit `feat: list qualities from yt-dlp`.

### Task 5: Extract a link and explain failures

**Files:** Create `lib/domain/i_media_extractor.dart`, `lib/infrastructure/ytdlp_args.dart`, `ytdlp_error_classifier.dart`, `ytdlp_media_extractor.dart`; test `test/ytdlp_error_classifier_test.dart`, `test/ytdlp_media_extractor_test.dart`

**Interfaces — Consumes** Tasks 2 and 4. **Produces:**
```dart
enum MediaFailure { loginRequired, privateVideo, drmProtected, engineOutdated, liveStream, noSpace, network, unsupported, cancelled, unknown }
class MediaExtractionException implements Exception { const MediaExtractionException(this.failure, [this.detail = '']); }
abstract class IMediaExtractor { Future<List<MediaInfo>> extract(String url); void cancel(); }
class YtDlpArgs { static List<String> extract(String url, {required String cacheDir}); }
MediaFailure classifyYtDlpError(String stderr);
```

Extract command (checked against 2026.12.12):
```
--ignore-config --no-playlist --playlist-items 1 --dump-single-json --socket-timeout 20
--cache-dir <cacheDir>/yt-dlp --extractor-args youtube:formats=dashy -- <url>
```
`dashy` splits YouTube files into pieces, which is what makes `-N` work there.

Classifier: match on the last `ERROR:` line, first rule wins, ignoring case and treating `’` as `'`:

| Text contains | Failure |
|---|---|
| `drm protected` | `drmProtected` |
| `private video`, `video is private`, `registered users who follow this account` | `privateVideo` |
| `sign in to confirm`, `members-only`, `registered users`, `log in to`, `requires authentication`, `without being logged-in`, `redirected to the login page` | `loginRequired` |
| `live event will begin`, `premieres in` | `liveStream` |
| `no space left on device` | `noSpace` |
| `unsupported url`, `no video formats found`, `there is no video in this post` | `unsupported` |
| `name resolution`, `no address associated`, `timed out`, `connection reset`, `network is unreachable` | `network` |
| `confirm you are on the latest version`, `http error 403` | `engineOutdated` |
| anything else | `unknown` |

- [ ] **Step 1: Failing classifier tests** — one real message per row, taken from the yt-dlp 2026.12.12 source, including `Private video. Sign in if you've been granted access to this video` → `privateVideo` and `Sign in to confirm you’re not a bot` → `loginRequired`.
- [ ] **Step 2: Failing extractor tests** (fake process): `the command matches`; `each result's JSON is saved to its own file and infoFilePath points to it`; `a playlist answer returns its entries`; `is_live and is_upcoming throw liveStream`; `an entry with nothing downloadable throws unsupported`, or `drmProtected` when every format has DRM; `cancel makes extract throw cancelled`; `JSON null or garbage throws unknown`; `info files older than 2 days are deleted on the next extract`.
- [ ] **Step 3:** Run — FAIL. **Step 4:** Implement; files go to `<cache>/media/info_<n>.json`. **Step 5:** Run — PASS.
- [ ] **Step 6:** Commit `feat: read video details with yt-dlp`.

### Task 6: Download, merge and audio-only with yt-dlp

**Files:** Create `lib/domain/download_job.dart`, `i_media_downloader.dart`, `media_file_name.dart`, `lib/infrastructure/ytdlp_download_service.dart`; modify `ytdlp_args.dart`, `lib/infrastructure/media_store_gateway.dart`, `lib/domain/download_request.dart` (add `toJson`/`fromJson`); test `test/download_job_test.dart`, `test/media_file_name_test.dart`, `test/ytdlp_download_service_test.dart`

**Interfaces — Produces:**
```dart
sealed class DownloadJob { String get id; String get displayName; Map<String, Object?> toJson(); factory DownloadJob.fromJson(Map<String, Object?> json); }
class DirectDownloadJob extends DownloadJob { DirectDownloadJob({required this.id, required DownloadRequest request}); }
class MediaDownloadJob extends DownloadJob { MediaDownloadJob({required this.id, required this.title, required this.pageUrl, required this.infoFilePath, required this.formatSelector, required MediaOptionKind kind}); }
class MediaProgress { const MediaProgress.downloading(double fraction); const MediaProgress.merging(); }
abstract class IMediaDownloader {
  Future<String> download(MediaDownloadJob job, {required void Function(MediaProgress) onProgress}); // temp path; throws MediaExtractionException
  void cancel();
  Future<void> discard(MediaDownloadJob job); // removes its partial files
}
String mediaFileName(String title, String extension);
static List<String> YtDlpArgs.download(MediaDownloadJob job, {required String cacheDir, required String outputDir, required bool infoExists});
```

Download command:
```
--ignore-config --no-playlist -f <selector> -N 4 --no-mtime --newline --socket-timeout 20
--cache-dir <cacheDir>/yt-dlp --extractor-args youtube:formats=dashy
--progress-template download:VDL|%(progress.status)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(info.format_id)s
--progress-template postprocess:VPP|%(progress.status)s|%(progress.postprocessor)s
-o <outputDir>/media.%(ext)s
video: --merge-output-format mp4/webm/mkv      audio: -x --audio-format m4a
last:  --load-info-json <infoFilePath>  when that file exists, else  -- <pageUrl>
```
`outputDir` is `<cache>/media/<job id>/`, kept after a failure so a retry continues from the `.part` files. With `--load-info-json`, yt-dlp reads the page again by itself when links have expired.

Progress: `NA` means unknown. One stream fills 0–1; with two, the first fills 0–0.95 and the second 0.95–1. The value never goes down. `VPP|started|Merger` and `VPP|started|ExtractAudio` report `merging`.

- [ ] **Step 1: Failing tests:**
  - jobs: both kinds survive `toJson` → `jsonEncode` → `fromJson`, including `DownloadRequest.headers`
  - names: `mediaFileName('a/b:c?', 'mp4')` is `a_b_c_.mp4`; newlines become spaces; empty gives `video.mp4`; **100 emoji plus `.mp4` is at most 200 UTF-8 bytes, valid, and keeps the extension**; leading dots are removed
  - command: video, audio, and **missing info file uses the page address**
  - progress: `NA` totals; two streams; never decreasing; merging
  - result: returns the only `media.*` file that is not `.part`/`.ytdl`; none found throws `unknown`
  - **`No space left on device` throws `noSpace`, and `discard` leaves no folder behind**
  - cancel throws `cancelled` and removes the folder
- [ ] **Step 2:** Run — FAIL. **Step 3:** Implement. `_mimeTypeFor` also learns `.m4a` → `audio/mp4`, `.mp3` → `audio/mpeg`, `.opus`/`.ogg` → `audio/ogg`, `.mkv` → `video/x-matroska`. **Step 4:** Run — PASS.
- [ ] **Step 5:** Commit `feat: download and merge with yt-dlp`.

### Task 7: One download queue for everything

**Files:** Create `lib/domain/download_snapshot.dart`, `i_download_queue.dart`, `download_worker.dart`, `lib/infrastructure/pending_job_store.dart`, `lib/infrastructure/in_process_download_queue.dart`; modify `browser_page.dart`, `lib/main.dart`, `test/share_flow_test.dart` (only `pumpPage`'s constructor call); test `test/download_worker_test.dart`, `test/pending_job_store_test.dart`

**Interfaces — Produces:**
```dart
enum DownloadPhase { queued, downloading, merging, saving, done, failed, cancelled }
class DownloadSnapshot { const DownloadSnapshot({required this.jobId, required this.name, required this.phase, this.progress, this.waiting = 0, this.message}); } // message: saved path, or error text; has toJson/fromJson
abstract class IPendingJobStore { Future<List<DownloadJob>> load(); Future<void> save(List<DownloadJob> jobs); }
abstract class IDownloadQueue {
  Stream<DownloadSnapshot> get snapshots;          // repeats the latest to a new listener
  Future<void> enqueue(DownloadJob job);
  Future<void> cancel(String jobId);
  Future<List<DownloadJob>> takeInterrupted();     // unfinished jobs of a stopped service, once
}
class DownloadWorker {
  DownloadWorker({required DownloadVideoUseCase direct, required IMediaDownloader media, required IStorageGateway storage, required IPendingJobStore pending, required void Function(DownloadSnapshot) onSnapshot, required void Function() onIdle});
  Future<void> add(DownloadJob job);
  void cancel(String jobId);
}
```
`BrowserPage` takes `IDownloadQueue downloadQueue` in place of `downloadUseCase`.

Direct jobs go through `DownloadVideoUseCase` unchanged. For yt-dlp jobs the worker saves the temp file itself, as `mediaFileName(job.title, <extension of the temp file>)`, then calls `discard`.

Failure text shown for yt-dlp jobs: `noSpace` → `Not enough free space on this phone.`; `network` → `No connection to the site. Check your internet and try again.`; `engineOutdated` → `The site refused the download. Updating yt-dlp usually fixes it.`; others → yt-dlp's last error line without `ERROR:`.

- [ ] **Step 1: Failing worker tests:** `jobs run one at a time in order`; **`a job added during a download waits, and the running one reports waiting: 1`**; `cancelling a waiting job never starts it`; `cancelling the running job starts the next`; `cancel is ignored while saving`; `a failed job does not stop the next`; `progress is reported only when the whole percent changes`; `a job is stored before it starts and removed when done, failed or cancelled`; `onIdle fires once, after the last job is removed from the store`; `kWebPageInsteadOfVideo reaches the snapshot message unchanged`.
- [ ] **Step 2: Failing store tests:** round trip; missing or corrupt file loads as empty.
- [ ] **Step 3:** Run — FAIL. **Step 4:** Implement; `InProcessDownloadQueue` wraps a worker in the same isolate. **Step 5:** Run — PASS.
- [ ] **Step 6:** Rewire `BrowserPage` to follow snapshots. Every existing test in `share_flow_test.dart` passes with its assertions unchanged. New tests: `a download already running is shown when the page opens`; `a second download can be started while one runs` (the download button stays visible).
- [ ] **Step 7:** Commit `refactor: run all downloads through one queue`.

### Task 8: Downloads survive closing the app

**Files:** Create `DownloadService.kt`, `DownloadHub.kt`, `DownloadNotification.kt`, `MediaStoreChannel.kt`, `lib/download_service_main.dart`, `lib/infrastructure/service_download_queue.dart`; move `in_process_download_queue.dart` to `test/support/`; modify `MainActivity.kt`, `AndroidManifest.xml`, `lib/main.dart`, `media_store_gateway.dart`, `browser_page.dart`, smoke test; test `test/service_download_queue_test.dart`

**Interfaces — Consumes** Task 7. **Produces** channels:
- `com.example.downloader/downloads` (UI): `enqueue {job}`, `cancel {id}`, `isRunning`; events on `com.example.downloader/download_events` as snapshot JSON, latest first on listen.
- `com.example.downloader/download_worker` (service engine): to Dart `add {job}`, `cancel {id}`; from Dart `ready`, `snapshot {json}`, `idle`.
- `@pragma('vm:entry-point') Future<void> downloadServiceMain()`; `lib/main.dart` exports it so it is compiled in.

Android rules:
- Manifest: `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, `POST_NOTIFICATIONS`; service `exported="false"`, `foregroundServiceType="dataSync"`, `stopWithTask="false"`.
- `onStartCommand` calls `startForeground` first, then creates the `FlutterEngine` if needed. Jobs wait until `ready`. Returns `START_NOT_STICKY`.
- On `idle`: `stopSelfResult(<last start id delivered>)`, so a job arriving at that moment keeps the service alive.
- `MediaStoreChannel` and `YtDlpBridge` attach to both engines. Saving runs on the service's engine, never the activity's.
- Notification built with the framework `Notification.Builder`, channel `downloads`, importance low: file name, `42%` / `Merging…` / `Saving…`, plus ` · 1 waiting`; `Cancel` action except while saving; tapping opens the app. Afterwards a dismissible `Saved to Downloads` or `Download failed`.

- [ ] **Step 1: Failing queue tests** (mock channels, injected permission callbacks): `enqueue sends the job JSON`; `events become snapshots`; `takeInterrupted returns stored jobs only when the service is not running, and only once`; **`a refused notification permission still downloads`**; `a refused storage permission on Android 9 and older throws "Storage permission denied"`.
- [ ] **Step 2:** Run — FAIL. **Step 3:** Implement the Dart side. Permissions are requested in `ServiceDownloadQueue.enqueue`, because the service has no activity; `MediaStoreGateway._saveLegacy` checks `Permission.storage.status` before requesting. **Step 4:** Run — PASS.
- [ ] **Step 5:** Implement the Kotlin side.
- [ ] **Step 6:** On opening, each interrupted job shows `<name> did not finish` with a `Retry` action that enqueues it again. Widget test.
- [ ] **Step 7: Emulator tests.** Grant `POST_NOTIFICATIONS` with `pm grant`. Serve an 8 MB file at about 400 KB/s:
  - start it, wait for the notification, close the app with `am stack remove <task id>`, assert the activity is gone, then assert the saved file's SHA-256
  - start it, close the app, reopen it, assert the progress bar shows
  - start it, press `Cancel` in the notification shade, assert that no file was saved and the notification is gone
- [ ] **Step 8:** Push; workflow green. Commit `feat: keep downloading after the app is closed`.

### Task 9: Shared links open the quality sheet

**Files:** Create `media_options_sheet.dart`, `link_notice_banner.dart`; modify `browser_page.dart`, `lib/main.dart`, smoke test, `android.yml` (`apt-get install -y ffmpeg` in `smoke`); test `test/media_link_flow_test.dart`

**Interfaces — Consumes** `IMediaExtractor`, `IDownloadQueue`, `IEngineUpdater`. `BrowserPage` gains `IMediaExtractor? mediaExtractor`; null keeps today's behaviour, so the existing tests stay as they are.

Flow in `_openLink`:
- Direct video link → unchanged.
- Otherwise cancel any earlier extraction, show `Getting video details…` with the action `Open in browser`, and call `extract`.
- Success → sheet: thumbnail (hidden if it fails to load), title, duration, one row per option such as `1080p · MP4 · 84.2 MB`, without the size when unknown. Tapping a row enqueues a `MediaDownloadJob`.
- Failure → `_openPage(url)` plus the banner below. `drmProtected` and `liveStream` show the banner only. `cancelled` does nothing.

| Failure | Banner | Action |
|---|---|---|
| `loginRequired` | `This video needs you to sign in.` | — (Task 11) |
| `privateVideo` | `This video is private. Only accounts that were given access can download it.` | — (Task 11) |
| `drmProtected` | `This video is DRM-protected and can't be downloaded.` | — |
| `engineOutdated` | `yt-dlp could not read this page. Updating yt-dlp usually fixes it.` | `Update` (updates, then extracts again) |
| `liveStream` | `Live streams can't be downloaded. Try again after the stream ends.` | — |
| `noSpace` | `Not enough free space on this phone.` | — |
| `network` | `No connection to the site. Check your internet and try again.` | `Retry` |
| `unsupported`, `unknown` | none | — |

- [ ] **Step 1: Failing widget tests:** each row of the table, including whether the page opens; success shows title and rows; the audio row enqueues `MediaOptionKind.audio`; `Open in browser` cancels and opens the page; a direct `.mp4` never calls the extractor; **a second share while the first is extracting shows only the second's sheet**; typing in the address bar never extracts.
- [ ] **Step 2:** Run — FAIL. **Step 3:** Implement. **Step 4:** Run — PASS, existing tests untouched.
- [ ] **Step 5: Emulator test with real merging.** On the runner, make a 20 s DASH video (720p and 360p H.264 plus a separate AAC track) and a page whose JSON-LD `VideoObject` has an Arabic name, a `thumbnailUrl` and `contentUrl` pointing to the manifest. Share `http://10.0.2.2:<port>/watch.html`; assert the title and `720p`; download it; `adb pull`; `ffprobe` finds one 720-line video stream and one audio stream. Repeat with `Audio only`: exactly one AAC stream. Repeat the first while closing the app mid-download. Share a page without video: the browser opens it.
- [ ] **Step 6:** Push; workflow green. Commit `feat: choose quality for shared links`.

### Task 10: YouTube hand-off — CHECKPOINT

**Files:** Modify `AGENTS.md`, `.github/workflows/android.yml`

- [ ] **Step 1:** Add a `workflow_dispatch`-only job, `continue-on-error: true`, that shares one public YouTube link into the APK on the emulator and downloads 360p. YouTube may refuse GitHub's addresses; report the outcome as seen, never as proof that phones fail or work.
- [ ] **Step 2:** Update `AGENTS.md`: scope, dependencies and GPL-3.0, structure, the two engines, background rules, the bundled-version bump steps (binary, checksum, `BUNDLED`), and the new tests.
- [ ] **Step 3:** superpowers:requesting-code-review on the branch; fix what holds up.
- [ ] **Step 4:** Open a **draft** pull request to `main`: tested, not tested, APK sizes, GPL-3.0. Do not merge.
- [ ] **Step 5:** Send the owner, in Arabic: the link to the workflow run's `downloader-apk` artifact, which APK to pick, that the older copy must be uninstalled first (CI signs with a temporary key), the battery setting for Xiaomi/Oppo-like phones, and this checklist: normal video 1080p, 4K, a Short, audio only, closing the app mid-download, cancelling from the notification, an age-restricted video, a private video, updating yt-dlp.
- [ ] **Step 6: STOP.** Continue only after the owner reports that YouTube works. Fix what they report first, each with a failing test.

---

## Stage C — Accounts and the other sites

### Task 11: Use my account, per site

**Files:** Create `lib/domain/media_site.dart`, `lib/infrastructure/site_cookies.dart`; modify `i_media_extractor.dart`, `download_job.dart`, `ytdlp_args.dart`, extractor, download service, `browser_page.dart`, settings sheet, both composition roots; test `test/media_site_test.dart`, `test/site_cookies_test.dart`, additions to the flow tests

**Interfaces — Produces:**
```dart
class MediaSite { final String name; final String cookieUrl; final String cookieDomain; static MediaSite? of(String url); }
class SiteCookies {
  Future<File?> writeFor(MediaSite site);   // null when the site has no cookies
  Future<Set<String>> allowedSites(); Future<void> allow(MediaSite site); Future<void> revoke(String name);
}
```
`IMediaExtractor.extract(String url, {bool useAccount = false})`; `MediaDownloadJob.useAccount`, default false; both commands take `cookieFile` → `--cookies <file>`.

Sites: `youtube.com`, `youtu.be` → `.youtube.com`; `instagram.com` → `.instagram.com`; `facebook.com`, `fb.watch` → `.facebook.com`; `pinterest.*`, `pin.it` → `.pinterest.com`; anything else → that exact host only, no subdomains. Matching is on the host with a dot boundary: `notyoutube.com` is not YouTube.

- [ ] **Step 1: Failing tests:** the site table and `notyoutube.com`; the file starts with `# Netscape HTTP Cookie File` and each line is `domain, TRUE|FALSE, /, TRUE, 0, name, value` joined by tabs; names or values with tabs or newlines are skipped; no other site's cookies are read; the file is deleted after success, failure and cancel; without permission no `--cookies` is passed; the job stores `useAccount` but never a cookie.
- [ ] **Step 2: Failing flow tests:** the `loginRequired` and `privateVideo` banners gain `Use my account`; login copy becomes `This video needs you to sign in. Sign in on the page below, then tap Use my account.`; tapping it remembers the site and extracts again with the account; later links to that site use it directly; with no cookies it says `Sign in on the page below first.`; for YouTube a dialog first says `YouTube may suspend accounts used with download tools. Consider using a second account.` with `Cancel` and `Continue`; settings list allowed sites with a remove button.
- [ ] **Step 3:** Run — FAIL. **Step 4:** Implement. **Step 5:** Run — PASS; workflow green.
- [ ] **Step 6:** Commit `feat: optional sign-in per site`.

### Task 12: Instagram — CHECKPOINT

**Files:** Modify `ytdlp_args.dart`, extractor, options sheet; add tests

- [ ] **Step 1: Failing tests:** Instagram links use `--playlist-items 1:20`, others stay at `1`; a post with several videos shows each with its own title and qualities, and each downloads its own `infoFilePath`; image entries in such a post are skipped; `Instagram sent an empty media response. Check if this post is accessible in your browser without being logged-in` → `loginRequired`.
- [ ] **Step 2:** FAIL → implement → PASS → workflow green → commit `feat: Instagram posts with several videos`.
- [ ] **Step 3:** Send an APK and checklist: public reel, post with several videos, story and private account after signing in. **STOP** for the result.

### Task 13: Facebook — CHECKPOINT

- [ ] **Step 1: Failing tests:** `No video found. Check if this post is accessible in your browser without being logged-in` → `loginRequired`; an error containing `impersonat` → `unknown`, so the browser takes over; tracking parameters `mibextid` and `fbclid` survive unchanged in the address given to yt-dlp.
- [ ] **Step 2:** FAIL → implement → PASS → workflow green → commit `feat: Facebook errors fall back to the browser`.
- [ ] **Step 3:** APK and checklist: public video, reel, `fb.watch` link, group video after signing in. **STOP** for the result.

### Task 14: Pinterest and the rest — CHECKPOINT

- [ ] **Step 1: Failing tests:** a pin with only an image → `unsupported`, and the page opens; HLS formats without sizes show no size.
- [ ] **Step 2:** FAIL → implement → PASS → workflow green → commit `feat: Pinterest videos`.
- [ ] **Step 3:** APK and checklist: video pin, `pin.it` link, image pin, plus TikTok, X and Vimeo as samples of other sites. **STOP** for the result.

### Task 15: Final report

- [ ] **Step 1:** superpowers:verification-before-completion, then a whole-branch review.
- [ ] **Step 2:** Update `AGENTS.md` and the pull request; mark it ready.
- [ ] **Step 3:** Report in Arabic: what was tested by unit tests, on the emulator, and by the owner on a phone; what was not; final APK sizes; the APK link and install steps. Ask before merging, and whether to raise `version` for a new release.
