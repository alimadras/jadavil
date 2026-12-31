"""Send a section's translations to the server (op submitTranslations).

    python3 -I tools/horizons_import/seed_translations.py fatimi-en.jsonl [--lang en] [--upload]

One JSON per line: {external_id, title, summary|null, source_sha}, where
source_sha = sha1(original title + "\\n" + original summary). Without
--upload it only checks the file. Re-sending is harmless: unchanged rows are
no-ops, and a row whose event has changed since is refused
(`source_changed`). Same environment as tools/wiki_seed/upload.py.

Never commit the translations file: the repository is public and the
content is gated.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "wiki_seed"))
from fetch import Fetcher  # noqa: E402
from upload import DEFAULT_URL  # noqa: E402

BATCH = 200
TITLE_MAX, SUMMARY_MAX = 300, 2000


def check(rows: list[dict]) -> list[str]:
    bad, seen = [], set()
    for i, r in enumerate(rows, 1):
        t, s = r.get("title"), r.get("summary")
        if not r.get("external_id") or r["external_id"] in seen:
            bad.append(f"line {i}: missing or repeated external_id")
        seen.add(r.get("external_id"))
        if not isinstance(t, str) or not t.strip() or len(t) > TITLE_MAX:
            bad.append(f"line {i}: title")
        if s is not None and (not isinstance(s, str) or not s.strip() or len(s) > SUMMARY_MAX):
            bad.append(f"line {i}: summary")
        if not re.fullmatch(r"[0-9a-f]{40}", str(r.get("source_sha"))):
            bad.append(f"line {i}: source_sha")
    return bad


def upload(rows: list[dict], lang: str) -> Counter:
    key, token = os.environ.get("JADAVIL_API_KEY"), os.environ.get("JADAVIL_ADMIN_TOKEN")
    if not key or not token:
        raise SystemExit("JADAVIL_API_KEY and JADAVIL_ADMIN_TOKEN must be set to --upload")
    fetcher, totals = Fetcher(Path("."), min_interval=0.0), Counter()
    for i in range(0, len(rows), BATCH):
        body = json.dumps({"op": "submitTranslations", "lang": lang, "rows": rows[i:i + BATCH]}, ensure_ascii=False)
        res = fetcher.get_json(os.environ.get("JADAVIL_API_URL", DEFAULT_URL), data=body.encode("utf-8"), headers={
            "Content-Type": "application/json", "X-Api-Key": key,
            "Authorization": f"Bearer {token}", "X-Auth-Token": token})
        if not res.get("ok"):
            raise SystemExit(f"server rejected batch {i // BATCH}: {res}")
        for k in ("accepted", "inserted", "updated", "unchanged", "rejected_count"):
            totals[k] += int(res.get(k, 0))
        for r in res.get("rejected", []):
            print(f"  rejected {r.get('external_id')}: {r.get('error')}")
    return totals


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("file", type=Path)
    ap.add_argument("--lang", default="en")
    ap.add_argument("--upload", action="store_true")
    a = ap.parse_args()
    rows = [json.loads(l) for l in a.file.read_text(encoding="utf-8").splitlines() if l.strip()]
    bad = check(rows)
    print(f"{len(rows)} translations, {len(bad)} problems")
    if bad:
        print("\n".join(bad[:50]))
        return 1
    if a.upload:
        totals = upload(rows, a.lang)
        print("uploaded:", dict(totals))
        return 1 if totals["rejected_count"] else 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
