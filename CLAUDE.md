# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Jadavil ("جداول — tables of my story") is a self-regulating "this day in history" app. It is built on the same framework, stack and design language as **Lisanish v2** (`alimadras/lisanish-v2`): when a pattern is missing here, copy it from there. The full roadmap is in `docs/plan.md`. Phases: 1 scaffold + calendar ✅ · 2 Wikipedia seed (scraper ✅, `submitCandidates` ✅, `promoteCandidates`/`today`/`event`/`refresh` ✅) + read-only cards (Today page ✅) · 3 sign-in, engagements, points, leaderboard, My contributions ✅ · 4 self-regulation (rules ✅) + admin pages ✅ · 5 zoomable timeline ✅ · 6 support + submit + leaderboard ✅ · 7 document parser ✅ · 8 gated Fatimid section ✅ · 9 Play Billing ✅.

## Toolchain

- Flutter SDK is pinned via **FVM** to channel `stable` (`.fvmrc`). Always prefix flutter/dart commands with `fvm`.
- Android builds need **JDK 17**. Kotlin DSL Gradle (`build.gradle.kts`). Bundle ID / applicationId: `com.musaaid.jadavil`. Pins: Gradle `9.5.0`, AGP `9.1.1`. Do not downgrade.
- Dart SDK constraint: `>=3.4.0 <4.0.0`.
- Icon + splash come from the artwork `tools/branding/artwork.png` (the leather book with the "جداول" emblem; kept outside `assets/` so it is not bundled). `tools/generate_icon.py` (Pillow) straightens the cover emblem from its perspective ellipse into a circle (`CX/CY/SEMI_A/SEMI_B/TILT_DEG`, `TURN_DEG` levels it) and writes `assets/branding/`: `icon_source.png` (round emblem on leather #202F3F), `icon_foreground.png` (adaptive, inside the 66% safe zone), `splash_source.png` (the whole book, on a white splash) and `splash12_source.png` (Android 12+). `flutter_launcher_icons` + `flutter_native_splash` (config in `pubspec.yaml`) emit the platform assets. The **Regenerate branding** workflow (`.github/workflows/branding.yml`, manual) runs all three and commits.

## Commands

- `fvm flutter pub get`
- `fvm flutter run -d chrome --dart-define=JADAVIL_API_KEY=<key> --dart-define=GOOGLE_OAUTH_CLIENT_ID=<id>`: the defines are compile-time (`String.fromEnvironment`), so pass them on every target once the sync and auth layers land (Phase 2/3). Phase 1 needs none.
- `fvm flutter analyze lib test`
- `fvm flutter test test/hijri_test.dart test/shell_smoke_test.dart test/event_model_test.dart test/today_page_test.dart test/home_deck_test.dart test/latest_test.dart test/personal_rank_test.dart test/search_test.dart test/auth_test.dart test/guest_test.dart test/engagement_test.dart test/leaderboard_test.dart test/my_contributions_test.dart test/rules_ui_test.dart test/timeline_lod_test.dart test/timeline_page_test.dart test/support_submit_test.dart test/fatimid_test.dart test/billing_test.dart`
- `JAVA_HOME=<jdk17> fvm flutter build apk --release --dart-define=...`

## Architecture

### Boot (`lib/main.dart`)
`async` main: `CalendarService.instance.load()`, `AuthService.instance.load()` (restores the session from prefs; its `me` refresh is unawaited), then an unawaited `SyncService.instance.hydrate()` (refreshes cached days), then it reads `onboarding_completed_v1` from SharedPreferences to choose between `Onboarding` and `Shell`.

### Sign-in (`lib/services/auth_service.dart`, `lib/pages/sign_in.dart`, `lib/pages/account.dart`)
- Google / Apple, the Lisanish flow and the **same server `users` / `auth_tokens`**, so one account covers both apps. Setup: `docs/oauth_setup.md`. Browsing needs no account; signing in is what earns points.
- `AuthService` keeps state only: **its requests go through `SyncService.call`**. It sets `SyncService.tokenProvider`, so every op sends the token in **both** `Authorization: Bearer` and `X-Auth-Token` (msbhorizons strips the first).
- Persisted: `auth_token_v1` and the last user row `auth_user_v1`, so an offline boot stays signed in. **Only a 401 from `me` signs out**; network errors keep the session.
- `AuthUser` carries `points`, `rank` (null when hidden), `alias`, `leaderboardVisible`, `fatimidAccess`; `publicName` = alias, else name, else the email's local part. Never show provider subjects.
- Drawer: the header shows the reader's name and points; the tile is **Sign in** or **Account** (alias, leaderboard visibility, sign out). Alias rules (`AccountPageRules`) mirror the server: 2–40 characters, no `<` `>` or control characters, '' clears it.
- **Guests** (`AuthService.signInAsGuest`, *Continue as a guest* on the sign-in page): a random 32-byte secret in prefs `guest_secret_v1` (kept across sign-out, so the same guest comes back; uninstalling loses it) → `authGuest`. `AuthUser.guest` / `AuthService.isGuest`. A guest earns points but is off the leaderboard (switch disabled), and the Fatimid request and Support buying send it to **Link Google** (the sign-in page, titled *Link an account*). Google / Apple from a guest **send the guest's token**: a new identity is attached to the guest's account (points kept, `linked`, secret dropped); an identity that already has an account signs into that one and `guestPointsLeft` says what stayed with the guest.
- The sign-in page scrolls (with the guest option it is taller than small screens); tests scroll to a button before tapping it.
- Tests set `AuthService.instance.googleIdTokenOverride` / `appleCredentialOverride` instead of the platform sheets, and call `resetForTest()`. **After signing in from `setUp`, `await EngagementService.instance.drain()`**: sign-in starts a drain outside the widget test's fake clock, and a page's own drain would otherwise wait on it until `pumpAndSettle` times out.

### Engagements (`lib/services/engagement_service.dart`, `lib/widgets/engage_panel.dart`, `lib/widgets/engage_sheets.dart`, `lib/data/point_rules.dart`)
- Kinds: `relevance` (1–5), `verdict` (true/false, optional source), `alt_date` (date + required source), `translation` (per language), `comment`, `witness` ("I was there", optional testimony; only non-recurring events from the last `kWitnessYears` = 100 years).
- **Local-first.** `submit` writes the reader's row to `mine` (shown at once) and queues it in `outbox`, then `drain()` sends `engage` batches (≤ 50). A queue row is deleted only after the server answered for it; network failures keep it. Drained after each action, on sign-in, at boot and on `AppLifecycleState.paused`. Sign-out drains, then clears `mine` + `outbox`.
- Queue rows are keyed by **okey** `event:kind:ukey`: one relevance / verdict / witness per event and one translation per language, so an offline edit replaces the queued one. Comments and alternate dates get their own (client id).
- **A re-send replaces the server row**: always send the kind's full state (e.g. the verdict with its source), never a partial patch.
- Item errors (`limit`, `same_date`, `not_recent`, `not_found`, `field:*`) drop that item and reload `mine` from `myEngagements`; the rest of the batch stands.
- Points: `point_rules.dart` mirrors the server's `POINT_RULES` only to show an optimistic "+N". Every `engage` answer carries the user row, which goes to `AuthService.applyServerUser`. **Change both rule tables together.**
- `EngagePanel` sits at the bottom of `EventDetailPage` ("Your take"): counters, stars, verdict chips, Other date, Translate, I was there, and the discussion (`discussion` op). Any action takes a signed-out reader to `SignInPage` first. It reloads `mine` only when the sign-in state changes.
- DB v2 added `outbox` and `mine` (non-destructive `onUpgrade`).

### Self-regulation in the app (Phase 4)
- **Reading language** (`lib/services/reading_service.dart`, `reading_lang_v1`, set on the *Calendar & language* page). `EventCard` and `EventDetailPage` show `HistEvent.translationIn(lang)` when readers promoted one (right-to-left for ur/ar/fa via `textDirectionFor`); the event page has a *show the original* toggle. No translation in that language → the original.
- **Also dated**: `HistEvent.altDates` (other dates that passed) show in a box under the date, with their sources.
- `EngagePanel` lists **Readers' proposals** (`proposals` op: everyone's translations and other dates, with support against the threshold) with an **Agree** chip (not on your own). Votes and **Report** (on others' comments/testimonies) go straight to the server, not through the queue. After a vote or a status-changing engagement, `onEventChanged` makes the page re-fetch the event.

### Timeline (`lib/pages/timeline.dart`, `lib/timeline/`, `lib/services/timeline_service.dart`)
- Pinch or scroll to zoom (14 days to 8000 years), drag to pan, plus zoom / *all of history* buttons. CE/AH toggles the axis calendar. No double-tap zoom: it delays every label tap by the double-tap timeout.
- **Level of detail** (`timeline_lod.dart`, pure): the view is cut into buckets on an **absolute grid of power-of-two day sizes**, the smallest at least `bucketPx` (120) wide. Each bucket shows its most relevant event as a label **above** the axis, the next one as a label **below** it (`labelsPerBucket: 2`, `LodNode.slot`), and the next 3 as dots. The axis runs through the **middle** of each lane; a lane too short for two label rows falls back to one label above an axis near its bottom. Because buckets nest as you zoom, **zooming in can only add detail, never hide an event** (tested). Labels are clamped inside their bucket, so they never overlap. Order = `compareTimelineItems`: relevance desc, selected, id, **the same as the server's `range` ORDER BY**; keep them in step.
- **Fetching**: `tilesFor` gives aligned 2^level-day tiles, at least one view wide. `TimelineService.ensure` fetches each (filter, tile) once per session with `range` (top `tileLimit` = 120 by relevance) and keeps every item. A coarse tile's top N contains every finer tile's events above its cut-off, which is what keeps the reveal monotonic. Offline it falls back to cached events (`DBHelper.eventsInJdnRange`) without marking the tile done.
- **Axis** (`time_axis.dart`, pure): days when a fortnight fits, else months, else years at 1/2/5/10/… steps, ticks ≥ 80 px apart. Years tick on round *historical* numbers (no year zero: "500 BCE" is astronomical −499; Hijri "N BH").
- **Filters**: kinds (events, births, deaths; observances have no year and never appear), regions (continents) and countries from `placeFacets`, ORed. **Lanes**: with 2+ regions and *compare side by side* on, one lane per region (≤ 4, name order), each fetched and laid out on its own. Each filter combination is its own tile cache (`TimelineFilter.key`).
- **Fatimid first**: `compareTimelineItems` (and the server's `range` ORDER BY) put `section = 'fatimid'` before relevance, so for an approved reader a Fatimid event always wins its slot. The filter sheet offers **Fatimid history only** (`TimelineFilter.section`, shown as a removable pill) on the main timeline for approved readers.
- Tapping a label (or near a dot) loads the full event (`SyncService.loadEvent`) and opens `EventDetailPage`.

### Latest entries (`lib/pages/latest.dart`)
- Drawer **Latest entries** (and *See all* on Today's strip): the newest published events whatever their date, newest first, as the same deck (EventCard + `QuickEngage`), 50 a page via `SyncService.loadLatest` (op `latest`, keyset `before_id`, cached with `upsertEvents`), the next page fetched within 5 cards of the end. Online only (*Try again*). `LatestPage(section: 'fatimid')` asks for that section only. `loadLatest` returns a `LatestBatch` (`events`, `more`, `beforeId`); don't name it `LatestPage`, which is the page widget.
- **Where you are** (`HomePlaceService`, `home_country_v1`: auto / none / ISO code; *Calendar & language* page): defaults to the phone's region (locale country code); `lib/data/countries.dart` (`kCountriesByIso`, GENERATED with the PHP table by `export_countries.py`) maps it to the country and region places use. Never sent to the server.
- Languages (`kTranslationLanguages`) start with **Lisaan ud Dawat** (`lsd`, right to left).

### Search (`lib/pages/search.dart`, `lib/services/search_service.dart`, `tools/admin/_jadavil_search.php`)
- Opened from the AppBar search icon, the drawer, the Go-to-date sheet, and from an event page: tapping its **place, a person or a source** searches for that (`SearchPage(initial:)`; a source is searched by book title, else the site/paper, else its title; `sourceSearchTerm`).
- Fields: words (all must appear in title/summary/details), person, place (name, area, country or region), source (title, author, work, publisher, kind, link), and a date in the Gregorian **or** Hijri calendar: any of day, month, year (year as written: −44 = 44 BCE, −N = N BH). Approved readers get *Fatimid history only*. Every given field must match (AND). Online only.
- `SearchResults` (ChangeNotifier) pages the `search` op 50 at a time, **oldest first**. Tapping a result opens `SearchBrowser`: the event page (`EventDetailPage(bottomBar:)`) with **‹ Earlier · N of M · Later ›** through the same results, fetching the next page when stepping past the last one.
- Server `search {q?, person?, place?, source?, calendar, year?, month?, day?, categories?, sections?, cursor?, limit ≤ 100}` → `{total, events, cursor, more}`; `empty_search` (400) when nothing is given; LIKE with `%`/`_` escaped; order `COALESCE(jdn, −2147483647), id` (observances first) with the keyset cursor `"jdn|id"`; a year excludes observances; a day needs day/approximate precision. Sections are gated like every read op.

### Submit an event and Support (`lib/pages/submit_event.dart`, `lib/pages/support.dart`)
- **Submit an event** (drawer, signed in): kind, title, what happened, a day/month/year in the Western **or Hijri** calendar (BCE/BH, approximate), place + country, people (comma-separated), one source. Online only, not queued; the form keeps one `client_id` (`lib/services/ids.dart`) until it succeeds, so a retry is never a duplicate. *Your submissions* lists waiting / published (tap opens the event) / not accepted with the editor's note. Points: `kSubmitPoints` 10 on submit, `kSubmitApprovalBonus` 25 when published (mirror of the server's `POINT_RULES['submit']`).
- **Support Jadavil** (drawer, anyone; buying needs sign-in): tiers come from `supportInfo`, with the store's localized price when there is one. The provider is chosen by the server's mode: `SupportService.providers['play']` (`PlayPurchaseProvider`, `in_app_purchase`, Android only) or `['mock']`. `mode == 'play'` on a device without Play shows *Support through Google Play* with the buttons off; `off` shows *Support opens soon*; `mock` a test-mode banner.
- **Receipts** (`Receipt`: tier, provider, order id or Play purchase token, user id) are saved in prefs (`support_pending_v1`) **before** they are sent and removed only when the server answered: confirmed, or refused for good (`SupportService.finalErrors`), and only then does the store close the purchase (`finish` → `completePurchase`). Network errors, `play_pending`, `play_unreachable` keep them; `deliverPending()` resends at boot (`SupportService.start` from `main`), on the Support page and after a late payment. A queued receipt of the same tier is resent instead of buying again. Receipts are only sent from the account that bought them.
- Play purchases are consumables bought with `autoConsume` and the server's `account_tag` as `applicationUserName` (Play's obfuscated account id). Pending payments throw `PurchasePending` and arrive later through the purchase stream as late receipts; `restore()` at boot surfaces purchases the app closed on. Setup: `docs/play_billing.md`.
- The leaderboard's **Supporters** tab sums `support` points.

### Fatimid history (`lib/pages/fatimid.dart`, `lib/services/fatimid_service.dart`)
- Drawer entry **Fatimid history** for everyone (lock icon until approved). Signed out: sign in first. Signed in: the request form (ITS ID, 8 digits; *I am a Jamea alumnus* → TR number; optional note) or the request's state: waiting (check again, correct details, withdraw), rejected / revoked with the editor's reason and the form again, or *Requests open soon* while the server has no access key. Approved: tabs **This day** (`Today(section: 'fatimid')`, a filter on the day's cache) and **Timeline** (`Timeline(section: 'fatimid')`, `TimelineFilter.section` → `sections` in `range`).
- **The ITS ID and TR number live only in the form's text fields**: sent once by `FatimidService.request`, never saved (no prefs, no DB), fields cleared after sending, keyboard learning off. The server never sends them back.
- `AuthService.fatimidApproved` follows the user row (`fatimid_access`). When it flips, `_sectionsChanged` calls `DBHelper.resetSections` (access ended, incl. sign-out: delete cached `section = 'fatimid'` rows, which the server would never tombstone; either way forget `day_fetches` so days are fetched again) and `TimelineService.clear()`.

### My contributions (`lib/pages/my_contributions.dart`)
- Drawer entry for signed-in readers. Online and paged (`myContributions`, 50 a page, keyset on id). It first drains the outbox, so the history includes queued actions; a "N waiting to send" card with **Send now** shows while anything is queued.
- Header: total points + tier. "Today: …" lists each kind's points today against its daily cap, flagging "(limit reached)", so readers see why an action earned 0.
- Kind filter chips carry counts. Each row shows the event (year · title), what the reader did (`describeContribution`, `formatEngageDate`) and the points it earned; tapping opens the event. Rows for events the reader can no longer see say "Event no longer available".

### Leaderboard (`lib/pages/leaderboard.dart`)
- Pushed from the drawer. Period tabs (This week / This month / All time) × kind chips (Everyone, Verifiers, Translators, Witnesses, Discussion; Supporters comes with Phase 6). Online only; switching tabs clears the old rows.
- Rows show rank (competition ranking: ties share a rank), public name, badge tier and points. The tier comes from the row's **all-time** `total`, not the period points. Tiers live in `kBadgeTiers` (`lib/data/point_rules.dart`): Taalib 0, Kaatib 100, Raawi 500, Muhaqqiq 2000, Muarrikh 10000.
- The reader's own row is highlighted in the list, or pinned below it with their live rank; hidden readers and signed-out readers get a note instead.
- **Public names**: other readers only ever see the alias, else "First L." (`jdv_public_name` on the server, `AuthUser.shownAs` in the app). Never show the full name or email of another reader.

### Shell (`lib/pages/shell.dart`)
- Scaffold and themed AppBar. The AppBar carries a Hijri date pill, which opens `CalendarSettingsPage`, and a `?` icon for the help sheet.
- Drawer, with top-level sections in an `IndexedStack`: **Today** (`lib/pages/today.dart`) and **Timeline** (`lib/pages/timeline.dart`).
- Secondary pages are pushed: Calendar, About, Help.
- The body sits inside `LinenBackground`.
- New top-level sections go into the `IndexedStack`. Everything else is a pushed page.

### Calendar (`lib/calendar/`): load-bearing, keep pure Dart
- **Every date is a Julian Day Number (int).** Western and Hijri dates are both views of a JDN, so BCE dates, pre-Hijra dates and both calendars sort on one axis. Store the JDN, and derive display values from it.
- Western dates follow the historical convention: **Julian before 15 Oct 1582, Gregorian from then on** (`westernToJdn` / `jdnToWestern`, cutover JDN 2299161). Wikipedia and most sources record old dates this way, so never run a pre-1582 date through the proleptic Gregorian conversion. Years use astronomical numbering internally (1 BCE = 0). `WesternDate.displayYear` / `formatWestern` add the "BCE".
- Hijri uses the **tabular Misri / Fatimid calendar**: leap years 2,5,8,10,13,16,19,21,24,27,29 of the 30-year cycle, with the astronomical (Thursday, JDN 1948439) epoch. This matches the Dawoodi Bohra calendar: 1 Shawwal 1445 = 9 Apr 2024, 1 Muharram 1446 = 7 Jul 2024. `HijriCalendar` also offers the other leap patterns and the civil epoch, but the app uses `HijriCalendar.misri` with the user's `adjustDays` (±2).
- Year ≤ 0 means before the Hijra; `formatHijri` shows it as `N BH`.
- `date_format.dart` holds the month names (transliterated + Arabic) and `DatePrecision` (day / month / year / approximate). An approximate date must never be shown as exact.
- `tools/jadavil_common/hijri.py` is the Python port, used by `tools/wiki_seed` now and `tools/parser` in Phase 7. It must stay **exact**: both sides test against `test/fixtures/calendar_vectors.json`.

### Today page, cache and sync (`lib/pages/today.dart`, `lib/services/dbhelper.dart`, `lib/services/sync_service.dart`)
- **Today** is compact (small `DateBadge`, dense controls) and shows:
  - the day's `DateBadge`, with ‹ › arrows, a **Go to a date** button (Gregorian `showDatePicker`, or Hijri `showHijriDatePicker` in `lib/widgets/hijri_date_picker.dart`; picking switches the basis to that calendar and shows that day/month in every year) and a *Back to today* icon;
  - the Gregorian/Hijri basis toggle and the caption "Events on D Month, in every year";
  - category filter chips with counts, plus **Fatimid only · N** for approved readers on the main page (`_fatimidFilter`);
  - the Go-to-date sheet also offers **Search events…** (the Search page);
  - by default a **deck** (`PageView`): one compact `EventCard` at a time with `QuickEngage` (`lib/widgets/quick_engage.dart`) as its footer: **Interesting** (relevance 5) / **Not interesting** (relevance 1) plus Translate, I was there (recent events only), Not true (verdict false) and Other date icons that open the `engage_sheets`. The deck runs **through time** (`compareChronological`: observances first, then oldest to newest); the list keeps the server's order. Under the deck, `YearScrubber` (`lib/widgets/year_scrubber.dart`) has one evenly spaced tick per card (gold once marked) and a thumb with the year: tap or drag to jump to a year. A relevance mark moves to the next unmarked card; a progress bar counts "N of M marked"; the page after the last card says when all are done. The deck holds **every event of the day** (after the kind / Fatimid-only filters, no cap), so a reader can mark as many as they like; the scrubber thins its ticks when hundreds are packed. The deck opens on the first unmarked card. A list icon toggles the full list. Card titles are regular weight, not bold. Cards show the status chip only for **Verified** / **Disputed**; pending (nearly every event, waiting for readers' verdicts) shows only on the event page, as *Not yet verified*. Under the deck, in a band of their own outside the swiping card (≤ 45% of the height, scrolling on its own), **Most relevant today** (`lib/widgets/top_cards.dart`): small tinted tiles in a horizontal row (year, relevance-tier dot, title, a check once marked), never the card in view; tapping one makes it the main card. They are **personal** (`lib/personal/personal_rank.dart`, pure, `personalTop`): **every Fatimid event first** (never cut, for readers with access), then the best `topCount` (20) others by `personalScore` = community relevance + Wikipedia's pick (+0.10) + sources (+0.03 each, ≤ 5) + the reader's taste + where they are (their country +0.20, else region +0.08); a card they marked Not interesting sinks (−1). Taste (`ReaderProfile.build`, rebuilt after each mark) learns on the phone from every relevance mark in `mine` (`DBHelper.relevanceMarks` + `eventsByIds`): each feature of a marked event (person, place, country, region, non-Wikipedia source, kind) nets +1 per Interesting and −1 per Not interesting, counted through tanh so a few marks matter and many can't drown the rest. Under them, **New in Jadavil** (`LatestStrip`): the 10 newest entries (`latest` op) in smaller gold tiles, with *See all* → the Latest page; tapping one jumps to it in the deck, or opens its page. The scrubber stays pinned under the deck. Moving to a card more than 2 away (a tile, the scrubber, *start again*) jumps instead of animating, which would build every card in between.
  - **Performance (a day is hundreds of cards):** marks come from one `relevanceMarks()` query; DB change bursts (a mark writes several times, sync writes) are read once after 250 ms; the profile re-learns 400 ms after a run of marks; the sorted deck and the ranking are cached per change of their inputs (`_shown`, `_topFor`), never computed per frame. In release builds big server answers (`SyncService.decodeJsonBody`, > 32 KB) and big days (`DBHelper.decodeRows`, > 60 rows) are decoded on a background isolate; `refresh` checks cached days in memory (`fetchedDayKeys` + `dayKeysOf`), never per event.
  - Comments, stars, sources and the rest stay on `EventDetailPage` (`lib/pages/event_detail.dart`), opened by tapping the card. Relevance ≥ 4 reads as "relevant" (`isRelevantScore`).
- Pull-to-refresh forces a server fetch. If the server can't be reached, cached cards stay and an offline banner appears; with nothing cached, a *Try again* card is shown.
- **Caching is per day, not a full mirror.** The corpus is about 100k events, so the app never pulls all of it.
  - `SyncService.loadDay(basis, m, d)` serves from `DBHelper` when the day was fetched less than `dayTtl` (12 h) ago. Otherwise it pages `today` and calls `DBHelper.replaceDay`, which also drops rows the server stopped returning.
  - The first `today` answer seeds the `refresh` cursor (`refresh_cursor_v1`).
  - `SyncService.refresh()` runs from `hydrate()` at boot. It applies later changes only to cached events or cached days, and it deletes tombstoned events.
- **Local schema** (`jadavil.db` v1):
  - `events` stores the server payload JSON plus the query columns: `greg_m/d`, `hijri_m/d`, `jdn`, `relevance`, `selected`, `category`, `section`, `status`, `updated_at`.
  - `day_fetches(basis, month, day, fetched_at)` records which days have been fetched.
  - The payload can grow without a schema bump. `HistEvent.toJson` must round-trip `fromJson`, and a test checks this.
  - Places and people get their own tables when the Phase 5 timeline filters need them.
- **The Hijri adjustment applies to *today* only.** `DateBadge(applyAdjust: false)` shows event dates in the plain tabular calendar, which is the one the server matches Hijri days on.
  - The Hijri basis sends the Hijri month/day of the user's *adjusted* today. So a card's Hijri day always equals the Hijri day shown at the top of the page.
  - Hijri days have no observances, because those carry no Hijri date.
- `lib/models/event.dart` holds `HistEvent`, `EventDate`, `Place`, `Person` and `Source`. `Source` keeps the raw fields, because each citation kind has different ones.
- **Without `--dart-define=JADAVIL_API_KEY`**, the app runs from the cache only (empty on a fresh install). Widget tests call `DBHelper.instance.useMemoryForTest()` (the real DB open does file I/O that hangs under the fake clock) and set `SyncService.instance.apiKeyOverride` + a `MockClient`.

### CalendarService (`lib/services/calendar_service.dart`)
- Singleton with two notifiers:
  - `ValueNotifier<HijriCalendar> calendar`, which carries the adjustment.
  - `ValueNotifier<TodayBasis> todayBasis`, which decides whether "this day" matches on the Western or the Hijri day/month.
- Persisted under `hijri_adjust_days_v1` and `today_basis_v1`.
- `DateBadge` (`lib/widgets/date_badge.dart`) listens to `calendar`, so a settings change re-renders every date. Event dates pass `applyAdjust: false` (see Today page). Always show dates through `DateBadge` or `formatHijri`/`formatWestern`.

### Theming (`lib/theme.dart`)
- Same palette as Lisanish: deep navy #0B2545 primary, muted gold #C9A24B accent, warm cream #F5F0E3 scaffold, with the linen hatch (`lib/widgets/linen_background.dart`) behind every screen.
- Import the `AppColors` semantic tokens and never raw `Colors.*` in feature code. Jadavil adds the status tokens (`verified*`, `disputed*`, `pending*`), points tokens (`points*`) and timeline tier tokens (`timelineTier1..3`).
- Script font: `kScriptFont = 'Amiri'` (SIL OFL 1.1) for any Arabic text.

### Onboarding + help
`lib/pages/onboarding.dart` (copied from Lisanish) and `lib/widgets/help_sheet.dart` both render from `kOnboardingSlides` in `lib/data/onboarding_slides.dart`. Edit the copy in that one place.

### Wikipedia seed (`tools/wiki_seed/`, see its README)
- Stdlib-only Python. It turns the 366 Wikipedia date pages into `seed_candidates` rows (`candidates.jsonl`) and writes a `report.json`. It reads three sources:
  - the on-this-day REST feed, for the items, linked pages and coordinates;
  - the date page wikitext, for each item's own `<ref>` citations and the revision id used in the CC BY-SA attribution;
  - optionally (`--wikidata`) SPARQL, for whether a page is a person, birth/death places, event locations, countries, continents and sitelinks.
- Responses are cached gzipped in `tools/wiki_seed/cache/` (gitignored). Run it locally with `python3 -I tools/wiki_seed/scrape.py --from MM-DD --to MM-DD`, or from **Actions → Wikipedia seed**, which keeps the cache and uploads the output as an artifact.
- Dates: feed years are historical (`-44` = 44 BC) and are stored as astronomical `year` plus `display_year`. `jdn`, `western` and `hijri` come from `tools/jadavil_common/hijri.py`, the Python twin of `lib/calendar/hijri.dart`. Both are tested against `test/fixtures/calendar_vectors.json`; **change one, change both, add a vector.**
- Nested observances: the feed sends each sub-observance as its own item with text `"<parent>\n<child>"`, and `wikitext.py` mirrors that with one line per child, carrying the child's own refs.
  - A child takes its own title. Its summary is "<child>. Related to <parent>.", and its place comes from the child line (Vanuatu, not the Commonwealth).
  - Under a list heading such as "Christian feast day:", the title is "<heading>: <child>".
  - The feed omits real parents such as Boxing Day, so `_synthetic_parents` rebuilds them. Headings are not rebuilt.
- **Coordinates are Earth only**: a Wikidata literal with another globe's IRI (`<…/Q111> Point(…)`, Mars) or a feed page with `globe` ≠ earth is no place (`wikidata._point`, `location._earth_point`), and longitudes are folded into −180..180. Space-probe items on Mars or Venus fall back to a country in their text or `needs_location` (the server rejects `place.lng` out of range).
- Wikidata entities are cached **parsed**, in `ENTITY_TABLE` (`entity_v2`) of the cache SQLite. When you change how entities are parsed, bump the table name so old rows are fetched again (v2 came from the Earth-only fix, whose old rows kept a Mars 0..360 longitude). `_as_place` also rejects any lat/lng out of range, so a stale row is never a place.
- Place resolution order: a linked non-person page with coordinates (the most precise wins); then Wikidata P276/P19/P20; then a country named in the text. If none of these finds a place, the row is marked `needs_location`. Every place and person carries a `confidence` and a `method`.
- `--upload` POSTs `op: submitCandidates` batches to `jadavil_api.php` (see Server below) with `JADAVIL_API_URL` / `JADAVIL_API_KEY` / `JADAVIL_ADMIN_TOKEN` in the environment. It works with `--offline`, because offline only applies to Wikipedia. It prints the rows the server rejected and sums the server's counters.
- Tests: `python3 -I -m unittest discover -s tools/wiki_seed/tests -t tools/wiki_seed/tests`. They use the fixtures for 26 December. `isolated mode` drops the script directory from `sys.path`, so entry points and `tests/_path.py` insert `tools/` and `tools/wiki_seed/` themselves.

### Document parser (`tools/parser/`, see its README)
- Stdlib-only CLI `jadavil_parse.py`: `.xlsx` (zip + XML, date-styled serials), `.csv`, `.docx`, `.txt`, `.pdf` (via `pdftotext` or `pypdf`), `.xls` (only with `xlrd`). It reuses `tools/wiki_seed/location.py` (countries, continents), `upload.py` (now with an `origin` argument) and `tools/jadavil_common/hijri.py`, so the date maths is the same twin the server checks.
- `dates.py` finds Western and Hijri dates (Arabic names and digits too), each with a precision. `extract.py` builds wiki-seed-shaped rows (origin `document_parser`): spreadsheet columns by header synonyms or a `--profile`; prose sentence by sentence, merging "359 AH (970 CE)" into one event (most precise wins, Hijri on a tie).
- `external_id` = `doc:<sha1 of the file>:<position>`, so re-running the same file is an update.
- **Year- and month-precision events never appear on a day's cards**: `today` filters `date_precision IN ('day', 'approximate')`, because their stored day is a placeholder. They do appear on the timeline.
- Tests (`tools/parser/tests/`) build real `.xlsx`/`.docx` files with `make_files.py`; the server test `test_95` runs the CLI and uploads its rows.

### Horizons jadwal import (`tools/horizons_import/`, see its README)
- `import_horizons.py` reads the Horizons phpMyAdmin export (data only, nothing executed) into seed candidates, origin **`horizons`**, section `fatimid`, for the seed queue (filter *Horizons jadwal*).
- **Only book-sourced Arabic entries**: English entries, eye-witness accounts and reports with no book are left out (the editors' decision). Sources are the bracketed codes in the text (ع م ف ق, رNN = Risalah Ramadaniyya 13NN by name, `RISALAH`), else a `jsource` the export marks `iskitaab`.
- Places: the row's (countries fixed in `PLACE_FIX`), else an Arabic place name of the export in the text, else a general place: a region the text names (`REGION_WORDS`), else the Dawat's region in that year (`ERAS`: Hijaz ≤148, Bilad al-Sham ≤296, Ifriqiya ≤361, Egypt ≤526, Yemen ≤974, India; method `era`). Hijri dates as written; `date_error` for impossible ones. Same report a year or less apart = one event, other dates in `details`.
- `--sheet` applies the editors' corrected review sheet (xlsx/csv): only its entries, its codes column (also full names, `طرس YYYY` and `الاقتباسات النورانية YYYY` credited to the Dai of the date, `DUAT`), date and text; English "Ashara Mubaraka held at X" rows translated to Arabic (`translate_english`). "وقيل" merges only up to 974 AH.
- **Never commit the export or its output** (the repo is public, the content gated). The export's member-number column is never read.

### Server (`tools/jadavil_api.php`, `tools/admin/_jadavil_*.php`, `tools/jadavil_migrations.sql`)
- **Deploy layout.** `tools/jadavil_api.php` goes to `horizons/jadavil_api.php` on msbhorizons, next to Lisanish's `api.php`. `tools/admin/_jadavil_*.php` go to `horizons/admin/`, where `.htaccess` denies direct requests to `_*.php`. Run `jadavil_migrations.sql` once; it is idempotent.
- **Shared tables.** Jadavil shares the database, `users` and `auth_tokens` with Lisanish, so one sign-in works for both apps. Every Jadavil table is prefixed `jdv_`.
- **Config.** Add the Jadavil block from `tools/admin/db_config.example.php` to the existing gitignored `db_config.php`: `$JADAVIL_API_KEY`, `$JADAVIL_SEED_TOKEN` (64 hex, the same value as the `JADAVIL_ADMIN_TOKEN` repo secret) and `$JADAVIL_ADMIN_USER_IDS`.
- **Auth.**
  - `X-Api-Key` is required on every op.
  - Admin ops (`submitCandidates`, `candidateStats`, `promoteCandidates`) also need a bearer token: either the seed token, or the `auth_tokens` token of a user in `$JADAVIL_ADMIN_USER_IDS`.
  - The responses are 401 for no key or no bearer, and 403 for a bearer that isn't an admin. A key missing from the server config is a 500 `server_config`.
  - **msbhorizons strips the `Authorization` header** before PHP sees it. The API therefore also reads the token from `X-Auth-Token`, and every client (seed tools now, `SyncService` in Phase 3) must send both headers.
- **Code layout.**
  - `jadavil_api.php` only does auth, parsing and op dispatch.
  - Op logic lives in `admin/_jadavil_<area>.php`; candidates are in `_jadavil_candidates.php`.
  - `_jadavil_db.php` holds `db()`, `fetch_all`/`fetch_one`, `jdv_bind` and `jdv_is_list`.
  - Keep it **PHP 7.4 compatible**, because the host's version is unknown. CI tests 7.4 and 8.3.
- **Sign-in ops** (`_jadavil_auth.php`): `authGoogle {idToken}` checks the token with Google's tokeninfo (`aud` in `$JADAVIL_GOOGLE_OAUTH_CLIENT_IDS`, falling back to Lisanish's `$GOOGLE_OAUTH_CLIENT_IDS`; `iss`; `exp`). `authApple {idToken, name?}` verifies the RS256 JWT against Apple's JWKS (cached a day in the temp dir, refetched on an unknown `kid`), with `aud` in `$JADAVIL_APPLE_OAUTH_CLIENT_IDS`. Both upsert `users` on `google_sub`/`apple_sub` (a later Apple sign-in without a name keeps the stored one), create the `jdv_profiles` row (migration 3: alias, leaderboard_visible, points, fatimid_access) and return `{token, user}`. `me`, `updateProfile {alias?, leaderboard_visible?}` and `signOut` (revokes only that token) need the bearer. `user` never includes provider subjects. Errors name the failed check (`google_verify_aud`, `apple_verify_sig`, ...). Tests run a local fake tokeninfo/JWKS server and mint real RS256 tokens (`$JADAVIL_GOOGLE_TOKENINFO_URL` / `$JADAVIL_APPLE_JWKS_URL` overrides).
- **Guests** (`_jadavil_auth.php`, migration 11 `jdv_guests`): `authGuest {secret}` (43–128 base64url chars; only its SHA-256 is stored) makes or returns a users row with no provider subject, profile `leaderboard_visible = 0`. New guests are limited to `GUESTS_PER_IP_PER_DAY` (10) per address (keyed HMAC of the IP; 429 `too_many_guests`). Guests weigh `JDV_RULES['weight']['guest']` (0.1) whatever their age or points, and get 403 `guest` on showing themselves on the leaderboard, `requestFatimidAccess` and `supportPurchase`. `authGoogle` / `authApple` with a guest's bearer attach a **new** identity to the guest (`linked: true`, `linked_at` set; the secret then gets 409 `guest_linked`); an identity that already has an account signs into it and returns `guest_left {points}`. `user.guest` is true until linked.
- **Engagement ops** (`_jadavil_engage.php`, migration 4: `jdv_engagements`, `jdv_points_ledger`, `jdv_event_stats`).
  - `engage {items[]}` (bearer, ≤ 50): each item is validated and applied in its own transaction; `results[]` (in order) carry `ok` + `points` or an `error`. The answer also has `points_awarded` and the user row.
  - One engagement row per (user, event, kind, ukey); a re-send replaces it. Points come from **`POINT_RULES`** (the single table: base, bonus, daily cap per kind). Each award is a ledger row unique on (engagement, reason: `base` | `bonus`), so retries and edits never pay twice; past the daily cap the row is written with 0 points. `jdv_profiles.points` is the ledger's running total.
  - Alternate dates: Western or Hijri with a precision, recomputed to a JDN on the server, never the event's own date, at most 3 per reader per event. Sources need a title; links must be http(s). Texts drop control characters.
  - Every engagement recomputes `jdv_event_stats` and bumps the event's `updated_at` (so `refresh` carries the new `engagement` counters and `witness_count`).
  - `myEngagements {event_id}` (bearer) returns the caller's rows with their points. `discussion {event_id, limit, before_id}` (key only) returns visible comments and testimonies, newest first, with the author's public name only.
  - Engagements on events the caller can't see (removed, gated) are `not_found`.
- **Self-regulation** (`_jadavil_rules.php`, migration 6: `jdv_event_rules`, `jdv_votes`, `jdv_flags`). **Every threshold lives in `JDV_RULES`**; everything is recomputed on write for the one event touched (`jdv_apply_rules`), no cron.
  - Reader **weight**: under 3 days of Jadavil account (`jdv_profiles.created_at`) 0.25; otherwise 1 + 0.002 per point + 0.01 per day, capped at 5. Admins weigh 5.
  - **Status: verified until shown untrue.** Every published event is `verified` (`promote_one`; migration 12 turned the old `pending` rows verified without bumping `updated_at`). It becomes **disputed** when verdict weight ≥ 3 with ≥ 40% "not true", or an other date passed, and returns to verified when that stops being so. A witness without a verdict counts as "true". `override_status` (set by the admin page, including `pending` = *Not yet verified*) wins over everything.
  - **Translations**: promoted when *other* readers' agreeing weight ≥ 2 (the author's vote never counts); the best per language is what readers see; the author gets +10 once (`promoted`, outside the daily cap).
  - **Other dates**: grouped by date; support = proposers' weights + agreeing votes; ≥ 3 shows it on the card and disputes the event.
  - **Flags**: a comment or testimony is hidden once flag weight ≥ 3 (`flag {engagement_id, reason: spam|abuse|off_topic|false}`, not your own).
  - `vote {engagement_id, value}` agrees with a translation or other date (1 point once, kind `vote`, cap 20/day). `proposals {event_id}` lists them with `support`, `needed`, `my_vote`, `mine`, `shown`. The event payload adds `translations {lang: {title, summary}}` and `alt_dates [{date, sources, support}]`, and the event's `updated_at` moves whenever its status or these change.
  - Ledger rows of a vote point at the voted-on engagement, so per-engagement point sums must filter `l.user_id = g.user_id`.
