"""Optional Wikidata enrichment (--wikidata).

For every linked page's Q-id, one SPARQL batch fetches:
  P31 instance-of   -> is it a human (Q5)? what kind of place?
  P625 coordinates, P17 country, P276 location, P30 continent
  P19 / P20         birth / death place (for births and deaths)
  sitelinks         number of language editions = fame, used for relevance (see fame)
Referenced places (P17/P276/P19/P20/P30) get a second pass so they carry
their own coordinates and labels. Results are cached per Q-id in SQLite, so
the full year only queries each entity once.
"""
from __future__ import annotations

import json
import sqlite3
import urllib.parse
from pathlib import Path

from fetch import Fetcher
import location
import mapping

SPARQL_URL = "https://query.wikidata.org/sparql"
BATCH = 150

HUMAN = "Q5"
COUNTRY_TYPES = {"Q6256", "Q3624078", "Q3024240", "Q7275", "Q1763527", "Q417175",
                 "Q28171280", "Q1250464", "Q12759805", "Q133442"}
CITY_TYPES = {"Q515", "Q1549591", "Q5119", "Q486972", "Q1637706", "Q15284", "Q3957",
              "Q532", "Q484170", "Q262166", "Q1093829", "Q200250", "Q7930989",
              "Q2264924", "Q174844", "Q15661340"}
REGION_TYPES = {"Q82794", "Q35657", "Q10864048", "Q107390", "Q34876", "Q23442",
                "Q5107", "Q1620908", "Q28575", "Q15642541", "Q4022", "Q165"}

_QUERY = """
SELECT ?item (SAMPLE(?c) AS ?coord) (GROUP_CONCAT(DISTINCT STRAFTER(STR(?t), "entity/"); separator=" ") AS ?types)
       (SAMPLE(?cty) AS ?country) (SAMPLE(?l) AS ?loc) (SAMPLE(?bp) AS ?birth) (SAMPLE(?dp) AS ?death)
       (SAMPLE(?cont) AS ?continent) (SAMPLE(?sl) AS ?links) (SAMPLE(?lab) AS ?label)
WHERE {
  VALUES ?item { %s }
  OPTIONAL { ?item wdt:P625 ?c }
  OPTIONAL { ?item wdt:P31 ?t }
  OPTIONAL { ?item wdt:P17 ?cty }
  OPTIONAL { ?item wdt:P276 ?l }
  OPTIONAL { ?item wdt:P19 ?bp }
  OPTIONAL { ?item wdt:P20 ?dp }
  OPTIONAL { ?item wdt:P30 ?cont }
  OPTIONAL { ?item wikibase:sitelinks ?sl }
  OPTIONAL { ?item rdfs:label ?lab FILTER(LANG(?lab) = "en") }
}
GROUP BY ?item
"""


# Parsed entities are cached, so a change to how they are parsed needs a new
# table: v2 drops coordinates on other globes (the old `entity` rows kept a
# Mars landing site's 0..360 longitude as if it were on Earth).
ENTITY_TABLE = "entity_v2"


