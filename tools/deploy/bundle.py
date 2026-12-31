"""Build the server deploy bundle for msbhorizons.

  python3 -I tools/deploy/bundle.py --out ~/jadavil-deploy            # code only
  python3 -I tools/deploy/bundle.py --out ~/jadavil-deploy --new-keys # + fresh keys

Writes jadavil-server-<git sha>.zip laid out like the server:
  horizons/jadavil_api.php
  horizons/admin/_jadavil_*.php, jadavil*.php (admin pages)
  jadavil_migrations.sql
  DEPLOY.txt
With --new-keys it also writes db_config.jadavil.php (the Jadavil block to
paste into horizons/admin/db_config.php) and keys.env (the same values for
the GitHub secrets). Both are mode 600 and never go into the zip or the repo.
"""
from __future__ import annotations

import argparse
import os
import secrets
import subprocess
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
TOOLS = REPO / "tools"

DEPLOY_TXT = """Jadavil server deploy ({sha})

1. Run jadavil_migrations.sql once in phpMyAdmin (or mysql) on the Lisanish
   database. It is idempotent; users/auth_tokens are shared and left as is.
   Always before the files: the new code reads the new tables.
2. Copy horizons/jadavil_api.php        -> <docroot>/horizons/jadavil_api.php
   Copy horizons/admin/_jadavil_*.php and jadavil*.php -> <docroot>/horizons/admin/
   (jadavil*.php are the admin pages: open horizons/admin/jadavil.php)
   (admin/.htaccess already denies direct requests to _*.php)
3. Append the Jadavil block (db_config.jadavil.php, made next to this zip)
   to horizons/admin/db_config.php. Do not replace the file.
   If that file ends with a closing PHP tag, paste the block ABOVE the tag
   (after it, the lines are plain text, not code). It must also not come
   after a `return` line.
4. Check. From the folder holding keys.env (made by --new-keys), load the keys:
     set -a; . ./keys.env; set +a
   then:
     curl -s -X POST https://msbhorizons.com/horizons/jadavil_api.php \\
       -H "X-Api-Key: $JADAVIL_API_KEY" -H "X-Auth-Token: $JADAVIL_ADMIN_TOKEN" \\
       -d '{{"op":"adminCheck"}}'
   expect {{"ok":true,"by":"seed-token","tables":{{...all true...}}}}
   "unauthorized" means no token arrived; "forbidden" means a wrong token;
   "server_config" means the Jadavil block is not active in db_config.php.
   "access_key": true means the Fatimi access key is set (step 5).
5. Fatimi section (once): append db_config.access.php (made with
   --access-key) the same way. Keep a private copy of that key: without it
   the stored ITS IDs cannot be read. Never change it once requests exist.
6. Chronology (after migrations 13 and 14, and safe to repeat): build the
   shared-topic and same-book threads for the events already published
   (the Fatimi section's chronology comes from the books). With the keys
   loaded as in step 4, this runs rebuildTopics in batches of 2000 until
   it reports no more:
     after=0
     while :; do
       r=$(curl -s -X POST https://msbhorizons.com/horizons/jadavil_api.php \\
         -H "X-Api-Key: $JADAVIL_API_KEY" -H "X-Auth-Token: $JADAVIL_ADMIN_TOKEN" \\
         -d "{{\\"op\\":\\"rebuildTopics\\",\\"limit\\":2000,\\"after_id\\":$after}}")
       echo "$r"
       more=$(printf '%s' "$r" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("more"))')
       after=$(printf '%s' "$r" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("after_id") or 0)')
       [ "$more" = True ] || break
     done
   Each answer is {{"ok":true,"events":N,"topics":N,"after_id":N,"more":...}};
   the loop stops at "more":false (or on an error, which it prints).
   Newly published events get their topics on promote; this is only for
   the backlog.
"""


def sha() -> str:
    try:
        return subprocess.run(["git", "-C", str(REPO), "rev-parse", "--short", "HEAD"],
                              capture_output=True, text=True, check=True).stdout.strip()
    except Exception:  # noqa: BLE001
        return "nogit"


def write_private(path: Path, text: str) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)


def build(out: Path, new_keys: bool, access_key: bool = False) -> list[Path]:
    out.mkdir(parents=True, exist_ok=True)
    rev = sha()
    zpath = out / f"jadavil-server-{rev}.zip"
    with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as z:
        z.write(TOOLS / "jadavil_api.php", "horizons/jadavil_api.php")
        for f in sorted((TOOLS / "admin").glob("_jadavil_*.php")) + sorted((TOOLS / "admin").glob("jadavil*.php")):
            z.write(f, f"horizons/admin/{f.name}")
        z.write(TOOLS / "jadavil_migrations.sql", "jadavil_migrations.sql")
        z.writestr("DEPLOY.txt", DEPLOY_TXT.format(sha=rev))
    made = [zpath]
    if new_keys:
        api_key = secrets.token_hex(24)
        seed = secrets.token_hex(32)
        cfg = out / "db_config.jadavil.php"
        write_private(cfg,
                      "\n// ---- Jadavil (append to horizons/admin/db_config.php) ----\n"
                      f"$JADAVIL_API_KEY = '{api_key}';\n"
                      f"$JADAVIL_SEED_TOKEN = '{seed}';\n"
                      "$JADAVIL_ADMIN_USER_IDS = [];\n")
        env = out / "keys.env"
        write_private(env, f"JADAVIL_API_KEY={api_key}\nJADAVIL_ADMIN_TOKEN={seed}\n")
        made += [cfg, env]
    if new_keys or access_key:
        # The key that encrypts ITS IDs / TR numbers. Never replaced: losing
        # it makes every stored request unreadable.
        acc = out / "db_config.access.php"
        if acc.exists():
            raise SystemExit(f"{acc} exists: keep using that key (delete the file only if no request was ever stored)")
        write_private(acc,
                      "\n// ---- Jadavil Fatimi access (append to horizons/admin/db_config.php) ----\n"
                      f"$JADAVIL_ACCESS_KEY = '{secrets.token_hex(32)}';\n")
        made.append(acc)
    return made


def main(argv=None) -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--new-keys", action="store_true")
    ap.add_argument("--access-key", action="store_true",
                    help="also write db_config.access.php with a new $JADAVIL_ACCESS_KEY (once)")
    args = ap.parse_args(argv)
    for p in build(args.out.expanduser(), args.new_keys, args.access_key):
        print(p)


if __name__ == "__main__":
    main()
