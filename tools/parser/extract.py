"""Turn tables and prose into seed candidates (the wiki_seed row shape).

Tables: columns are mapped by header name (or a saved profile); each row
with a usable date becomes one candidate. Prose: each sentence with a
date becomes a candidate, its sentence the summary, the document and
page the source. Western and Hijri dates in one sentence that name the
same moment ("359 AH (970 CE)") are merged into one candidate.
"""
from __future__ import annotations

import datetime as dt
import hashlib
import re
from dataclasses import dataclass, field

import location  # tools/wiki_seed
from jadavil_common import hijri as H

from dates import WESTERN_MONTHS, DateMatch, _hijri_month, find_dates, normalize_digits, parse_date_value
from readers import Table, Unit

ORIGIN = "document_parser"
TITLE_MAX = 110

# ---- column mapping ----------------------------------------------------------

SYNONYMS = {
    "date": ["date", "dated", "when", "gregorian date", "western date", "date ce", "date ad", "english date",
             "event date"],
    "hijri_date": ["hijri date", "hijri", "date ah", "ah date", "islamic date", "misri date", "tarikh", "تاريخ"],
    "year": ["year", "year ce", "year ad", "gregorian year"],
    "month": ["month"],
    "day": ["day", "date of month"],
    "hijri_year": ["hijri year", "year ah", "ah", "sanah"],
    "hijri_month": ["hijri month", "month ah", "islamic month"],
    "hijri_day": ["hijri day", "day ah"],
    "title": ["title", "event", "heading", "headline", "name of event", "occasion"],
    "summary": ["description", "summary", "details", "what happened", "text", "narrative", "account"],
    "place": ["place", "location", "city", "site", "where", "town", "venue"],
    "country": ["country", "nation"],
    "area": ["area", "province", "state", "district", "region"],
    "people": ["people", "persons", "person", "characters", "main characters", "who", "personalities", "names"],
    "source": ["source", "reference", "citation", "book", "sources", "ref"],
    "url": ["url", "link", "source url", "web"],
    "category": ["category", "type", "kind"],
}


def _norm_header(h: str) -> str:
    return re.sub(r"[^\w\u0600-\u06ff]+", " ", (h or "").lower()).strip()


def guess_columns(headers: list[str]) -> dict[str, str]:
    """Field -> header, by exact synonym first, then by containment."""
    norm = {h: _norm_header(h) for h in headers if h}
    out: dict[str, str] = {}
    used: set[str] = set()
    for exact in (True, False):
        for fld, names in SYNONYMS.items():
            if fld in out:
                continue
            for h, n in norm.items():
                if h in used:
                    continue
                if (n in names) if exact else any(re.search(rf"\b{re.escape(s)}\b", n) for s in names if len(s) > 3):
                    out[fld] = h
                    used.add(h)
                    break
    return out


# ---- people and places -------------------------------------------------------

BUILTIN_PLACES = [
    ("Cairo", "Egypt"), ("Fustat", "Egypt"), ("Alexandria", "Egypt"), ("Mecca", "Saudi Arabia"),
    ("Makkah", "Saudi Arabia"), ("Medina", "Saudi Arabia"), ("Madinah", "Saudi Arabia"), ("Jerusalem", None),
    ("Damascus", "Syria"), ("Aleppo", "Syria"), ("Salamiyah", "Syria"), ("Baghdad", "Iraq"), ("Kufa", "Iraq"),
    ("Karbala", "Iraq"), ("Najaf", "Iraq"), ("Basra", "Iraq"), ("Mahdia", "Tunisia"), ("Kairouan", "Tunisia"),
    ("Qayrawan", "Tunisia"), ("Sanaa", "Yemen"), ("Sana'a", "Yemen"), ("Haraz", "Yemen"), ("Zabid", "Yemen"),
    ("Aden", "Yemen"), ("Dhu Jibla", "Yemen"), ("Hutaib", "Yemen"), ("Surat", "India"), ("Ahmedabad", "India"),
    ("Mumbai", "India"), ("Bombay", "India"), ("Ujjain", "India"), ("Burhanpur", "India"), ("Siddhpur", "India"),
    ("Udaipur", "India"), ("Jamnagar", "India"), ("Khambhat", "India"), ("Cambay", "India"), ("Pune", "India"),
    ("Karachi", "Pakistan"), ("Colombo", "Sri Lanka"), ("Istanbul", "Turkey"), ("Constantinople", "Turkey"),
    ("Cordoba", "Spain"), ("Samarra", "Iraq"), ("Taif", "Saudi Arabia"), ("Shiraz", "Iran"), ("Isfahan", "Iran"),
]


