# Horizons jadwal import

Turns the Horizons "jadwal" phpMyAdmin export (`jadwalmain`, `jplaces`,
`jsources`, `jlanguages`) into seed candidates with origin `horizons`, all in
the gated **Fatimid** section, for checking in the admin **Seed queue**
(filter *Horizons jadwal*). Nothing is published by the import.

    python3 -I tools/horizons_import/import_horizons.py "horizons_data.sql" \
        --out candidates.jsonl --review review.csv [--upload]

`--upload` uses the same environment as `tools/wiki_seed/upload.py`
(`JADAVIL_API_URL`, `JADAVIL_API_KEY`, `JADAVIL_ADMIN_TOKEN`). Re-running is an
update (`external_id` = `horizons:<export id>`); rows already checked or
published are never overwritten.

**Never commit the export or its output**: the repository is public and the
content is gated.

## Rules

- **Only book-sourced entries.** English entries, eye-witness accounts and
  reports with no book named are left out (the editors' decision: not
  authentic). A row that is only codes ("(ع، م، ر44)") is the source line of
  the row before it.
- **Sources** come from the bracketed codes in the text:
  ع Uyun al-Akhbar (Syedna Idris Imaduddin RA), م Muntaza al-Akhbar (Syedi
  Qutbuddin QR), ف Iftitah al-Dawah and ق Kitab al-Manaqib wal-Mathalib
  (Syedna al-Qadi al-Noman RA), رNN the Risalah Ramadaniyya of 13NN AH by its
  title and author (`RISALAH`, from en.wikipedia.org/wiki/Risalah_Ramadaniyya).
  Without a code, the row's `jsource` when the export marks it a book. The
  codes and footnote marks leave the text; the original is each source's
  `quote`.
- **Place**: the row's place (countries corrected in `PLACE_FIX`: the export
  says India for Karbala, London, Nairobi...), else an Arabic place name of
  the export found in the text (method `text`, with attached letters: بدمشق،
  الى بغداد), else a general place: a region the text names (مصر، اليمن، المغرب…), else the
  Dawat's region in that year (`ERAS`: Hijaz to 148 AH, Bilad al-Sham to 296,
  Ifriqiya to 361, Egypt to 526, Yemen to 974, then India; method `era`). Short names that are ordinary words
  (بدر، احد، منى...) count only after a preposition; "بدر الدين" is a name.
- **Dates** are Hijri as written: no day = month precision, no month = year
  precision (on the timeline, not on a day's cards); `-53` = 53 BH. Impossible
  dates get `date_error` and must be fixed on the check page.
- **Repeats**: exact repeats are dropped; the same report on another date a
  year or less away ("وقيل") becomes one event, the other dates in `details`.
- The export's member-number column is never read.

Tests: `python3 -I -m unittest discover -s tools/horizons_import/tests -t tools/horizons_import/tests`
(a made-up `sample_dump.sql`). The server test `test_95b` uploads the rows;
`JDV_HORIZONS_DUMP=<path>` runs it on the real export locally.