- **Admin pages** (`tools/admin/jadavil*.php`, logic in `_jadavil_admin.php`, look in `_jadavil_admin_layout.php`; migration 7 `jdv_admin_log`). Open `horizons/admin/jadavil.php`, behind the existing admin `.htaccess` password.
  - **Overview**: counts plus the recent admin actions. **Seed queue**: the candidates still `new` (filters by kind, day, place, confidence, title). Publish (pending), publish as verified, reject, or add a place by hand. **Reports**: comments/testimonies with open flags, or hidden ones; restore (clears the flags), hide, or hide + take the points back. **Events**: disputed, votes both ways, overridden, or find by id/title; set an override (verified / disputed / pending / removed) with a note, or clear it. **Readers**: find by id, email, name or alias; points by kind, weight, recent engagements; reverse selected engagements as spam.
  - Every change is written to `jdv_admin_log` (the Basic-auth user as actor). Forms carry a CSRF token (session key `jdv_csrf`, separate from Lisanish admin) and use post/redirect/get.
  - The pages **refuse to run (403) unless PHP sees the Basic-auth user** (`PHP_AUTH_USER` / `REMOTE_USER`). On hosts where PHP cannot see it, `$JADAVIL_ADMIN_TRUST_HTACCESS = true` in `db_config.php`, only after the password prompt is confirmed working.
  - **Clawback** is a negative ledger row (reason `clawback`, unique per engagement, so it can't be taken twice) and lowers `jdv_profiles.points`. Hidden engagements stop counting in stats and in the rules.
  - Removing an event via override makes it a tombstone; clearing the override (or setting another status) brings it back, and the rules decide again.
- **Checking a row** (`jadavil_candidate.php?id=`, from a title in the seed queue): the source quote and page beside editable title, text, kind, section, date (entered in its own calendar, year as written: negative = BCE / BH; recomputed by `jdv_admin_update_candidate`), place, people; plus possible duplicates (events with the same JDN, candidates with the same `dedupe_key`). Saving marks the row **checked** (status `verified`): the queue lists `new` + `verified`, a re-upload never overwrites it, and publishing it makes a verified event.
- **`latest {limit ≤ 100, before_id?, categories?, sections?}`** (key; `events_latest` in `_jadavil_events.php`) → `{events, more, before_id}`: published events by id descending (ids follow publishing), gated like every read op.
- **Timeline ops** (`_jadavil_timeline.php`, key only): `range {start_jdn, end_jdn, limit ≤ 300, categories?, regions?, countries?}` returns `{items: [{id, category, title, jdn, year, precision, relevance, selected, status, place{name, country, region}}], more}`, dated non-recurring events only, `ORDER BY relevance_score DESC, selected DESC, id`. `placeFacets` returns `{regions: [{name, count, countries: [{name, count}]}]}` (no region = "Elsewhere").
- **Relevance** = `relevance_baseline` (the seed's 0..1) + readers: `(avg mark − 3) / 2 × max_shift × min(votes, full_votes) / full_votes` + `per_witness` per witness up to `max_witness` (`JDV_RULES['relevance']`: 0.5, 10, 0.02, 0.2). Recomputed with the event stats on every engagement.
- **Countries → regions** (`_jadavil_countries.php`, GENERATED by `tools/wiki_seed/export_countries.py` from the scraper's country list, aliases and continent rule; a seed test checks it is current): `jdv_country_info(name)` → `[country as stored, region]` (case-insensitive; "England" → United Kingdom, Europe). Reader submissions, places an editor types (`jadavil_candidate.php`, *add a place*) and publishing (`jdv_place_id`, when the row has no region) take the region from it, so the timeline's region filter and lanes include them. The overview page's **Fill missing regions** sets it on older places / waiting rows (and bumps their events' `updated_at` so apps sync).
- **Submissions** (`_jadavil_submit.php`, migration 8 `jdv_submissions`): `submitEvent {client_id, category: event|birth|death, title, summary, date {calendar: western|hijri, year (astronomical), month, day, precision: day|approximate}, place {name, country?, area?}, people[], sources[{title, url?}] (1–5)}` (bearer) validates the date in its own calendar (`date_invalid`, `date_future`), stores Western + JDN + Hijri like every row, and upserts a seed candidate with origin **`reader`** and `external_id` `reader:<user>:<client_id>`. Idempotent on (user, client_id). 10 points (kind `submit`, cap 50/day). `mySubmissions` returns `{items: [{id, title, year, month, day, place, state: waiting|published|rejected|removed, event_id, note}]}`.
  - In the admin seed queue (filter *Readers' submissions*), publishing pays the author 25 once (`paid_approved` flag, reason `approved`, outside the cap); the reject reason box is stored as the note the author sees.
  - Ledger rows not tied to an engagement go through `jdv_ledger_add` (engagement_id NULL); once-only comes from a flag flipped atomically first (`jdv_submissions.paid_*`, `jdv_support.order_id`).
- **Play Billing** (`_jadavil_play.php`, migration 10 `jdv_play_purchases` + `jdv_support_refunds`; setup `docs/play_billing.md`). Mode `'play'` (falls back to `off` until `$JADAVIL_PLAY_SERVICE_ACCOUNT_JSON` parses): `supportPurchase {tier, provider: 'play', purchase_token}` verifies with `purchases.products.get` (product id = tier id) using a service-account JWT → OAuth token (cached in the temp dir). Errors carry `final`: `play_invalid` / `play_canceled` / `play_test` / `play_other_account` / `order_used` are final (the app finishes the purchase, no points); `play_pending` (409), `play_unreachable` / `play_auth` (502) are retried. The obfuscated account id must equal `jdv_play_account_tag(user)` (`supportInfo.account_tag`, signed in only). One token pays once (`token_hash`), to its buyer; the order id is Play's `orderId` (or `token:<hash>`). License-tester purchases (`purchaseType 0`) only with `$JADAVIL_PLAY_ALLOW_TEST`. `playRefunds {days}` (admin; daily from `.github/workflows/play-refunds.yml`, or the admin **Support** page) reads `voidedpurchases` and takes each refunded purchase's points back once (ledger `refund:<support id>`). `adminCheck` reports `support_mode` and `play_ready`. Tests run a fake token endpoint and Play API in `FakeIdp`.
- **Support** (`_jadavil_support.php`, `jdv_support`): `SUPPORT_TIERS` Ink $1 → 100, Quill $5 → 600, Manuscript $20 → 2500. `supportInfo` (key) returns `{mode, tiers, mine}`; `supportPurchase {tier, provider, order_id}` (bearer) is refused with `support_off` unless **`$JADAVIL_SUPPORT_MODE`** is `'mock'` (default `'off'`; mock awards real points without money, so never leave it on for a public build). The provider must equal the mode. One payment per (provider, order_id); another reader's order is `409 order_used`.
- **`myContributions {kind?, limit ≤ 100, before_id?}`** (bearer): the caller's engagements newest first, each with `event {id, title, year, category, available}` and its `points`, plus `totals` per kind `{count, points, today, cap}` and the user row. An event the caller can no longer see (removed, gated) keeps the row with `title: null, available: false`, so gated text never leaks through the history.
- **`leaderboard {period: week|month|all, kind, limit ≤ 100}`** (`_jadavil_leaderboard.php`): sums `jdv_points_ledger` from the period start (weeks start Monday 00:00 UTC; all-time + all kinds reads `jdv_profiles.points`), skipping hidden readers and zero totals. Rows `{rank, name, points, total, me?}` never carry user ids. The top list is cached in `jdv_leaderboard_cache` (migration 5) for `$JADAVIL_LEADERBOARD_TTL` seconds (default 600; a new week/month starts a fresh window). `me {rank, points, visible, in_top}` is always computed live.
- **`submitCandidates`** (batch ≤ 500) upserts `jdv_seed_candidates` on `external_id`:
  - Each row is validated on its own. Bad rows come back in `rejected` with an error, and the rest of the batch still lands.
  - The server recomputes `jdn` and the Hijri date with `_jadavil_calendar.php`, the **third calendar twin**, tested against `calendar_vectors.json`. A row whose numbers disagree is rejected.
  - A row whose payload is unchanged is a no-op (`payload_hash`).
  - **A row whose status is not `new` is never overwritten**, so a re-scrape can't undo review work.
  - The response is `{ok, accepted, inserted, updated, unchanged, skipped_reviewed, rejected_count, rejected[≤50]}`.
- **Published tables** (migration 2):
  - `jdv_events` holds the published events. `jdv_places` and `jdv_people` are shared rows, deduped on the Wikidata id or else a normalised key. `jdv_event_people` links people to events, and `jdv_sources` holds the sources in order.
  - `updated_at` is `DATETIME(3)` and drives sync.
- **`promoteCandidates`** (admin) copies candidates into `jdv_events`:
  - It takes either explicit `ids`, or a filter: `origin`, `categories`, `min_confidence`, `require_place` (default true; observances are exempt), `statuses` (new/verified) and `month`+`day`, with `limit` ≤ 1000. Re-call it while `more` is true.
  - Rows without a usable date are never promoted.
  - Every promoted candidate becomes a `verified` event (the seed queue has one *Publish selected* button).
  - Each promoted candidate becomes `seeded` with `merged_into` set. Re-promoting rebuilds that event's people and sources.
- **Read ops** need the API key; the bearer is optional. They all return the same event payload: `{id, category, section, selected, title, summary, details, date{year, display_year, month, day, precision, calendar_origin, recurring, jdn, hijri{y,m,d}}, place, needs_location, people[], sources[], relevance, witness_count, engagement{relevance_votes, relevance_avg, verdict_true, verdict_false, alt_dates, translations, comments}, status, updated_at}`.
  - `today {month, day, basis: western|hijri, categories?, limit ≤ 500, offset}` returns `{total, events}`, ordered selected-first, then by relevance. Western basis includes recurring observances. For Hijri basis the client sends the Hijri day of its *adjusted* today.
  - `event {id}` returns the event, or 404.
  - `refresh {cursor, limit ≤ 1000}` returns `{events, removed[], cursor, more}`. It uses keyset pagination on `(updated_at, id)` with an opaque cursor (`''` means a full pull). Removed events come back as tombstones. It lags "now" by `$JADAVIL_REFRESH_LAG` seconds (default 30), so a row from a slow transaction can't slip behind a client's cursor.
  - Status `removed` is hidden everywhere except as a tombstone.
- **Gating** (`_jadavil_access.php`, migration 9 `jdv_access_requests`). `jdv_allowed_sections($user)` is applied in SQL in every read op and in every engagement/discussion/proposal lookup: `['general']`, plus `'fatimid'` only when `jdv_profiles.fatimid_access = 'approved'` (admins get no automatic access). `today` and `range` take `sections` to narrow (never widen) it; asking only for a gated section gives no rows.
- **Access requests.** `fatimidAccess` → `{access: {status: none|pending|approved|rejected|revoked, alumnus, submitted_at, reviewed_at, note, can_request}}`; `requestFatimidAccess {its_id (8 digits, string), alumnus (bool), tr_no (alumni), note?}` (400 `field:*`, 409 `already_approved`, 503 `access_closed` without a key) replaces a pending/rejected/revoked request; `withdrawFatimidAccess`. All bearer; the last two also return the user row. `jdv_profiles.fatimid_access` mirrors the request's status.
- **The numbers**: AES-256-GCM with `$JADAVIL_ACCESS_KEY` (64 hex; separate sub-keys for encryption and lookup), associated data `jdv:<user>:<field>` so a ciphertext can't be moved to another reader; `its_hash` is a keyed HMAC to spot one ITS ID on two accounts. **No op returns them, errors name only the field, the admin log names only the reader.** Rejecting, revoking or withdrawing wipes them. Only `admin/jadavil_access.php` decrypts them (folded behind *show*): approve / reject (pending) and revoke (approved), with a reason the reader sees. `adminCheck` reports `access_key`. Generate the key once with `bundle.py --access-key` (it refuses to overwrite one); losing it makes stored requests unreadable.
- **Deploying** (`tools/deploy/README.md`).
  - The repo can't reach msbhorizons. `tools/deploy/bundle.py` builds a server-shaped zip with a `DEPLOY.txt`; with `--new-keys` it also writes the `db_config` block and `keys.env` (mode 600, kept outside the repo; currently in `~/jadavil-deploy/`).
  - After deploying, `adminCheck` must return ok with every table `true`. An `unauthorized` answer means no token arrived in either header.
  - Upload and publish run from **Actions → Wikipedia seed** with `upload` + `promote` ticked. It checks the server first, then runs `tools/wiki_seed/promote.py`.
- **Tests.**
  - `php tools/server_tests/calendar_test.php`.
  - `python3 -I -m unittest discover -s tools/server_tests -p 'test_*.py'` lays out a server-shaped docroot in a temp dir, runs `php -S` (opcache off, because some tests rewrite `db_config.php`), and drives the API with the 26 December fixture rows. It needs a MySQL/MariaDB (`JDV_TEST_DB_*` env) and skips without one unless `JDV_TEST_REQUIRE_DB=1`.

## Rules carried over from Lisanish (apply as the layers land)

- **Only `DBHelper` opens the database**: `jadavil.db`, sqflite, with an in-memory fallback on web. Add queries as methods there. Schema bumps after release must be non-destructive.
- **All HTTP lives in `SyncService`**, to `jadavil_api.php` on msbhorizons. Each call is a closed op set POSTed as JSON `{op, ...}`, with an `X-Api-Key` header plus a bearer token for user ops. The server allowlists tables, so the client never sends SQL or table names. Every write on the server is a prepared statement. CORS uses `*` + OPTIONS.
- Engagement writes are local-first into an outbound queue. Queue rows are deleted only on HTTP 200, and drained at commit moments and on `AppLifecycleState.paused`.
- **Points are awarded server-side only.** The client shows an optimistic value and reconciles from `me`.
- **Gated Fatimid content is filtered on the server**, so it never reaches an unapproved client. ITS ID and Jamea TR numbers are never stored on the device, never returned by an API op, and never logged.
- Release Android builds need `<uses-permission android:name="android.permission.INTERNET"/>` in the **main** `AndroidManifest.xml` (already present).
- `tools/admin/db_config.php` holds the DB credentials, `$JADAVIL_API_KEY`, the OAuth client ids and the encryption key. It is gitignored; never commit it.

## Where things live

- `lib/main.dart`: boot + onboarding gate. `JadavilApp` is public so tests can pump it.
- `lib/pages/shell.dart`: Scaffold, AppBar date pill, Drawer, `IndexedStack`.
- `lib/pages/today.dart`: today's dual date, day stepping, basis toggle, filter chips, event cards.
- `lib/pages/event_detail.dart`: read-only event detail (both dates, place, people, sources + attribution).
- `lib/widgets/event_card.dart`: `EventCard`, `YearTag`, `StatusChip`, `Pill`.
- `lib/models/event.dart`: event payload model.
- `lib/services/dbhelper.dart`, `lib/services/sync_service.dart`: local cache, HTTP.
- `lib/services/auth_service.dart`, `lib/pages/sign_in.dart`, `lib/pages/account.dart`: sign-in state, sign-in page, account page.
- `tools/admin/_jadavil_auth.php`: Google/Apple verification, users/tokens, `jdv_profiles`.
- `tools/admin/_jadavil_engage.php`: engagement validation, `POINT_RULES`, ledger, stats, discussion.
- `tools/admin/_jadavil_rules.php`: `JDV_RULES`, weights, status / promotion / other-date recompute, vote, flag, proposals.
- `lib/services/reading_service.dart`: reading language.
- `tools/admin/_jadavil_leaderboard.php`: leaderboard op and cache. `lib/pages/leaderboard.dart`: the page.
- `lib/pages/my_contributions.dart`: the reader's history page.
- `lib/pages/fatimid.dart`, `lib/services/fatimid_service.dart`, `tools/admin/_jadavil_access.php`, `tools/admin/jadavil_access.php`: the gated Fatimid section.
- `lib/pages/submit_event.dart`, `lib/services/submission_service.dart`, `tools/admin/_jadavil_submit.php`: event submissions.
- `lib/pages/support.dart`, `lib/services/support_service.dart`, `lib/services/play_purchase_provider.dart`, `tools/admin/_jadavil_support.php`, `tools/admin/_jadavil_play.php`, `tools/admin/jadavil_support.php`: support purchases and Play Billing; `docs/play_billing.md`: Play Console / service account setup.
- `lib/services/engagement_service.dart`, `lib/widgets/engage_panel.dart`, `lib/widgets/engage_sheets.dart`, `lib/data/point_rules.dart`: engagements in the app.
- `docs/oauth_setup.md`: Google Cloud / Apple setup for sign-in.
- `test/fixtures/today_12-26.json`: a real `today` answer from the PHP API (used by the model + Today tests).
- `lib/pages/timeline.dart`, `lib/timeline/` (`timeline_item.dart`, `timeline_lod.dart`, `time_axis.dart`), `lib/services/timeline_service.dart`, `tools/admin/_jadavil_timeline.php`: the timeline.
- `lib/pages/calendar_settings.dart`: Hijri ±day adjustment with live preview.
- `lib/pages/about.dart`, `lib/pages/onboarding.dart`: static pages.
- `lib/calendar/hijri.dart`, `lib/calendar/date_format.dart`: calendar arithmetic + formatting.
- `lib/services/calendar_service.dart`: calendar prefs.
- `lib/widgets/date_badge.dart`, `linen_background.dart`, `help_sheet.dart`.
- `tools/generate_icon.py`, `tools/branding/artwork.png`: branding sources (icon, splash).
- `tools/wiki_seed/`: Wikipedia on-this-day scraper (`scrape.py`, `fetch.py`, `wikitext.py`, `mapping.py`, `location.py`, `people.py`, `wikidata.py`, `upload.py`, `data/countries.json`).
- `tools/jadavil_common/hijri.py`: Python port of the calendar module.
- `tools/parser/`: document parser (`jadavil_parse.py`, `dates.py`, `readers.py`, `extract.py`). `tools/admin/jadavil_candidate.php`: check one row.
- `test/fixtures/calendar_vectors.json`: shared Dart + Python calendar vectors.
- `tools/jadavil_api.php`: the server API (auth + op dispatch).
- `tools/admin/_jadavil_db.php`, `_jadavil_calendar.php`, `_jadavil_candidates.php`, `_jadavil_events.php`: server helpers and op logic. `db_config.example.php` is the config template.
- `tools/jadavil_migrations.sql`: MySQL schema (`jdv_seed_candidates`, `jdv_events`/`places`/`people`/`event_people`/`sources`, plus `users`/`auth_tokens` if they are missing).
- `tools/server_tests/`: PHP calendar test + API integration test.
- `tools/admin/jadavil*.php`, `_jadavil_admin.php`, `_jadavil_admin_layout.php`: the admin pages.
- `tools/admin/.htaccess`: Basic-auth guard for the PHP admin pages; denies `_*.php` and `db_config.php`.
- `docs/plan.md`: the approved roadmap (data model, ops, timeline LOD, seed and parser pipelines).

## Cloud workflow (GitHub + Actions)

The source of truth is `alimadras/jadavil` (private). Work on the repo: clone it, branch, push.

- `.github/workflows/checks.yml` runs `flutter analyze lib test`, `test/hijri_test.dart`, `test/shell_smoke_test.dart`, the Python seed-tool, parser and Horizons import tests and the server job (PHP 7.4 + 8.3 against a MySQL 8 service) on every branch except `main`. Add new test files to it.
- `.github/workflows/wiki-seed.yml` (manual, inputs `from`/`to`/`wikidata`/`upload`/`promote`/`min_confidence`) runs the Wikipedia scraper; with upload/promote it checks the server first (secrets `JADAVIL_API_KEY`, `JADAVIL_ADMIN_TOKEN`, both set).
- `.github/workflows/android-release.yml` runs on push to `main`, `v*` tags or manual dispatch. It builds a release-signed APK with the `JADAVIL_API_KEY` + `GOOGLE_OAUTH_CLIENT_ID` defines.
  - The *Signing certificate* step prints the APK's signer (DN, SHA-1, SHA-256) to the run summary: that SHA-1 goes in the Android OAuth client (`docs/oauth_setup.md`). It warns when `GOOGLE_OAUTH_CLIENT_ID` is missing (Google sign-in is then off in that build).
  - Needs secrets `KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD` (PKCS12: the key password equals the store password), `JADAVIL_API_KEY` and `GOOGLE_OAUTH_CLIENT_ID`.
  - Without `KEYSTORE_BASE64` the decode step is skipped and the APK is debug-signed (`android/app/build.gradle.kts` checks `KEYSTORE_PATH`).
- `/android/` and `/web/` are tracked; `/ios/` is ignored (regenerate with `fvm flutter create . --project-name jadavil --org com.musaaid --platforms=ios`).