@dataclass
class Gazetteer:
    places: list[tuple[str, str | None]] = field(default_factory=lambda: list(BUILTIN_PLACES))
    people: list[str] = field(default_factory=list)

    def __post_init__(self):
        self._compile()

    def _compile(self):
        self._place_res = [(re.compile(rf"(?<![\w-]){re.escape(n)}(?![\w-])"), n, c)
                           for n, c in sorted(self.places, key=lambda p: len(p[0]), reverse=True)]
        self._people_res = [(re.compile(rf"(?<![\w-]){re.escape(n)}(?![\w-])", re.IGNORECASE), n)
                            for n in sorted(self.people, key=len, reverse=True)]

    def add_places(self, rows: list[tuple[str, str | None]]):
        self.places = rows + self.places
        self._compile()

    def add_people(self, names: list[str]):
        self.people = names + self.people
        self._compile()

    def place(self, text: str) -> dict | None:
        for rx, name, country in self._place_res:
            if rx.search(text):
                rec = location.country_record(country) if country else None
                return {"name": name, "area": None, "country": country,
                        "region": location._continent(rec), "lat": None, "lng": None,
                        "precision": "city", "wikidata": None, "confidence": 0.75, "method": "gazetteer"}
        found = location.find_country_in_text(text)
        if found:
            return location.place_from_country(found[0], found[1], "text_country")
        return None

    def known_people(self, text: str) -> list[str]:
        return [n for rx, n in self._people_res if rx.search(text)]


_HONORIFIC = r"(?:Syedna|Sayyidna|Imam|Maulana|Moulana|Mawlana|Dai|Da'i|Sultan|Caliph|King|Queen|Pope|Emperor|Sheikh|Shaikh|Prince|Princess|Saint|St\.|Sir|Lady|Mulla|Mullah|Bhai|Bai|Qadi|Qazi)"
_NAME_WORD = r"(?:[A-Z][a-z'’]+(?:-[A-Z]?[a-z'’]+)*|al-[A-Z][a-z'’]+|ibn|bin|bint|ud-Din|al|ul|ad-Din|ud|bnt)"
_NAME = re.compile(rf"(?:{_HONORIFIC}\s+)?[A-Z][a-z'’]+(?:-[A-Za-z'’]+)*(?:\s+{_NAME_WORD}){{1,5}}")
_NOT_NAMES = {m.capitalize() for m in WESTERN_MONTHS} | {
    "The", "In", "On", "At", "During", "After", "Before", "From", "This", "That", "His", "Her", "Their", "When",
    "AH", "CE", "BC", "BCE", "AD", "Rajab", "Ramadan", "Shawwal", "Safar", "Muharram", "Moharram"}


_NOT_PERSON_ENDINGS = {"Crusade", "War", "Battle", "Caliphate", "Mosque", "Empire", "Dynasty", "Revolution",
                       "Treaty", "Council", "Church", "University", "Kingdom", "Sultanate", "Republic", "Day",
                       "Masjid", "Jamea", "Madrasa", "Fort", "Palace", "Ocean", "Sea", "River", "Mountains"}


def people_in(text: str, gaz: Gazetteer) -> list[dict]:
    out, seen = [], set()
    for n in gaz.known_people(text):
        if n.lower() not in seen:
            out.append({"name": n, "confidence": 0.85, "method": "list"})
            seen.add(n.lower())
    for m in _NAME.finditer(text):
        name = m.group(0).strip()
        words = name.split()
        while words and words[0] in _NOT_NAMES:
            words = words[1:]
        while words and words[-1] in ("ibn", "bin", "bint", "al", "ul", "ud"):
            words = words[:-1]
        if len(words) < 2 or any(w.rstrip(".") in _NOT_NAMES and w not in ("St.",) for w in words[1:2]):
            continue
        if words[-1] in _NOT_PERSON_ENDINGS:
            continue
        name = " ".join(words)
        if gaz.place(name) and gaz.place(name)["name"] == name:
            continue
        if any(name.lower() in s or s in name.lower() for s in seen):
            continue
        out.append({"name": name, "confidence": 0.5, "method": "text"})
        seen.add(name.lower())
        if len(out) >= 6:
            break
    return out


# ---- building rows -------------------------------------------------------------

_PREC_RANK = {"day": 3, "month": 2, "approximate": 1, "year": 1}


