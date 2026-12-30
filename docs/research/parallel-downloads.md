# Parallel downloads, pause and resume

Checked on 2026-12-29 against youtubedl-android 0.18.1 and the bundled yt-dlp 2026.12.12. "Test" means a run of the bundled yt-dlp on a Linux computer against a small local server. **Nothing here was run on a phone.**

## Answer

- **How many at once:** default **2**, maximum **3**, with a setting from 1 to 3. Use 1 on phones that Android calls low-memory (`isLowRamDevice`). This is a judgement from what similar apps ship. No source gives an official safe number.
- **Cancel exactly one:** the library and `YtDlpBridge.kt` can already do it. The Dart services cannot, because each one remembers a single running download.
- **Pause and resume:** yes for all three kinds while a file is *downloading*. No while it is *merging* or *saving*.

| Kind | Pause | Resume | Cost |
|---|---|---|---|
| yt-dlp | Stop the process, keep the folder | Run the same job again; it continues, and reads the page again if links expired | Small |
| Direct file | Stop the request, keep the temp file | `Range` request; only if the server supports it and the link still works | Medium |
| HLS | Stop, keep finished segments | Skip the segments already on disk; only if the playlist link still works | Medium |

- **A bug found on the way, in version 1.0.0** (fixed after this research, on the same branch): when the connection drops or a link expires in the middle of a split download, yt-dlp **sometimes** skips the missing pieces and exits with 0, and the app then saves a **cut video as "Saved"**. Adding `--abort-on-unavailable-fragments` to `ytdlp_args.dart` fixed it in every test (section 5).

## 1. Several yt-dlp processes, and cancelling one

**Library: yes.** The source file inside the Maven package is the same as the GitHub tag 0.18.1.

- Each run starts its own process. A shared map keeps each process by id, and only a repeated id is refused ([source][lib-exec]). `execute` takes no lock; only `init` does.
- `destroyProcessById(id)` stops that one process ([L124][lib-destroy]). Seal runs up to 3 tasks on an older version of this library (0.17.3).

**Bridge: yes.** Runs use a thread pool with no upper limit (`YtDlpBridge.kt:101`). The lock covers only setup and counters, not the run (`:135-139`, `:145`). `cancel` stops one id, also when its process is still starting (`:163-171`). Ids are unique across both Flutter engines (`ytdlp_process.dart:59-61`).

- **FFmpeg survives a cancel.** The library looks for child processes with `pstree -p <id>`, but passes our text id, not the process number ([L142-L152][lib-children]), so it cannot find FFmpeg. Test: after yt-dlp was stopped during a sound conversion, FFmpeg still ran 8 seconds later. A normal merge ends quickly; a conversion to m4a can run on and use CPU. YTDLnis notes the same problem on Android and stops the children itself, by reading `/proc` ([source][ytdlnis-tree]).
- A yt-dlp update is refused while any run is active (`YtDlpBridge.kt:175`). With more downloads this happens more often.
- Sharing one yt-dlp cache folder is safe: files get a temporary name first, then are renamed (`write_json_file` in yt-dlp). Test: 3 runs at once gave 3 correct files.

## 2. Do sites slow down or block?

- The yt-dlp wiki gives YouTube limits per hour, not per connection: about **300 videos/hour** (~1000 page requests) without login, about 2000 with an account. Above that comes "This content isn't available, try again later", and it advises 5–10 seconds between downloads ([wiki][wiki-limit]).
- For other sites, HTTP 429 or 402 means the site is blocking the IP address for overuse ([FAQ][wiki-429]).
- Our downloads start from the saved info file (`ytdlp_args.dart:74-76`), so a normal download asks YouTube for **no page again**. Two at once does not use the hourly limit faster; reading many links quickly does.
- **Not found:** any yt-dlp maintainer statement on a safe number of connections, or proof that `-N 4` times 2 is or is not slowed. One user in [issue 17395][i17395] queued several videos and about half failed with 403, but the maintainers tied that report to a token plugin, not to parallel downloads.

| App | Downloads at once | Pieces per download | Connections by default |
|---|---|---|---|
| This app today | 1 | 4 | 4 |
| Seal | 3, fixed ([source][seal-max]) | 8 ([source][seal-n]) | up to 24 |
| YTDLnis | 1, up to 10 ([source][ytdlnis-pref]) | 1, up to 25 | 1 |
| NewPipe | 1, because "limit queue" is on ([source][np-queue]) | 3 threads ([source][np-threads]) | 3 |
| **Proposed** | **2, up to 3** | 4 | 8, up to 12 |

