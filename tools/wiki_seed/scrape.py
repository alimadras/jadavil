#!/usr/bin/env python3
"""Scrape Wikipedia's "on this day" date pages into Jadavil seed candidates.

  python3 -I tools/wiki_seed/scrape.py --from 12-26 --to 12-26
  python3 -I tools/wiki_seed/scrape.py --from 01-01 --to 12-31 --wikidata
  python3 -I tools/wiki_seed/scrape.py --offline --upload   # re-map cache, send

For each date (Feb 29 included) it reads the on-this-day feed (events,
births, deaths, holidays, selected) and the date page's wikitext (citations +
a completeness check). It writes:

  <out>/candidates.jsonl   one seed_candidates row per line
  <out>/report.json        per-day counts, feed vs wikitext diffs, ratios

Stdlib only. Responses are cached (see fetch.py), so re-runs are offline.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from fetch import Fetcher  # noqa: E402
import mapping  # noqa: E402
from wikitext import parse_date_page  # noqa: E402


def dates(start: str, end: str):
    """Inclusive MM-DD range over a leap year, so Feb 29 is included."""
    s = dt.date.fromisoformat(f"2024-{start}")
    e = dt.date.fromisoformat(f"2024-{end}")
    if e < s:
        raise SystemExit("--to must not be before --from")
    d = s
    while d <= e:
        yield d.month, d.day
        d += dt.timedelta(days=1)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--from", dest="start", default="01-01", help="MM-DD (default 01-01)")
    ap.add_argument("--to", dest="end", default="12-31", help="MM-DD inclusive (default 12-31)")
    ap.add_argument("--out", type=Path, default=HERE / "out")
    ap.add_argument("--cache-dir", type=Path, default=HERE / "cache")
    ap.add_argument("--offline", action="store_true", help="use only cached responses")
    ap.add_argument("--no-wikitext", action="store_true", help="skip date-page wikitext (no citations)")
    ap.add_argument("--wikidata", action="store_true", help="enrich people/places/relevance from Wikidata")
    ap.add_argument("--interval", type=float, default=1.0, help="seconds between requests")
    ap.add_argument("--upload", action="store_true", help="send candidates to jadavil_api.php")
    ap.add_argument("--rescore", action="store_true",
                    help="send only new relevance scores, published events included (needs --wikidata)")
    ap.add_argument("--batch-size", type=int, default=200)
    args = ap.parse_args(argv)
    if args.rescore and not args.wikidata:
        ap.error("--rescore needs --wikidata: without it the scores know nothing of fame")

    fetcher = Fetcher(args.cache_dir, offline=args.offline, min_interval=args.interval)
    args.out.mkdir(parents=True, exist_ok=True)

    all_rows: list[dict] = []
    days: list[dict] = []
    for month, day in dates(args.start, args.end):
        feed = fetcher.feed(month, day)
        wt = lines = None
        if not args.no_wikitext:
            wt = fetcher.wikitext(month, day)
            lines = parse_date_page(wt["wikitext"])
        rows, stats = mapping.build_day(month, day, feed, wt, lines)
        all_rows.extend(rows)
        days.append(stats)
        print(f"{stats['date']}: {stats['candidates']:4d} candidates, "
              f"{stats['needs_location']:4d} need location, "
              f"{stats['with_citation']:4d} cited  (requests so far: {fetcher.requests})",
              flush=True)

    enrichment = None
    if args.wikidata:
        import wikidata
        cache = wikidata.WikidataCache(args.cache_dir / "wikidata.sqlite", fetcher)
        enrichment = wikidata.enrich(all_rows, cache)
        print(f"wikidata: {enrichment}", flush=True)

    out_file = args.out / "candidates.jsonl"
    with open(out_file, "w", encoding="utf-8") as f:
        for r in all_rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")

    report = summarize(days, all_rows, enrichment)
    with open(args.out / "report.json", "w", encoding="utf-8") as f:
        json.dump(report, f, ensure_ascii=False, indent=2)

    t = report["totals"]
    print(f"\n{t['candidates']} candidates over {len(days)} days -> {out_file}")
    print(f"by category: {t['by_category']}")
    print(f"needs_location: {t['needs_location']} ({t['needs_location_ratio']:.1%}), "
          f"cited: {t['with_citation_ratio']:.1%}, invalid dates: {t['invalid_dates']}")
    if report["wikitext_gaps"]:
        print(f"days where feed and wikitext counts differ: {len(report['wikitext_gaps'])}")

    if args.upload:
        import upload
        res = upload.upload(all_rows, fetcher, batch_size=args.batch_size)
        print(f"uploaded: {res}")
    if args.rescore:
        import upload
        print(f"rescored: {upload.rescore(all_rows, fetcher)}")
    return 0


def summarize(days: list[dict], rows: list[dict], enrichment: dict | None) -> dict:
    by_cat: dict[str, int] = {}
    for r in rows:
        by_cat[r["category"]] = by_cat.get(r["category"], 0) + 1
    n = max(1, len(rows))
    needs = sum(1 for r in rows if r["needs_location"])
    cited = sum(1 for r in rows if any(s["kind"].startswith("citation") for s in r["sources"]))
    gaps = []
    for d in days:
        wt = d.get("wikitext")
        if wt is None:
            continue
        feed = d["feed"]
        diff = {s: (feed.get(s, 0), wt.get(s, 0)) for s in ("events", "births", "deaths", "holidays")
                if feed.get(s, 0) != wt.get(s, 0)}
        if diff:
            gaps.append({"date": d["date"], "feed_vs_wikitext": diff})
    return {
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "totals": {
            "candidates": len(rows),
            "by_category": by_cat,
            "selected": sum(1 for r in rows if r["selected"]),
            "needs_location": needs,
            "needs_location_ratio": needs / n,
            "with_citation_ratio": cited / n,
            "invalid_dates": sum(1 for r in rows if r.get("date_error")),
            "place_methods": _count(r["place"]["method"] for r in rows if r["place"]),
            "place_precision": _count(r["place"]["precision"] for r in rows if r["place"]),
        },
        "enrichment": enrichment,
        "wikitext_gaps": gaps,
        "days": days,
    }


def _count(it) -> dict:
    out: dict[str, int] = {}
    for x in it:
        out[x] = out.get(x, 0) + 1
    return out


if __name__ == "__main__":
    sys.exit(main())
