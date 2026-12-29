# What the app may do with files it saved

Checked on 2026-12-29. App today: `targetSdk 34`, `minSdk 24` (Android 7.0), because Flutter 3.47.7 sets [`minSdkVersion = 24`][flutter-min]. Newest Android in the docs: 17 (API 37). "Source" means Android's own code (AOSP, GitHub mirror), read for Android 10, 11 and 16. For Android 17 only the docs were read. Nothing here was run on a phone.

## Answer

- **While the app stays installed, it can play, open, share and delete its own files with no new permission and no system question** on Android 10 and newer. On Android 7–9 the storage permission that the app already asks for is enough.
- The app must keep the address that Android gives it (the *content URI*), not only a path. Today it gets the URI, shows it in a message, and forgets it.
- **Ownership is lost on uninstall.** After a reinstall Android treats the old files as someone else's. Today's release builds are signed with a temporary key, so an update can force an uninstall, and every file saved before it is then lost to the app.
- **Folder:** save to `Download/<AppName>` through MediaStore. Do not add a free folder picker in the first version.

## Each action by Android version

| Action on the app's own file | Android 7–9 (API 24–28) | Android 10 (API 29) | Android 11–17 (API 30–37) |
|---|---|---|---|
| Play inside the app | By file path, with the storage permission [1] | By URI, no permission [2] | By URI, no permission; the direct path also works [2] |
| Open in another app | Needs a `FileProvider` URI: a `file://` link throws an exception [3] | MediaStore URI plus the read flag; no `FileProvider` [4] | Same |
| Share | Same as "open" | Same as "open" | Same. Always add the read flag: Android 18 stops adding it for us [5] |
| Delete | `File.delete()`, no question; then rescan so the gallery forgets it | `resolver.delete(uri)`, no question [2][6] | Same, no question [2][6] |
| Thumbnail | `ThumbnailUtils.createVideoThumbnail(path)` [7] | `loadThumbnail`, but only with a **video** URI; a `downloads` URI fails [8] | `loadThumbnail` with either URI [9] |

| Action on a file saved **before a reinstall** | Android 7–9 | Android 10 | Android 11–12 | Android 13–17 |
|---|---|---|---|---|
| See and play | Yes, with the storage permission [1] | Only with `READ_EXTERNAL_STORAGE` ([docs][media-owner]) | Only with `READ_EXTERNAL_STORAGE` ([docs][media-owner]) | Only with `READ_MEDIA_VIDEO` / `READ_MEDIA_AUDIO` [11]; from 14 the user may allow only some files [12] |
| Delete | Yes, with the storage permission | `RecoverableSecurityException`: one system question per file [13] | `createDeleteRequest`: one system question for a group [14] | Same [14] |

Traps found in the source:

- `createDeleteRequest` refuses `…/downloads/<id>` URIs. It takes only video, audio and image URIs ([source][m16-request]). The row number is the same in both tables, so build `…/video/media/<id>` (or `audio/media`) from it.
- After a reinstall the old files are missing from `MediaStore.Downloads` even with the media permission, because that table checks only the owner ([source][ac16]). They must be looked up in `MediaStore.Video` / `Audio`. The docs say the same: another app's download needs the system file picker ([docs][saf-other]).
- Deleting a `downloads` URI that is not ours gives **0 rows and no error** ([source][m16-delete]). Treat 0 as "gone or not ours", never as success.
- Android asks nothing before the app deletes its own file, so the app must show its own "Delete file?" question.

**If `targetSdk` rises:** 35 – no change found for these actions. 36 – `getVersion()` becomes different for each app ([docs][a16]), one delete request takes at most 2000 files ([docs][delreq]), and if the app asks for the photo/video permission the user can also take away files the app owns ([docs][media-owner]). That is one more reason not to ask for it. Other effects of a higher target were not studied.

## Noticing that a file was deleted, renamed or moved

The URI ends in a row number of Android's media database. It is stable while that row lives.

| What happened outside the app | Android 11 and newer | Android 10 | Android 7–9 (path) |
|---|---|---|---|
| Renamed or moved on the same storage | Row is updated, so the **URI and ownership stay** ([source][m16-rename], same in 11) | No such hook in the source. After a scan the old row goes and a new row without an owner appears ([source][mms]): **URI dead** | Path dead |
| Moved to another storage (phone ↔ SD) | Copy + delete: URI dead | URI dead | Path dead |
| Deleted | Row goes away ([source][m16-fusedel]) | Row may stay until a scan, but opening fails (my inference) | `File.exists()` is false |
| Put in the trash by a gallery | Row stays with `IS_TRASHED = 1`, normally for 30 days ([docs][trash]) | – | – |
| Media database rebuilt | `MediaStore.getVersion()` changes; read everything again ([docs][media-version]) | Same | – |

