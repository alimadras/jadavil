# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Jadavil ("جداول — tables of my story") is a self-regulating "this day in history" app. It is built on the same framework, stack and design language as **Lisanish v2** (`alimadras/lisanish-v2`): when a pattern is missing here, copy it from there. The full roadmap is in `docs/plan.md`. Phases: 1 scaffold + calendar ✅ · 2 Wikipedia seed (scraper ✅) + read-only cards · 3 sign-in, engagements, points · 4 self-regulation + admin · 5 zoomable timeline · 6 support + submit + leaderboard · 7 document parser · 8 gated Fatimid section · 9 real billing.

## Toolchain

- Flutter SDK is pinned via **FVM** to channel `stable` (`.fvmrc`). Always prefix flutter/dart commands with `fvm`.
- Android builds need **JDK 17**. Kotlin DSL Gradle (`build.gradle.kts`). Bundle ID / applicationId: `com.musaaid.jadavil`. Pins: Gradle `9.5.0`, AGP `9.1.1`. Do not downgrade.
- Dart SDK constraint: `>=3.4.0 <4.0.0`.
- Icon + splash are code-generated. `tools/generate_icon.py` (Pillow + `arabic-reshaper` + `python-bidi`) renders a gold "جداول" on navy into `assets/branding/`; `flutter_launcher_icons` + `flutter_native_splash` (config in `pubspec.yaml`) emit the platform assets. The **Regenerate branding** workflow (`.github/workflows/branding.yml`, manual) runs all three and commits. **The PNGs committed at scaffold time are Lisanish placeholders** until that workflow has run once.

## Commands

- `fvm flutter pub get`
- `fvm flutter run -d chrome --dart-define=JADAVIL_API_KEY=<key> --dart-define=GOOGLE_OAUTH_CLIENT_ID=<id>`: the defines are compile-time (`String.fromEnvironment`), so pass them on every target once the sync and auth layers land (Phase 2/3). Phase 1 needs none.
- `fvm flutter analyze lib test`
- `fvm flutter test test/hijri_test.dart test/shell_smoke_test.dart`
- `JAVA_HOME=<jdk17> fvm flutter build apk --release --dart-define=...`

## Architecture

### Boot (`lib/main.dart`)
`async` main: `CalendarService.instance.load()`, then it reads `onboarding_completed_v1` from SharedPreferences to choose between `Onboarding` and `Shell`. Later phases add `AuthService.load()` (in parallel) and an unawaited `SyncService.hydrate()`, the same as in Lisanish.

### Shell (`lib/pages/shell.dart`)
- Scaffold and themed AppBar. The AppBar carries a Hijri date pill, which opens `CalendarSettingsPage`, and a `?` icon for the help sheet.
- Drawer, with top-level sections in an `IndexedStack`: **Today** (`lib/pages/today.dart`) and **Timeline** (`lib/pages/timeline.dart`, a placeholder until Phase 5).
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

### CalendarService (`lib/services/calendar_service.dart`)
- Singleton with two notifiers:
  - `ValueNotifier<HijriCalendar> calendar`, which carries the adjustment.
  - `ValueNotifier<TodayBasis> todayBasis`, which decides whether "this day" matches on the Western or the Hijri day/month.
- Persisted under `hijri_adjust_days_v1` and `today_basis_v1`.
- `DateBadge` (`lib/widgets/date_badge.dart`) listens to `calendar`, so a settings change re-renders every date. Always show dates through `DateBadge` or `formatHijri`/`formatWestern`.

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
- Place resolution order: a linked non-person page with coordinates (the most precise wins); then Wikidata P276/P19/P20; then a country named in the text. If none of these finds a place, the row is marked `needs_location`. Every place and person carries a `confidence` and a `method`.
- `--upload` POSTs `op: submitCandidates` batches to `jadavil_api.php`, which upserts on `external_id`. The server op does not exist yet (next step of Phase 2).
- Tests: `python3 -I -m unittest discover -s tools/wiki_seed/tests -t tools/wiki_seed/tests`. They use the fixtures for 26 December. `isolated mode` drops the script directory from `sys.path`, so entry points and `tests/_path.py` insert `tools/` and `tools/wiki_seed/` themselves.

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
- `lib/pages/today.dart`: today's dual date, basis toggle, and event cards (placeholder until Phase 2).
- `lib/pages/timeline.dart`: placeholder until Phase 5.
- `lib/pages/calendar_settings.dart`: Hijri ±day adjustment with live preview.
- `lib/pages/about.dart`, `lib/pages/onboarding.dart`: static pages.
- `lib/calendar/hijri.dart`, `lib/calendar/date_format.dart`: calendar arithmetic + formatting.
- `lib/services/calendar_service.dart`: calendar prefs.
- `lib/widgets/date_badge.dart`, `linen_background.dart`, `help_sheet.dart`.
- `tools/generate_icon.py`: branding source generator.
- `tools/wiki_seed/`: Wikipedia on-this-day scraper (`scrape.py`, `fetch.py`, `wikitext.py`, `mapping.py`, `location.py`, `people.py`, `wikidata.py`, `upload.py`, `data/countries.json`).
- `tools/jadavil_common/hijri.py`: Python port of the calendar module.
- `test/fixtures/calendar_vectors.json`: shared Dart + Python calendar vectors.
- `tools/admin/.htaccess`: Basic-auth guard for the future PHP admin pages.
- `docs/plan.md`: the approved roadmap (data model, ops, timeline LOD, seed and parser pipelines).

## Cloud workflow (GitHub + Actions)

The source of truth is `alimadras/jadavil` (private). Work on the repo: clone it, branch, push.

- `.github/workflows/checks.yml` runs `flutter analyze lib test`, `test/hijri_test.dart`, `test/shell_smoke_test.dart` and the Python seed-tool tests on every branch except `main`. Add new test files to it.
- `.github/workflows/wiki-seed.yml` (manual, inputs `from`/`to`/`wikidata`/`upload`) runs the Wikipedia scraper.
- `.github/workflows/android-release.yml` runs on push to `main`, `v*` tags or manual dispatch. It builds a release-signed APK with the `JADAVIL_API_KEY` + `GOOGLE_OAUTH_CLIENT_ID` defines.
  - Needs secrets `KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD` (PKCS12: the key password equals the store password), `JADAVIL_API_KEY` and `GOOGLE_OAUTH_CLIENT_ID`.
  - Without `KEYSTORE_BASE64` the decode step is skipped and the APK is debug-signed (`android/app/build.gradle.kts` checks `KEYSTORE_PATH`).
- `/android/` and `/web/` are tracked; `/ios/` is ignored (regenerate with `fvm flutter create . --project-name jadavil --org com.musaaid --platforms=ios`).