def date_fields(dm: DateMatch) -> tuple[dict, str | None]:
    """The candidate `date` dict and a date_error (None when usable)."""
    m, d = dm.month or 1, dm.day or 1
    if dm.calendar == "hijri":
        if d > H.hijri_month_length(dm.year, m):
            return ({"calendar_origin": "hijri", "month": m, "day": min(d, 30), "precision": dm.precision,
                     "recurring": False}, f"not a real Hijri date: {dm.raw}")
        jdn = H.hijri_to_jdn(dm.year, m, d)
    else:
        if not H.is_valid_western(dm.year, m, d):
            return ({"calendar_origin": "western", "month": m, "day": min(d, 31), "precision": dm.precision,
                     "recurring": False, "year": dm.year,
                     "display_year": H.astronomical_to_historical(dm.year)}, f"not a real date: {dm.raw}")
        jdn = H.western_to_jdn(dm.year, m, d)
    w = H.jdn_to_western(jdn)
    h = H.jdn_to_hijri(jdn)
    return ({
        "calendar_origin": dm.calendar, "year": w.year, "display_year": H.astronomical_to_historical(w.year),
        "month": w.month, "day": w.day, "precision": dm.precision, "recurring": False, "jdn": jdn,
        "western": {"y": w.year, "m": w.month, "d": w.day}, "hijri": {"y": h.year, "m": h.month, "d": h.day},
    }, None)


def _approx_jdn(dm: DateMatch) -> int | None:
    f, err = date_fields(dm)
    return f.get("jdn") if err is None else None


def merge_same_moment(matches: list[DateMatch]) -> list[list[DateMatch]]:
    """Group dates within ~a year of each other (the same moment in two calendars)."""
    groups: list[list[DateMatch]] = []
    for dm in matches:
        j = _approx_jdn(dm)
        for g in groups:
            gj = _approx_jdn(g[0])
            if j is not None and gj is not None and abs(j - gj) <= 400 and dm.calendar != g[0].calendar:
                g.append(dm)
                break
        else:
            groups.append([dm])
    return groups


def best_of(group: list[DateMatch]) -> DateMatch:
    # Most precise wins; on a tie the Hijri date (the community's own record).
    return max(group, key=lambda d: (_PREC_RANK[d.precision], d.calendar == "hijri"))


def category_near(text: str, dm: DateMatch, default: str = "event") -> str:
    window = text[max(0, dm.start - 60): dm.end + 60].lower()
    if re.search(r"\b(born|birth|milad|was born)\b", window):
        return "birth"
    if re.search(r"\b(died|death|passed away|martyred|martyrdom|wafat|vafat|urs|demise|killed)\b", window):
        return "death"
    return default


_LEAD_PREP = re.compile(r"(?:\b(?:on|in|at|during|by|of|around|about|from|dated|since)\s+(?:the\s+)?)$", re.IGNORECASE)


def _expand(sentence: str, s: int, e: int) -> tuple[int, int]:
    """Widen a date span over its preposition ("died on 18 Zilhaj") and brackets ("(970 CE)")."""
    m = _LEAD_PREP.search(sentence[:s])
    if m:
        s = m.start()
    if s > 0 and sentence[s - 1] == "(" and sentence[e:e + 1] == ")":
        s, e = s - 1, e + 1
    return s, e


def strip_dates(sentence: str, spans: list[tuple[int, int]]) -> str:
    t = sentence
    for s, e in sorted((_expand(sentence, s, e) for s, e in spans), reverse=True):
        t = t[:s] + " " + t[e:]
    t = re.sub(r"\(\s*\)|\[\s*\]", "", t)
    return re.sub(r"\s+([,.;:])", r"\1", re.sub(r"\s{2,}", " ", t)).strip()


def make_title(sentence: str, spans: list[tuple[int, int]]) -> str:
    t = strip_dates(sentence, spans).strip(" ,;:–—-").rstrip(".")
    t = re.sub(r"^(?:(?:on|in|during|by|from|at|around|about|circa)\b\s*)", "", t, flags=re.IGNORECASE)
    t = t.strip(" ,;:–—-")
    if not t:
        return sentence[:TITLE_MAX]
    t = t[0].upper() + t[1:]
    if len(t) > TITLE_MAX:
        cut = t[:TITLE_MAX].rsplit(" ", 1)[0]
        t = cut.rstrip(",;:") + "…"
    return t


def confidence(dm: DateMatch, place: dict | None, people: list, structured: bool) -> float:
    c = 0.3 + {"day": 0.3, "month": 0.2, "approximate": 0.1, "year": 0.1}[dm.precision]
    if place:
        c += 0.15
    if people:
        c += 0.1
    if structured:
        c += 0.1
    if dm.kind in ("w_y_in", "w_range"):
        c -= 0.1
    return round(max(0.05, min(0.95, c)), 3)


