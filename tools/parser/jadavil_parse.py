"""Parse spreadsheets and documents into Jadavil seed candidates.

  python3 -I tools/parser/jadavil_parse.py FILE [FILE ...] --out candidates.jsonl --review review.csv

Each dated row (spreadsheets) or dated sentence (documents) becomes a
candidate in the same shape as the Wikipedia seed. Nothing is published:
upload with --upload (env JADAVIL_API_URL / JADAVIL_API_KEY /
JADAVIL_ADMIN_TOKEN, as for tools/wiki_seed) and an editor checks each one
in the admin seed queue (horizons/admin/jadavil_candidates.php) before it
is published. See tools/parser/README.md.
"""
from __future__ import annotations

import argparse
import collections
import csv
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "wiki_seed")]

import extract  # noqa: E402
from readers import ReadError, read_any  # noqa: E402


def _read_list(path: Path) -> list[str]:
    return [ln.strip() for ln in path.read_text(encoding="utf-8-sig").splitlines() if ln.strip() and not ln.startswith("#")]


def _read_places(path: Path) -> list[tuple[str, str | None]]:
    out = []
    for ln in _read_list(path):
        name, _, country = ln.partition(",")
        out.append((name.strip(), country.strip() or None))
    return out


def parse_files(paths: list[Path], args, log=print) -> tuple[list[dict], dict]:
    gaz = extract.Gazetteer()
    if args.places:
        gaz.add_places(_read_places(Path(args.places)))
    if args.people:
        gaz.add_people(_read_list(Path(args.people)))
    profile = json.loads(Path(args.profile).read_text(encoding="utf-8")) if args.profile else {}
    saved_profile = {}
    rows: list[dict] = []
    report = collections.Counter()
    skipped: list[str] = []
    for path in paths:
        try:
            kind, items = read_any(path)
        except ReadError as e:
            log(f"skip: {e}")
            report["files_failed"] += 1
            continue
        report["files"] += 1
        fid = extract.file_id(path.read_bytes())
        title = args.title or path.stem.replace("_", " ")
        if kind == "table":
            for si, table in enumerate(items):
                mapping = profile.get("columns") or extract.guess_columns(table.headers)
                saved_profile = {"columns": mapping, "calendar": args.calendar}
                if not any(k in mapping for k in ("date", "hijri_date", "year", "hijri_year")):
                    log(f"{path.name} [{table.sheet}]: no date column among {table.headers}; "
                        f"write a --profile to map them")
                    continue
                if not any(k in mapping for k in ("title", "summary")):
                    log(f"{path.name} [{table.sheet}]: no title or description column among {table.headers}")
                    continue
                log(f"{path.name} [{table.sheet}]: columns " + ", ".join(f"{k}={v!r}" for k, v in mapping.items()))
                got, skip = extract.from_table(table, mapping, file_id=fid, sheet_index=si, doc_title=title,
                                               gaz=gaz, section=args.section, relevance=args.relevance,
                                               calendar=profile.get("calendar") or args.calendar,
                                               default_category=args.category)
                report["table_rows"] += len(table.rows)
                rows += got
                skipped += [f"{path.name} {s}" for s in skip]
        else:
            report["paragraphs"] += len(items)
            rows += extract.from_prose(items, file_id=fid, doc_title=title, gaz=gaz, section=args.section,
                                       relevance=args.relevance, default_category=args.category)
    # Duplicates within the run: keep the most confident.
    best: dict[str, dict] = {}
    for r in rows:
        k = r["dedupe_key"]
        if k not in best or r["confidence"] > best[k]["confidence"]:
            best[k] = r
    report["duplicates_dropped"] = len(rows) - len(best)
    rows = [r for r in rows if best.get(r["dedupe_key"]) is r]
    kept = [r for r in rows if r["confidence"] >= args.min_confidence]
    report["below_min_confidence"] = len(rows) - len(kept)
    report["candidates"] = len(kept)
    for r in kept:
        report[f"precision_{r['date']['precision']}"] += 1
        report[f"calendar_{r['date']['calendar_origin']}"] += 1
        report["needs_location"] += r["needs_location"]
        report["date_error"] += "date_error" in r
    report["skipped_rows"] = len(skipped)
    if args.save_profile:
        Path(args.save_profile).write_text(json.dumps(saved_profile, indent=2, ensure_ascii=False) + "\n",
                                           encoding="utf-8")
    for s in skipped[:20]:
        log(f"  {s}")
    return kept, dict(report)