What to do: when the downloads screen opens or comes back, query each saved URI for name, size and (Android 11+) `IS_TRASHED`. No row, trashed, or cannot be opened → show "File missing" with *Download again* and *Remove from list*. Take the name from Android each time, since the user may have renamed the file. Do not delete the history entry by itself: an SD card may only be out of the phone.

## Uninstall, signing key, application ID

- Android stores the owner as the package name. When the app is fully removed, that field is emptied for all its files ([listener][svc16], [source][m16-orphan]; the same in Android 10). A new install does not get them back ([docs][media-owner]). The files stay on the phone.
- **Other signing key:** an update must have the same certificate ([docs][appid]). With another key the user must uninstall first, so ownership is lost as above. This happens today: `android/app/build.gradle.kts:45` signs with debug keys and `.github/workflows/android.yml:175` tells users "Builds are signed with a temporary key … uninstall that copy first".
- **Other `applicationId`:** Android sees a different app ([docs][appid]). Old files belong to the old package and the new app cannot see them without the permission. The ID is still the placeholder `com.example.downloader`.
- So: **fix the signing key and the final `applicationId` before the downloads screen ships.**

## Choosing another save folder

| | A. MediaStore `Download/<AppName>` | B. MediaStore `Movies/<AppName>` | C. Folder picker (SAF, `ACTION_OPEN_DOCUMENT_TREE`) | D. MediaStore on the SD card |
|---|---|---|---|---|
| Question to the user | None | None | System picker once; the grant can be kept after a restart ([docs][saf-keep]) | None |
| Android versions | 10+; plain path on 7–9 | Same | All | 10+ at best |
| Video and audio together | Yes, one table takes both ([source][m16-dirs]) | No: `Movies` is for video, audio must go to `Music` through another table ([source][m16-dirs]) | Yes | Yes |
| Limits | Only below `Download` | Only below `Movies`, `DCIM`, `Pictures` | Android 11+: not `Download` itself, not the top of the phone storage or SD card; a subfolder is allowed ([docs][saf-limits], [source][esp16]) | **Docs disagree**, see below |
| Play, share, delete | As in the first table | Same | Allowed for all files in the folder; needs separate code | As A |
| If the folder or file is moved | See the table above | Same | Access is lost, the user must pick again ([docs][saf-keep]) | As A |
| Thumbnails | Made by Android | Same | Android's file provider offers them for images only ([source][fsp16-thumb]); we must make our own for video | Same as A |
| Speed | Normal | Normal | Docs warn about folders with many files ([docs][saf-limits]) | Card speed |
| After a reinstall | Ownership lost | Ownership lost | User picks the folder again and gets all of it back ([docs][saf-limits]) | Ownership lost |

**SD card.** One doc page says only the main storage can be changed through MediaStore ([docs][media-volume]). The API reference says every attached volume name can be used ([docs][volumes]). A third page says MediaStore on Android 11 and the folder picker on Android 10 and older ([docs][usecases-sd]). In the source I found no check that blocks an SD card. So this is **unverified until tried on a phone with a card**. Another cost: when a card has been out for more than a week, Android forgets its rows ([source][m16-stale], [week][sms-week]), so the URIs and ownership are lost.

**Recommendation**

1. First version: **A only**. No permission, one code path for video and audio, and it keeps Downloads tidy. On Android 7–9 use the same subfolder by path.
2. Do not ask for `READ_MEDIA_*`. Build the screen from the app's own history plus the rows it owns.
3. Later, if wanted: a simple "Phone / SD card" switch (D), only after a test on a real card. Use C only if D fails.
4. Later, if wanted: "Find my old downloads" after a reinstall, using C once on `Download/<AppName>`. This works only because of the subfolder: `Download` itself cannot be picked on Android 11+.
5. Files already saved in `Download` stay where they are. The app may move its own files by changing `RELATIVE_PATH` ([docs][media-move]), but there is little to gain.

## Thumbnails and the gallery