class WikidataCache:
    def __init__(self, path: Path, fetcher: Fetcher) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        self.db = sqlite3.connect(str(path))
        self.db.execute(f"CREATE TABLE IF NOT EXISTS {ENTITY_TABLE} (qid TEXT PRIMARY KEY, json TEXT NOT NULL)")
        self.fetcher = fetcher

    def get_many(self, qids: set[str]) -> dict[str, dict]:
        qids = {q for q in qids if q and q.startswith("Q")}
        found: dict[str, dict] = {}
        missing = []
        for q in qids:
            row = self.db.execute(f"SELECT json FROM {ENTITY_TABLE} WHERE qid = ?", (q,)).fetchone()
            if row:
                found[q] = json.loads(row[0])
            else:
                missing.append(q)
        total = len(missing)
        for i in range(0, total, BATCH):
            chunk = missing[i:i + BATCH]
            res = self._query_split(chunk)
            for q in chunk:  # cache misses too, so they are not re-queried
                ent = res.get(q, {"qid": q})
                found[q] = ent
                self.db.execute(f"INSERT OR REPLACE INTO {ENTITY_TABLE} VALUES (?, ?)",
                                (q, json.dumps(ent, ensure_ascii=False)))
            self.db.commit()
            done = min(i + BATCH, total)
            if done % (BATCH * 20) == 0 or done == total:
                print(f"  wikidata: {done}/{total} entities", flush=True)
        return found

    def _query_split(self, qids: list[str]) -> dict[str, dict]:
        """Query; on a server timeout, halve the batch and retry each half.
        A single entity that still fails is skipped (cached as unknown)."""
        try:
            return self._query(qids)
        except Exception as e:  # noqa: BLE001 - timeouts surface as 500/502/RuntimeError
            if len(qids) == 1:
                print(f"  wikidata: giving up on {qids[0]}: {e}", flush=True)
                return {}
            mid = len(qids) // 2
            out = self._query_split(qids[:mid])
            out.update(self._query_split(qids[mid:]))
            return out

    def _query(self, qids: list[str]) -> dict[str, dict]:
        q = _QUERY % " ".join(f"wd:{x}" for x in qids)
        body = urllib.parse.urlencode({"query": q}).encode()
        data = self.fetcher.get_json(
            SPARQL_URL, data=body,
            headers={"Accept": "application/sparql-results+json",
                     "Content-Type": "application/x-www-form-urlencoded"})
        out = {}
        for b in data["results"]["bindings"]:
            qid = _qid(b["item"]["value"])
            lat = lng = None
            pt = _point(b["coord"]["value"]) if "coord" in b else None
            if pt:
                lng, lat = pt
            out[qid] = {
                "qid": qid,
                "types": (b.get("types", {}).get("value") or "").split(),
                "lat": lat, "lng": lng,
                "country": _qid(b["country"]["value"]) if "country" in b else None,
                "loc": _qid(b["loc"]["value"]) if "loc" in b else None,
                "birth": _qid(b["birth"]["value"]) if "birth" in b else None,
                "death": _qid(b["death"]["value"]) if "death" in b else None,
                "continent": _qid(b["continent"]["value"]) if "continent" in b else None,
                "links": int(b["links"]["value"]) if "links" in b else 0,
                "label": b.get("label", {}).get("value"),
            }
        return out


def enrich(rows: list[dict], cache: WikidataCache) -> dict:
    """Mutates rows in place. Returns counters for the report."""
    qids = {p["wikidata"] for r in rows for p in r["pages"] if p.get("wikidata")}
    ents = cache.get_many(qids)
    refs = set()
    for e in ents.values():
        refs.update(x for x in (e.get("country"), e.get("loc"), e.get("birth"),
                                e.get("death"), e.get("continent")) if x)
    ents.update(cache.get_many(refs - set(ents)))
    # Countries of referenced places, then continents of everything seen.
    second = {ents[x].get("country") for x in refs if x in ents} - {None} - set(ents)
    ents.update(cache.get_many(second))
    third = {e.get("continent") for e in ents.values() if e.get("continent")} - set(ents)
    ents.update(cache.get_many(third))

    # Whatever something else is located in, or was born in, is a place.
    place_ids = refs | second | third

    counters = {"people_confirmed": 0, "people_dropped": 0, "place_upgraded": 0}
    for r in rows:
        page_ents = [ents.get(p.get("wikidata") or "", {}) for p in r["pages"]]
        _people(r, ents, counters)
        place = _place(r, page_ents, ents)
        if place and (r["place"] is None or place["confidence"] > r["place"]["confidence"]):
            r["place"] = place
            counters["place_upgraded"] += 1
        mapping.rescore(r, fame(r, page_ents, place_ids))
    return counters


PLACE_TYPES = COUNTRY_TYPES | CITY_TYPES | REGION_TYPES


def fame(row: dict, page_ents: list[dict], place_ids: set[str]) -> int:
    """Language editions of what the row is about.

    A birth or death is as famous as its person. Anything else is as famous
    as its best known linked page that is not a country, city or region: a
    small event in France is not as famous as France."""
    if row["category"] in ("birth", "death"):
        subject = next((p.get("wikidata") for p in row["people"]
                        if p.get("role") == "subject" and p.get("wikidata")), None)
        for e in page_ents:
            if subject and e.get("qid") == subject:
                return e.get("links", 0)
        humans = [e for e in page_ents if HUMAN in (e.get("types") or [])]
        return humans[0].get("links", 0) if humans else 0
    return max((e.get("links", 0) for e in page_ents
                if e.get("qid") not in place_ids
                and not PLACE_TYPES & set(e.get("types") or [])), default=0)


