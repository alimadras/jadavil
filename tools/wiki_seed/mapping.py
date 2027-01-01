"""Turn one day's feed (+ optional wikitext) into seed_candidates rows.

One row per item. Field names match the server's seed_candidates table and
the app's events model (docs/plan.md, "Wikipedia on-this-day seed").
"""
from __future__ import annotations

import difflib
import hashlib
import math
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))      # tools/wiki_seed
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))  # tools/

from jadavil_common import hijri  # noqa: E402
import location  # noqa: E402
from people import looks_like_person  # noqa: E402
from wikitext import WikiLine, normalize_title  # noqa: E402

FEED_TO_CATEGORY = {
    "events": "event",
    "births": "birth",
    "deaths": "death",
    "holidays": "observance",
}
WIKITEXT_SECTION = {"event": "events", "birth": "births", "death": "deaths",
                    "observance": "holidays"}

# Kind is only a starting point; fame (Wikipedia language editions, from
# Wikidata) decides most of the score, so an obscure event stays below the
# birth of a giant.
BASE_RELEVANCE = {"event": 0.30, "death": 0.20, "birth": 0.20, "observance": 0.30}
FAME_WEIGHT = 0.50
FAME_FULL = 250  # language editions that count as full fame
SELECTED_BOOST = 0.25
LICENSE = "CC BY-SA 4.0"
TITLE_MAX = 90


def build_day(month: int, day: int, feed: dict,
              wikitext: dict | None = None,
              wiki_lines: list[WikiLine] | None = None) -> tuple[list[dict], dict]:
    """Returns (candidates, stats) for one date page."""
    page_title = (wikitext or {}).get("title") or f"{_MONTHS[month - 1]} {day}"
    page_url = "https://en.wikipedia.org/wiki/" + page_title.replace(" ", "_")
    revid = (wikitext or {}).get("revid")
    date_source = {
        "kind": "wikipedia",
        "title": page_title,
        "url": page_url,
        "revision": revid,
        "license": LICENSE,
        "attribution": f'From the Wikipedia article "{page_title}", licensed under {LICENSE}.',
    }

    by_section: dict[str, list[WikiLine]] = {}
    for ln in wiki_lines or []:
        by_section.setdefault(ln.section, []).append(ln)
    used_lines: set[int] = set()

    rows: list[dict] = []
    for sec, category in FEED_TO_CATEGORY.items():
        items = list(feed.get(sec) or [])
        if category == "observance":
            items += _synthetic_parents(items)
        for item in items:
            line = _match_line(item, by_section.get(WIKITEXT_SECTION[category], []), used_lines)
            row = _row(month, day, category, item, line, date_source)
            if row:
                rows.append(row)

    selected_dupes = 0
    events = [r for r in rows if r["category"] == "event"]
    for item in feed.get("selected") or []:
        twin = _find_twin(item, [e for e in events if not e["selected"]])
        if twin is not None:
            twin["selected"] = True
            twin["relevance_baseline"] = _relevance(twin)
            selected_dupes += 1
            continue
        line = _match_line(item, by_section.get("events", []), used_lines)
        row = _row(month, day, "event", item, line, date_source)
        if row:
            row["selected"] = True
            row["relevance_baseline"] = _relevance(row)
            rows.append(row)

    # The feed occasionally repeats an item verbatim (the same front-page
    # blurb twice). Same external id = same item: keep the first.
    seen: set[str] = set()
    unique: list[dict] = []
    for r in rows:
        if r["external_id"] in seen:
            continue
        seen.add(r["external_id"])
        unique.append(r)
    repeats = len(rows) - len(unique)
    rows = unique

    stats = {
        "date": f"{month:02d}-{day:02d}",
        "repeats_dropped": repeats,
        "feed": {s: len(feed.get(s) or []) for s in ("selected", *FEED_TO_CATEGORY)},
        "wikitext": {s: len(v) for s, v in by_section.items()} if wiki_lines is not None else None,
        "selected_merged": selected_dupes,
        "candidates": len(rows),
        "with_citation": sum(1 for r in rows if any(s["kind"].startswith("citation") for s in r["sources"])),
        "needs_location": sum(1 for r in rows if r["needs_location"]),
        "invalid_dates": sum(1 for r in rows if r.get("date_error")),
    }
    return rows, stats


# --- one row -------------------------------------------------------------------

