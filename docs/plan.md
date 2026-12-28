# Jadavil — "tables of my story" (جداول)

## Context
A new Flutter app built on the same framework, stack and design language as **Lisanish v2** (`alimadras/lisanish-v2`, CLAUDE.md read in full). Jadavil shows **"this day in history" cards**. Users engage with each card (relevance, translation, true/false, alternate date, comment) and earn points. They can also earn points by supporting the app with money. A **zoomable timeline** shows the most relevant events when zoomed out and reveals less relevant ones as the user zooms in. Moderation is community-driven ("self regulated"), with an admin override.

Decisions confirmed by the user:
- Identity: Google/Apple sign-in (reuse the Lisanish `AuthService` pattern). Browsing is anonymous; earning points requires signing in.
- Content: admin seed corpus + user-submitted events (review queue).
- Moderation: weighted community thresholds auto-promote; admin override page.
- Backend: msbhorizons PHP + MySQL, new `jadavil_api.php`; support payments through a mock IAP seam (real Play Billing later).

## Repo & toolchain (copied from Lisanish)
- New private repo `alimadras/jadavil`, cloned to `/tmp/jadavil-<task>` (same cloud workflow as Lisanish).
- FVM `stable` (`.fvmrc`), Dart `>=3.4.0 <4.0.0`, `flutter_lints ^5.0.0`, Kotlin DSL Gradle, JDK 17, Gradle 9.5.0 / AGP 9.1.1, applicationId `com.musaaid.jadavil`.
- Copy `.github/workflows/android-release.yml` + `checks.yml` and swap `LISANISH_API_KEY` → `JADAVIL_API_KEY` (plus `GOOGLE_OAUTH_CLIENT_ID`). Use a new keystore and the same PKCS12 password rule.
- Keep the INTERNET permission in the main `AndroidManifest.xml` (Lisanish gotcha).
- `tools/generate_icon.py` (Pillow + arabic-reshaper + python-bidi) renders a "جداول" wordmark, then `flutter_launcher_icons` + `flutter_native_splash` run.
- Write a CLAUDE.md for the new repo in the same style as the Lisanish one.

**Dependencies:** the same as Lisanish (`sqflite`, `sqflite_common_ffi_web`, `path_provider`, `http`, `internet_connection_checker_plus`, `shared_preferences`, `package_info_plus`, `crypto`, `share_plus`, `google_sign_in`, `sign_in_with_apple`), plus `intl` for Gregorian formatting. Hijri conversion is our own code (see below), not a package.