def _people(row: dict, ents: dict, counters: dict) -> None:
    kept = []
    seen = {p["wikidata"] for p in row["people"]}
    for person in row["people"]:
        e = ents.get(person.get("wikidata") or "")
        if e and e.get("types"):
            if HUMAN in e["types"]:
                person["confidence"] = max(person["confidence"], 0.95)
                person["method"] = "wikidata"
                counters["people_confirmed"] += 1
            elif person.get("role") != "subject":
                counters["people_dropped"] += 1
                continue
        kept.append(person)
    # Humans the description heuristic missed.
    for p in row["pages"]:
        e = ents.get(p.get("wikidata") or "")
        if e and HUMAN in (e.get("types") or []) and p["wikidata"] not in seen:
            kept.append({
                "name": (p.get("title") or "").replace("_", " "),
                "wikidata": p["wikidata"], "description": p.get("description"),
                "wiki_url": "https://en.wikipedia.org/wiki/" + (p.get("title") or ""),
                "role": None, "confidence": 0.95, "method": "wikidata",
            })
            counters["people_confirmed"] += 1
    row["people"] = kept


def _place(row: dict, page_ents: list[dict], ents: dict) -> dict | None:
    cat = row["category"]
    if cat in ("birth", "death"):
        subject = page_ents[0] if page_ents else {}
        pid = subject.get("birth" if cat == "birth" else "death")
        e = ents.get(pid or "")
        return _as_place(e, ents, 0.8, f"wikidata_{cat}_place") if e else None
    best = None
    for e in page_ents:
        if not e or HUMAN in (e.get("types") or []):
            continue
        cand = None
        if e.get("loc") and ents.get(e["loc"], {}).get("lat") is not None:
            cand = _as_place(ents[e["loc"]], ents, 0.85, "wikidata_location")
        elif e.get("lat") is not None:
            cand = _as_place(e, ents, None, "wikidata_coordinates")
        if cand and (best is None or location.PRECISION_RANK[cand["precision"]]
                     < location.PRECISION_RANK[best["precision"]]):
            best = cand
    return best


def _as_place(e: dict, ents: dict, confidence: float | None, method: str) -> dict | None:
    if e.get("lat") is None or e.get("lng") is None:
        return None
    if not (-90 <= e["lat"] <= 90 and -180 <= e["lng"] <= 180):
        return None  # never a place on Earth (see _point)
    types = set(e.get("types") or [])
    if types & COUNTRY_TYPES:
        precision = "country"
    elif types & CITY_TYPES:
        precision = "city"
    elif types & REGION_TYPES:
        precision = "region"
    else:
        precision = "exact"
    country = e if precision == "country" else ents.get(e.get("country") or "", {})
    continent = ents.get(country.get("continent") or e.get("continent") or "", {})
    return {
        "name": e.get("label") or e["qid"],
        "area": e.get("label") if precision in ("city", "region") else None,
        "country": country.get("label"),
        "region": continent.get("label"),
        "lat": e["lat"], "lng": e["lng"],
        "precision": precision,
        "wikidata": e["qid"],
        "confidence": confidence if confidence is not None
        else location.PRECISION_CONFIDENCE[precision] + 0.05,
        "method": method,
    }


def _qid(uri: str) -> str:
    return uri.rsplit("/", 1)[-1]


EARTH = "Q2"


def _point(wkt: str) -> tuple[float, float] | None:
    """(lon, lat) of a Wikidata coordinate literal, or None when it is not on
    Earth or not usable.

    Earth: "Point(lon lat)". Any other globe carries its IRI first:
    "<http://www.wikidata.org/entity/Q111> Point(lon lat)" (Mars), with
    longitudes that may run 0..360. A landing site on Venus is no place on
    the timeline's map, so those are dropped (the item falls back to a
    place named in its text, or needs a location)."""
    wkt = wkt.strip()
    if wkt.startswith("<"):
        globe = _qid(wkt[1: wkt.index(">")])
        if globe != EARTH:
            return None
    try:
        inner = wkt[wkt.index("(") + 1: wkt.index(")")]
        lon, lat = (float(x) for x in inner.split())
    except ValueError:
        return None
    return normalize_point(lon, lat)


def normalize_point(lon: float, lat: float) -> tuple[float, float] | None:
    """Longitude folded into -180..180; None for an impossible latitude."""
    if not -90 <= lat <= 90 or lon != lon:
        return None
    if not -180 <= lon <= 180:
        lon = (lon + 180) % 360 - 180
    return lon, lat
