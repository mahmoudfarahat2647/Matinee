# App store rules for app names, and how the name affects discovery and installs (as of 30 Dec 2026)

## What are the official limits and prohibitions for app names on Google Play and the Apple App Store?

### Takeaway
Both stores cap the name at 30 characters. Both forbid gaming the name (stuffing, price or ranking claims, other people's brands, impersonation). Google explicitly restricts emoji, ALL CAPS and store-performance wording; Apple forbids prices, irrelevant terms and other developers' brands. Apple's guidelines were read directly; Google's policy pages could not be fetched (see Gaps), so Google wording comes from search-result excerpts.

### Cited Findings

**Google Play** (from search excerpts of official pages, not a direct fetch)
- "Your app title must be 30 characters or less." — [Play Console Help: Metadata](https://support.google.com/googleplay/android-developer/answer/9898842?hl=en)
- No emojis, emoticons or repeated special characters in the title, icon or developer name; no ALL CAPS unless it is part of the brand name — [Metadata policy](https://support.google.com/googleplay/android-developer/answer/9898842?hl=en)
- Banned in title, icon and developer name: images or text indicating store performance or ranking, "such as 'App of the year', 'No.1', 'Best of Play 20XX', 'Popular', award icons" — [Metadata policy](https://support.google.com/googleplay/android-developer/answer/9898842?hl=en)
- Banned: price and promotional information, "such as '10% off', '£50 cash back', 'free for limited time only'" — [Metadata policy](https://support.google.com/googleplay/android-developer/answer/9898842?hl=en)
- The rules apply to all translations of the listing — [Metadata policy](https://support.google.com/googleplay/android-developer/answer/9898842?hl=en)
- The 30-character rule was announced in April 2021 and enforced later in 2021 (previous limit 50) — [Android Developers Blog](https://android-developers.googleblog.com/2021/04/updated-guidance-to-improve-your-app.html), [AppTweak](https://www.apptweak.com/en/aso-blog/how-to-prepare-for-new-google-metadata-policy-changes?format=md) (vendor)
- Impersonation: apps may not mislead users by impersonating another developer, company, entity or app, and titles, icons, descriptions or in-app elements must not mislead about the relationship to someone else. Example: a title like "Justin Bieber Official" without permission is not allowed — [Impersonation policy](https://support.google.com/googleplay/android-developer/answer/9888374?hl=en)
- "Official" may not be used in a title without the necessary rights — [Deceptive Behavior / Misleading Claims](https://support.google.com/googleplay/android-developer/answer/17006354?hl=en-GB)
- Older wording also bans developer or app names that misrepresent status on Play ("Editor's Choice", "Number 1 App", "Top Paid"); this came from an archived policy version — [Developer Program Policy (2020)](https://support.google.com/googleplay/android-developer/answer/10111791?hl=en)
- Developer-community anecdotes (not policy) show impersonation enforcement can be broad: purely descriptive titles (a city plus transport types; a generic tax-ID acronym) were rejected or suspended — [thread 1](https://support.google.com/googleplay/games-on-pc-developer/thread/427212717/clarification-on-impersonation-policy-for-descriptive-transport-app-title?hl=en), [thread 2](https://support.google.com/googleplay/android-developer/thread/435129272/impersonation-rejection-for-generic-acronym-%E2%80%94-multiple-appeals-identical-apps-remain-live)

**Apple App Store** (guidelines fetched directly; page showed no "last updated" date in the fetched text)
- 2.3.7: "Choose a unique app name, assign keywords that accurately describe your app, and don't try to pack any of your metadata with trademarked terms, popular app names, pricing information, or other irrelevant phrases just to game the system. App names must be limited to 30 characters." Names, subtitles, screenshots and previews should not include prices or terms not specific to that metadata type. Subtitles must not reference other apps or make unverifiable claims — [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- 2.3.8: app names and icons across sizes and variants should be similar to avoid confusion; "For Kids"/"For Children" are reserved for the Kids Category — [Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- 2.3.10: no names of other mobile platforms or alternative app marketplaces in the app or metadata (without approved interactive functionality) — [Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- 4.1(a): don't make minor changes to another app's name or UI and pass it off; 4.1(b): impersonating apps or services may lead to removal from the Developer Program; 4.1(c): "You cannot use another developer's icon, brand, or product name in your app's icon or name, without approval from the developer." — [Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- 5.2.1: no unlicensed protected material and no "misleading, false, or copycat representations, names, or metadata in your app bundle or developer name" — [Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- App Store Connect: name is 2–30 characters; subtitle up to 30; name is localizable; it can be edited until submission, and afterwards with a new version or when the version status allows — [App information reference](https://developer.apple.com/help/app-store-connect/reference/app-information/app-information)
- Apple's naming advice: "Choose a simple, memorable name that is easy to spell and hints at what your app does. Be distinctive. Avoid names that use generic terms or are too similar to existing app names." — [Apple: Product page](https://developer.apple.com/app-store/product-page/)

### Inferences
- A safe cross-store name: at most 30 characters, unique, easy to spell, no emoji, no all-caps (unless the brand), no "best/#1/free/top/new", no other company's mark, no "official".
- Character count is per localized title, so every translation has to fit in 30.

### Gaps
- support.google.com and android-developers.googleblog.com are outside this session's allowed network domains, so Google's current policy text was not verified verbatim. Anyone relying on exact wording should open the Metadata, Impersonation and Intellectual Property pages (or allow these hosts in the session's network settings).
- Whether "Free" alone is banned in a Google Play title is not confirmed verbatim (the excerpts confirm price/promotional text is banned).
- No official Google statement on "keyword stuffing in the title" specifically was retrieved (the policy family covers excessive or irrelevant metadata, but the text was not fetched).
- No confirmed late-2026 change to either store's name rules was found; absence of evidence, not a verified changelog check.

## How much does the title matter for search ranking and conversion?

### Takeaway
Officially, Apple says title text is a relevance factor alongside subtitle, keywords, category and user behavior; Google says ranking weighs relevance, engagement and quality with no published weights. Any numeric "title weight" or "rank lift" is vendor lore; no rigorous study isolating the title's effect on ranking or conversion was found.

### Cited Findings

**Official**
- Apple: "Search results are based on a number of factors, including text relevance (matches for your app's title, subtitle, keywords, and primary category), as well as user behavior (downloads, ratings and reviews, and more)." — [Apple: App Store search](https://developer.apple.com/app-store/search/)
- Apple: keyword field is 100 characters, comma-separated without spaces; don't repeat words already in the app name, subtitle or category; skip plurals of included words, "app"/"game", filler words; don't include unauthorized trademarks, competing app names or irrelevant terms (a common rejection reason) — [Apple: search](https://developer.apple.com/app-store/search/)
- Apple: popular terms bring traffic but are highly competitive, especially for a new or small app; less common terms bring less traffic with less competition — [Apple: search](https://developer.apple.com/app-store/search/)
- Apple: the name "plays a critical role in how users discover it"; use the subtitle, rather than the name, to explain value in more detail — [Apple: Product page](https://developer.apple.com/app-store/product-page/)
- Google: search weighs relevance, engagement and quality; the mix varies by query type. A specific app name tends to return that app; broad queries return many apps ranked by experience signals — [Play Help: how search works](https://support.google.com/googleplay/answer/11906913) (search excerpt), [Play Console Help: discovery and ranking](https://support.google.com/googleplay/android-developer/answer/9958766) (search excerpt)
- Google's store-listing guidance also advises against subtle misspellings of general terms, since users may correct misspelled searches (search excerpt; exact page attribution less certain) — [Play Console Help](https://support.google.com/googleplay/android-developer/answer/4448378?hl=en)

**Vendor claims (ASO companies sell ASO tools and services, so they have an interest in saying metadata work pays off)**
- "Apps with a keyword in the title rank up to 10 positions higher" / "+10.3%": widely repeated, attributed to Sensor Tower, found only in secondary blogs with no primary methodology — e.g. [ScreenCraft](https://screencraftapp.com/blog/app-store-optimization-tips-data-guide), [WifiTalents](https://wifitalents.com/app-store-optimization-statistics/). Treat as unverified.
- AppTweak says the title typically has the greatest impact on keyword rankings and that a keyword in title or subtitle gets higher rank; no controlled test published in what was found — [AppTweak](https://www.apptweak.com/en/aso-blog/how-to-add-keywords-to-apps-on-google-play)
- A vendor whitepaper's "title keywords = 18% of ranking weight in 2026, down from 25% in 2024" is the author's own estimate, not measurement — [AppShotMaker](https://appshotmaker.com/en/articles/google-play-aso-optimization-whitepaper-2026)
- One agency cites Sensor Tower that keyword stuffing can lower rankings and hurt conversion (secondary, unverified) — surfaced via search among results such as [Apsteq](https://apsteq.com/blog/app-keyword-optimization/) / [Udonis](https://www.blog.udonis.co/mobile-marketing/mobile-apps/complete-guide-to-app-store-optimization); attribution to a single page is uncertain, so do not quote it as fact.

**Research**
- An MDPI *Analytics* paper, "Can Length Limit for App Titles Benefit Consumers?", states there is no research directly examining the relationship between app-name length and consumers' download decision, and hypothesizes a threshold beyond which longer titles don't get more downloads (I saw only a search excerpt, not the results) — [doi:10.3390/analytics5010003](https://doi.org/10.3390/analytics5010003)
- An *International Journal of Interactive Mobile Technologies* paper notes average app name length of 23 characters (limit 30) and that stores favor a brand or generic name plus one keyword; it was not seen to test downloads against length — [i-jim article](https://online-journals.org/index.php/i-jim/article/download/14143/7675/54289) (may predate current limits/practice)

### Inferences
- The defensible statement: the name is indexed text on both stores, so a relevant descriptive word in it can help relevance for that query; size of the effect is unknown publicly and is outweighed or gated by behavior signals (installs, ratings, retention/quality).
- A new app with few installs is more likely to surface for long-tail descriptive terms than for head terms like "video downloader".
- Apple ranking and Google ranking differ: Apple has a hidden keyword field, so the name need not carry every keyword; Google has none, so the title and descriptions do that work.

### Gaps
- No trustworthy large-sample, methodology-published data on the title's causal effect on ranking or on impression→install conversion. Claims like "47% higher conversion" (attributed to App Annie on aggregator pages) could not be traced and should not be used.
- Full text of the MDPI paper not read.

## Recommended patterns, localizing titles (including Arabic), and A/B testing — can the name be tested?

### Takeaway
The common pattern is "Brand: short descriptor" within 30 characters. Names can be localized on both stores, Arabic included. Neither store's native A/B tool lists the app name as a testable element (Apple's lists only icon, screenshots, previews; Google's lists icon, feature graphic, screenshots, descriptions).

### Cited Findings

**Brand + descriptor**
- Many top apps add generic keywords to the title next to the brand; on Android this is prominent in Dating, Social and Photography — [AppTweak: keywords vs brand name](https://www.apptweak.com/en/aso-blog/optimizing-your-app-title-keywords-vs-brand-name) (vendor; article appears ~2.5 years old)
- Secondary figure attributed to AppTweak 2025: 41% of top iOS apps and 47% of top Android apps include generic keywords in the title — [ASO Agency](https://asoagency.io/blogs/optimizing-your-app-title); not found in AppTweak's own post, unverified. Note it means a majority of top apps do *not*.
- Apple's guidance leans to a distinctive, non-generic name plus a subtitle for explanation — [Apple: Product page](https://developer.apple.com/app-store/product-page/)

**Localization and Arabic**
- Apple supports Arabic among ~50 App Store localizations; the primary language is the fallback where no localization exists — [App Store localizations](https://developer.apple.com/help/app-store-connect/reference/app-information/app-store-localizations)
- Apple: "You can also translate your app's name and tailor your keywords to reflect the values of each market" — [Apple: Product page](https://developer.apple.com/app-store/product-page/)
- Google Play lets developers localize title, short description and full description; Arabic is supported; Play does not create localized listings itself (users may see machine-translated views) — [Play Console Help: translate and localize](https://support.google.com/googleplay/android-developer/answer/9844778?hl=en) (search excerpt)
- Google Play custom store listings can vary app name, icon, descriptions and graphics for targeted audiences (up to 50 listings) — [Play: custom store listings](https://play.google.com/console/about/customstorelistings/)
- Agency advice (they sell the service): write Arabic listing fields natively, not machine-translated, and research Arabic keywords per country — [Creative 4 All](https://creative4all.com/en/blog/app-store-optimization-arabic-english/)

**A/B testing**
- Google Play store listing experiments: default-graphics experiments test icon, feature graphic, screenshots; localized experiments test icon, feature graphic, screenshots and descriptions in up to five languages — [Play Console Help: A/B tests](https://support.google.com/googleplay/android-developer/answer/6227309?hl=en) (search excerpt)
- Google advises testing one asset at a time and running at least a week — [Android Developers: store listing experiments](https://developer.android.com/distribute/best-practices/grow/store-listing-experiments)
- Apple product page optimization: tests icons, screenshots, preview videos only; up to 3 treatments; up to 90 days; one test at a time; treatments localizable; alternate icons must be in the app binary; Apple suggests waiting for 90% confidence — [Apple: Product page optimization](https://developer.apple.com/app-store/product-page-optimization/)

### Inferences
- To test a name, use proxies: preference surveys / recall and spelling tests with target users (especially Arabic speakers), ad-creative click tests with different names, or sequential before/after title changes (confounded by seasonality). Custom store listings can show different names to different audiences but are targeting, not a randomized test.
- For Arabic, a practical pattern is keeping a Latin brand plus an Arabic descriptor (or a transliterated brand plus descriptor), checked for right-to-left display and the 30-character limit. This is reasoning, not a sourced finding.

### Gaps
- No official statement saying explicitly "app title cannot be tested" on Google Play; it is simply not listed. Verify in the current Play Console experiment setup.
- No data on whether Arabic-localized titles outperform English-brand titles in Arab markets.

## What matters for an Android video downloader: downloader policy, third-party trademarks, and distribution outside Google Play

### Takeaway
A downloader faces the biggest risk on store policy rather than naming alone: Google bans apps that induce or encourage copyright infringement, and Apple bans downloading from third-party sources without authorization. Putting "YouTube", "YT" or a variant in the name is a clear trademark/impersonation risk. Outside stores, discovery is mostly text matching on name/summary/description (F-Droid) and name/description/topics (GitHub).

### Cited Findings

**Downloader policy**
- Google: "We don't allow apps that induce or encourage copyright infringement" — [Play Console Help: Intellectual Property](https://support.google.com/googleplay/android-developer/answer/9888072?hl=en) (search excerpt)
- Google's listed violations (from a search excerpt that may be an archived version) include streaming apps that let users download a local copy of copyrighted content without authorization, and listings whose description or screenshots encourage unauthorized downloading — [Intellectual Property](https://support.google.com/googleplay/android-developer/answer/9888072?hl=en)
- Apple 5.2.3: "Apps should not ... include the ability to save, convert, or download media from third-party sources (such as Apple Music, YouTube, SoundCloud, Vimeo, etc.) without explicit authorization from those sources." — [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)

**Third-party trademarks in the name**
- YouTube API branding guidelines: never use the YouTube name, or any abbreviation, acronym or variant such as "YT" or "You-Tube", in conjunction with the overall name of your application; also no YouTube branding images — [YouTube API Branding Guidelines](https://developers.google.com/youtube/terms/branding-guidelines). These terms govern API clients.
- Apple 4.1(c) forbids another developer's brand or product name in your app's name or icon without approval — [Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- F-Droid: apps must not infringe third-party rights including trademarks; forks need a new application ID and corresponding name, icon and string changes; minor rebrands without meaningful improvement shouldn't be included — [F-Droid Inclusion Policy](https://f-droid.org/docs/Inclusion_Policy/) (page appears old; verify)

**F-Droid discovery**
- F-Droid 2.0 (Sept 2026) searches app descriptions, categories and translated content, not only names — [F-Droid 2.0 announcement](https://f-droid.org/en/2026/09/24/f-droid-2.0-a-new-chapter-for-android-freedom.html), [XenoSpectrum](https://xenospectrum.com/en/fdroid-update-install-privacy-changes/) (excerpts)
- A client merge request ordered results by name match, then summary, then description (merge status and applicability to 2.0 unconfirmed) — [fdroidclient !889](https://gitlab.com/fdroid/fdroidclient/-/merge_requests/889)
- The summary is what appears in the app list; metadata Name overrides other name sources — [Build Metadata Reference](https://f-droid.org/en/docs/Build_Metadata_Reference/)

**GitHub discovery**
- Without an `in:` qualifier, repository search matches name, description and topics, not README; `in:readme` searches README; `topic:` filters by topic — [GitHub Docs: searching for repositories](https://docs.github.com/en/search-github/searching-on-github/searching-for-repositories)

**Change to flag: Android developer verification (affects sideloaded and F-Droid/GitHub APKs)**
- Enforcement began 30 Sept 2026 in Brazil, Indonesia, Singapore and Thailand (seven participating stores initially), with global expansion to certified devices planned for 2027; exact 2027 timing is disputed between sources — [F-Droid forum](https://forum.f-droid.org/t/google-will-require-developer-verification-to-install-android-apps-including-sideloading/33123), [anoni.net](https://anoni.net/news/en/2026/10/fdroid-2-android-developer-verification/), [linuxundich](https://linuxundich.de/en/android-sideloading-google-developer-verification/)
- Unregistered apps will be installable via ADB or an "advanced flow" that includes a one-time 24-hour wait — [XDA](https://www.xda-developers.com/googles-controversial-advanced-flow-sideloading-rolling-out-ahead-of-stricter-developer-verification/)

### Inferences
- Avoid "YouTube", "YT", "Tube", "Insta", "TikTok", "Tik" etc. in the name, icon and arguably the listing headline. ("Tube" alone is not named in YouTube's rule; treating it as a risky variant is judgment.) A yt-dlp-based app is not necessarily a YouTube API client, but trademark and store impersonation rules still apply. A "not affiliated" disclaimer should not be assumed to cure a name that uses the mark.
- A general-purpose video downloader is very unlikely to be allowed on the Apple App Store, and risky on Google Play if it downloads from sites that don't authorize it (especially YouTube). A GitHub-releases / F-Droid route makes store ASO largely moot; there the levers are a distinctive, searchable name, a descriptive one-line summary/description containing "video downloader", GitHub topics, and word of mouth.
- A distinctive brand matters more off-store: users find these apps through web search and recommendations, where a generic name ("Video Downloader") is hard to single out.
- F-Droid inclusion is not automatic for an app bundling prebuilt yt-dlp/FFmpeg binaries; check F-Droid's build-from-source requirements separately (not researched here).

### Gaps
- No official Google statement naming YouTube downloaders specifically was retrieved (the YouTube Terms of Service restriction on downloading was not fetched in this session).
- No F-Droid guidance on naming downloaders, and no GitHub documentation of how "best match" ranks repositories.
- No data on how much name choice affects F-Droid or GitHub installs.
