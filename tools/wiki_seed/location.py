"""Location resolution for seed candidates (without Wikidata).

Order of preference, each with its own confidence:
  1. A linked, non-person page that carries coordinates in the feed. Its
     precision (exact / city / region / country) is guessed from its short
     description; the most precise one wins, ties go to the earliest mention.
  2. A country named in the text (gazetteer + aliases + demonyms) -> country
     precision at the country's centroid.
  3. Nothing -> needs_location (unless the item is an observance).

wikidata.py can later upgrade these (birth/death places, P276, P17).
"""
from __future__ import annotations

import json
import re
from functools import lru_cache
from pathlib import Path

from people import looks_like_person
from wikitext import normalize_title

DATA = Path(__file__).resolve().parent / "data" / "countries.json"

PRECISION_RANK = {"exact": 0, "city": 1, "region": 2, "country": 3}
PRECISION_CONFIDENCE = {"exact": 0.85, "city": 0.8, "region": 0.65, "country": 0.55}
TEXT_MATCH_CONFIDENCE = 0.4
DEMONYM_CONFIDENCE = 0.3

# Countries missing from the "sovereign state" query (their Wikidata item is
# the constituent country, not the state) plus constituent countries of the UK.
EXTRA_COUNTRIES = [
    {"qid": "Q35", "name": "Denmark", "iso": "DK", "lat": 56.0, "lng": 10.0, "continents": ["Europe"]},
    {"qid": "Q21", "name": "England", "iso": "GB", "lat": 52.5, "lng": -1.5, "continents": ["Europe"], "parent": "United Kingdom"},
    {"qid": "Q22", "name": "Scotland", "iso": "GB", "lat": 56.8, "lng": -4.2, "continents": ["Europe"], "parent": "United Kingdom"},
    {"qid": "Q25", "name": "Wales", "iso": "GB", "lat": 52.3, "lng": -3.7, "continents": ["Europe"], "parent": "United Kingdom"},
    {"qid": "Q26", "name": "Northern Ireland", "iso": "GB", "lat": 54.6, "lng": -6.7, "continents": ["Europe"], "parent": "United Kingdom"},
]

ALIASES = {
    "China": "People's Republic of China",
    "Ireland": "Republic of Ireland",
    "Netherlands": "Kingdom of the Netherlands",
    "Holland": "Kingdom of the Netherlands",
    "Bahamas": "The Bahamas",
    "Gambia": "The Gambia",
    "Czechia": "Czech Republic",
    "East Timor": "Timor-Leste",
    "Burma": "Myanmar",
    "Persia": "Iran",
    "Britain": "United Kingdom",
    "Great Britain": "United Kingdom",
    "U.K.": "United Kingdom",
    "UK": "United Kingdom",
    "U.S.": "United States",
    "US": "United States",
    "USA": "United States",
    "United States of America": "United States",
    "Côte d'Ivoire": "Ivory Coast",
    "Swaziland": "Eswatini",
    "Macedonia": "North Macedonia",
    "Vatican": "Vatican City",
}