## Code to reuse from lisanish-v2 (copy, then rename)
- `lib/theme.dart`: same `AppColors` palette (navy #0B2545 / gold #C9A24B / cream #F5F0E3), `buildAppTheme()`, `kScriptFont = 'Amiri'`. New semantic tokens: `verifiedBg/Fg`, `disputedBg/Fg`, `pendingBg/Fg`, `pointsAccent`, plus timeline tier colours.
- `lib/widgets/linen_background.dart`: unchanged; wraps the Shell and Onboarding.
- `lib/services/auth_service.dart`: same `me`/token flow and `AuthUser`, extended with `points` and `rank`.
- `lib/services/analytics_ids.dart`: session id + rotating submitter hash for the anonymous browsing telemetry.
- `lib/services/entitlement.dart`: becomes `SupportService` (mock `purchase()` seam for support tiers).
- `lib/widgets/help_sheet.dart`, `lib/pages/onboarding.dart` + `lib/data/onboarding_slides.dart` pattern, `lib/pages/about.dart`, `lib/pages/sign_in.dart`.
- `lib/pages/shell.dart` pattern: Scaffold + AppBar (date pill + `?`) + Drawer + `IndexedStack`.
- Server: the `tools/api.php` structure (closed op set, prepared statements, CORS + OPTIONS, `X-Api-Key` + bearer), `db_config.php` (gitignored), and the Google/Apple token verification from the Lisanish auth phase (`docs/oauth_setup.md`).

## App structure
```
lib/main.dart                    async boot: AuthService.load, Prefs, CalendarService, Sync.hydrate (unawaited); onboarding gate
lib/theme.dart
lib/data/onboarding_slides.dart
lib/data/point_rules.dart        single table of action -> points (tunable in one place)
lib/models/event.dart            HistEvent, Person, Source, AltDate, Translation, Comment, Verdict
lib/calendar/hijri.dart          Gregorian<->Hijri conversion (pure Dart, unit-tested)
lib/pages/shell.dart             Drawer: Today · Timeline · Search · Fatimid History (gated) · My contributions · Leaderboard · Support · Submit event · About · Help · Sign in
lib/pages/today.dart             swipeable PageView of cards for today's day+month (toggle Greg/Hijri "today")
lib/pages/event_detail.dart      full card + engagement tabs
lib/pages/timeline.dart          zoomable timeline (see below)
lib/pages/submit_event.dart      propose new event
lib/pages/my_contributions.dart  like Lisanish My Words: my votes/translations/comments + points ledger
lib/pages/leaderboard.dart
lib/pages/support.dart           support tiers -> points (mock IAP)
lib/widgets/event_card.dart      the card
lib/widgets/engage_bar.dart      relevance / translate / verdict / alt-date / comment actions
lib/widgets/date_badge.dart      dual Hijri + Gregorian date
lib/services/dbhelper.dart       sqflite singleton + web in-memory fallback (Lisanish rules: only place the DB opens)
lib/services/sync_service.dart   all HTTP to jadavil_api.php
lib/services/engagement_service.dart  local-first writes + outbound queue
lib/services/points_service.dart      ValueNotifier<int> balance, ledger
lib/services/support_service.dart     mock IAP seam
lib/services/auth_service.dart, analytics_ids.dart
```

### Event card
- Title, summary/details. The original language is stored, with the user's language shown if an approved translation exists.
- `DateBadge`: Gregorian `d MMMM yyyy` + Hijri `d <month> yyyy AH`, both always shown. BCE/pre-Hijri years are handled (Hijri shows "— before Hijra" when the date is negative).
- **Date precision** field (`day | month | year | approximate`) so approximate dates aren't presented as exact.
- Sources: list of (title, author, url/reference, page). Main characters: chips (Person with name, Arabic name, role); tapping a chip filters the timeline to that person.
- **Location (required)**: a `Place` with name, optional Arabic name, `area` (city/region), `country`, `region` (continent / historical region such as Maghrib, Hijaz, Sindh), and `lat/lng`. `precision` can be exact, city, region or country. Shown as a place chip; tapping it filters the timeline to that place or area. Places are shared rows (`places` table) so filters group consistently.
- Status chip: Verified / Disputed / Pending (colour tokens).
- Engage bar with the user's points earned on the card.

### Engagements → points (`point_rules.dart`)
| Action | Points | Notes |
|---|---|---|
| Relevance mark (1–5 personal) | 1 | once per event per user (change allowed, no re-award) |
| True/False verdict (+ optional source) | 2 / 5 with source | |
| Alternate date claim (date + source required) | 10 | |
| Translation (per language) | 5 + 10 bonus on promotion | |
| Comment | 2 (cap/day) | |
| **"I was there" witness** (+ optional short testimony, optional photo later) | 5 / 10 with testimony | only offered for **recent events** (event year ≥ current year − 100, configurable); once per event; the card shows a "N witnesses" count; testimonies are moderated like comments; a witness from a high-weight user strengthens the verdict weight |
| Submit event | 10 + 25 on approval | |
| Support (money) | e.g. 100 per $1 tier | via SupportService |
| Contribution reversed by admin as spam | negative | |

Points are **awarded server-side only**: the client shows an optimistic value and reconciles from `me`. There are daily caps per action type to stop farming.

### Self-regulation (community thresholds)
- Each user has a **weight** = f(points, account age), capped. Low-point accounts count less.
- Verdict status: `verified` when the weighted true-ratio is ≥ 0.75 with min weight W; `disputed` when contested or an alt-date claim passes threshold; otherwise `pending`.
- A translation is promoted when it gets ≥ N weighted upvotes from other users for that language; the best one becomes canonical.
- Alt-date claims are shown on the card as "Also claimed: <date> — <source>" once they pass threshold.
- User-submitted events start `review=0` (visible only to the submitter, as in Lisanish) and go public when they pass the community threshold or an admin approves.
- Every threshold constant lives in one PHP config array, recomputed on write (no cron needed in v1).
- Admin page `tools/admin/jadavil.php` (behind the existing `.htaccess`): queues for pending events, flagged comments, contested verdicts; approve/reject/override, with points clawback.

### Zoomable timeline (`lib/pages/timeline.dart`)
- A horizontal `CustomPaint` axis driven by a `GestureDetector` with scale + pan (pinch to zoom, drag to pan). Zoom range: millennia → single days. The axis label switches Hijri ↔ Gregorian with a toggle, and tick density adapts (century / decade / year / month / day).
- **Level of detail by relevance**: each event has a global `relevance_score` (server aggregate of everyone's relevance marks, weighted, plus a seed baseline set by the admin). At each zoom level the visible window is split into horizontal buckets about one card-width wide, and **each bucket shows only events whose score clears the threshold for that zoom level**. In practice: sort by score, take the top K per bucket (K = 1 when zoomed far out, more as you zoom in), and draw the rest as small dots or hide them. Zooming in shrinks the time per bucket, so lower-relevance events appear naturally. A personal boost is optional: events the user marked 4–5 always survive LOD.
- Node size and opacity scale with score; tapping opens `event_detail`. Person and category filter chips.
- **Location dimension**:
  - Filter sheet with a hierarchical place picker (region → country → area/city), multi-select, plus "near me / within N km" using lat/lng. The active filters show as chips over the axis.
  - **Lanes mode** toggle: split the timeline into horizontal swim lanes, one per selected region or country, so parallel histories can be compared. LOD runs per lane, so every lane keeps its own top events.
  - Optional **map view** (`flutter_map` + OSM tiles, phase 5b). It is the same LOD and time window shown as map pins, with a time-range scrubber linked to the timeline.
  - The query becomes `DBHelper.eventsInRange(startJd, endJd, minScore, limit, placeIds?, bbox?)`, with an index on `(place_id, jd)`.
- Data: `DBHelper.eventsInRange(startJd, endJd, minScore, limit)` over a local index on `(jd, relevance_score)`. Dates are stored as **Julian Day Number** so both calendars and BCE dates share one sortable axis. Pull ranges lazily from the server (`op: eventsRange`) and cache them locally.
- Performance: the LOD calculation is a pure function (`timeline_lod.dart`), unit-tested, and runs per frame only on the cached in-range list.

### Hijri calendar (`lib/calendar/hijri.dart`)
Pure-Dart JDN ↔ Hijri conversion. The default is the **tabular (Misri/Fatimid) arithmetic calendar**, which Lisaan al-Dawah users follow; an Umm al-Qura option is planned for later. A user setting chooses the calendar, plus a ±day adjustment. Tests cover known date pairs.

### Leaderboard (`lib/pages/leaderboard.dart`)
- Tabs: **All-time · This month · This week**, plus a filter by contribution type (translators, verifiers, supporters). The top 100 are listed, and the signed-in user's own rank row is pinned at the bottom if they fall outside it.
- Each row shows display name, avatar initial, points, and a badge tier (e.g. Kaatib / Muhaqqiq / Raawi, defined in `point_rules.dart`).
- Privacy: users choose a public alias or hide from the board (`users.leaderboard_visible`, `users.alias`). The board shows nothing else about the user.
- Server: `op: leaderboard {period, kind, limit}` aggregates `points_ledger` by `created_at` window, cached in a `leaderboard_cache` table recomputed at most every 10 minutes.

### Gated Fatimid history section
- Every event gets a `section` field (`general` | `fatimid`). Fatimid events are **filtered server-side**: `today`, `eventsRange`, `search`, `event` and `refresh` never return `section='fatimid'` rows unless the bearer user has `fatimid_access='approved'`. The client never receives gated content it isn't entitled to.
- Drawer entry **Fatimid History** (lock icon) opens `lib/pages/fatimid_access.dart` if the user isn't approved, otherwise `lib/pages/fatimid_home.dart`. The home page reuses Today, Timeline and EventCard with a `section` parameter.
- Access request form (signed-in users only):
  - ITS ID, 8 digits, validated with a regex.
  - "I am a Jamea alumnus" toggle. When it is on, the Jamea TR number is required.
  - Optional note.
- Submitting the form sends `op: requestFatimidAccess`, which sets the status to `pending`. The page then shows "Pending manual verification".
- Admin page `tools/admin/jadavil_access.php` lists pending requests. The admin verifies them manually outside the app, then approves or rejects with a note. The user picks up the change on the next `me` refresh (`AuthUser.fatimidAccess`).
- Data handling: the ITS ID and TR number are sensitive community identifiers. They are stored only in a separate `access_requests` table, encrypted at rest with a key in `db_config.php` (`openssl_encrypt`), and readable only by the admin page. They are never returned by any API op, never logged, and never stored on the device. Revoking access purges the locally cached Fatimid rows on the next sync (`DBHelper.purgeSection('fatimid')`).
- Engagement and points work the same inside the section. Its leaderboard is filterable as a section tab.

### Document → event parser (seed pipeline)
An admin/trusted-contributor tool that turns spreadsheets and documents into **candidate events**. People verify the candidates before they are seeded into the Jadavil tables.
- **Tool**: Python CLI `tools/parser/jadavil_parse.py` (in its own directory, run with `python3 -I`). Inputs:
  - `.xlsx/.xls/.csv` (openpyxl / pandas)
  - `.docx` (python-docx)
  - `.pdf` (pdfplumber)
  - `.txt`
- **Extraction**:
  - Spreadsheets: column-mapping heuristics (date / title / description / source / people columns detected by header names; otherwise prompt for a mapping, saved as a reusable profile).
  - Prose: sentence-level scan with regexes for
    - Gregorian dates (numeric, `12 March 1095`, `March 1095`, `1095 CE/AD`, BCE)
    - Hijri dates (`15 Rajab 487 AH`, Arabic month names and Arabic-Indic digits, `هـ`)
    - date precision.
  - Each match takes its surrounding sentence or paragraph as the summary, the document name + page/row as the source, and capitalised name sequences plus a known-people list (`people` table export) as the main characters.
  - Both calendars are filled in via the same Hijri algorithm, ported to Python (`tools/parser/hijri.py`) with shared test vectors, so results match the app.
  - Each candidate gets a confidence score and a dedupe key (jd + normalised title), checked against existing events.
- **Output**: a review CSV/JSON, and/or upload through `op: submitCandidates` (admin bearer) into a staging table `seed_candidates(status: new|verified|rejected|merged, confidence, raw_excerpt, file, location, parsed fields…)`.
- **Verification UI**: `tools/admin/jadavil_seed.php`. Each candidate shows its raw excerpt next to the parsed fields, which are editable (title, dates/precision, calendar origin, section general/fatimid, people, sources, baseline relevance). Actions: verify / reject / merge into an existing event. **Seed selected** inserts verified candidates into `events/people/event_people/sources` in one transaction, after which clients receive them via `refresh`.
- An optional later step is LLM-assisted extraction for messy prose; v1 is deterministic regex/heuristics.
- Tests: `tools/parser/tests/` with fixture files (xlsx, docx, pdf) covering both calendars, ranges ("1094–1101"), and approximate dates ("c. 970").

### Wikipedia "on this day" initial seed (`tools/wiki_seed/`)
Scrape all 366 date pages (e.g. `https://en.wikipedia.org/wiki/December_26`) for **Events, Births, Deaths, Holidays and observances**.
- **Source**:
  - Primary: the Wikimedia structured feed `https://api.wikimedia.org/feed/v1/wikipedia/en/onthisday/all/{MM}/{DD}`. It returns `selected/events/births/deaths/holidays`, each with year, text and linked page summaries, often including **coordinates**, a description and a thumbnail.
  - Fallback / completeness check: the MediaWiki parse API (`action=parse&page=December_26&prop=wikitext`), parsing `== Events ==` etc., where each line is `* [[year]] – text`.
- **Running it**:
  - Generic User-Agent (`JadavilSeedBot/1.0`, no personal details), about 1 request per second.
  - Raw JSON is cached to `tools/wiki_seed/cache/MM-DD.json`, so re-runs are offline and idempotent.
- **Mapping each item to a `seed_candidates` row**:
  - category: `event | birth | death | observance`, from the section.
  - Gregorian date: the day + month from the page, and the year from the item (BCE handled). The Hijri date and JDN are computed with `hijri.py`.
  - title / summary: from the item text.
  - Main characters: linked pages whose summary type is a person. Births and deaths use the subject page.
  - **Location**, in priority order:
    1. Coordinates on the linked place page.
    2. A gazetteer match in the text (GeoNames `cities15000` + countries, stored in `tools/wiki_seed/geo/`).
    3. The birth/death place from the person page's Wikidata (P19/P20), with an optional Wikidata lookup.
    Each location gets a confidence score; a missing location is marked `needs_location`.
  - Source: the Wikipedia page URL + revision id, **CC BY-SA attribution** stored with it (and shown on the card).
- **Holidays/observances**: these have no year. They are stored as recurring `observance` entries (`recurring=1`, `year=null`) that show on Today cards but are excluded from the timeline axis.
- **Baseline relevance** for the timeline LOD: `selected` items get a high score, then events > deaths > births, scaled by the linked page's size or pageviews (optional pageviews API). This gives a sensible zoomed-out view before any users engage.
- **Verification at scale**: the scrape yields roughly 100k+ items, too many for one-by-one checking.
  - The admin page gets **bulk actions**: filter by date, category, confidence or missing location, then verify/seed all.
  - High-confidence Wikipedia items with a location go straight into `events` as `status=pending` (public, community-verified through the normal thresholds).
  - Low-confidence items and those needing a location stay in the review queue.
- **Command**: `python3 -I tools/wiki_seed/scrape.py --from 01-01 --to 12-31 --out candidates.jsonl`, then `--upload` sends batches through `op: submitCandidates`.

## Local schema (sqflite `jadavil.db`, v1)
`events(id, server_id UNIQUE, title, summary, lang, jd, greg_y/m/d, hijri_y/m/d, precision, category, recurring, section, place_id, relevance_score, witness_count, status, review, updated_at)` · `places(id, name, name_ar, area, country, region, lat, lng, precision)` · `witnesses(event_id, testimony, synced)` · `people` · `event_people` · `sources` · `translations(event_id, lang, title, summary, status)` · `alt_dates` · `comments` · `my_engagements(event_id, kind, payload, synced)` (outbound queue drained like Lisanish's `pending_usage`, deleted only on HTTP 200) · `points_ledger`. Indexes: `(greg_m, greg_d)`, `(hijri_m, hijri_d)`, `(jd, relevance_score)`.

## Server (`tools/jadavil_api.php` + `tools/jadavil_migrations.sql`)
MySQL tables mirroring the above, plus `users` (reuse the auth tables if shared, otherwise a jadavil-prefixed copy), `engagements`, `points_ledger`, `support_purchases`. Ops:
- Read (API key): `today`, `event`, `eventsRange`, `search`, `person`, `refresh(since)`.
- Bearer-required: `relevance`, `verdict`, `altDate`, `translate`, `voteTranslation`, `comment`, `flag`, `submitEvent`, `myContributions`, `leaderboard`, `supportMock`.
- `me` returns points and rank. All writes use prepared statements; thresholds and recompute logic live in one `jadavil_rules.php`.
- Seed import: `tools/seed/import_events.php` loads a CSV (title, summary, date, precision, calendar, sources, people, baseline relevance).

## Build order (phases)
1. Scaffold the repo from the Lisanish skeleton, then theme, linen background, Shell, onboarding, icon/splash, CI. Calendar module + tests.
2. Wikipedia on-this-day scraper → `seed_candidates` → bulk seed (gives real data from day one). Local schema incl. places, seed import on the server, `today`/`event`/`refresh`, Today page + EventCard + detail (read-only).
3. Sign-in (copy the auth flow), engagements with the outbound queue, server-side points, My contributions, leaderboard.
4. Self-regulation: thresholds, statuses, translation promotion, alt-dates display, admin page.
5. Zoomable timeline with relevance LOD.
6. Support page (mock IAP), submit-event flow, full leaderboard (periods, kinds, aliases).
7. Document parser CLI + `seed_candidates` staging + admin verification/seed page.
8. Gated Fatimid section: `section` field + server-side filtering, access request flow, encrypted `access_requests`, admin approval page.
9. Real Play Billing (later).

## Verification
- `fvm flutter analyze lib`; unit tests: `test/hijri_test.dart` (known conversions incl. edge years), `test/timeline_lod_test.dart` (top-K per bucket, monotonic reveal as zoom increases), `test/point_rules_test.dart`.
- `fvm flutter run -d chrome --dart-define=JADAVIL_API_KEY=<key> --dart-define=GOOGLE_OAUTH_CLIENT_ID=<id>`: check Today cards for the current date, both dates on every card, sources and people, and the engage actions update points after the `me` refresh.
- Server: curl each op with and without the key/bearer (expect 401s), seed ~200 events, and simulate weighted votes to see the status flip to verified/disputed.
- Timeline: pinch from millennia to days. Only top events show at far zoom, more appear progressively, and pan/zoom stays at 60fps on a mid-range Android device.
- Wiki seed: scrape `12-26` only first. Diff the counts per section against the live page, spot-check 20 items for date, people and location, and confirm attribution is stored. Then run the full year and check the totals and the needs_location ratio.
- Witness: offered only on events within the recency window, once per user; the count increments and points are awarded server-side.
- Location: filtering the timeline by region narrows the results; lanes mode shows independent LOD per lane.
- Parser: `python3 -I tools/parser/jadavil_parse.py fixtures/sample.xlsx --out review.json`. Check that expected dates, people and sources are extracted, that dedupe flags existing events, and that verify → seed in the admin page makes the event appear in the app after Sync.
- Gated section: an unapproved user gets no `fatimid` rows from any op (curl with their bearer). Approve the user in the admin page, and after a `me` refresh the section unlocks; revoke the approval and the cached rows are purged. Confirm the ITS/TR numbers never appear in any API response or log.
- Leaderboard: seed ledger rows across dates; check the all-time/month/week ordering, the pinned own-rank row, and that hidden users are excluded.
- CI: push to `main` produces a signed APK artifact; install it and smoke-test in release (INTERNET permission check).