def _row(month: int, day: int, category: str, item: dict,
         line: WikiLine | None, date_source: dict) -> dict | None:
    text = clean_text(item.get("text"))
    if not text:
        return None
    pages = item.get("pages") or []
    year = item.get("year")
    recurring = category == "observance"

    date: dict = {"calendar_origin": "western", "month": month, "day": day,
                  "precision": "day", "recurring": recurring}
    date_error = None
    if not recurring and year is None:
        date_error = "item has no year"
    elif not recurring:
        date["display_year"] = int(year)
        astro = hijri.historical_to_astronomical(int(year)) if int(year) != 0 else None
        date["year"] = astro
        if astro is None:
            date_error = "year 0 does not exist in historical numbering"
        elif hijri.is_valid_western(astro, month, day):
            jdn = hijri.western_to_jdn(astro, month, day)
            h = hijri.jdn_to_hijri(jdn)
            date["jdn"] = jdn
            date["western"] = {"y": astro, "m": month, "d": day}
            date["hijri"] = {"y": h.year, "m": h.month, "d": h.day}
        else:
            date_error = f"{year}-{month:02d}-{day:02d} is not a valid date"

    title, summary = _title_summary(category, text, pages)
    people = _people(category, pages)
    # A sub-observance happens where the child says ("Family Day (Vanuatu)"),
    # not where its parent does ("Boxing Day ... (Commonwealth of Nations)").
    place_text = text
    if category == "observance":
        place_text = split_observance(text)[1] or text
    place = location.resolve(place_text, [p for p in pages if not _is_subject(category, p, pages)])
    if place is None and category == "observance":
        # "Wren Day (Ireland and the Isle of Man)": the region is the text.
        found = location.find_country_in_text(place_text)
        if found:
            place = location.place_from_country(found[0], found[1], "text_country")

    sources = [dict(date_source)]
    main = _main_page(category, pages, text)
    if main and main.get("url"):
        sources.append({
            "kind": "wikipedia",
            "title": (main.get("normalizedtitle") or main.get("title") or "").replace("_", " "),
            "url": main["url"],
            "revision": main.get("revision"),
            "license": LICENSE,
        })
    if line:
        sources += [c.as_source() for c in line.citations]

    row = {
        "external_id": _external_id(month, day, category, year, text,
                                    group_subject(category, text, pages)),
        "origin": "wikipedia_onthisday",
        "category": category,
        "section": "general",
        "selected": False,
        "lang": "en",
        "title": title,
        "summary": summary,
        "details": (main or {}).get("extract") or None,
        "date": date,
        "people": people,
        "place": place,
        "needs_location": place is None and category != "observance",
        "sources": sources,
        "pages": [
            {"title": p.get("title"), "wikidata": p.get("wikibase_item"),
             "description": p.get("description"), "coordinates": p.get("coordinates")}
            for p in pages
        ],
        "wikitext_matched": line is not None,
    }
    if date_error:
        row["date_error"] = date_error
    row["dedupe_key"] = _dedupe_key(row)
    row["relevance_baseline"] = _relevance(row)
    row["confidence"] = _confidence(row)
    return row


HEADING_IN_TITLE_MAX = 40
_RELATED = re.compile(r",?\s*and (?:its|their) related observances:?\s*$", re.I)
_TRAILING_PARENS = re.compile(r"\s*\([^)]*\)\s*$")


def split_observance(text: str) -> tuple[str, str | None]:
    """Feed observances nest one level: "<parent>\n<child>". Returns
    (parent, child); child is None for a plain observance."""
    parent, _, child = text.partition("\n")
    child = child.strip() or None
    return parent.strip(), child


def _parent_kind(parent: str) -> str:
    """'related': "Boxing Day ..., and its related observances:";
    'header': a list heading such as "Christian feast day:";
    'observance': a real observance with sub-items under it."""
    if _RELATED.search(parent):
        return "related"
    if parent.endswith(":"):
        return "header"
    return "observance"


def _parent_name(parent: str) -> str:
    """Short name of a parent observance: "Boxing Day", "Saint Stephen's Day"."""
    base = _RELATED.sub("", parent)
    return re.split(r"[,(.]", base, maxsplit=1)[0].strip()


# A full stop after one of these (or a lone initial) does not end a sentence:
# "St. Paul's Shipwreck", "Mt. Carmel", "J. R. R. Tolkien".
_ABBREV = {"st", "sts", "ste", "mt", "dr", "fr", "br", "rev", "gen", "no", "vol", "ca", "c"}


def _first_sentence(text: str) -> str:
    for m in re.finditer(r"\. ", text):
        word = re.split(r"[\s(]", text[:m.start()])[-1]
        if word.lower() in _ABBREV or re.fullmatch(r"[A-Z]", word):
            continue
        return text[:m.start()]
    return text