DEMONYMS = {
    "American": "United States", "British": "United Kingdom", "English": "England",
    "Scottish": "Scotland", "Welsh": "Wales", "Irish": "Republic of Ireland",
    "French": "France", "German": "Germany", "Italian": "Italy", "Spanish": "Spain",
    "Portuguese": "Portugal", "Dutch": "Kingdom of the Netherlands", "Belgian": "Belgium",
    "Swiss": "Switzerland", "Austrian": "Austria", "Polish": "Poland", "Russian": "Russia",
    "Ukrainian": "Ukraine", "Swedish": "Sweden", "Norwegian": "Norway", "Danish": "Denmark",
    "Finnish": "Finland", "Greek": "Greece", "Turkish": "Turkey", "Egyptian": "Egypt",
    "Iranian": "Iran", "Iraqi": "Iraq", "Syrian": "Syria", "Saudi": "Saudi Arabia",
    "Yemeni": "Yemen", "Indian": "India", "Pakistani": "Pakistan", "Bangladeshi": "Bangladesh",
    "Chinese": "People's Republic of China", "Japanese": "Japan", "Korean": "South Korea",
    "Vietnamese": "Vietnam", "Indonesian": "Indonesia", "Filipino": "Philippines",
    "Thai": "Thailand", "Australian": "Australia", "Canadian": "Canada", "Mexican": "Mexico",
    "Brazilian": "Brazil", "Argentine": "Argentina", "Chilean": "Chile", "Cuban": "Cuba",
    "Nigerian": "Nigeria", "Kenyan": "Kenya", "Ethiopian": "Ethiopia", "Moroccan": "Morocco",
    "Algerian": "Algeria", "Tunisian": "Tunisia", "Libyan": "Libya", "Sudanese": "Sudan",
    "Afghan": "Afghanistan", "Israeli": "Israel", "Palestinian": "Palestine",
    "Lebanese": "Lebanon", "Jordanian": "Jordan", "Hungarian": "Hungary", "Czech": "Czech Republic",
    "Romanian": "Romania", "Bulgarian": "Bulgaria", "Serbian": "Serbia", "Croatian": "Croatia",
    "South African": "South Africa", "New Zealand": "New Zealand", "Sri Lankan": "Sri Lanka",
    "Nepalese": "Nepal", "Omani": "Oman", "Kuwaiti": "Kuwait", "Emirati": "United Arab Emirates",
    "Qatari": "Qatar", "Bahraini": "Bahrain", "Tanzanian": "Tanzania", "Ugandan": "Uganda",
    "Somali": "Somalia", "Ghanaian": "Ghana", "Senegalese": "Senegal", "Malaysian": "Malaysia",
    "Singaporean": "Singapore", "Peruvian": "Peru", "Colombian": "Colombia",
    "Venezuelan": "Venezuela", "Icelandic": "Iceland", "Estonian": "Estonia",
    "Latvian": "Latvia", "Lithuanian": "Lithuania", "Georgian": "Georgia", "Armenian": "Armenia",
}

_COUNTRY_DESC = re.compile(
    r"\b(country|sovereign state|nation|kingdom|empire|republic|caliphate|sultanate|"
    r"dynasty|state in|federation|principality|duchy)\b", re.I)
_CITY_DESC = re.compile(
    r"\b(city|town|village|capital|municipality|commune|borough|county seat|"
    r"metropolis|settlement|neighbourhood|neighborhood|suburb|port)\b", re.I)
_REGION_DESC = re.compile(
    r"\b(region|province|state of|u\.s\. state|island|peninsula|county|district|"
    r"governorate|territory|archipelago|desert|valley|river|sea|ocean|mountain range)\b",
    re.I)


@lru_cache(maxsize=1)
def countries() -> dict[str, dict]:
    """name -> country record (includes extras; aliases resolved separately)."""
    with open(DATA, encoding="utf-8") as f:
        rows = json.load(f)
    by_name = {r["name"]: r for r in rows}
    for r in EXTRA_COUNTRIES:
        by_name.setdefault(r["name"], r)
    return by_name


@lru_cache(maxsize=1)
def _name_patterns() -> list[tuple[re.Pattern, str]]:
    names = dict.fromkeys(countries())
    for alias, target in ALIASES.items():
        names.setdefault(alias, None)
    # Longest first so "South Korea" beats "Korea", "Republic of Ireland" beats "Ireland".
    pats = []
    for n in sorted(names, key=len, reverse=True):
        target = ALIASES.get(n, n)
        pats.append((re.compile(rf"(?<![\w-]){re.escape(n)}(?![\w-])"), target))  # case-sensitive: "turkey", "china", "chad"
    return pats


def precision_from_description(desc: str | None) -> str:
    d = desc or ""
    if _CITY_DESC.search(d):
        return "city"
    if _COUNTRY_DESC.search(d) and not _REGION_DESC.search(d):
        return "country"
    if _REGION_DESC.search(d):
        return "region"
    return "exact"


