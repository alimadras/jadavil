"""Send candidates to the server's seed_candidates staging table.

POSTs {op: "submitCandidates", origin, rows: [...]} in batches to
jadavil_api.php with the app API key and an admin bearer token. The server
upserts on external_id, so re-sending a batch is harmless; rows an admin has
already reviewed are never overwritten. Bad rows are rejected one by one
(printed) without failing the batch.

Env:
  JADAVIL_API_URL      default https://msbhorizons.com/horizons/jadavil_api.php
  JADAVIL_API_KEY      X-Api-Key value (same as the app's --dart-define)
  JADAVIL_ADMIN_TOKEN  bearer token of an admin user
"""
from __future__ import annotations

import json
import os
from pathlib import Path

from fetch import Fetcher

DEFAULT_URL = "https://msbhorizons.com/horizons/jadavil_api.php"


def rescore(rows: list[dict], fetcher: Fetcher | None = None, *, batch_size: int = 500,
            log=print) -> dict:
    """Send only the relevance baselines, to events already published too
    (submitCandidates never touches those). Readers' marks are kept."""
    from promote import call
    if fetcher is None or fetcher.offline:
        fetcher = Fetcher(Path("."), min_interval=0.0)
    totals = {"sent": 0, "candidates": 0, "events": 0}
    for i in range(0, len(rows), batch_size):
        batch = [{"external_id": r["external_id"], "relevance_baseline": r["relevance_baseline"]}
                 for r in rows[i:i + batch_size]]
        res = call(fetcher, {"op": "rescoreEvents", "origin": "wikipedia_onthisday", "rows": batch})
        totals["sent"] += len(batch)
        totals["candidates"] += int(res["candidates"])
        totals["events"] += int(res["events"])
        log(f"  rescored {totals['sent']}/{len(rows)}: {totals['events']} events changed")
    return totals


def upload(rows: list[dict], fetcher: Fetcher | None = None, *, batch_size: int = 200,
           log=print, origin: str = "wikipedia_onthisday") -> dict:
    """Send rows; returns the summed server counters.

    Uses its own online Fetcher (no throttle) unless one is passed, so
    `scrape.py --offline --upload` works: offline only applies to Wikipedia.
    """
    url = os.environ.get("JADAVIL_API_URL", DEFAULT_URL)
    key = os.environ.get("JADAVIL_API_KEY")
    token = os.environ.get("JADAVIL_ADMIN_TOKEN")
    if not key or not token:
        raise SystemExit("JADAVIL_API_KEY and JADAVIL_ADMIN_TOKEN must be set to --upload")
    if fetcher is None or fetcher.offline:
        fetcher = Fetcher(Path("."), min_interval=0.0)
    totals = {"sent": 0, "accepted": 0, "rejected": 0, "inserted": 0,
              "updated": 0, "unchanged": 0, "skipped_reviewed": 0}
    for i in range(0, len(rows), batch_size):
        batch = rows[i:i + batch_size]
        body = json.dumps({"op": "submitCandidates", "origin": origin,
                           "rows": batch}, ensure_ascii=False).encode("utf-8")
        res = fetcher.get_json(url, data=body, headers={
            "Content-Type": "application/json",
            "X-Api-Key": key,
            "Authorization": f"Bearer {token}",
            "X-Auth-Token": token,  # hosts that strip Authorization
        })
        if not res.get("ok"):
            raise SystemExit(f"server rejected batch {i // batch_size}: {res}")
        totals["sent"] += len(batch)
        totals["accepted"] += int(res.get("accepted", 0))
        totals["rejected"] += int(res.get("rejected_count", 0))
        for k in ("inserted", "updated", "unchanged", "skipped_reviewed"):
            totals[k] += int(res.get(k, 0))
        for r in res.get("rejected", []):
            log(f"  rejected {r.get('external_id')}: {r.get('error')}")
    return totals