def write_review(rows: list[dict], path: Path) -> None:
    from jadavil_common import hijri as H
    from dates import WESTERN_MONTHS  # noqa: F401
    months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    with path.open("w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["external_id", "confidence", "category", "western", "hijri", "precision", "calendar",
                    "title", "place", "people", "where", "excerpt", "notes"])
        for r in rows:
            d = r["date"]
            west = hij = ""
            if d.get("jdn") is not None:
                wy = H.astronomical_to_historical(d["year"])
                west = f"{d['day']} {months[d['month'] - 1]} {abs(wy)}{' BCE' if wy < 0 else ''}"
                h = d["hijri"]
                hij = f"{h['d']}/{h['m']}/{h['y']} AH" if h["y"] > 0 else f"{h['d']}/{h['m']}/{1 - h['y']} BH"
            else:
                west = r.get("date_error", "")
            src = r["sources"][0]
            w.writerow([r["external_id"], r["confidence"], r["category"], west, hij, d["precision"],
                        d["calendar_origin"], r["title"], (r["place"] or {}).get("name", ""),
                        "; ".join(p["name"] for p in r["people"]), src.get("page", ""), src.get("quote", ""),
                        "; ".join(r.get("notes") or [])])


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("files", nargs="+", type=Path)
    ap.add_argument("--out", type=Path, default=Path("candidates.jsonl"), help="candidates, one JSON per line")
    ap.add_argument("--review", type=Path, help="a CSV to check the parse by eye")
    ap.add_argument("--title", help="source title (default: the file name)")
    ap.add_argument("--calendar", choices=["western", "hijri"], default="western",
                    help="calendar of bare years / date cells without a marker (default western)")
    ap.add_argument("--category", choices=["event", "birth", "death"], help="force a category for every row")
    ap.add_argument("--section", choices=["general", "fatimid"], default="general")
    ap.add_argument("--relevance", type=float, default=0.3, help="baseline relevance 0..1 (default 0.3)")
    ap.add_argument("--min-confidence", type=float, default=0.0)
    ap.add_argument("--places", help="extra gazetteer: one 'Place, Country' per line")
    ap.add_argument("--people", help="known people: one name per line")
    ap.add_argument("--profile", help="column mapping JSON for spreadsheets (see --save-profile)")
    ap.add_argument("--save-profile", help="write the guessed column mapping, to edit and reuse")
    ap.add_argument("--upload", action="store_true", help="send to the server's seed queue")
    args = ap.parse_args(argv)
    if not 0 <= args.relevance <= 1:
        ap.error("--relevance must be between 0 and 1")

    rows, report = parse_files(args.files, args)
    with args.out.open("w", encoding="utf-8") as f:
        for r in rows:
            out = {k: v for k, v in r.items() if k != "notes"}
            f.write(json.dumps(out, ensure_ascii=False) + "\n")
    if args.review:
        write_review(rows, args.review)
    print(json.dumps(report, indent=2, sort_keys=True))
    print(f"wrote {len(rows)} candidates to {args.out}" + (f", review sheet {args.review}" if args.review else ""))
    if args.upload and rows:
        from upload import upload  # tools/wiki_seed
        totals = upload([{k: v for k, v in r.items() if k != "notes"} for r in rows], origin=extract.ORIGIN)
        print("upload:", json.dumps(totals))
    return 0 if report.get("files", 0) else 1


if __name__ == "__main__":
    sys.exit(main())
