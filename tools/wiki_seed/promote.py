"""Publish uploaded candidates: call promoteCandidates until nothing is left.

  python3 -I tools/wiki_seed/promote.py --check            # auth + tables only
  python3 -I tools/wiki_seed/promote.py --min-confidence 0.7

Env: JADAVIL_API_URL, JADAVIL_API_KEY, JADAVIL_ADMIN_TOKEN (as upload.py).
Only candidates with a place (observances exempt) and a usable date are
promoted; the rest stay in the review queue for the admin page.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
for p in (str(HERE), str(HERE.parent)):
    if p not in sys.path:
        sys.path.insert(0, p)

from fetch import Fetcher  # noqa: E402
from upload import DEFAULT_URL  # noqa: E402


def call(fetcher: Fetcher, body: dict) -> dict:
    key = os.environ.get("JADAVIL_API_KEY")
    token = os.environ.get("JADAVIL_ADMIN_TOKEN")
    if not key or not token:
        raise SystemExit("JADAVIL_API_KEY and JADAVIL_ADMIN_TOKEN must be set")
    res = fetcher.get_json(os.environ.get("JADAVIL_API_URL", DEFAULT_URL),
                           data=json.dumps(body).encode("utf-8"), headers={
                               "Content-Type": "application/json",
                               "X-Api-Key": key,
                               "Authorization": f"Bearer {token}",
                               "X-Auth-Token": token,  # hosts that strip Authorization
                           })
    if not res.get("ok"):
        raise SystemExit(f"server refused {body.get('op')}: {res}")
    return res


def check(fetcher: Fetcher) -> dict:
    res = call(fetcher, {"op": "adminCheck"})
    missing = [t for t, ok in res.get("tables", {}).items() if not ok]
    if missing:
        raise SystemExit(f"server reachable but tables missing (run jadavil_migrations.sql): {missing}")
    return res


def promote_all(fetcher: Fetcher, *, min_confidence: float, batch: int = 1000,
                max_calls: int = 1000, log=print) -> int:
    total = 0
    for _ in range(max_calls):
        res = call(fetcher, {"op": "promoteCandidates", "origin": "wikipedia_onthisday",
                             "min_confidence": min_confidence, "limit": batch})
        total += int(res["promoted"])
        log(f"  promoted {res['promoted']} (total {total})")
        if not res.get("more"):
            break
    return total


def main(argv=None) -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--check", action="store_true", help="only verify the server")
    ap.add_argument("--min-confidence", type=float, default=0.7)
    ap.add_argument("--batch", type=int, default=1000)
    args = ap.parse_args(argv)
    fetcher = Fetcher(Path("."), min_interval=0.0)
    info = check(fetcher)
    print(f"server ok: admin={info['by']} php={info.get('php')}")
    if args.check:
        return
    n = promote_all(fetcher, min_confidence=args.min_confidence, batch=args.batch)
    print(f"published {n} events")


if __name__ == "__main__":
    main()
