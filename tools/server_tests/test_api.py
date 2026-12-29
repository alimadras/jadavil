"""Integration test for jadavil_api.php against a real MySQL/MariaDB.

Lays out a throwaway docroot shaped like the server (jadavil_api.php +
admin/_jadavil_*.php + a generated db_config.php), runs `php -S` on it,
applies tools/jadavil_migrations.sql, and drives the API over HTTP with the
rows tools/wiki_seed builds from the 26 December fixtures.

Env (all optional): JDV_TEST_DB_HOST (127.0.0.1), JDV_TEST_DB_PORT (3306),
JDV_TEST_DB_USER (root), JDV_TEST_DB_PASS (''), JDV_TEST_DB_NAME (jadavil_test),
JDV_TEST_DB_SOCKET. Skips when no database is reachable unless
JDV_TEST_REQUIRE_DB=1 (CI sets it).

Run: python3 -I -m unittest discover -s tools/server_tests -p 'test_*.py'
"""
from __future__ import annotations

import copy
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
for p in (str(TOOLS / "wiki_seed"), str(TOOLS)):
    if p not in sys.path:
        sys.path.insert(0, p)

import mapping  # noqa: E402
from wikitext import parse_date_page  # noqa: E402

FIXTURES = TOOLS / "wiki_seed" / "tests" / "fixtures"
API_KEY = "test-api-key-0123456789"
SEED_TOKEN = "ab" * 32
USER_TOKEN = "cd" * 32       # admin user
PLAIN_TOKEN = "ef" * 32      # signed-in, not admin

DB = {
    "host": os.environ.get("JDV_TEST_DB_HOST", "127.0.0.1"),
    "port": int(os.environ.get("JDV_TEST_DB_PORT", "3306")),
    "user": os.environ.get("JDV_TEST_DB_USER", "root"),
    "pass": os.environ.get("JDV_TEST_DB_PASS", ""),
    "name": os.environ.get("JDV_TEST_DB_NAME", "jadavil_test"),
    "socket": os.environ.get("JDV_TEST_DB_SOCKET", ""),
}

SQL_HELPER = r"""<?php
// php sql.php <file|-> : run a multi-statement SQL script; prints JSON rows of the last SELECT.
require __DIR__ . '/admin/_jadavil_db.php';
$sql = $argv[1] === '-' ? stream_get_contents(STDIN) : file_get_contents($argv[1]);
$db = db();
$db->multi_query($sql);
$last = [];
do {
    if ($r = $db->store_result()) { $last = $r->fetch_all(MYSQLI_ASSOC); $r->free(); }
} while ($db->more_results() && $db->next_result());
echo json_encode($last);
"""