def country_record(name: str | None) -> dict | None:
    if not name:
        return None
    return countries().get(ALIASES.get(name, name))


def _continent(rec: dict | None) -> str | None:
    if not rec:
        return None
    conts = [c for c in rec.get("continents") or [] if c != "Eurasia"]
    return conts[0] if conts else None


def find_country_in_text(text: str) -> tuple[dict, float] | None:
    best = None
    for pat, target in _name_patterns():
        m = pat.search(text)
        if m and (best is None or m.start() < best[0]):
            best = (m.start(), target)
    if best:
        rec = country_record(best[1])
        if rec:
            return rec, TEXT_MATCH_CONFIDENCE
    for dem, target in sorted(DEMONYMS.items(), key=lambda kv: len(kv[0]), reverse=True):
        if re.search(rf"(?<![\w-]){re.escape(dem)}(?![\w-])", text):
            rec = country_record(target)
            if rec:
                return rec, DEMONYM_CONFIDENCE
    return None


def place_from_country(rec: dict, confidence: float, method: str) -> dict:
    parent = rec.get("parent")
    return {
        "name": rec["name"],
        "area": None,
        "country": parent or rec["name"],
        "region": _continent(rec),
        "lat": rec.get("lat"),
        "lng": rec.get("lng"),
        "precision": "country" if not parent else "region",
        "wikidata": rec.get("qid"),
        "confidence": confidence,
        "method": method,
    }


def _earth_point(coords: dict) -> tuple[float, float] | None:
    """(lon, lat) of a feed page's coordinates, folded into range; None when
    missing, impossible or on another globe (the feed marks those with a
    "globe" other than earth)."""
    globe = (coords.get("globe") or "earth").lower()
    if globe != "earth":
        return None
    lat, lon = coords.get("lat"), coords.get("lon")
    if not isinstance(lat, (int, float)) or not isinstance(lon, (int, float)):
        return None
    if not -90 <= lat <= 90:
        return None
    if not -180 <= lon <= 180:
        lon = (lon + 180) % 360 - 180
    return float(lon), float(lat)


def resolve_from_pages(text: str, pages: list[dict]) -> dict | None:
    """Best coordinate-bearing, non-person page mentioned for this item."""
    low = text.lower()
    best = None
    for idx, p in enumerate(pages):
        coords = p.get("coordinates")
        if not coords or looks_like_person(p.get("description")):
            continue
        if _earth_point(coords) is None:
            continue
        title = p.get("normalizedtitle") or (p.get("title") or "").replace("_", " ")
        precision = precision_from_description(p.get("description"))
        if country_record(title):
            precision = "country"
        pos = low.find(normalize_title(title).split(" (")[0])
        key = (PRECISION_RANK[precision], pos if pos >= 0 else 10_000 + idx)
        if best is None or key < best[0]:
            best = (key, p, title, precision)
    if not best:
        return None
    _, p, title, precision = best
    crec = country_record(title) if precision == "country" else None
    if crec is None:
        # "City in Minnesota, United States" beats guessing from the item text.
        found = find_country_in_text(p.get("description") or "") or find_country_in_text(text)
        crec = found[0] if found else None
    country_name = (crec.get("parent") or crec["name"]) if crec else None
    return {
        "name": title,
        "area": title if precision in ("city", "region") else None,
        "country": country_name,
        "region": _continent(crec),
        "lat": _earth_point(p["coordinates"])[1],
        "lng": _earth_point(p["coordinates"])[0],
        "precision": precision,
        "wikidata": p.get("wikibase_item"),
        "confidence": PRECISION_CONFIDENCE[precision],
        "method": "feed_coordinates",
    }


def resolve(text: str, pages: list[dict]) -> dict | None:
    place = resolve_from_pages(text, pages)
    if place:
        return place
    found = find_country_in_text(text)
    if found:
        rec, conf = found
        return place_from_country(rec, conf, "text_country")
    return None
