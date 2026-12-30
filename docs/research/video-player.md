# Research: which video player fits this app?

Checked on 2026-12-29 by reading package files, source code and Android docs. **Nothing was compiled or run on a phone.**
"Inferred" = my conclusion from the code or docs. "Unverified" = I could not check it.
Subtitles are left out on purpose.

## Answer

**Use AndroidX Media3 (ExoPlayer) 1.11.2 directly, in a small native part of the app:** a `PlaybackService` that owns the player, and a `PlayerActivity` that shows it. Flutter only sends "open this file" over a method channel. No new pub package.

Why:

- Lock-screen audio needs the player inside a service. Android's docs say to do this with `MediaSessionService`, which also makes the media notification by itself ([docs][bg]).
- Android 17 silences background audio from apps without a foreground service, whatever their `targetSdk`, and recommends this same component ([docs][a17]).
- A separate player activity means only the video goes into Picture-in-Picture (PiP). The browser and the downloads list stay usable. Android's docs recommend a single playback activity ([docs][pip]).
- It adds no `.so` files, so nothing can clash with yt-dlp's FFmpeg.
- It does not touch the app's two Flutter engines, which break or complicate several plugins (see "Why not the others").

The cost: the player screen is Android UI, not Flutter. Colours, icons and buttons can be changed, but it will not be drawn by the same code as the rest of the app. The Kotlin code can only be proven in CI.

**Runner-up: `video_player` + `audio_service` + `floating`**, with our own Flutter controls or `chewie`. Choose it if the player screen must be Flutter, or must play inside another Flutter page. It needs three or four packages, changes `MainActivity`'s engine, and PiP shrinks the whole app.

## Comparison

| Option | Latest (date) | Licence | Added size, arm64 / armv7 | Screen-locked audio + media controls | PiP | `content://` | SDK needs |
|---|---|---|---|---|---|---|---|
| **Media3 native** | [1.11.2 (2026-12-15)][m3notes] | [Apache-2.0][m3lic] | Code only, no `.so`; MB unverified | Yes, [built in][bg] | Yes, own activity | [Yes][dds] | [min 23, compile 36][m3toml] |
| **video_player** (+ chewie UI) | [2.14.1 (2026-10-02)][vp]; chewie [1.18.1 (2026-11-17)][chewie] | BSD-3; MIT | Media3 1.9.2 code only; MB unverified | [Not offered][vp181595]: no service, no media controls | No | [Yes][vpdart] | [min 24][vpgradle] |
| + audio_service | [0.18.19 (2026-06-29)][as] | MIT | Small Java code | Adds the controls | No | n/a | min 19, compile 35 |
| + floating | [7.0.0 (2026-12-29)][floating] | MIT | Small Kotlin code | No | Adds it, whole `MainActivity` | n/a | min 24, compile 36 |
| better_player_plus | [2.4.1 (2026-12-28)][bpp] | Apache-2.0 | Media3 1.11.2 code | Partly, see below | Yes, whole `MainActivity` | Not documented; code path accepts it (inferred) | [min 24, compile 36][bppgradle] |
| better_player | [1.39.1 (2026-12-16)][bp] | Apache-2.0 | Media3 1.11.1 code | No foreground service | Yes, whole `MainActivity` | Same as above | [min 24, compile 36][bpgradle] |
| media_kit | [1.2.6 (2025-12-13)][mk] | MIT; libmpv built [without GPL parts][mpvsh] | **5.7 / 5.5 MB** ([measured][mkjar]) | No, needs audio_service | No | [Yes][mkmedia] | min 16, compile 36 |
| fvp | [0.41.0 (2026-12-23)][fvp] | BSD-3, but **libmdk is closed** | **about 6.3 / 5.5 MB** (measured) | No | No | Passes it on (inferred) | [min 21, compile 36][fvpgradle] |
| just_audio | [0.10.6 (2026-06-29)][ja] | MIT / Apache-2.0 | Media3 1.4.1 code | Yes, with audio_service | No | Not checked | Sound only, no video |

Notes on the table:

- This app: Flutter 3.47.7 sets [minSdk 24 and compileSdk 36](https://github.com/flutter/flutter/blob/3.47.7/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt), so every option passes on paper. AGP is 9.1.0.
- Dart 3.13 and Flutter 3.47 satisfy the version limits of all packages listed (read from their `pubspec.yaml` on pub.dev).
- `android.builtInKotlin=false` is fine for plugins that moved to AGP 9's built-in Kotlin: Flutter then [applies the Kotlin plugin for them](https://github.com/flutter/flutter/blob/3.47.7/packages/flutter_tools/gradle/src/main/kotlin/FlutterPluginUtils.kt#L565-L590).
- Sizes: `useLegacyPackaging = true` compresses `.so` files in the APK, so I give compressed sizes. media_kit = its release jar. fvp = `libffmpeg`, `libmdk`, `libass`, `libdav1d` from the MDK SDK after gzip; its README says "about 10MB".
- Media3's size: Google's Maven host was blocked here, and the docs give only a [relative number](https://developer.android.com/media/media3/exoplayer/shrinking) (about 40% smaller after shrinking, for a DASH app). Flutter already [shrinks release builds](https://github.com/flutter/flutter/blob/3.47.7/packages/flutter_tools/gradle/src/main/kotlin/FlutterPlugin.kt#L218). CI prints APK sizes, so one build answers this.

### Licence

- Apache-2.0 code may go into a GPLv3 app ([Apache](https://www.apache.org/licenses/GPL-compatibility.html)). MIT, BSD-3 and LGPL are commonly accepted too, but gnu.org was blocked, so I did not re-check that.
- fvp is the problem. Its engine, libmdk, is a [binary with a licence key](https://github.com/wang-bin/mdk-sdk/blob/master/README.md), and only small modules of it are open. Our rule is that anyone with the APK can get its source, so fvp does not fit (inferred, not legal advice).

### File formats

Media3 plays MP4, M4A, fragmented MP4, WebM, Matroska and MPEG-TS files ([docs](https://developer.android.com/media/media3/exoplayer/supported-formats)). It uses the phone's own decoders, so some codecs, such as AV1, may not play on older phones. media_kit brings its own decoders and would cover more; this is its one real advantage.

**Found in our own code:** `hls_download_service.dart` saves fragmented HLS as "init bytes + segments" in one `.mp4`. Media3 marks a fragmented MP4 as **not seekable** when it has no `sidx` or `mfra` index ([source](https://github.com/androidx/media/blob/1.11.2/libraries/extractor/src/main/java/androidx/media3/extractor/mp4/FragmentedMp4Extractor.java#L669-L682)). Such files would play, but seeking would fail in every ExoPlayer-based option (inferred). A fix is to rewrite the file once with the FFmpeg we already ship (stream copy, no re-encode).

## Why not the others

- **better_player:** it keeps the Flutter texture registry in one [static field](https://github.com/jhomlala/betterplayer/blob/master/packages/better_player_android/android/src/main/kotlin/pl/hasoft/better_player/BetterPlayerApi.kt). Our `DownloadService` starts a second Flutter engine, and a new engine [attaches all plugins](https://github.com/flutter/flutter/blob/3.47.7/engine/src/flutter/shell/platform/android/io/flutter/embedding/engine/FlutterEngine.java), so starting a download would replace that field. The next video would draw into the wrong engine (inferred). It also has [no service in its manifest](https://github.com/jhomlala/betterplayer/blob/master/packages/better_player_android/android/src/main/AndroidManifest.xml), so Android 17 would silence it in the background.
- **better_player_plus:** closest ready-made package, but the background part is weak ([player](https://github.com/SunnatilloShavkatov/better_player_plus/blob/master/android/src/main/kotlin/uz/plugin/better_player_plus/BetterPlayer.kt), [service](https://github.com/SunnatilloShavkatov/better_player_plus/blob/master/android/src/main/kotlin/uz/plugin/better_player_plus/BetterPlayerForegroundService.kt)):
  - It makes a media session only when PiP starts and never gives it to the notification. Android 13+ [builds media controls from the player state](https://developer.android.com/media/implement/surfaces/mobile), so proper lock-screen controls are unlikely (inferred).
  - It posts two notifications (two different IDs), and its wake lock ends after 10 minutes.
  - It has 76 GitHub stars and no listed team; it is active, with 8 releases since late October.
- **media_kit:** fits the licence and has no clashing file names, but adds 5.7 MB, has no background service or PiP, and its last pub.dev release is a year old. Fixes for [Flutter 3.44+](https://github.com/media-kit/media-kit/commits/main/) are on GitHub but not released, so Flutter 3.47.7 support is unverified.
- **fvp:** besides the licence, it **clashes with yt-dlp**. Both ship `lib/<abi>/libffmpeg.so`: ours is a program that yt-dlp runs ([AAR](https://repo1.maven.org/maven2/io/github/junkfood02/youtubedl-android/ffmpeg/0.18.1/)), fvp's is a library ([SDK](https://sourceforge.net/projects/mdk-sdk/files/nightly/)). Gradle's `pickFirsts` keeps [only one of them](https://developer.android.com/reference/tools/gradle-api/9.1/com/android/build/api/dsl/JniLibsPackaging), so one side breaks.
- **video_player alone:** it can keep playing in the background, but has no foreground service, so Android 17 would silence it. Media notifications are only an open [design proposal][vp181595]. PiP is not offered.
- **audio_service** (runner-up): it needs `MainActivity` to use its [shared, cached Flutter engine](https://github.com/ryanheise/audio_service/blob/minor/audio_service/README.md). That engine outlives the activity, so our share handling (`onFlutterUiDisplayed`, early intents) must be tested again. `flutter_media_session` 3.3.2 avoids that change, but keeps [one static instance](https://github.com/wyrindev/flutter-media-session/blob/main/android/src/main/kotlin/dev/wyrin/flutter_media_session/FlutterMediaSessionPlugin.kt), so our second engine is a risk there too (inferred).

Native library names, for reference. youtubedl-android 0.18.1: `libpython.so`, `libpython.zip.so`, `libqjs.so`, `libffmpeg.so`, `libffmpeg.zip.so`, `libffprobe.so`. It has no `libc++_shared.so` outside its archives. media_kit: `libmpv.so`, `libmediakitandroidhelper.so`. No clash between those two.

## What the app must change (recommended option)

**Dependencies** (`android/app/build.gradle.kts`): `androidx.media3:media3-exoplayer`, `media3-session` and `media3-ui`, all 1.11.2. Nothing in `pubspec.yaml`.

**Manifest** (needs approval):

```xml
<!-- New permission. FOREGROUND_SERVICE and WAKE_LOCK are already there. -->
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK" />

<activity android:name=".PlayerActivity" android:exported="false"
    android:launchMode="singleTask" android:supportsPictureInPicture="true"
    android:configChanges="screenSize|smallestScreenSize|screenLayout|orientation" />

<service android:name=".PlaybackService" android:exported="true"
    android:foregroundServiceType="mediaPlayback">
    <intent-filter><action android:name="androidx.media3.session.MediaSessionService" /></intent-filter>
</service>
```

- The service part is from the [background playback docs][bg], the activity part from the [PiP docs][pip]. `MainActivity` stays as it is.
- The permission is install-time: Android asks the user nothing, and the type has [no runtime conditions](https://developer.android.com/develop/background-work/services/fgs/service-types). Media notifications are also [exempt from the notification permission](https://developer.android.com/develop/ui/compose/notifications/notification-permission).
- The service is exported so the system can connect. Check callers with `ControllerInfo.isTrusted()` ([docs][bg]).
- No storage permission on Android 10+: the app owns the files it saved ([docs](https://developer.android.com/training/data-storage/shared/media)). On Android 9 and lower our files are plain paths, which Media3 also opens.

**Kotlin:**

- `PlaybackService`: ExoPlayer + `MediaSession`. Set audio attributes with focus, `setHandleAudioBecomingNoisy(true)` (off by default) and `C.WAKE_MODE_LOCAL`, meant for [playback with the screen off](https://github.com/androidx/media/blob/1.11.2/libraries/exoplayer/src/main/java/androidx/media3/exoplayer/ExoPlayer.java#L819-L844).
- `PlayerActivity`: Media3 `PlayerView` connected through a `MediaController`. It already has a [speed menu](https://github.com/androidx/media/blob/1.11.2/libraries/ui/src/main/java/androidx/media3/ui/PlayerControlView.java) and back/forward buttons (defaults [5 s and 15 s](https://github.com/androidx/media/blob/1.11.2/libraries/common/src/main/java/androidx/media3/common/C.java), can be changed). [Icons can be replaced](https://developer.android.com/media/media3/ui/customization) and colours set.
- PiP needs Android 8+. On Android 12+ use `setAutoEnterEnabled(true)` for a smooth change, and check `FEATURE_PICTURE_IN_PICTURE` ([docs][pip]).

**Dart:** a small domain interface ("open this saved file"), a channel in `lib/infrastructure/`, and the saved URI from `MediaStoreHelper` kept with each finished download.

**Runner-up needs instead:** `video_player`, `audio_service`, `floating` (and maybe `chewie`) in `pubspec.yaml`; the same new permission; audio_service's service and receiver; `supportsPictureInPicture` on `MainActivity` (its `configChanges` already fit); and the engine change above.

## Open risks

1. **APK growth is unknown** until CI builds it with Media3. Set a limit before merging.
2. **Seeking in HLS files:** see "File formats". Joined `.ts` files are also untested; time jumps between segments may confuse the seek bar.
3. **Two entries in Recents:** `MainActivity` has an empty `taskAffinity`, so a `singleTask` player will probably get its own task (inferred from the [docs](https://developer.android.com/guide/topics/manifest/activity-element)). Test sharing a link while a video is in PiP.
4. **After a reinstall** the app no longer owns its old downloads, so opening them may fail without extra permission (inferred). Show a clear message.
5. **Closing PiP:** decide whether sound stops or goes on. Android does not choose for us.
6. **Look:** the owner picks from three designs. The player screen should be one of the mock-ups, made with what `PlayerView` can do.
7. **CI tests to add:** open a saved file, lock the screen, check `dumpsys media_session`, enter PiP, and run a download at the same time. On Android 17, `adb shell cmd audio set-enable-hardening throw` shows [silent failures][a17].

[bg]: https://developer.android.com/media/media3/session/background-playback
[a17]: https://developer.android.com/about/versions/17/changes/bg-audio
[pip]: https://developer.android.com/develop/ui/views/picture-in-picture
[m3notes]: https://github.com/androidx/media/blob/release/RELEASENOTES.md
[m3lic]: https://github.com/androidx/media/blob/1.11.2/LICENSE
[m3toml]: https://github.com/androidx/media/blob/1.11.2/gradle/libs.versions.toml
[dds]: https://github.com/androidx/media/blob/1.11.2/libraries/datasource/src/main/java/androidx/media3/datasource/DefaultDataSource.java
[vp]: https://pub.dev/packages/video_player
[vpdart]: https://github.com/flutter/packages/blob/main/packages/video_player/video_player/lib/video_player.dart
[vpgradle]: https://github.com/flutter/packages/blob/main/packages/video_player/video_player_android/android/build.gradle.kts
[vp181595]: https://github.com/flutter/flutter/issues/181595
[chewie]: https://pub.dev/packages/chewie
[as]: https://pub.dev/packages/audio_service
[floating]: https://pub.dev/packages/floating
[ja]: https://pub.dev/packages/just_audio
[bpp]: https://pub.dev/packages/better_player_plus
[bppgradle]: https://github.com/SunnatilloShavkatov/better_player_plus/blob/master/android/build.gradle.kts
[bp]: https://pub.dev/packages/better_player
[bpgradle]: https://github.com/jhomlala/betterplayer/blob/master/packages/better_player_android/android/build.gradle
[mk]: https://pub.dev/packages/media_kit
[mkjar]: https://github.com/media-kit/libmpv-android-video-build/releases/tag/v1.1.7
[mkmedia]: https://github.com/media-kit/media-kit/blob/main/media_kit/lib/src/models/media/media_native.dart
[mpvsh]: https://github.com/media-kit/libmpv-android-video-build/blob/main/buildscripts/scripts/mpv.sh
[fvp]: https://pub.dev/packages/fvp
[fvpgradle]: https://github.com/wang-bin/fvp/blob/master/android/build.gradle