Two of the three apps start with 1, so 2 is a middle choice. If a site answers 429 or "try again later", stop starting new jobs for a while. `ytdlp_error_classifier.dart` does not know these two messages yet.

## 3. Memory, CPU and Android's limits

| Measured on a computer (not a phone) | Memory | CPU |
|---|---|---|
| One yt-dlp with `-N 4` (same with three at once) | 55–68 MB | under 1 s for an 8 MB file |
| FFmpeg joining a 150 MB video with sound, no conversion | 55 MB | 0.2 s |
| FFmpeg turning 30 minutes of sound into m4a | 56 MB | 17 s on one core |

- Rough guess for the phone: 2 jobs that both merge need about 250 MB on top of the app. Real YouTube pages may need more. **Unverified.**
- **32 child processes:** the limit is real, and still 32 in Android's main source ([source][a-32]). It counts the child processes of **all apps together** and removes extra ones starting with the least important apps ([source][a-trim]). We use 1 process per download, 2 while merging, plus 1–2 while reading a link: **about 8 at most with 3 downloads**. Our foreground service also ranks us above background apps.
- Android also stops child processes that use too much CPU, but only when the app's state is "home" or lower ([source][a-cpu]). A foreground service is above that.
- **6-hour limit:** apps that target Android 15 or higher get 6 hours per day of `dataSync` work in the background ([docs][a-fgs]). We target 34, so it does not apply yet. When it does, pause gives a clean way to stop.
- **Storage:** each job needs room for its pieces, the merged file and the copy in Downloads, so about twice the video size at the end. Two jobs need this twice. Saving already runs one file at a time (`MediaStoreChannel.kt:20`).

## 4. What assumes one running job

| File | What blocks parallel jobs | Size |
|---|---|---|
| `lib/domain/download_worker.dart` | One `_running` (:42), one loop that takes the first job (:86-91), `cancel` calls shared services (:64-69), `_report` only knows the running job (:203-216). Needs a map of runs, a limit, and paused jobs that do not keep the service alive | **Large** |
| `lib/domain/download_snapshot.dart` | No "waiting" or "paused" phase (:4-28); `waiting` is a number on the running job (:70) | Small |
| `lib/domain/i_download_queue.dart` | No `pause` or `resume`; a new listener gets one download (:19). `takeInterrupted` hands jobs out and forgets them (:28-30), which would lose paused jobs | Medium, with `service_download_queue.dart` |
| `lib/infrastructure/pending_job_store.dart` | Stores bare jobs. Needs a state (waiting, paused, failed) and progress. Must still read old files | Small |
| `lib/domain/download_video_use_case.dart` | `cancel()` stops whatever runs and one counter is shared (:55, :203-208) | Small |
| `dio_download_service.dart` | One `_cancelToken`, overwritten by the next download (:22, :38), so the first can no longer be cancelled | Small |
| `hls_download_service.dart` | Same (:29, :57). `download` already accepts its own token (:52), but nobody passes one | Small |
| `ytdlp_download_service.dart` | `cancel()` stops every run of the object (:72-75), then deletes the folder (:59-61). Pause needs "stop but keep" | Small |
| `DownloadHub.kt` | Remembers one state, `latest` (:26, :68, :74). Needs one per job | Small |
| `DownloadService.kt` | One `lastPhase`, `lastShownAt` and `delayedUpdate` (:46-48); any ended job clears them (:161-164) | Medium |
| `DownloadNotification.kt` | One ongoing notification (:111). **All Cancel buttons share one `PendingIntent`** (:102-107) | Medium |
| `lib/presentation/browser_page.dart` | One `_download` (:154), a start placeholder only when nothing runs (:826), cancel without choosing a job (:903-907), one progress bar (:1105-1108) | Medium; more with the downloads screen |

**Is cancel per job possible? Yes, and cheaply.** Give every job its **own** `DownloadVideoUseCase`, `DioDownloadService`, `HlsDownloadService` and `YtDlpDownloadService`, made by a small factory in `download_service_main.dart:34-46`. Then `cancel()` means "this job", and `IFileDownloader`, `IHlsDownloader` and `IMediaDownloader` keep their shape. `ChannelYtDlpProcess` is already built to be used side by side (`ytdlp_process.dart:50`).