def php_str(v: str) -> str:
    return "'" + v.replace("\\", "\\\\").replace("'", "\\'") + "'"


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class ApiTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not shutil.which("php"):
            cls._skip("php not installed")
        cls.root = Path(tempfile.mkdtemp(prefix="jdv-api-"))
        (cls.root / "admin").mkdir()
        shutil.copy(TOOLS / "jadavil_api.php", cls.root)
        for f in (TOOLS / "admin").glob("_jadavil_*.php"):
            shutil.copy(f, cls.root / "admin")
        (cls.root / "admin" / "db_config.php").write_text(
            "<?php\n"
            f"$DB_HOST = {php_str(DB['host'])};\n$DB_USER = {php_str(DB['user'])};\n"
            f"$DB_PASS = {php_str(DB['pass'])};\n$DB_NAME = {php_str(DB['name'])};\n"
            f"$DB_PORT = {DB['port']};\n"
            + (f"$DB_SOCKET = {php_str(DB['socket'])};\n" if DB["socket"] else "")
            + f"$JADAVIL_API_KEY = {php_str(API_KEY)};\n"
            f"$JADAVIL_SEED_TOKEN = {php_str(SEED_TOKEN)};\n"
            "$JADAVIL_ADMIN_USER_IDS = [1];\n"
            "$JADAVIL_REFRESH_LAG = 0;\n")
        (cls.root / "sql.php").write_text(SQL_HELPER)

        # Fresh database + schema (twice: the migration must be re-runnable).
        try:
            cls.sql(f"DROP DATABASE IF EXISTS `{DB['name']}`; CREATE DATABASE `{DB['name']}`;", db=False)
        except RuntimeError as e:
            if os.environ.get("JDV_TEST_REQUIRE_DB") == "1":
                raise
            cls._skip(f"no database: {e}")
        mig = (TOOLS / "jadavil_migrations.sql").read_text()
        cls.sql(mig)
        cls.sql(mig)
        cls.sql(
            "INSERT INTO users (id, google_sub, display_name) VALUES (1,'g-admin','Admin'),(2,'g-plain','Plain');"
            f"INSERT INTO auth_tokens (token, user_id) VALUES ('{USER_TOKEN}',1),('{PLAIN_TOKEN}',2);")

        cls.port = free_port()
        cls.server = subprocess.Popen(
            ["php", "-S", f"127.0.0.1:{cls.port}", "-t", str(cls.root)],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(50):
            try:
                socket.create_connection(("127.0.0.1", cls.port), timeout=0.2).close()
                break
            except OSError:
                time.sleep(0.1)
        cls.url = f"http://127.0.0.1:{cls.port}/jadavil_api.php"

        feed = json.loads((FIXTURES / "feed_12-26.json").read_text(encoding="utf-8"))
        wt = json.loads((FIXTURES / "wikitext_12-26.json").read_text(encoding="utf-8"))
        cls.rows, _ = mapping.build_day(12, 26, feed, wt, parse_date_page(wt["wikitext"]))

    @classmethod
    def _skip(cls, why):
        raise unittest.SkipTest(why)

    @classmethod
    def tearDownClass(cls):
        server = getattr(cls, "server", None)
        if server:
            server.terminate()
            server.wait(5)
        if getattr(cls, "root", None):
            shutil.rmtree(cls.root, ignore_errors=True)

    @classmethod
    def sql(cls, script: str, db: bool = True):
        cfg = cls.root / "admin" / "db_config.php"
        text = cfg.read_text()
        if not db:  # connect without selecting the (maybe missing) database
            cfg.write_text(text.replace(f"$DB_NAME = {php_str(DB['name'])};", "$DB_NAME = '';"))
        try:
            p = subprocess.run(["php", str(cls.root / "sql.php"), "-"], input=script,
                               capture_output=True, text=True, timeout=60)
        finally:
            cfg.write_text(text)
        if p.returncode != 0 or p.stdout.startswith("{\"ok\":false"):
            raise RuntimeError((p.stdout + p.stderr).strip()[:500])
        return json.loads(p.stdout or "[]")

    def call(self, body, *, key=API_KEY, token=SEED_TOKEN, method="POST", raw=None,
             token_header="authorization"):
        headers = {"Content-Type": "application/json"}
        if key is not None:
            headers["X-Api-Key"] = key
        if token is not None and token_header == "authorization":
            headers["Authorization"] = f"Bearer {token}"
        elif token is not None:
            headers["X-Auth-Token"] = token
        data = raw if raw is not None else json.dumps(body).encode()
        req = urllib.request.Request(self.url, data=data if method == "POST" else None,
                                     headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.status, json.loads(r.read() or b"null")
        except urllib.error.HTTPError as e:
            payload = e.read()
            e.close()
            try:
                return e.code, json.loads(payload)
            except ValueError:
                raise AssertionError(f"HTTP {e.code} non-JSON: {payload[:400]!r}")

    def submit(self, rows, **kw):
        return self.call({"op": "submitCandidates", "origin": "wikipedia_onthisday", "rows": rows}, **kw)

    def count(self, where="1=1"):
        return int(self.sql(f"SELECT COUNT(*) AS n FROM jdv_seed_candidates WHERE {where}")[0]["n"])

    # ---- tests (run in name order) ----

    def test_01_auth(self):
        self.assertEqual(self.call({"op": "ping"}, key=None, token=None)[0], 401)
        self.assertEqual(self.call({"op": "ping"}, key="wrong", token=None)[0], 401)
        status, body = self.call({"op": "ping"}, token=None)
        self.assertEqual((status, body["ok"]), (200, True))
        self.assertEqual(self.call({"op": "ping"}, method="GET")[0], 405)
        self.assertEqual(self.call(None, raw=b"not json")[0], 400)
        self.assertEqual(self.call({"op": "nope"})[0], 400)
        self.assertEqual(self.submit([], token=None)[0], 401)
        self.assertEqual(self.submit([], token="00" * 32)[0], 403)
        self.assertEqual(self.submit([], token=PLAIN_TOKEN)[0], 403)
        self.assertEqual(self.submit([], token=USER_TOKEN)[0], 200)
        req = urllib.request.Request(self.url, method="OPTIONS")
        with urllib.request.urlopen(req) as r:
            self.assertEqual(r.status, 204)
            self.assertEqual(r.headers["Access-Control-Allow-Origin"], "*")

    def test_01a_missing_key_is_a_config_error(self):
        cfg = self.root / "admin" / "db_config.php"
        text = cfg.read_text()
        cfg.write_text(text.replace(f"$JADAVIL_API_KEY = {php_str(API_KEY)};", ""))
        try:
            status, body = self.call({"op": "ping"})
        finally:
            cfg.write_text(text)
        self.assertEqual((status, body["error"], body["missing"]), (500, "server_config", "JADAVIL_API_KEY"))
        self.assertEqual(self.call({"op": "ping"})[0], 200)

    def test_01c_token_in_x_auth_token(self):
        # Hosts that strip Authorization: the same token in X-Auth-Token works.
        status, body = self.call({"op": "adminCheck"}, token_header="x-auth-token")
        self.assertEqual((status, body.get("by")), (200, "seed-token"))
        self.assertEqual(self.call({"op": "adminCheck"}, token=PLAIN_TOKEN,
                                   token_header="x-auth-token")[0], 403)

    def test_01b_admin_check(self):
        status, body = self.call({"op": "adminCheck"})
        self.assertEqual((status, body["by"]), (200, "seed-token"))
        self.assertTrue(all(body["tables"].values()), body)
        self.assertEqual(self.call({"op": "adminCheck"}, token=None)[0], 401)

    def test_02_submit_full_day(self):
        rows = self.rows
        inserted = 0
        for i in range(0, len(rows), 200):
            status, body = self.submit(rows[i:i + 200])
            self.assertEqual(status, 200, body)
            self.assertEqual(body["rejected"], [], body["rejected"][:3])
            inserted += body["inserted"]
        self.assertEqual(inserted, len(rows))
        self.assertEqual(self.count(), len(rows))
        r = self.sql("SELECT * FROM jdv_seed_candidates WHERE summary LIKE '%Trenton%' AND category='event'")[0]
        self.assertEqual((int(r["date_year"]), int(r["jdn"])), (1776, 2370091))
        self.assertEqual((int(r["hijri_year"]), int(r["hijri_month"]), int(r["hijri_day"])), (1190, 11, 16))
        self.assertEqual(r["status"], "new")
        self.assertEqual(r["submitted_by"], "seed-token")
        self.assertTrue(any(p["name"] == "George Washington" for p in json.loads(r["people_json"])))
        obs = self.count("category='observance' AND recurring=1 AND jdn IS NULL")
        self.assertEqual(obs, sum(1 for x in rows if x["category"] == "observance"))
        # Unicode survives the round trip byte for byte.
        uni = next(x for x in rows if any(ord(c) > 0x2000 for c in x["summary"]))
        got = self.sql(f"SELECT summary FROM jdv_seed_candidates WHERE external_id='{uni['external_id']}'")
        self.assertEqual(got[0]["summary"], uni["summary"])

    def test_03_resubmit_is_noop(self):
        status, body = self.submit(self.rows[:200])
        self.assertEqual(status, 200)
        self.assertEqual((body["unchanged"], body["inserted"], body["updated"]), (200, 0, 0))

    def test_04_update_and_reviewed_rows_are_kept(self):
        a, b = copy.deepcopy(self.rows[0]), copy.deepcopy(self.rows[1])
        self.sql(f"UPDATE jdv_seed_candidates SET status='verified', title='Edited by admin' "
                 f"WHERE external_id='{b['external_id']}'")
        a["summary"] += " (revised)"
        b["summary"] += " (revised)"
        status, body = self.submit([a, b])
        self.assertEqual(status, 200)
        self.assertEqual((body["updated"], body["skipped_reviewed"]), (1, 1))
        got = {r["external_id"]: r for r in self.sql(
            "SELECT external_id, summary, title, status FROM jdv_seed_candidates "
            f"WHERE external_id IN ('{a['external_id']}','{b['external_id']}')")}
        self.assertTrue(got[a["external_id"]]["summary"].endswith("(revised)"))
        self.assertEqual(got[b["external_id"]]["title"], "Edited by admin")
        self.assertFalse(got[b["external_id"]]["summary"].endswith("(revised)"))

    def test_05_bad_rows_rejected_individually(self):
        good = copy.deepcopy(next(r for r in self.rows if r["category"] == "event"))
        good["external_id"] = "test:good:1"
        bad_jdn = copy.deepcopy(good)
        bad_jdn["external_id"] = "test:bad:jdn"
        bad_jdn["date"]["jdn"] += 1
        bad_hijri = copy.deepcopy(good)
        bad_hijri["external_id"] = "test:bad:hijri"
        bad_hijri["date"]["hijri"]["d"] = 1 if bad_hijri["date"]["hijri"]["d"] != 1 else 2
        no_source = copy.deepcopy(good)
        no_source["external_id"] = "test:bad:sources"
        no_source["sources"] = []
        bad_id = copy.deepcopy(good)
        bad_id["external_id"] = "test bad id; DROP TABLE x"
        bad_day = copy.deepcopy(good)
        bad_day["external_id"] = "test:bad:day"
        bad_day["date"].update(month=2, day=30, jdn=None, hijri=None)
        status, body = self.submit([good, bad_jdn, bad_hijri, no_source, bad_id, bad_day, "x"])
        self.assertEqual(status, 200, body)
        self.assertEqual((body["accepted"], body["inserted"], body["rejected_count"]), (1, 1, 6))
        errors = {r["index"]: r["error"] for r in body["rejected"]}
        self.assertIn("date.jdn", errors[1])
        self.assertIn("date.hijri", errors[2])
        self.assertIn("sources", errors[3])
        self.assertIn("external_id", errors[4])
        self.assertIn("not a real date", errors[5])
        self.assertIn("not an object", errors[6])

    def test_06_batch_limits(self):
        self.assertEqual(self.call({"op": "submitCandidates", "origin": "elsewhere", "rows": []})[0], 400)
        self.assertEqual(self.call({"op": "submitCandidates", "origin": "wikipedia_onthisday",
                                    "rows": {"a": 1}})[0], 400)
        status, body = self.submit([self.rows[0]] * 501)
        self.assertEqual((status, body["error"]), (400, "batch"))
        status, body = self.submit([self.rows[0], self.rows[0]])
        self.assertEqual(body["rejected_count"], 1)

    def test_07_stats(self):
        status, body = self.call({"op": "candidateStats"})
        self.assertEqual(status, 200)
        total = sum(r["n"] for r in body["stats"])
        self.assertEqual(total, self.count())
        self.assertEqual(self.call({"op": "candidateStats"}, token=PLAIN_TOKEN)[0], 403)

    def test_08_upload_client(self):
        """tools/wiki_seed/upload.py talks to the real server."""
        import upload
        from fetch import Fetcher
        env = {"JADAVIL_API_URL": self.url, "JADAVIL_API_KEY": API_KEY, "JADAVIL_ADMIN_TOKEN": SEED_TOKEN}
        old = {k: os.environ.get(k) for k in env}
        os.environ.update(env)
        try:
            res = upload.upload(self.rows[:50], Fetcher(Path(self.root), offline=True), batch_size=20)
        finally:
            for k, v in old.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v
        self.assertEqual(res["sent"], 50)
        self.assertEqual(res["accepted"], 50)
        self.assertEqual(res["rejected"], 0)

    # ---- published events: promote + today / event / refresh ----

    def promoted_events(self):
        return {int(r["id"]): r for r in self.sql("SELECT id, external_id, status, section FROM jdv_events")}

    def test_10_promote(self):
        expected = self.count("status IN ('new','verified') AND (jdn IS NOT NULL OR recurring=1) "
                              "AND (place_name IS NOT NULL OR category='observance')")
        verified_ext = self.rows[1]["external_id"]  # marked verified in test_04
        status, body = self.call({"op": "promoteCandidates", "origin": "wikipedia_onthisday"})
        self.assertEqual(status, 200, body)
        self.assertEqual(body["promoted"], expected)
        self.assertEqual(self.call({"op": "promoteCandidates"})[1]["promoted"], 0)
        self.assertEqual(self.count("status='seeded' AND merged_into IS NOT NULL"), expected)
        self.assertEqual(self.call({"op": "promoteCandidates"}, token=PLAIN_TOKEN)[0], 403)
        ev = self.sql(f"SELECT status FROM jdv_events WHERE external_id='{verified_ext}'")
        self.assertEqual(ev[0]["status"], "verified")
        # Shared people/places: Washington is one row however many events name him.
        self.assertEqual(int(self.sql("SELECT COUNT(*) AS n FROM jdv_people WHERE wikidata='Q23'")[0]["n"]), 1)
        # Promote a needs_location row by id: it is published, flagged.
        nl = self.sql("SELECT id FROM jdv_seed_candidates WHERE place_name IS NULL AND status='new' "
                      "AND jdn IS NOT NULL LIMIT 1")
        if nl:
            body = self.call({"op": "promoteCandidates", "ids": [int(nl[0]["id"])]})[1]
            self.assertEqual(body["promoted"], 1)

    def test_11_today_western(self):
        status, body = self.call({"op": "today", "month": 12, "day": 26, "limit": 500}, token=None)
        self.assertEqual(status, 200, body)
        events = body["events"]
        self.assertEqual(body["total"], len(self.promoted_events()))
        self.assertEqual(len(events), body["total"])
        self.assertTrue(events[0]["selected"])
        rel = [e["relevance"] for e in events if not e["selected"]]
        self.assertEqual(rel, sorted(rel, reverse=True))
        t = next(e for e in events if e["category"] == "event" and "Trenton" in e["summary"])
        self.assertEqual(t["date"]["hijri"], {"y": 1190, "m": 11, "d": 16})
        self.assertEqual((t["date"]["jdn"], t["date"]["display_year"]), (2370091, 1776))
        self.assertEqual(t["place"]["country"], "United States")
        self.assertAlmostEqual(t["place"]["lat"], 40.225833, places=5)
        self.assertIn("George Washington", [p["name"] for p in t["people"]])
        self.assertEqual(t["sources"][0]["license"], "CC BY-SA 4.0")
        self.assertTrue(any(s["kind"] == "citation:book" and s.get("isbn") for s in t["sources"]))
        obs = [e for e in events if e["category"] == "observance"]
        self.assertTrue(obs and all(e["date"]["recurring"] and e["date"]["jdn"] is None for e in obs))
        # Paging + category filter.
        page = self.call({"op": "today", "month": 12, "day": 26, "limit": 10, "offset": 10})[1]
        self.assertEqual([e["id"] for e in page["events"]], [e["id"] for e in events[10:20]])
        births = self.call({"op": "today", "month": 12, "day": 26, "categories": ["birth"]})[1]
        self.assertTrue(births["events"] and all(e["category"] == "birth" for e in births["events"]))
        self.assertEqual(self.call({"op": "today", "month": 12, "day": 27})[1]["total"], 0)
        self.assertEqual(self.call({"op": "today", "month": 13, "day": 1})[0], 400)
        self.assertEqual(self.call({"op": "today", "month": 12})[0], 400)

    def test_12_today_hijri(self):
        body = self.call({"op": "today", "basis": "hijri", "month": 11, "day": 16, "limit": 500})[1]
        self.assertTrue(any("Trenton" in e["summary"] for e in body["events"]))
        self.assertTrue(all(e["date"]["hijri"]["m"] == 11 and e["date"]["hijri"]["d"] == 16
                            for e in body["events"]))
        self.assertFalse(any(e["category"] == "observance" for e in body["events"]))

    def test_12b_today_cursor_starts_incremental_sync(self):
        cursor = self.call({"op": "today", "month": 12, "day": 26, "limit": 1})[1]["cursor"]
        body = self.call({"op": "refresh", "cursor": cursor})[1]
        self.assertEqual((body["events"], body["removed"]), ([], []))
        some = next(iter(self.promoted_events()))
        self.sql(f"UPDATE jdv_events SET witness_count = witness_count + 1 WHERE id={some}")
        body = self.call({"op": "refresh", "cursor": cursor})[1]
        self.assertEqual([e["id"] for e in body["events"]], [some])

    def test_13_event(self):
        some = next(iter(self.promoted_events()))
        status, body = self.call({"op": "event", "id": some}, token=None)
        self.assertEqual((status, body["event"]["id"]), (200, some))
        self.assertEqual(self.call({"op": "event", "id": 99999999})[0], 404)
        self.assertEqual(self.call({"op": "event", "id": "1"})[0], 400)

    def refresh_all(self, cursor="", limit=97):
        seen, removed, pages = [], [], 0
        while True:
            status, body = self.call({"op": "refresh", "cursor": cursor, "limit": limit}, token=None)
            self.assertEqual(status, 200, body)
            seen += [e["id"] for e in body["events"]]
            removed += [r["id"] for r in body["removed"]]
            cursor = body["cursor"]
            pages += 1
            if not body["more"]:
                return seen, removed, cursor, pages

    def test_14_refresh_and_tombstones_and_gating(self):
        events = self.promoted_events()
        seen, removed, cursor, pages = self.refresh_all()
        self.assertEqual(sorted(seen), sorted(events))
        self.assertEqual(len(seen), len(set(seen)))
        self.assertGreater(pages, 1)
        self.assertEqual(removed, [])
        # Nothing changed: an empty page with the same cursor.
        again = self.call({"op": "refresh", "cursor": cursor})[1]
        self.assertEqual((again["events"], again["removed"], again["cursor"]), ([], [], cursor))
        self.assertEqual(self.call({"op": "refresh", "cursor": "bogus"})[0], 400)

        ids = sorted(events)
        gone, gated = ids[0], ids[1]
        self.sql(f"UPDATE jdv_events SET status='removed' WHERE id={gone};"
                 f"UPDATE jdv_events SET section='fatimid' WHERE id={gated};")
        seen2, removed2, _, _ = self.refresh_all(cursor)
        self.assertEqual((seen2, removed2), ([], [gone]))
        self.assertEqual(self.call({"op": "event", "id": gone})[0], 404)
        # Gated rows never reach a client: not in today, event, or a full pull.
        self.assertEqual(self.call({"op": "event", "id": gated}, token=USER_TOKEN)[0], 404)
        today = self.call({"op": "today", "month": 12, "day": 26, "limit": 500})[1]
        self.assertNotIn(gated, [e["id"] for e in today["events"]])
        self.assertNotIn(gone, [e["id"] for e in today["events"]])
        full, full_removed, _, _ = self.refresh_all()
        self.assertNotIn(gated, full + full_removed)
        self.assertIn(gone, full_removed)

    def test_15_promote_cli(self):
        """tools/wiki_seed/promote.py: --check and the publish loop."""
        import promote
        from fetch import Fetcher
        env = {"JADAVIL_API_URL": self.url, "JADAVIL_API_KEY": API_KEY, "JADAVIL_ADMIN_TOKEN": SEED_TOKEN}
        old = {k: os.environ.get(k) for k in env}
        os.environ.update(env)
        try:
            f = Fetcher(Path(self.root), min_interval=0.0)
            self.assertEqual(promote.check(f)["by"], "seed-token")
            fresh = [dict(copy.deepcopy(r), external_id=f"cli:{i}") for i, r in enumerate(
                [r for r in self.rows if r.get("place")][:5])]
            self.assertEqual(self.submit(fresh)[1]["inserted"], 5)
            self.assertEqual(promote.promote_all(f, min_confidence=0, batch=2, log=lambda *_: None), 5)
            self.assertEqual(promote.promote_all(f, min_confidence=0, log=lambda *_: None), 0)
        finally:
            for k, v in old.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v


if __name__ == "__main__":
    unittest.main()
