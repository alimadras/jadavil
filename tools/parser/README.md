# Document parser

Turns spreadsheets and documents into **seed candidates**: the rows an
editor checks in the admin seed queue before anything is published.
Stdlib only (Python ≥ 3.9). Run it in isolated mode:

```
python3 -I tools/parser/jadavil_parse.py chronicle.docx dates.xlsx --out candidates.jsonl --review review.csv
```

## Inputs

| File | How it is read |
|---|---|
| `.xlsx` | each sheet; the first row with two or more text cells is the header; date-formatted cells become dates |
| `.csv` / `.tsv` | `,` `;` or tab, UTF-8 (BOM ok) |
| `.docx` | paragraphs (table cells included) |
| `.txt` / `.md` | paragraphs separated by blank lines |
| `.pdf` | `pdftotext` (poppler-utils) if installed, else the `pypdf` package; scanned PDFs need OCR first |
| `.xls` | only with the `xlrd` package; otherwise save it as `.xlsx` or `.csv` |

## What it finds

- **Western dates**: `12 March 1095`, `March 12, 1095`, `12th of March 1095`, `March 1095`, `1095 CE`, `44 BC`, `c. 970`, `1095-03-12`, `in 1453`, ranges `1096–1099` (kept as the first year, precision *year*).
- **Hijri dates**: `15 Rajab al-Asab 487 AH`, `Rajab 487 AH`, `487 AH` / `A.H.` / `H`, Arabic month names and digits (`١٥ رجب ٤٨٧ هـ`). Many transliterations (Moharram/Muharram, Zilhaj/Dhu al-Hijjah, ...).
- Every date carries a **precision** (day, month, year, approximate). Year- and month-only events go to the **timeline only**: the server leaves them off a day's cards.
- **"359 AH (970 CE)"** in one sentence is one event: the more precise date wins, and on a tie the Hijri one.
- **Category**: *born*, *died* / *martyred* / *wafat* near the date make a birth or death; otherwise an event (`--category` forces one).
- **Title**: the sentence without its date phrase. **Summary**: the sentence. A bare date line (`15 Rajab 1229 AH`) takes the next sentence as its text.
- **Place**: a built-in list of cities important to Fatimid and Bohra history, plus `--places` (one `Place, Country` per line), plus country names in the text.
- **People**: capitalised names, with honorifics (Syedna, Imam, Qadi, ...), plus `--people` (one name per line). Event names (`First Crusade`) are skipped.
- **Source**: the document (`--title` or the file name) with the page or paragraph, and the sentence quoted. Editors see the quote next to the parsed fields.

## Spreadsheets

Columns are mapped by header name: `Date`, `Hijri Date` / `Date (AH)`, `Year` / `Month` / `Day` (and `Hijri Year` / ...), `Event` / `Title`, `Description`, `Place` / `City` / `Location`, `Country`, `People`, `Source`, `URL`, `Category`. The mapping is printed for every sheet. If the headers are something else, save the guess, edit it and reuse it:

```
python3 -I tools/parser/jadavil_parse.py list.csv --save-profile profile.json   # writes the guess
# edit profile.json: {"columns": {"year": "Yr", "month": "Mon", "day": "Dy", "title": "What"}, "calendar": "western"}
python3 -I tools/parser/jadavil_parse.py list.csv --profile profile.json --out candidates.jsonl
```

`--calendar hijri` reads bare years and date cells without a marker as Hijri.

## Output

- `--out` candidates, one JSON per line, the same shape as `tools/wiki_seed` (origin `document_parser`). `external_id` comes from the file's content and the position in it, so re-running on the same file updates the same rows and never duplicates them.
- `--review` a CSV with both calendars, the precision, title, place, people, where in the file and the excerpt, to check by eye before uploading.
- A JSON report: candidates by precision and calendar, rows without a place, rows skipped (no date, or no text).
- Rows repeated within a run (same day, same title) are dropped, keeping the most confident one.

Other options: `--section fatimid` (the gated section), `--relevance` (0–1 baseline, default 0.3), `--min-confidence`.

## Upload and review

```
JADAVIL_API_KEY=... JADAVIL_ADMIN_TOKEN=... python3 -I tools/parser/jadavil_parse.py chronicle.docx --upload
```

The rows land in the seed queue (`horizons/admin/jadavil_candidates.php`, filter *Parsed documents*). Click a title to **check** it: the source quote sits next to editable fields (title, text, kind, section, the date in its own calendar, place, people), plus possible duplicates (published events on the same day, rows with the same key). *Save as checked* marks it verified (a later upload never overwrites it); *Save and publish* publishes it as a verified event.

Tests: `python3 -I -m unittest discover -s tools/parser/tests -t tools/parser/tests`.