def _observance_title(line: str) -> str:
    first = _first_sentence(_RELATED.sub("", line))
    return _TRAILING_PARENS.sub("", first).rstrip(":").strip()


def group_subject(category: str, text: str, pages: list[dict]) -> str | None:
    """For a birth/death item that names a group ("crew of Apollo 1"), the
    person it is about. The feed sends one item per member with the same
    text, each with that member's page first."""
    if category not in ("birth", "death") or not pages:
        return None
    name = text.split(",", 1)[0].strip()
    subject = (pages[0].get("normalizedtitle") or pages[0].get("title") or "").replace("_", " ")
    subject = _TRAILING_PARENS.sub("", subject).strip()
    if not subject or subject.lower() in text.lower() or not looks_like_person(pages[0].get("description")):
        return None
    if any(w in name.lower().split() for w in subject.lower().split()):
        return None  # "Abraham Lincoln" vs "Lincoln": a renamed person, not a group
    return subject


def _title_summary(category: str, text: str, pages: list[dict] | None = None) -> tuple[str, str]:
    if category in ("birth", "death"):
        verb = "Birth" if category == "birth" else "Death"
        member = group_subject(category, text, pages or [])
        if member:
            return _clip(f"{verb} of {member}"), f"{member}, {text}"
        name = text.split(",", 1)[0].strip()
        return _clip(f"{verb} of {name}"), text
    if category == "observance":
        parent, child = split_observance(text)
        if child is None:
            return _clip(_observance_title(parent)), text
        child_title = _observance_title(child)
        if re.fullmatch(r"(%s) \d{1,2}" % "|".join(_MONTHS), child_title):
            # "December 26 (Eastern Orthodox liturgics)": the date alone says nothing.
            child_title = child.rstrip(".")
        if _parent_kind(parent) == "header":
            heading = parent.rstrip(":").strip()
            # Short headings name the kind ("Christian feast day: X"); long
            # ones are explanations and would push the child out of the title.
            title = f"{heading}: {child_title}" if len(heading) <= HEADING_IN_TITLE_MAX else child_title
            return _clip(title), f"{heading}: {child}"
        return _clip(child_title), f"{child.rstrip('.')}. Related to {_parent_name(parent)}."
    return _clip(text), text


def _synthetic_parents(items: list[dict]) -> list[dict]:
    """The feed sends only the children of a nested observance ("Day of Good
    Will" under "Boxing Day"), so the parent would be lost. Build one item
    per real parent (not list headings), with the child pages that the
    parent names."""
    standalone = {clean_text(i.get("text")) for i in items}
    out: dict[str, dict] = {}
    for item in items:
        parent, child = split_observance(clean_text(item.get("text")))
        if child is None or parent in standalone or _parent_kind(parent) == "header":
            continue
        entry = out.setdefault(parent, {"text": parent, "pages": [], "_titles": set()})
        for pg in item.get("pages") or []:
            title = (pg.get("normalizedtitle") or pg.get("title") or "").replace("_", " ")
            if title and title in parent and title not in entry["_titles"]:
                entry["_titles"].add(title)
                entry["pages"].append(pg)
    for e in out.values():
        del e["_titles"]
    return list(out.values())


def _clip(s: str) -> str:
    s = s.strip().rstrip(".")
    if len(s) <= TITLE_MAX:
        return s
    cut = s[:TITLE_MAX].rsplit(" ", 1)[0].rstrip(",;:")
    return cut + "…"


def _is_subject(category: str, page: dict, pages: list[dict]) -> bool:
    return category in ("birth", "death") and bool(pages) and page is pages[0]


def _people(category: str, pages: list[dict]) -> list[dict]:
    out = []
    for i, p in enumerate(pages):
        subject = category in ("birth", "death") and i == 0
        if not subject and not looks_like_person(p.get("description")):
            continue
        out.append({
            "name": (p.get("normalizedtitle") or p.get("title") or "").replace("_", " "),
            "wikidata": p.get("wikibase_item"),
            "description": p.get("description"),
            "wiki_url": p.get("url"),
            "role": "subject" if subject else None,
            "confidence": 0.95 if subject else 0.6,
            "method": "subject" if subject else "description",
        })
    return out


def _main_page(category: str, pages: list[dict], text: str) -> dict | None:
    """The page that best stands for the item itself."""
    if not pages:
        return None
    if category in ("birth", "death"):
        return pages[0]
    # Prefer a page that is about an event (coordinates, not a person/country).
    for p in pages:
        if p.get("coordinates") and not looks_like_person(p.get("description")) \
                and location.precision_from_description(p.get("description")) == "exact":
            return p
    for p in pages:
        if not looks_like_person(p.get("description")) and not location.country_record(
                (p.get("normalizedtitle") or "").strip()):
            return p
    return pages[0]


