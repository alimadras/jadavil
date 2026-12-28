"""Send candidates to the server's seed_candidates staging table.

POSTs {op: "submitCandidates", origin, rows: [...]} in batches to
jadavil_api.php with the app API key and an admin bearer token. The server
upserts on external_id, so re-sending a batch is harmless.

Env:
  JADAVIL_API_URL      default https://msbhorizons.com/horizons/jadavil_api.php
  JADAVIL_API_KEY      X-Api-Key value (same as the app's --dart-define)
  JADAVIL_ADMIN_TOKEN  bearer token of an admin user
"""
from __future__ import annotations

import json
import os

from fetch import Fetcher

DEFAULT_URL = "https://msbhorizons.com/horizons/jadavil_api.php"


def upload(rows: list[dict], fetcher: Fetcher, *, batch_size: int = 200) -> dict:
    url = os.environ.get("JADAVIL_API_URL", DEFAULT_URL)
    key = os.environ.get("JADAVIL_API_KEY")
    token = os.environ.get("JADAVIL_ADMIN_TOKEN")
    if not key or not token:
        raise SystemExit("JADAVIL_API_KEY and JADAVIL_ADMIN_TOKEN must be set to --upload")
    sent = accepted = 0
    for i in range(0, len(rows), batch_size):
        batch = rows[i:i + batch_size]
        body = json.dumps({"op": "submitCandidates", "origin": "wikipedia_onthisday",
                           "rows": batch}, ensure_ascii=False).encode("utf-8")
        res = fetcher.get_json(url, data=body, headers={
            "Content-Type": "application/json",
            "X-Api-Key": key,
            "Authorization": f"Bearer {token}",
        })
        if not res.get("ok"):
            raise SystemExit(f"server rejected batch {i // batch_size}: {res}")
        sent += len(batch)
        accepted += int(res.get("accepted", len(batch)))
    return {"sent": sent, "accepted": accepted}
