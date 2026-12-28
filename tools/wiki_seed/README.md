# Wikipedia "on this day" seed

Turns Wikipedia's 366 date pages (e.g. [December 26](https://en.wikipedia.org/wiki/December_26)) into Jadavil seed candidates. Each page contributes its events, births, deaths, and holidays and observances.

```
python3 -I tools/wiki_seed/scrape.py --from 12-26 --to 12-26          # one day
python3 -I tools/wiki_seed/scrape.py --from 01-01 --to 12-31 --wikidata
python3 -I tools/wiki_seed/scrape.py --offline --upload                # re-map cache, send
python3 -I -m unittest discover -s tools/wiki_seed/tests -t tools/wiki_seed/tests
```

The tools are stdlib only, with no pip installs. You can also run them from GitHub with **Actions → Wikipedia seed** (`.github/workflows/wiki-seed.yml`). That workflow keeps its response cache between runs and uploads `candidates.jsonl` and `report.json` as an artifact.

## Sources

| What | Where | Used for |
|---|---|---|
| On-this-day feed | `en.wikipedia.org/api/rest_v1/feed/onthisday/all/MM/DD` | items, years, linked pages (descriptions, coordinates, Wikidata ids, extracts) |
| Date page wikitext | `action=parse&prop=wikitext\|revid` | each item's own `<ref>` citations, page revision for attribution, completeness check |
| Wikidata (optional) | `query.wikidata.org/sparql` | human or not (P31), birth/death place (P19/P20), event location (P276), country (P17), continent (P30), sitelinks (fame) |

Requests are spaced 1 s apart and retried on 429/5xx. Responses are cached gzipped in `cache/` (gitignored), so a re-run is offline. Set `WIKI_USER_AGENT` (in the workflow, the `WIKI_USER_AGENT` repo variable) to add contact details, as Wikimedia's bot policy asks.

## Candidate rows (`candidates.jsonl`)

- **Identity:** `external_id` (stable: date + category + hash of year and text), `origin`, `category` (event, birth, death or observance), `section` (`general`), `selected` (featured on Wikipedia's front page).
- **Text:** `title`, `summary`, and `details` (the extract of the item's main page).
- **`date`:** month and day from the page, and the year from the item.
  - BCE years arrive as `-44` and are stored as astronomical `year: -43`, with `display_year: -44`.
  - `jdn`, `western` and `hijri` are computed with `tools/jadavil_common/hijri.py`. That file is an exact port of the app's `lib/calendar/hijri.dart`, and both are tested against the shared `test/fixtures/calendar_vectors.json`.
  - Dates before 1582 are Julian, which is how Wikipedia writes them.
  - Observances have `recurring: true` and no year.
- **`people`:** the subject of a birth or death, plus linked pages that look like people. People come from description heuristics, or from Wikidata when it is enabled. Each has a `confidence` and a `method`.
- **`place`:** includes `name, area, country, region (continent), lat, lng, precision (exact, city, region or country), confidence, method`. It is resolved in this order:
  1. A linked non-person page that has coordinates. The most precise one wins, and ties go to the earliest mention in the text.
  2. With `--wikidata`: the event's P276 location or the person's P19/P20 birth/death place.
  3. A country named in the text (gazetteer `data/countries.json`, plus aliases and demonyms).

  If none of these finds a place, the row is marked `needs_location`.
- **`sources`:** the date page (URL, revision, **CC BY-SA 4.0** attribution), the item's main article, and every inline citation (book, web, news, journal, with title, author, publisher, date, page, url and isbn).
- **Scores:**
  - `relevance_baseline` (0–1) seeds the timeline's zoom levels. Events score highest, then observances, deaths and births; front-page selected items get +0.25. With `--wikidata` it adds up to +0.2 for fame (sitelinks).
  - `confidence` (0–1) feeds the admin review queue: high-confidence rows that have a place can publish straight away as `pending`.
- **Bookkeeping:** `dedupe_key` (`jdn:normalised-title`), `date_error` (for example 29 Feb 1900), `wikitext_matched`.

## Report (`report.json`)

Totals by category, the share of rows that need a location or have a citation, how places were resolved and at what precision, Wikidata counters, and every day where the feed and wikitext counts differ.

`data/countries.json` is generated from Wikidata (sovereign states with ISO code, centroid and continent). `location.py` adds Denmark and the UK's constituent countries. The fixtures in `tests/fixtures/` are Wikipedia content (CC BY-SA 4.0), captured on 2026-12-29.
