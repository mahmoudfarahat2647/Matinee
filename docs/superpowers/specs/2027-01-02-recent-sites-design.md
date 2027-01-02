# Design: managing recent sites in the Browser (save or remove each one)

Status: **approved (2027-01-02). Implemented.**

Layout prototype (opens in any web browser): [2027-01-02-recent-sites-prototype.html](2027-01-02-recent-sites-prototype.html). It has 3 layouts; switch between them with the arrows. It is throwaway.

## Problem

The Browser start page shows the last 8 sites and gives no control over them. To remove one site you have to use **Browser data → Clear** in Settings, which removes every site and also signs you out of websites. A site you like drops off after you visit 8 others.

## Solution

Each recent site has two buttons:

- **✕** removes that site only.
- **☆** saves it. Saved sites move to the top under **Saved**, and neither the limit of 8 nor clearing browser data removes them.

## Decisions

| Question | Proposed decision |
|---|---|
| What does "history" mean here? | The recent sites on the start page. The app does not store a log of every page, and we will not add one |
| Removing a site | ✕ on a Recent row, with no confirmation and no Undo. The site returns if you visit it again |
| Removing a saved site | It has no ✕. Tap ★ first, which moves it back to Recent, then ✕, so one mis-tap cannot lose it |
| Saving a site | ☆ / ★ on the row |
| Limit of saved sites | 8 |
| Limit of recent sites | 8, not counting saved ones |
| Clearing browser data | Removes recent sites and keeps saved ones |
| Selecting several sites at once | No. The list is small and ✕ is enough |

**Why no Undo?** A message with a button stays on screen until it is answered, and the Retry messages use the same place. Removing a recent site is also cheap to reverse.

**The three layouts in the prototype:**

- **A:** ✕ only. The simplest, but nothing can be saved.
- **B:** an Edit button, tick sites, then Remove or Keep only these. Removing several sites is faster, but removing one takes 3 taps and there is no ✕.
- **C (approved):** Saved and Recent, with ☆ and ✕ on Recent rows and ★ only on Saved rows. The only one with both the ✕ and saving.

## Names

- **Recent site:** a site the app recorded by itself.
- **Saved site:** a site the user tapped ☆ on.

## Behaviour

- Tapping the row opens the site, as it does now. ☆ and ✕ each have a tap area of at least 44, and tapping them does not open the site. The `›` arrow is removed.
- The **Saved** heading shows only when there is a saved site. The **Recent** heading shows only when both sections exist, so with nothing saved the page looks as it does today.
- Order inside each section: most recently visited first.
- Visiting a saved site updates its address and title, and it stays saved.
- ★ on a saved site moves it to the top of Recent (its visit time becomes now), so that an old one does not disappear at once.
- A Saved row has ★ only.
- With 8 sites saved, ☆ shows a short message at the bottom with no button (through `_showMessage`): "You can save up to 8 sites. Unsave one first."
- When the last row is removed, the ticket drawing returns.
- If storage fails, the list on screen stays as it is and no message appears, as with recording a visit today.
- ✕ removes the row from the list only. The site's cookies and stored data stay.

## English texts

| Where | Text |
|---|---|
| Headings | Saved, Recent |
| Button descriptions (screen reader) | Save, Remove from saved, Remove |
| Limit | You can save up to 8 sites. Unsave one first. |
| Browser data question | Clear browser data? Recent sites go away, and websites sign you out. Saved sites and videos stay. |

## Implementation

- **`IRecentSites`:** `RecentSite` gains `saved`. Two new methods: `remove(host)` and `setSaved(host, saved)`; the latter returns `false` when the limit is reached. `list()` returns all saved sites and the last 8 recent ones. `clear()` removes only unsaved sites.
- **Database v5:** a column `saved INTEGER NOT NULL DEFAULT 0` in `sites`. The upgrade must work on a database that already has the column (an earlier version of the app sets the version back and leaves the tables), so check that it is missing before `ALTER TABLE`. A new install creates it in `onCreate`.
- **`record` has to change:** it uses `ConflictAlgorithm.replace`, which would reset `saved` to 0 on every visit. Keep it one SQL statement that takes the old value (`COALESCE((SELECT saved ...), 0)`). Do not use `UPSERT`, which older Android versions do not have.
- **Limit of 8:** the trim after recording, and after unsaving, looks at `saved = 0` only.
- **No transactions**, as elsewhere on the screen side. The limit of saved sites is a condition inside the same `UPDATE` statement.
- **Screen:** `BrowserStartPage` takes `onRemoveSite` and `onToggleSaved`. `browser_tab.dart` reads the list again after every change, and only the last answer counts, so that an older read cannot bring a removed row back.
- **`AGENTS.md`** is updated with v5 and the rules for saved sites.

## Tests

All Dart, with no new emulator step. The existing Browser data step in `share_smoke_test.py` looks for "Clear browser data?" and checks that the sites are gone; it has no saved site, so it should pass unchanged.

- **`sqflite_recent_sites_test.dart`:** removing one site; visiting a saved site keeps it saved; a saved site survives 8 newer visits; a ninth site cannot be saved; unsaving puts it at the top of Recent; `clear` keeps saved sites; the upgrade from v4 keeps the rows; the upgrade works on a database that already has the column.
- **`browser_start_page_test.dart`:** when each heading shows; ☆ and ✕ do not open the site; tap area size; a long Arabic title; the drawing returns after the last removal.
- **`webview_browser_data_test.dart` and `settings_screen_test.dart`:** saved sites stay, and the new question.

## Done when

- You remove one site, the others stay, and it is still gone after closing and reopening the app.
- You save a site, visit 8 others and clear browser data, and the site is still there.
- Sites recorded before the update are still there after it.

## Points that need approval

1. ~~**Layout**~~ Decided: C (Saved + Recent).
2. **Changing `IRecentSites`** (a domain interface).
3. **Upgrading the database to v5.**
4. **Changing the approved Browser data text**, and with it what clearing means: saved sites stay.
5. **The controls are available only before the first page.** The start page does not come back after a site is opened until the app restarts. The proposal is to accept this for now. The alternative, a button back to the start page, is extra work.
6. **A saved site has no ✕**, so removing it takes two taps.

## Out of scope

- A log of every page, and searching it.
- Adding a site by hand, renaming it, or reordering saved sites.
- Saving a site while its page is open (from the address bar).

## Known limits

- There is one row per site, not per page: a saved site opens the last page you visited on it.

## Changes to the Matinee design

If approved, this amends [the Matinee design](2026-12-29-matinee-design.md): the recent sites line in its browser section, the "clearing Browser data" bullet, and the Browser data text in its English texts.
