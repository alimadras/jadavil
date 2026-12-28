"""HTTP + on-disk cache for the Wikipedia seed. Stdlib only.

Raw responses are slimmed to the fields the mapper uses and stored gzipped
under the cache dir, so a full-year re-run is offline and idempotent:

  <cache>/feed/MM-DD.json.gz       on-this-day feed (en.wikipedia REST)
  <cache>/wikitext/MM-DD.json.gz   {title, revid, wikitext} of the date page
"""
from __future__ import annotations

import gzip
import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

FEED_URL = "https://en.wikipedia.org/api/rest_v1/feed/onthisday/all/{mm}/{dd}"
PARSE_URL = "https://en.wikipedia.org/w/api.php"
# Generic by default. Wikimedia asks bots to include contact details; set
# WIKI_USER_AGENT to add your own, e.g. "JadavilSeedBot/1.0 (you@example.org)".
USER_AGENT = os.environ.get("WIKI_USER_AGENT") or "JadavilSeedBot/1.0"  # empty counts as unset

MONTHS = ["January", "February", "March", "April", "May", "June", "July",
          "August", "September", "October", "November", "December"]

FEED_SECTIONS = ("selected", "events", "births", "deaths", "holidays")


class Fetcher:
    def __init__(self, cache_dir: Path, *, offline: bool = False,
                 min_interval: float = 1.0, retries: int = 4) -> None:
        self.cache_dir = Path(cache_dir)
        self.offline = offline
        self.min_interval = min_interval
        self.retries = retries
        self._last = 0.0
        self.requests = 0

    # --- public -------------------------------------------------------------

    def feed(self, month: int, day: int) -> dict:
        key = f"{month:02d}-{day:02d}"
        path = self.cache_dir / "feed" / f"{key}.json.gz"
        cached = _read(path)
        if cached is not None:
            return cached
        raw = self.get_json(FEED_URL.format(mm=f"{month:02d}", dd=f"{day:02d}"))
        slim = slim_feed(raw)
        _write(path, slim)
        return slim

    def wikitext(self, month: int, day: int) -> dict:
        key = f"{month:02d}-{day:02d}"
        path = self.cache_dir / "wikitext" / f"{key}.json.gz"
        cached = _read(path)
        if cached is not None:
            return cached
        title = f"{MONTHS[month - 1]}_{day}"
        q = urllib.parse.urlencode({
            "action": "parse", "page": title, "prop": "wikitext|revid",
            "format": "json", "formatversion": "2",
        })
        raw = self.get_json(f"{PARSE_URL}?{q}")
        p = raw["parse"]
        data = {"title": p["title"], "revid": p["revid"], "wikitext": p["wikitext"]}
        _write(path, data)
        return data

    def get_json(self, url: str, *, data: bytes | None = None,
                 headers: dict | None = None) -> dict:
        if self.offline:
            raise RuntimeError(f"offline and not cached: {url}")
        hdrs = {"User-Agent": USER_AGENT, "Accept": "application/json",
                "Accept-Encoding": "gzip"}
        hdrs.update(headers or {})
        delay = 2.0
        for attempt in range(self.retries + 1):
            self._throttle()
            req = urllib.request.Request(url, data=data, headers=hdrs)
            try:
                with urllib.request.urlopen(req, timeout=90) as res:
                    body = res.read()
                    if res.headers.get("Content-Encoding") == "gzip":
                        body = gzip.decompress(body)
                    self.requests += 1
                    return json.loads(body)
            except urllib.error.HTTPError as e:
                retry_after = e.headers.get("Retry-After") if e.headers else None
                if e.code in (429, 500, 502, 503, 504) and attempt < self.retries:
                    time.sleep(float(retry_after) if retry_after and retry_after.isdigit() else delay)
                    delay *= 2
                    continue
                try:
                    detail = e.read()[:400].decode("utf-8", "replace")
                except Exception:  # noqa: BLE001
                    detail = ""
                raise RuntimeError(
                    f"HTTP {e.code} from {url.split('?')[0]} "
                    f"(User-Agent: {USER_AGENT!r}): {detail.strip()}") from e
            except (urllib.error.URLError, TimeoutError):
                if attempt < self.retries:
                    time.sleep(delay)
                    delay *= 2
                    continue
                raise
        raise RuntimeError("unreachable")

    # --- internals ----------------------------------------------------------

    def _throttle(self) -> None:
        wait = self.min_interval - (time.monotonic() - self._last)
        if wait > 0:
            time.sleep(wait)
        self._last = time.monotonic()


def slim_feed(raw: dict) -> dict:
    """Keep only what the mapper needs (~10x smaller than the raw feed)."""
    out = {}
    for sec in FEED_SECTIONS:
        items = []
        for it in raw.get(sec) or []:
            pages = []
            for p in it.get("pages") or []:
                pages.append({
                    "title": p.get("title"),
                    "normalizedtitle": p.get("normalizedtitle"),
                    "description": p.get("description"),
                    "coordinates": p.get("coordinates"),
                    "wikibase_item": p.get("wikibase_item"),
                    "revision": p.get("revision"),
                    "type": p.get("type"),
                    "url": ((p.get("content_urls") or {}).get("desktop") or {}).get("page"),
                    "extract": (p.get("extract") or "")[:600],
                })
            items.append({"text": it.get("text"), "year": it.get("year"), "pages": pages})
        out[sec] = items
    return out


def _read(path: Path):
    if not path.exists():
        return None
    with gzip.open(path, "rt", encoding="utf-8") as f:
        return json.load(f)


def _write(path: Path, data) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with gzip.open(tmp, "wt", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False)
    tmp.replace(path)