# --- matching + scoring ----------------------------------------------------

def _match_line(item: dict, lines: list[WikiLine], used: set[int]) -> WikiLine | None:
    text = clean_text(item.get("text"))
    year = item.get("year")
    best, best_score = None, 0.0
    for ln in lines:
        if id(ln) in used or (year is not None and ln.year != year):
            continue
        score = difflib.SequenceMatcher(None, ln.text.lower(), text.lower()).ratio()
        if score > best_score:
            best, best_score = ln, score
    if best is not None and best_score >= 0.6:
        used.add(id(best))
        return best
    return None


def _find_twin(item: dict, events: list[dict]) -> dict | None:
    """The regular event a front-page "selected" blurb restates, if any.

    Blurbs are reworded, so text similarity alone misses most twins. Same
    year + at least half the linked pages in common is the real signal. A
    blurb with a single page must share one that has coordinates (the event
    itself), so "World War II" alone never merges two different battles.
    """
    year = item.get("year")
    pages = item.get("pages") or []
    titles = {normalize_title(p.get("title") or "") for p in pages}
    located = {normalize_title(p.get("title") or "") for p in pages if p.get("coordinates")}
    text = clean_text(item.get("text")).lower()
    best, best_score = None, 0.0
    for r in events:
        if r["date"].get("display_year") != year:
            continue
        other = {normalize_title(p.get("title") or "") for p in r["pages"]}
        shared = titles & other
        overlap = len(shared) / max(1, min(len(titles), len(other)))
        ratio = difflib.SequenceMatcher(None, text, r["summary"].lower()).ratio()
        strong = overlap >= 0.5 and (min(len(titles), len(other)) >= 2 or shared & located)
        if ratio >= 0.7 or strong:
            score = overlap + ratio
            if score > best_score:
                best, best_score = r, score
    return best


def _relevance(row: dict, sitelinks: int | None = None) -> float:
    score = BASE_RELEVANCE[row["category"]]
    if row.get("selected"):
        score += SELECTED_BOOST
    if sitelinks is not None:
        score += FAME_WEIGHT * min(1.0, math.log1p(sitelinks) / math.log1p(FAME_FULL))
    else:
        score += 0.02 * min(5, len(row.get("pages") or []))
    return round(min(1.0, score), 3)


def _confidence(row: dict) -> float:
    date_c = 0.95 if not row.get("date_error") else 0.1
    place_c = (row.get("place") or {}).get("confidence", 0.0 if row["needs_location"] else 0.5)
    cited = any(s["kind"].startswith("citation") for s in row["sources"])
    return round(0.5 * date_c + 0.3 * place_c + 0.2 * (1.0 if cited else 0.5), 3)


def rescore(row: dict, sitelinks: int | None = None) -> None:
    """Recompute derived scores after enrichment changed people/place."""
    row["needs_location"] = row.get("place") is None and row["category"] != "observance"
    row["relevance_baseline"] = _relevance(row, sitelinks)
    row["confidence"] = _confidence(row)


def _external_id(month: int, day: int, category: str, year, text: str,
                 member: str | None = None) -> str:
    # The member is only added for group items, so every other id is
    # unchanged from earlier scrapes.
    key = f"{year}|{text}" if member is None else f"{year}|{text}|{member}"
    h = hashlib.sha1(key.encode("utf-8")).hexdigest()[:12]
    return f"wiki:{month:02d}-{day:02d}:{category}:{h}"


def _dedupe_key(row: dict) -> str:
    d = row["date"]
    anchor = d.get("jdn") if d.get("jdn") is not None else f"r{d['month']:02d}{d['day']:02d}"
    norm = re.sub(r"[^a-z0-9]+", "", row["title"].lower())[:60]
    return f"{anchor}:{norm}"


_MONTHS = ["January", "February", "March", "April", "May", "June", "July",
           "August", "September", "October", "November", "December"]


_ODD_SPACE = re.compile(r"[\u00a0\u2007\u202f\u2009\u200a\u3000]")


def clean_text(s: str | None) -> str:
    """Feed text uses no-break/thin spaces ("World War\u00a0II"); store plain
    spaces so search, matching and the app's text all behave. Newlines (used
    between sub-observances) are kept."""
    s = _ODD_SPACE.sub(" ", s or "")
    return "\n".join(re.sub(r"[ \t]+", " ", ln).strip() for ln in s.splitlines()).strip()