def dedupe_key(date: dict, title: str) -> str:
    anchor = date.get("jdn") if date.get("jdn") is not None else f"r{date['month']:02d}{date['day']:02d}"
    norm = re.sub(r"[^a-z0-9]+", "", title.lower())[:60]
    if not norm:
        norm = hashlib.sha1(title.encode("utf-8")).hexdigest()[:12]
    return f"{anchor}:{norm}"


def build_row(*, ext_id: str, dm: DateMatch, title: str, summary: str, category: str, place: dict | None,
              people: list[dict], sources: list[dict], section: str, relevance: float, structured: bool,
              extra_notes: list[str] = ()) -> dict:
    date, err = date_fields(dm)
    row = {
        "external_id": ext_id,
        "origin": ORIGIN,
        "category": category,
        "section": section,
        "selected": False,
        "lang": "en",
        "title": title[:255],
        "summary": summary[:20000],
        "details": None,
        "date": date,
        "people": people,
        "place": place,
        "needs_location": place is None,
        "sources": sources,
        "pages": None,
        "wikitext_matched": False,
        "relevance_baseline": relevance,
        "confidence": confidence(dm, place, people, structured),
        "notes": list(dm.notes) + list(extra_notes),
    }
    if err:
        row["date_error"] = err
    row["dedupe_key"] = dedupe_key(date, title)
    return row


# ---- prose -------------------------------------------------------------------

_ABBREV = re.compile(r"\b(?:c|ca|St|Dr|Mr|Mrs|Ms|Jr|Sr|vol|no|p|pp|ed|al|cf|viz|i\.e|e\.g|"
                     r"Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)\.|\b[A-Z]\.(?=\s?[A-Z])|"
                     r"\bA\.\s?H\.|\bA\.\s?D\.|\bB\.\s?C\.(?:\s?E\.)?|\bC\.\s?E\.")
_SENT_END = re.compile(r"(?<=[.!?؟])\s+(?=[\"“'(\[]?[A-Z0-9\u0600-\u06ff])")


def sentences(text: str) -> list[str]:
    protected = _ABBREV.sub(lambda m: m.group(0).replace(".", "\u2024"), text)
    return [s.replace("\u2024", ".").strip() for s in _SENT_END.split(protected) if s.strip()]


def from_prose(units: list[Unit], *, file_id: str, doc_title: str, gaz: Gazetteer, section: str,
               relevance: float, default_category: str | None) -> list[dict]:
    rows = []
    for ui, u in enumerate(units):
        sents = sentences(u.text)
        for si, sent in enumerate(sents):
            matches = find_dates(sent)
            if not matches:
                continue
            groups = merge_same_moment(matches)
            norm_sent = normalize_digits(sent)
            # A bare date heading ("15 Rajab 487 AH") takes the next sentence as its text.
            body = sent
            if len(groups) == 1 and len(make_title(norm_sent, [(m.start, m.end) for m in matches])) < 12 \
                    and si + 1 < len(sents):
                body = sent + " " + sents[si + 1]
            for gi, g in enumerate(groups):
                dm = best_of(g)
                others = [m for m in matches if m not in g]
                spans = [(m.start, m.end) for m in g]
                text_for_title = normalize_digits(body)
                title = make_title(text_for_title, spans)
                cat = default_category or category_near(norm_sent, dm)
                plain = strip_dates(text_for_title, [(m.start, m.end) for m in find_dates(text_for_title)])
                place = gaz.place(plain)
                people = people_in(plain, gaz)
                notes = [f"also: {o.raw}" for o in others] if len(groups) > 1 else []
                if len(g) > 1:
                    notes.append("same moment as " + ", ".join(m.raw for m in g if m is not dm))
                rows.append(build_row(
                    ext_id=f"doc:{file_id}:{ui}:{si}:{gi}", dm=dm, title=title, summary=body, category=cat,
                    place=place, people=people,
                    sources=[{"kind": "document", "title": doc_title, "page": u.where, "quote": body[:500]}],
                    section=section, relevance=relevance, structured=False, extra_notes=notes))
    return rows


# ---- tables ------------------------------------------------------------------

def _cell_str(v) -> str | None:
    if v is None:
        return None
    if isinstance(v, float) and v.is_integer():
        v = int(v)
    s = str(v).strip()
    return s or None