**Traps**

- Temp names use the clock in milliseconds (`dio_download_service.dart:50`, `hls_download_service.dart:60-61`). Two jobs that start together can get the **same file**. Use the job id.
- Android treats two `PendingIntent`s that differ only in extras as the same one ([docs in source][a-pi]). With two notifications, both Cancel buttons would cancel the newest job. Give each its own request code or data URI.
- Android drops notification updates above 5 per second for the whole app ([source][a-rate]). Three jobs at 2 per second each is too many. Share one limit across all jobs, or show one summary notification.

## 5. Pause and resume

**yt-dlp: cheap**

- Continuing is on by default ([options][yt-continue]). Whole files continue with `Range` ([source][yt-http]). Split downloads store the number of the last finished piece in a `.ytdl` file ([source][yt-frag]).
- After a failure the app already keeps the folder and Retry uses the same job id (`ytdlp_download_service.dart:57-63`, `browser_page.dart` `_showWithRetry`). Pause is the same path, started by the user. YTDLnis does exactly this: it stops the process and marks the item paused ([source][ytdlnis-pause]).
- Expired links: with an info file, yt-dlp reads the page again after a download error ([source][yt-info]). But by default a missing piece is **not** an error, except the first one ([source][yt-skip], [dash.py][yt-dash]).

| Test: 40 pieces, 8.0 MB | Options of 1.0.0 | With `--abort-on-unavailable-fragments` |
|---|---|---|
| Stopped, then continued, link still valid | Correct file | Correct file |
| Stopped, then continued, link expired | **6.2 MB, exit 0** | Page read again, correct file (3 of 3) |
| Server gone in the middle, no pause at all | **3.4 MB, exit 0** | Exit 1, pieces kept for later |

This does not happen every time. A second test ran the app's exact options 25 times against a server that failed half-way (403, 404, dropped connection, or gone): **4 runs ended with exit 0 and half a file**, the other 21 ended with an error. With `--abort-on-unavailable-fragments`, all 25 runs ended with an error and kept the pieces. Today's options also gave a confusing "No such file" error in some runs.

- Two rare problems remain. If the process dies while writing `.ytdl`, that file is damaged and yt-dlp starts over but **adds to the old file** (test: 13.0 MB, exit 0). If it dies between writing a piece and writing its number, the piece should be written twice (from reading the code, not tested). Before resuming, delete the `.part` and `.ytdl` files if `.ytdl` cannot be read.
- Old job folders are deleted after 2 days, at the next link reading (`ytdlp_media_extractor.dart:21`, `:139-150`), and Android may empty the cache folder itself. Paused jobs must be left out of that cleanup, and are safer outside the cache folder.

**Direct file: medium**

- Today the temp file is deleted on every error and cancel (`dio_download_service.dart:87`, `:93`), and Dio deletes it too unless `deleteOnError: false`. Dio 5.11.1 can add to a file with `FileAccessMode.append` ([source][dio]), but progress then starts from 0, so the old size must be added.
- To do it safely: save the `ETag` or `Last-Modified`, send `Range` with `If-Range`, and continue only on 206 with the right `Content-Range`. On 200, start over. NewPipe checks a renewed link in this way ([source][np-recover]).
- **Impossible without the user:** renewing an expired link. The job keeps the file's address, not the page's (`download_request.dart`). Show "Link expired, open the page again".

**HLS: medium**

- Each segment is its own file (`hls_download_service.dart:276`), which suits resuming, but the folder is always deleted at the end (`:165`). Keep it under the job id, and write each segment under a temporary name first, so a half-written one is never trusted.
- Resume must fetch the playlist again and check that the segments are the same. If the list changed, start over. An expired playlist link has the same limit as a direct file.

**Not worth doing:** pause while merging (small gain, and the old FFmpeg could write to the same file as the new one) and pause while saving (the copy cannot be interrupted).

**Suggested order:** (1) `--abort-on-unavailable-fragments` with a test (done); (2) own services and temp names per job, and stop FFmpeg on cancel; (3) worker, snapshots, hub and notification for several jobs; (4) pause for yt-dlp, then direct files and HLS. Steps 2–4 change Kotlin code and domain interfaces, which `AGENTS.md` allows only with approval.

## Open risks (unverified)