- `ContentResolver.loadThumbnail(uri, size, signal)` exists from Android 10 ([docs][thumb]). On Android 10 use the video URI, as said above. It throws when it cannot make a picture, for example audio without a cover, so an icon is needed as a fallback.
- When a save is published (`IS_PENDING` → 0), Android scans the file and lists it as a video or audio by its type, also inside `Download` ([source][mms-type]). Gallery apps read that list, but each one decides which folders it shows: unverified per app.
- On Android 7–9 nothing tells Android about the new file (`media_store_gateway.dart:88` only copies it), so it can be missing from the gallery until the next scan. Fix: [`MediaScannerConnection.scanFile`](https://developer.android.com/reference/android/media/MediaScannerConnection).

## What the code does now, and what must change

| Now | Where | Needed |
|---|---|---|
| Android 10+ returns a **content URI**, Android 7–9 returns a **path**, both as a plain `String`. The comment promises a "final saved file path" | `MediaStoreHelper.kt:61`, `media_store_gateway.dart:71`, `:88`, `i_storage_gateway.dart:4`, `:8` | Return a small `SavedFile` value: address, real name, size, type, time |
| Name may differ from the one asked for, because Android adds a number to duplicates ([source](https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android-16.0.0_r1/src/com/android/providers/media/MediaProvider.java#L4884-L4896)) | `MediaStoreHelper.kt:40`, `:101` | Read name and size back after the save |
| Saves straight into `Download`, main storage only | `MediaStoreHelper.kt:42`, `:45`, `media_store_gateway.dart:17` | `Download/<AppName>`; ask Android for the folder instead of the fixed `/storage/emulated/0` path |
| The address travels as `message` and is shown raw: `Saved: content://…` | `download_worker.dart:172`, `:107`, `download_snapshot.dart:72`, `browser_page.dart:868` | Own field in the snapshot; show the file name |
| **Nothing stores finished downloads.** With no screen open the last snapshot is dropped | `DownloadHub.kt:67`, `pending_job_store.dart:18` (unfinished jobs only) | A history store written by the download service, not by the screen |
| The channel knows only `saveToDownloads` and `getSdkVersion` | `MediaStoreChannel.kt:38` | New calls: `query`, `delete`, `open`, `share`, `thumbnail`, all off the main thread |
| The channel holds only the application context | `MediaStoreChannel.kt:16` | Open/share need an activity or `FLAG_ACTIVITY_NEW_TASK`. A system delete question needs `MainActivity` (only for files from before a reinstall) |
| No `FileProvider` of our own | `AndroidManifest.xml` | One `<provider>` for the app's folder in Downloads, used on Android 7–9 only ([docs][fp]) |
| `IStorageGateway` can only save | `i_storage_gateway.dart:5` | New domain interface for check, delete, open, share, thumbnail |
| `saveLegacy` in Kotlin is never used: Dart handles Android 7–9 itself | `MediaStoreHelper.kt:72`, `media_store_gateway.dart:26`, `:36` | Keep one of the two |

For playing: Flutter's `video_player` has a `contentUri` constructor for Android ([source][vp]), so the saved URI can be passed as it is. The choice of player is a separate decision.

**Approvals needed (per `AGENTS.md`):** Kotlin changes, the `<provider>` in the manifest, the changed `saveToDownloads` signature, the new save folder, the final `applicationId` and signing key, and any new player package. **No new Android permission is needed.**

## Open risks

- Not tested on a phone: every "source" claim, above all rename and move on Android 10 and on phones whose maker changed the media code.
- On SD cards the system Files app works on a path below MediaStore ([source][volinfo], [source][fsp16]), so a rename there probably loses the URI even on Android 11+. This is my reading of the code: unverified.
- Android backup is on by default ([docs][backup]) and the manifest does not turn it off. A reinstall may bring back an old history whose files the app no longer owns. The "File missing" state must cover this.
- Google Play allows `READ_MEDIA_VIDEO` only for some kinds of apps ([docs](https://developer.android.com/training/data-storage/shared/media#media-store)); the policy text itself was not read. How single apps (WhatsApp and others) accept a shared file was not checked.
- Pages on `source.android.com` and `android.googlesource.com` could not be opened here; the GitHub mirror was used for the source.

[1]: https://developer.android.com/training/data-storage/shared/media#extra-permissions
[2]: https://developer.android.com/training/data-storage/shared/media#storage-permission-not-always-needed
[3]: https://developer.android.com/reference/android/os/FileUriExposedException
[4]: https://developer.android.com/training/data-storage/shared/media#share
[5]: https://developer.android.com/about/versions/17/behavior-changes-all#restrict-implicit-uri-grants
[6]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android-16.0.0_r1/src/com/android/providers/media/MediaProvider.java#L11554-L11566
[7]: https://developer.android.com/reference/android/media/ThumbnailUtils
[8]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android10-release/src/com/android/providers/media/MediaProvider.java#L5203-L5236
[9]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android-16.0.0_r1/src/com/android/providers/media/MediaProvider.java#L9842-L9890
[11]: https://developer.android.com/reference/android/Manifest.permission#READ_MEDIA_VIDEO
[12]: https://developer.android.com/about/versions/14/changes/partial-photo-video-access
[13]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android10-release/src/com/android/providers/media/MediaProvider.java#L5636-L5710
[14]: https://developer.android.com/training/data-storage/shared/media#manage-groups-files
[flutter-min]: https://github.com/flutter/flutter/blob/3.47.7/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt#L25-L26
[saf-other]: https://developer.android.com/training/data-storage/shared/media#saf-other-apps-downloads
[media-owner]: https://developer.android.com/training/data-storage/shared/media#app-attribution
[media-version]: https://developer.android.com/training/data-storage/shared/media#check-for-updates
[media-volume]: https://developer.android.com/training/data-storage/shared/media#storage-volume
[media-move]: https://developer.android.com/training/data-storage/shared/media#update-item
[volumes]: https://developer.android.com/reference/android/provider/MediaStore#getExternalVolumeNames(android.content.Context)
[delreq]: https://developer.android.com/reference/android/provider/MediaStore#createDeleteRequest(android.content.ContentResolver,%20java.util.Collection%3Candroid.net.Uri%3E)
[trash]: https://developer.android.com/reference/android/provider/MediaStore.MediaColumns#DATE_EXPIRES
[thumb]: https://developer.android.com/reference/android/content/ContentResolver#loadThumbnail(android.net.Uri,%20android.util.Size,%20android.os.CancellationSignal)
[a16]: https://developer.android.com/about/versions/16/behavior-changes-16#mediastore-lockdown
[appid]: https://developer.android.com/build/configure-app-module#set-application-id
[usecases-sd]: https://developer.android.com/training/data-storage/use-cases#write-files-secondary-storage-volumes
[saf-limits]: https://developer.android.com/training/data-storage/shared/documents-files#grant-access-directory
[saf-keep]: https://developer.android.com/training/data-storage/shared/documents-files#persist-permissions
[backup]: https://developer.android.com/identity/data/autobackup
[vp]: https://github.com/flutter/packages/blob/main/packages/video_player/video_player/lib/video_player.dart
[ac16]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android-16.0.0_r1/src/com/android/providers/media/AccessChecker.java#L127-L134
[m16-request]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android-16.0.0_r1/src/com/android/providers/media/MediaProvider.java#L8322-L8353
[m16-delete]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android-16.0.0_r1/src/com/android/providers/media/MediaProvider.java#L6920-L6990
[m16-rename]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android-16.0.0_r1/src/com/android/providers/media/MediaProvider.java#L3662-L3724
[m16-fusedel]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android-16.0.0_r1/src/com/android/providers/media/MediaProvider.java#L11237-L11282
[m16-orphan]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android-16.0.0_r1/src/com/android/providers/media/MediaProvider.java#L2378-L2389
[m16-stale]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android-16.0.0_r1/src/com/android/providers/media/MediaProvider.java#L1945-L1967
[m16-dirs]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android-16.0.0_r1/src/com/android/providers/media/MediaProvider.java#L4626-L4712
[svc16]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android16-release/src/com/android/providers/media/MediaService.java#L77-L81
[mms]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android10-release/src/com/android/providers/media/scan/ModernMediaScanner.java#L278-L320
[fp]: https://developer.android.com/reference/androidx/core/content/FileProvider
[mms-type]: https://github.com/aosp-mirror/platform_packages_providers_mediaprovider/blob/android16-release/src/com/android/providers/media/scan/ModernMediaScanner.java#L1090-L1097
[sms-week]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android16-release/services/core/java/com/android/server/StorageManagerService.java#L4074-L4083
[esp16]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android16-release/packages/ExternalStorageProvider/src/com/android/externalstorage/ExternalStorageProvider.java#L385-L411
[fsp16]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android16-release/core/java/com/android/internal/content/FileSystemProvider.java#L281-L300
[fsp16-thumb]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android16-release/core/java/com/android/internal/content/FileSystemProvider.java#L632-L634
[volinfo]: https://github.com/aosp-mirror/platform_frameworks_base/blob/android16-release/core/java/android/os/storage/VolumeInfo.java#L390-L399