def _int_cell(v) -> int | None:
    s = _cell_str(v)
    if s is None:
        return None
    s = normalize_digits(s)
    return int(s) if re.fullmatch(r"-?\d+", s) else None


def _month_cell(v, hijri: bool) -> int | None:
    n = _int_cell(v)
    if n is not None:
        return n if 1 <= n <= 12 else None
    s = _cell_str(v)
    if not s:
        return None
    if hijri:
        return _hijri_month(s)
    return WESTERN_MONTHS.get(s.lower().rstrip("."))


def row_date(cells: dict[str, object], calendar: str) -> DateMatch | None:
    hd = cells.get("hijri_date")
    if hd is not None and _cell_str(hd):
        dm = parse_date_value(hd, calendar_hint="hijri")
        if dm:
            return dm
    for prefix, cal in (("hijri_", "hijri"), ("", calendar)):
        y = _int_cell(cells.get(prefix + "year"))
        if y is not None and y != 0:
            m = _month_cell(cells.get(prefix + "month"), cal == "hijri")
            d = _int_cell(cells.get(prefix + "day")) if m else None
            prec = "day" if d else ("month" if m else "year")
            return DateMatch(0, 0, f"{d or ''} {m or ''} {y}".strip(), cal, y, m, d, prec, "cell_parts")
    v = cells.get("date")
    if isinstance(v, dt.date):
        return DateMatch(0, 0, v.isoformat(), "western", v.year, v.month, v.day, "day", "cell_date")
    if v is not None:
        return parse_date_value(v, calendar_hint=calendar if calendar == "hijri" else None)
    return None


def from_table(table: Table, mapping: dict[str, str], *, file_id: str, sheet_index: int, doc_title: str,
               gaz: Gazetteer, section: str, relevance: float, calendar: str,
               default_category: str | None) -> tuple[list[dict], list[str]]:
    idx = {fld: table.headers.index(h) for fld, h in mapping.items() if h in table.headers}
    rows, skipped = [], []
    for ri, raw in enumerate(table.rows):
        cells = {fld: raw[i] if i < len(raw) else None for fld, i in idx.items()}
        line = table.first_row + ri
        dm = row_date(cells, calendar)
        title = _cell_str(cells.get("title"))
        summary = _cell_str(cells.get("summary"))
        if dm is None:
            if title or summary:
                skipped.append(f"{table.sheet} row {line}: no date")
            continue
        if not title and not summary:
            skipped.append(f"{table.sheet} row {line}: no title or description")
            continue
        text = " ".join(x for x in (title, summary) if x)
        if not title:
            title = make_title(summary, [])
        place_name = _cell_str(cells.get("place"))
        country = _cell_str(cells.get("country"))
        if place_name or country:
            rec = location.country_record(country) if country else None
            place = {"name": place_name or country, "area": _cell_str(cells.get("area")), "country": country,
                     "region": location._continent(rec), "lat": None, "lng": None,
                     "precision": "country" if not place_name else "city", "wikidata": None,
                     "confidence": 0.9, "method": "column"}
        else:
            place = gaz.place(text)
        people_cell = _cell_str(cells.get("people"))
        people = ([{"name": n.strip(), "confidence": 0.9, "method": "column"}
                   for n in re.split(r"[;,\n]|\band\b", people_cell) if n.strip()][:8]
                  if people_cell else people_in(text, gaz))
        cat_cell = (_cell_str(cells.get("category")) or "").lower()
        cat = (default_category or
               ("birth" if "birth" in cat_cell or "born" in cat_cell else
                "death" if "death" in cat_cell or "died" in cat_cell or "wafat" in cat_cell else
                "event" if cat_cell else category_near(text, DateMatch(0, len(text), "", dm.calendar, dm.year,
                                                                       None, None, dm.precision, ""))))
        sources = [{"kind": "document", "title": doc_title, "page": f"{table.sheet}, row {line}", "quote": text[:500]}]
        src = _cell_str(cells.get("source"))
        url = _cell_str(cells.get("url"))
        if src or url:
            s = {"kind": "cited", "title": src or url}
            if url and re.match(r"https?://", url):
                s["url"] = url
            sources.append(s)
        rows.append(build_row(ext_id=f"doc:{file_id}:s{sheet_index}:r{line}", dm=dm, title=title,
                              summary=summary or title, category=cat, place=place, people=people,
                              sources=sources, section=section, relevance=relevance, structured=True))
    return rows, skipped


def file_id(data: bytes) -> str:
    return hashlib.sha1(data).hexdigest()[:10]
