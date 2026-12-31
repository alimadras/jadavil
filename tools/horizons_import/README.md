# Horizons jadwal import

Turns the Horizons "jadwal" phpMyAdmin export (`jadwalmain`, `jplaces`,
`jsources`, `jlanguages`) into seed candidates with origin `horizons`, all in
the gated **Fatimi** section, for checking in the admin **Seed queue**
(filter *Horizons jadwal*). Nothing is published by the import.

    python3 -I tools/horizons_import/import_horizons.py "horizons_data.sql" \
        --out candidates.jsonl --review review.csv [--upload]

With `--sheet edited.xlsx` (the review sheet `horizons_all_rows.csv` as the
editors corrected it, `.xlsx` or `.csv`) only the sheet's entries come in,
with its **codes in text**, date and text, and each needs a source there
(the editors' decision replaces the book-only rule). Its English entries
are translated ("Ashara Mubaraka held at Mumbai" → "انعقدت العشرة المباركة
في ممبئي", `translate_english`; anything else is left out and counted) and
keep the English in the notes.

`--upload` uses the same environment as `tools/wiki_seed/upload.py`
(`JADAVIL_API_URL`, `JADAVIL_API_KEY`, `JADAVIL_ADMIN_TOKEN`). Re-running is an
update (`external_id` = `horizons:<export id>`); rows already checked or
published are never overwritten.

**Never commit the export or its output**: the repository is public and the
content is gated.

## English

    python3 -I tools/horizons_import/seed_translations.py ~/jadavil-deploy/fatimi-en.jsonl --upload

sends the section's English translation (op `submitTranslations`, migration
15) for the published events, matched by `external_id`. Machine-made; the app
labels it so, and a translation readers promote replaces it.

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
- The codes column also takes full book names (عيون الاخبار = ع...), ر + a
  full year (ر1335) and the yearly **طرس YYYY** and **الاقتباسات النورانية
  YYYY**, credited to the Dai of the entry's date (`DUAT`, handing over on
  10 Rabi I 1333, 19 Rajab 1385, 16 Rabi I 1435; a source of another year
  gets that year's end and a note).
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
  year or less away ("وقيل") becomes one event, the other dates in `details`,
  only up to 974 AH: later the same line is a yearly event (the Ashara, عيد
  غدير خم, a journey), and translated entries never merge.
- The export's member-number column is never read.

Tests: `python3 -I -m unittest discover -s tools/horizons_import/tests -t tools/horizons_import/tests`
(a made-up `sample_dump.sql`). The server test `test_95b` uploads the rows;
`JDV_HORIZONS_DUMP=<path>` runs it on the real export locally.
