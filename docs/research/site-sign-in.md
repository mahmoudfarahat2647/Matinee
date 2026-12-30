# Signing in to Instagram and Facebook inside the app

Checked on 2026-12-29 against the bundled yt-dlp 2026.12.12. "Offline test" means the bundled yt-dlp was run on this computer with made-up pages and cookies, without curl_cffi. Nobody signed in anywhere, and the real sites were not reachable. **Unverified** marks what is not proven.

## Answer

| Site | Worth building? | Why |
|---|---|---|
| Instagram | **Yes, for reels and posts** | Signed-in reels and posts work with cookies alone, without curl_cffi. This also covers private accounts the user follows. |
| Instagram stories | **Not now** | Broken in yt-dlp even with good cookies. The fix is not merged. |
| Facebook | **Partly. Do it second, after a phone test** | Public videos can work without an account. Signed in, yt-dlp often needs curl_cffi, which the app does not have, and cookies can break videos that work without them. |

Build one "Use my account" switch per site, off by default, offered only after a signed-out try fails.

## What works, per site and kind

"No curl_cffi" is the app today.

| Kind | Signed out, no curl_cffi | Signed in, no curl_cffi |
|---|---|---|
| Instagram reel or post, public | Sometimes. yt-dlp skips its main signed-out request without curl_cffi and only reads the web page ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/extractor/instagram.py#L470-L520)). Users of Seal, an app without curl_cffi, get "empty media response" ([Dec 2026](https://github.com/JunkFood02/Seal/issues/2714)). A YTDLnis user says it depends on the location ([thread](https://github.com/deniscerri/ytdlnis/issues/1252)). | **Works.** One request ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/extractor/instagram.py#L439-L447)). A log from 2026.08.19 with no curl_cffi shows a reel downloading with cookies ([log](https://github.com/yt-dlp/yt-dlp/issues/17755)). |
| Instagram, private account the user follows | No: "only available for registered users who follow this account" ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/extractor/instagram.py#L499-L503)) | Works, says an Android user of YTDLnis ([Dec 2026](https://github.com/deniscerri/ytdlnis/issues/1549)). Newer YTDLnis has curl_cffi, so without it this is **unverified**. |
| Instagram story or highlight | No ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/extractor/instagram.py#L721-L745)) | **Broken** for many people, not all: "You need to log in" with good cookies. Open since Sept 2026 ([#17755](https://github.com/yt-dlp/yt-dlp/issues/17755)); fixes [#18313](https://github.com/yt-dlp/yt-dlp/pull/18313) and [#17885](https://github.com/yt-dlp/yt-dlp/pull/17885) are not merged. |
| Instagram profile page | No, marked not working ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/extractor/instagram.py#L632-L633)) | No |
| Instagram `/share/` link | Has no extractor of its own; yt-dlp follows the redirect, then as above (offline test) | Same |
| Facebook watch, video or reel, public | Can work. The same yt-dlp version, without curl_cffi or cookies, read a `/share/v/` link ([log, Dec 2026](https://github.com/yt-dlp/yt-dlp/issues/18320)). Others get "No video found" ([Seal, Dec 2026](https://github.com/JunkFood02/Seal/issues/2729)). | **Risky.** See "The curl_cffi gap". Open: "No video found" for reels when signed in ([#17720](https://github.com/yt-dlp/yt-dlp/issues/17720)). |
| Facebook `/share/` and `fb.watch` | yt-dlp follows the redirect. If it lands on the login page, the error is "Unsupported URL" (offline test). `/share/p/` post links fail for some ([#15287](https://github.com/yt-dlp/yt-dlp/issues/15287)). | Same |
| Facebook group | Address supported ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/extractor/facebook.py#L47-L70)); private groups need an account | Mixed. One Android user: private group reels work **with** cookies, public group reels work only **without** ([Jan 2026](https://github.com/deniscerri/ytdlnis/issues/1064)). |
| Facebook, private or friends only | No | Mixed ([#10058](https://github.com/yt-dlp/yt-dlp/issues/10058), open) |
| Facebook, age-restricted | No, asks for sign-in ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/extractor/facebook.py#L855-L859)) | Reported failing in Oct 2026, even with curl_cffi ([#17720](https://github.com/yt-dlp/yt-dlp/issues/17720)) |
| Facebook story | No extractor ([#5763](https://github.com/yt-dlp/yt-dlp/issues/5763), open) | No |

## The curl_cffi gap

- curl_cffi makes yt-dlp's requests look like a real browser's. The bundled yt-dlp file does not include it ([README](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/README.md#impersonation)).
- **Instagram** uses it when it is there and goes on without it.
- **Facebook** first reads the page. If the video is not in it, yt-dlp sends a second request, which its code says signed-in users "tend to need". Signed out, a missing curl_cffi is a warning. **Signed in, it stops the download** ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/extractor/facebook.py#L820-L853)). The offline test gave: "none of these impersonate targets are available: chrome-99".
- youtubedl-android 0.18.1 is still the newest release ([Maven](https://repo.maven.apache.org/maven2/io/github/junkfood02/youtubedl-android/library/maven-metadata.xml)). The request for curl_cffi is open ([#326](https://github.com/yausername/youtubedl-android/issues/326)). A change with Python 3.14 and curl_cffi was closed unmerged in Oct 2026 and lives on in a fork ([#361](https://github.com/yausername/youtubedl-android/pull/361)).
- curl_cffi now has Android files, only for 64-bit ARM, Android 7+ and Python 3.13 or newer ([PyPI](https://pypi.org/project/curl-cffi/#files)). The app's Python 3.12 cannot use them. yt-dlp 2026.12.12 accepts versions below 0.18 ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/networking/_curlcffi.py#L36)), so not the 0.18.0 released today.
- It can be done: YTDLnis 1.9.0 ships Python 3.14 with curl_cffi, on 64-bit ARM only ([releases](https://github.com/deniscerri/ytdlnis/releases)). For this app it means a new Python runtime, so it is a separate job.

## Can the user sign in inside the app?

- **Instagram: yes, in a similar app.** A YTDLnis user signed in in its WebView and then downloaded ([July 2026](https://github.com/deniscerri/ytdlnis/issues/1252)). With this app's Chrome User-Agent: **unverified**.
- **Facebook: unclear.** Meta ended "Facebook Login" in Android WebViews on 2021-10-05 and says some users may be blocked ([Meta blog](https://developers.facebook.com/blog/post/2021/06/28/deprecating-support-fb-login-authentication-android-embedded-browsers/), read through search results only). That is about other apps' Facebook buttons; the post does not mention facebook.com's own sign-in page. YTDLnis users do have working Facebook cookies ([#1064](https://github.com/deniscerri/ytdlnis/issues/1064)), but how they signed in is not stated.
- **"Continue with Google": do not count on it.** Google refuses embedded WebViews with `disallowed_useragent` ([policy](https://developers.google.com/identity/protocols/oauth2/policies), read through search results only). The app's Chrome User-Agent may get past this check, but the policy forbids it, so do not build on it.
- **"Continue with Facebook" on Instagram**: covered by the Meta rule above, so it may fail. Also, `browser_page.dart` has no code for pop-up windows, which such buttons often use.
- Tell the user to sign in with a username and password.

## How it would work

1. Try signed out. If the site wants an account, show "Use my account".
2. The user signs in on the site's own page in the WebView. The app never sees or stores the password. Signed in means: `sessionid` exists for Instagram ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/extractor/instagram.py#L50)), or both `c_user` and `xs` for Facebook ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/extractor/facebook.py#L36-L38)).
3. Read all cookies of that one site with `getCookies(url)`. This includes HttpOnly ones: Chromium's WebView code asks for everything ([code](https://github.com/chromium/chromium/blob/main/android_webview/browser/cookie_manager.cc), [option](https://github.com/chromium/chromium/blob/main/net/cookies/cookie_options.cc)).
4. Write a Netscape file and pass `--cookies <file>`. First line `# Netscape HTTP Cookie File`, seven tab-separated fields, `\n` line ends ([FAQ](https://github.com/yt-dlp/yt-dlp/wiki/FAQ#how-do-i-pass-cookies-to-yt-dlp)). An expiry of `0` is fine, and `#HttpOnly_` lines are read (offline test). Older WebViews do not give the domain and path, so use `.instagram.com` or `.facebook.com`, and `/`.
5. Delete the file when the run ends, in `finally`, and sweep leftovers at app start, because a killed app skips `finally`.

What `webview_cookie_bridge.dart` does today: it reads cookies through the same API and builds a `Cookie` header for the app's own downloads. It drops domain, path and flags, and nothing goes to yt-dlp. Do not reuse the header: yt-dlp calls it "a potential security risk" ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/YoutubeDL.py#L1836-L1842)).

Details that matter:

- **User-Agent: start without changing it.** yt-dlp sends a desktop Chrome one ([code](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/yt_dlp/utils/networking.py#L17-L21)); the WebView sends a phone one. Matching them (`--user-agent`) is general advice for some sites, but the Facebook code turns `m.` addresses into `www.` ones, so a phone User-Agent may get a page it cannot read (**unverified**). Seal does send the WebView's own ([code](https://github.com/JunkFood02/Seal/blob/main/app/src/main/java/com/junkfood/seal/util/DownloadUtil.kt)).
- **yt-dlp rewrites the cookie file** when it ends (offline test), so never give it a file you want to keep.
- **Cookies can leak into the saved details.** yt-dlp puts them in the JSON as `cookies` when the media is on the same site (offline test). The app keeps that JSON for about two days. Instagram and Facebook media are on other domains, but remove the field before saving anyway.
- **Only the reading step needs cookies**, not the download from the saved details. If the links expire, the page is read again and needs them. Store "use account" in the job, never the cookies.
- **Some signed-in reels may come without sound** ([#16327](https://github.com/yt-dlp/yt-dlp/issues/16327), open, cause not known).
- **Error texts to add to `ytdlp_error_classifier.dart`:** "content is unreachable" (story, signed out) and "none of these impersonate targets" (Facebook, signed in) both end up as `unknown`. A redirect to `facebook.com/login` ends up as `unsupported`. The story bug looks like `loginRequired`, so a signed-in user would be asked to sign in again and again.

## Account risk

- Both sites forbid it. The terms do not allow collecting data by automated means without permission, **even while logged in**, and allow the account to be disabled ([Meta](https://www.facebook.com/terms/), [Instagram](https://help.instagram.com/581066165581870)). These pages were read through search results only.
- Instagram has a page about accounts restricted for "data scraping". It names automated access and unauthorized apps, and says to check logins and change the password ([help](https://help.instagram.com/740480200552298/)).
- yt-dlp warns that an account used with it can be banned, temporarily or for good, and says to use it only when needed. This is in its YouTube section ([wiki](https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies)); that wiki page says nothing about Instagram or Facebook.
- Suspensions do happen with heavy use: one person lost two accounts after reading under a thousand posts with another tool, over a VPN ([Instaloader, 2022](https://github.com/instaloader/instaloader/issues/1702)). No report was found of a ban from a few single downloads, which does not prove it is safe.

What should lower the risk (sensible steps, not proven numbers):

- Signed out first; the account only for the video that needs it.
- One signed-in reading at a time per site, even if several downloads run together. `-N 4` only affects the media servers.
- A pause between signed-in readings, plus `--sleep-requests 1` ([option](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/README.md#workarounds)). No automatic retries.
- Stop using the account when the site shows a checkpoint or says "wait", and send the user to the site.
- No whole profiles, and a clear warning before the first sign-in. A second account is safer than the main one.

## Keeping and clearing sign-in data

- **Cookie file:** put it in `noBackupFilesDir` or the cache folder. Android never backs these up ([docs](https://developer.android.com/identity/data/autobackup#Files)).
- **Backup, a gap today:** the manifest does not set `allowBackup`, so it is on, and folders made with `getDir()` are included ([docs](https://developer.android.com/identity/data/autobackup#Files)). WebView cookies are in such a folder, `app_webview/Default/Cookies` ([Seal reads it there](https://github.com/JunkFood02/Seal/blob/main/app/src/main/java/com/junkfood/seal/util/DownloadUtil.kt)). Fix: `allowBackup="false"`, plus rules that exclude `root` / `app_webview` for both cloud backup and device transfer, since some phones ignore `allowBackup` for transfers ([docs](https://developer.android.com/about/versions/12/backup-restore#functionality-changes)). This is a manifest change and needs the owner's approval.
- **Clearing one site**, best first:
  1. `WebStorageCompat.deleteBrowsingDataForSite` removes cookies, cache and storage of one site ([docs](https://developer.android.com/reference/androidx/webkit/WebStorageCompat)). It needs androidx.webkit 1.13 (the plugin brings 1.12), a small Kotlin method and a check that the phone's WebView supports it.
  2. Fallback: the plugin's `deleteCookies(url, domain, path)`, which expires each cookie ([source](https://pub.dev/packages/flutter_inappwebview_android/versions/1.1.3)). Call it with the dotted domain and again without a domain. It leaves page storage, and `WebStorage.deleteOrigin` only covers Web SQL ([docs](https://developer.android.com/reference/android/webkit/WebStorage#deleteOrigin(java.lang.String))).
  3. "Clear all sites": `removeAllCookies` and `deleteAllData`.
- Separate WebView profiles would isolate sign-in best ([docs](https://developer.android.com/reference/androidx/webkit/ProfileStore)), but the plugin version in use has no support for them.
- Clearing cookies does not end the session on the site. Offer the site's own log-out first (**unverified** how each site reacts).

## Only the owner's phone can settle

1. Does Instagram sign-in with a password work in the app's WebView? Does Facebook's, or does it say "embedded browser is disabled"?
2. Do a public reel, a private reel and a post download from Instagram with cookies and no curl_cffi?
3. Facebook: one public reel, one public group reel, one private group reel, each with and without cookies. How many stop with the "chrome-99" error? If most do, wait for curl_cffi.
4. When yt-dlp fails on Facebook, does the in-app browser, signed in, find the video itself?
5. Does Instagram's signed-out reading work often enough on the owner's network that sign-in is rarely needed?
6. Does a phone User-Agent help or break either site?
7. Does either site show a warning or checkpoint after a few days of light use? Use a second account for this.