- Memory, heat and speed of 2–3 downloads on a real mid-range phone. Measure before allowing 3.
- Whether YouTube slows 8–12 connections from one home IP address.
- The tests used a computer, a plain test server and Linux's normal stop signal. One early resume run ended with an error (not a cut file) because the test server answered a continued piece wrongly. So cancel on a phone, and how YouTube answers a continued piece, still need a real test.
- How long YouTube links stay valid: about 6 hours is often said, but no primary source was found.

[lib-exec]: https://github.com/yausername/youtubedl-android/blob/0.18.1/library/src/main/java/com/yausername/youtubedl_android/YoutubeDL.kt#L177-L261
[lib-destroy]: https://github.com/yausername/youtubedl-android/blob/0.18.1/library/src/main/java/com/yausername/youtubedl_android/YoutubeDL.kt#L124-L140
[lib-children]: https://github.com/yausername/youtubedl-android/blob/0.18.1/library/src/main/java/com/yausername/youtubedl_android/YoutubeDL.kt#L142-L152
[seal-max]: https://github.com/JunkFood02/Seal/blob/dc3ddca9115bb3ad86635d6fe1d58a41559670a6/app/src/main/java/com/junkfood/seal/download/DownloaderV2.kt#L43
[seal-n]: https://github.com/JunkFood02/Seal/blob/dc3ddca9115bb3ad86635d6fe1d58a41559670a6/app/src/main/java/com/junkfood/seal/util/PreferenceUtil.kt#L226
[ytdlnis-tree]: https://github.com/deniscerri/ytdlnis/blob/1903dfd5e1dcb694b82b0623fc9d1ed6ae68bea3/app/src/main/java/com/deniscerri/ytdl/core/RuntimeManager.kt#L370-L408
[ytdlnis-pref]: https://github.com/deniscerri/ytdlnis/blob/1903dfd5e1dcb694b82b0623fc9d1ed6ae68bea3/app/src/main/res/xml/downloading_preferences.xml#L122-L140
[ytdlnis-pause]: https://github.com/deniscerri/ytdlnis/blob/1903dfd5e1dcb694b82b0623fc9d1ed6ae68bea3/app/src/main/java/com/deniscerri/ytdl/database/viewmodel/DownloadViewModel.kt#L911-L924
[np-queue]: https://github.com/TeamNewPipe/NewPipe/blob/06b03fd4f8df8d586a21b30e359d9353399c4333/app/src/main/res/xml/download_settings.xml#L74-L80
[np-threads]: https://github.com/TeamNewPipe/NewPipe/blob/06b03fd4f8df8d586a21b30e359d9353399c4333/app/src/main/java/org/schabi/newpipe/download/DownloadDialog.java#L318
[np-recover]: https://github.com/TeamNewPipe/NewPipe/blob/06b03fd4f8df8d586a21b30e359d9353399c4333/app/src/main/java/us/shandian/giga/get/DownloadMissionRecover.java#L186-L215
[wiki-limit]: https://github.com/yt-dlp/yt-dlp/wiki/Extractors#this-content-isnt-available-try-again-later
[wiki-429]: https://github.com/yt-dlp/yt-dlp/wiki/FAQ#http-error-429-too-many-requests-or-402-payment-required
[i17395]: https://github.com/yt-dlp/yt-dlp/issues/17395
[yt-continue]: https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/options.py#L1465-L1468
[yt-http]: https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/downloader/http.py#L59-L147
[yt-frag]: https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/downloader/fragment.py#L147-L216
[yt-skip]: https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/downloader/fragment.py#L432-L482
[yt-dash]: https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/downloader/dash.py#L68
[yt-info]: https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/YoutubeDL.py#L3725-L3745
[a-32]: https://github.com/aosp-mirror/platform_frameworks_base/blob/main/services/core/java/com/android/server/am/ActivityManagerConstants.java#L229
[a-trim]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android14-release/services/core/java/com/android/server/am/PhantomProcessList.java#L418-L466
[a-cpu]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android14-release/services/core/java/com/android/server/am/ActivityManagerService.java#L16133-L16167
[a-rate]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android14-release/services/core/java/com/android/server/notification/NotificationManagerService.java#L7229-L7243
[a-pi]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android14-release/core/java/android/app/PendingIntent.java#L97-L116
[a-fgs]: https://developer.android.com/develop/background-work/services/fgs/timeout
[dio]: https://github.com/cfug/dio/blob/dio_v5.11.1/dio/lib/src/dio/dio_for_native.dart#L29-L135
