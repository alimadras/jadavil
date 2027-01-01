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

import base64
import copy
import http.cookiejar
import http.server
import json
import secrets
import hashlib
import re
import threading
import urllib.parse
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
ACCESS_KEY = "0f" * 32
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


APPLE_KEYS_PHP = r"""<?php
// Mint a throwaway RSA key, its JWKS, and Apple-shaped identity tokens.
$k = openssl_pkey_new(['private_key_bits' => 2048, 'private_key_type' => OPENSSL_KEYTYPE_RSA]);
$d = openssl_pkey_get_details($k)['rsa'];
$b64 = function ($s) { return rtrim(strtr(base64_encode($s), '+/', '-_'), '='); };
$jwt = function (array $claims, string $kid = 'k1') use ($k, $b64) {
    $h = $b64(json_encode(['alg' => 'RS256', 'kid' => $kid]));
    $p = $b64(json_encode($claims));
    openssl_sign("$h.$p", $sig, $k, OPENSSL_ALGO_SHA256);
    return "$h.$p." . $b64($sig);
};
$base = ['iss' => 'https://appleid.apple.com', 'aud' => 'com.musaaid.jadavil',
         'sub' => '001234.apple', 'email' => 'a@privaterelay.example', 'exp' => time() + 600];
$good = $jwt($base);
$parts = explode('.', $good);
openssl_pkey_export($k, $pem);
echo json_encode([
    'pem' => $pem,
    'jwks' => ['keys' => [['kty' => 'RSA', 'kid' => 'k1', 'alg' => 'RS256',
                           'n' => $b64($d['n']), 'e' => $b64($d['e'])]]],
    'good' => $good,
    'wrong_aud' => $jwt(['aud' => 'com.other.app'] + $base),
    'expired' => $jwt(['exp' => time() - 10] + $base),
    'unknown_kid' => $jwt($base, 'k9'),
    'tampered' => $parts[0] . '.' . $b64(json_encode(['sub' => 'someone-else'] + $base)) . '.' . $parts[2],
]);
"""

# Google tokeninfo stand-in: token -> claims.
GOOGLE_TOKENS = {
    "g-good": {"sub": "g-100", "aud": "web-client", "iss": "https://accounts.google.com",
               "email": "reader@example.com", "name": "Reader One"},
    "g-wrong-aud": {"sub": "g-100", "aud": "someone-else", "iss": "accounts.google.com"},
    "g-expired": {"sub": "g-100", "aud": "web-client", "iss": "accounts.google.com", "exp": "1"},
    "g-new": {"sub": "g-900", "aud": "web-client", "iss": "https://accounts.google.com",
              "email": "guest-linked@example.com", "name": "Linked Guest"},
}


# Fake Google Play: purchase tokens -> (product id, purchase resource).
PLAY_PURCHASES: dict = {}
PLAY_VOIDED: list = []
PLAY_CALLS = {"token": 0, "get": 0}
PLAY_ACCESS = "play-access-token"


class FakeIdp(http.server.BaseHTTPRequestHandler):
    jwks: dict = {}

    def _send(self, body, code):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):  # noqa: N802
        """OAuth token endpoint for the service-account JWT."""
        form = urllib.parse.parse_qs(self.rfile.read(int(self.headers.get("Content-Length", 0))).decode())
        PLAY_CALLS["token"] += 1
        try:
            assert form["grant_type"] == ["urn:ietf:params:oauth:grant-type:jwt-bearer"]
            head, claims, sig = form["assertion"][0].split(".")
            c = json.loads(base64.urlsafe_b64decode(claims + "=" * (-len(claims) % 4)))
            assert c["scope"] == "https://www.googleapis.com/auth/androidpublisher"
            assert c["iss"].endswith("@jadavil-test.iam.gserviceaccount.com") and sig
            assert c["aud"].endswith("/token") and c["exp"] > c["iat"]
        except Exception:  # noqa: BLE001
            return self._send({"error": "invalid_grant"}, 400)
        self._send({"access_token": PLAY_ACCESS, "expires_in": 3600, "token_type": "Bearer"}, 200)

    def _play_get(self, u):
        if self.headers.get("Authorization") != "Bearer " + PLAY_ACCESS:
            return self._send({"error": {"code": 401}}, 401)
        parts = u.path.split("/")
        # /androidpublisher/v3/applications/<pkg>/purchases/...
        if parts[4] != "com.musaaid.jadavil":
            return self._send({"error": {"code": 404}}, 404)
        if parts[6] == "voidedpurchases":
            q = urllib.parse.parse_qs(u.query)
            assert q["type"] == ["0"] and int(q["startTime"][0]) > 0
            page = int(q.get("token", ["0"])[0])
            items = PLAY_VOIDED[page:page + 1]
            body = {"voidedPurchases": items}
            if page + 1 < len(PLAY_VOIDED):
                body["tokenPagination"] = {"nextPageToken": str(page + 1)}
            return self._send(body, 200)
        product, token = urllib.parse.unquote(parts[7]), urllib.parse.unquote(parts[9])
        PLAY_CALLS["get"] += 1
        found = PLAY_PURCHASES.get(token)
        if found is None or found[0] != product:
            return self._send({"error": {"code": 400, "message": "Invalid Value"}}, 400)
        self._send(dict(found[1], kind="androidpublisher#productPurchase"), 200)

    def do_GET(self):  # noqa: N802
        u = urllib.parse.urlparse(self.path)
        if u.path.startswith("/androidpublisher/"):
            return self._play_get(u)
        if u.path == "/jwks":
            body, code = self.jwks, 200
        else:
            tok = urllib.parse.parse_qs(u.query).get("id_token", [""])[0]
            claims = GOOGLE_TOKENS.get(tok)
            if claims is None:
                body, code = {"error": "invalid_token"}, 400
            else:
                body = dict(claims)
                body.setdefault("exp", str(int(time.time()) + 600))
                code = 200
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *a):
        pass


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
        for pattern in ("_jadavil_*.php", "jadavil*.php"):
            for f in (TOOLS / "admin").glob(pattern):
                shutil.copy(f, cls.root / "admin")
        apple = subprocess.run(["php", "-r", APPLE_KEYS_PHP[len("<?php"):]],
                               capture_output=True, text=True, check=True)
        cls.apple = json.loads(apple.stdout)
        FakeIdp.jwks = cls.apple["jwks"]
        cls.idp = http.server.ThreadingHTTPServer(("127.0.0.1", 0), FakeIdp)
        threading.Thread(target=cls.idp.serve_forever, daemon=True).start()
        idp = f"http://127.0.0.1:{cls.idp.server_address[1]}"
        (cls.root / "admin" / "db_config.php").write_text(
            "<?php\n"
            f"$DB_HOST = {php_str(DB['host'])};\n$DB_USER = {php_str(DB['user'])};\n"
            f"$DB_PASS = {php_str(DB['pass'])};\n$DB_NAME = {php_str(DB['name'])};\n"
            f"$DB_PORT = {DB['port']};\n"
            + (f"$DB_SOCKET = {php_str(DB['socket'])};\n" if DB["socket"] else "")
            + f"$JADAVIL_API_KEY = {php_str(API_KEY)};\n"
            f"$JADAVIL_SEED_TOKEN = {php_str(SEED_TOKEN)};\n"
            "$JADAVIL_ADMIN_USER_IDS = [1];\n"
            f"$JADAVIL_ACCESS_KEY = {php_str(ACCESS_KEY)};\n"
            "$JADAVIL_REFRESH_LAG = 0;\n"
            "$JADAVIL_LEADERBOARD_TTL = 0;\n"
            "$JADAVIL_GOOGLE_OAUTH_CLIENT_IDS = ['web-client'];\n"
            "$JADAVIL_APPLE_OAUTH_CLIENT_IDS = ['com.musaaid.jadavil'];\n"
            f"$JADAVIL_GOOGLE_TOKENINFO_URL = {php_str(idp + '/tokeninfo')};\n"
            f"$JADAVIL_APPLE_JWKS_URL = {php_str(idp + '/jwks')};\n")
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
            # opcache off: some tests rewrite db_config.php mid-run, and a
            # cached compile of the old file would hide the change.
            ["php", "-d", "opcache.enable=0", "-d", "opcache.enable_cli=0",
             "-S", f"127.0.0.1:{cls.port}", "-t", str(cls.root)],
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
        if getattr(cls, "idp", None):
            cls.idp.shutdown()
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

    def refresh_all(self, cursor="", limit=97, token=None):
        seen, removed, pages = [], [], 0
        while True:
            status, body = self.call({"op": "refresh", "cursor": cursor, "limit": limit}, token=token)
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

    # ---- sign-in ----

    def test_20_google_sign_in_me_profile_sign_out(self):
        status, body = self.call({"op": "authGoogle", "idToken": "g-good"}, token=None)
        self.assertEqual(status, 200, body)
        token, user = body["token"], body["user"]
        self.assertEqual(len(token), 64)
        self.assertEqual((user["email"], user["display_name"], user["points"], user["fatimid_access"]),
                         ("reader@example.com", "Reader One", 0, "none"))
        self.assertTrue(user["has_google"] and not user["has_apple"])
        self.assertNotIn("google_sub", user)
        # Same Google account again: same user, a second token.
        again = self.call({"op": "authGoogle", "idToken": "g-good"}, token=None)[1]
        self.assertEqual(again["user"]["id"], user["id"])
        self.assertNotEqual(again["token"], token)
        # me works with either header (msbhorizons strips Authorization).
        for header in ("authorization", "x-auth-token"):
            status, me = self.call({"op": "me"}, token=token, token_header=header)
            self.assertEqual((status, me["user"]["id"]), (200, user["id"]))
        self.assertEqual(self.call({"op": "me"}, token=None)[0], 401)
        # Profile.
        status, upd = self.call({"op": "updateProfile", "alias": "  Kaatib   of  Surat ",
                                 "leaderboard_visible": False}, token=token)
        self.assertEqual(status, 200, upd)
        self.assertEqual((upd["user"]["alias"], upd["user"]["leaderboard_visible"], upd["user"]["rank"]),
                         ("Kaatib of Surat", False, None))
        for bad in ("x", "a" * 41, "<b>hi</b>", 5):
            self.assertEqual(self.call({"op": "updateProfile", "alias": bad}, token=token)[0], 400, bad)
        self.assertIsNone(self.call({"op": "updateProfile", "alias": ""}, token=token)[1]["user"]["alias"])
        vis = self.call({"op": "updateProfile", "leaderboard_visible": True}, token=token)[1]["user"]
        self.assertEqual(vis["rank"], 1)
        # Sign out revokes only this token.
        self.assertEqual(self.call({"op": "signOut"}, token=token)[0], 200)
        self.assertEqual(self.call({"op": "me"}, token=token)[0], 401)
        self.assertEqual(self.call({"op": "me"}, token=again["token"])[0], 200)

    def test_21_google_rejections(self):
        for tok, err in (("g-wrong-aud", "google_verify_aud"), ("g-expired", "google_verify_expired"),
                         ("nope", "google_verify_shape")):
            status, body = self.call({"op": "authGoogle", "idToken": tok}, token=None)
            self.assertEqual((status, body["error"]), (401, err), tok)
        self.assertEqual(self.call({"op": "authGoogle", "idToken": ""}, token=None)[0], 400)

    def test_22_apple_sign_in(self):
        status, body = self.call({"op": "authApple", "idToken": self.apple["good"], "name": "Apple Person"},
                                 token=None)
        self.assertEqual(status, 200, body)
        self.assertTrue(body["user"]["has_apple"])
        self.assertEqual(body["user"]["display_name"], "Apple Person")
        # Apple omits the name after the first sign-in: keep the stored one.
        again = self.call({"op": "authApple", "idToken": self.apple["good"]}, token=None)[1]
        self.assertEqual((again["user"]["id"], again["user"]["display_name"]),
                         (body["user"]["id"], "Apple Person"))
        for key, err in (("wrong_aud", "apple_verify_aud"), ("expired", "apple_verify_expired"),
                         ("tampered", "apple_verify_sig"), ("unknown_kid", "apple_verify_kid")):
            status, b = self.call({"op": "authApple", "idToken": self.apple[key]}, token=None)
            self.assertEqual((status, b["error"]), (401, err), key)
        self.assertEqual(self.call({"op": "authApple", "idToken": "a.b"}, token=None)[1]["error"],
                         "apple_verify_shape")

    # ---- engagements + points ----

    def visible_event(self, where):
        rows = self.sql("SELECT id FROM jdv_events WHERE status <> 'removed' AND section = 'general' "
                        f"AND {where} ORDER BY id LIMIT 1")
        self.assertTrue(rows, where)
        return int(rows[0]["id"])

    def engage(self, items, token=PLAIN_TOKEN):
        return self.call({"op": "engage", "items": items}, token=token)

    def points(self, user_id=2):
        return int(self.sql(f"SELECT points FROM jdv_profiles WHERE user_id={user_id}")[0]["points"])

    def test_30_engage_points_once_and_edits(self):
        ev = self.visible_event("category='event' AND date_year < 1900")
        self.assertEqual(self.engage([{"event_id": ev, "kind": "relevance", "score": 4}], token=None)[0], 401)
        status, body = self.engage([
            {"client_id": "r1", "event_id": ev, "kind": "relevance", "score": 4},
            {"client_id": "v1", "event_id": ev, "kind": "verdict", "value": True},
        ])
        self.assertEqual(status, 200, body)
        self.assertEqual([r["points"] for r in body["results"]], [1, 2])
        self.assertEqual((body["points_awarded"], body["user"]["points"]), (3, 3))
        # Change the mark and the verdict: stored, no new points.
        body = self.engage([
            {"client_id": "r2", "event_id": ev, "kind": "relevance", "score": 2},
            {"client_id": "v2", "event_id": ev, "kind": "verdict", "value": False},
        ])[1]
        self.assertEqual(body["points_awarded"], 0)
        # Adding a source later earns the bonus once.
        src = {"title": "Encyclopaedia of Islam", "url": "https://example.org/eoi"}
        self.assertEqual(self.engage([{"event_id": ev, "kind": "verdict", "value": False,
                                       "source": src}])[1]["points_awarded"], 3)
        self.assertEqual(self.engage([{"event_id": ev, "kind": "verdict", "value": False,
                                       "source": src}])[1]["points_awarded"], 0)
        self.assertEqual(self.points(), 6)
        mine = self.call({"op": "myEngagements", "event_id": ev}, token=PLAIN_TOKEN)[1]["items"]
        by = {m["kind"]: m for m in mine}
        self.assertEqual((by["relevance"]["score"], by["relevance"]["points"]), (2, 1))
        self.assertEqual((by["verdict"]["value"], by["verdict"]["source"]["title"], by["verdict"]["points"]),
                         (False, "Encyclopaedia of Islam", 5))
        # The event payload carries the counters, and refresh sees the change.
        e = self.call({"op": "event", "id": ev})[1]["event"]
        self.assertEqual(e["engagement"]["relevance_votes"], 1)
        self.assertEqual(e["engagement"]["relevance_avg"], 2.0)
        self.assertEqual((e["engagement"]["verdict_true"], e["engagement"]["verdict_false"]), (0, 1))
        # A second user's mark averages in.
        self.engage([{"event_id": ev, "kind": "relevance", "score": 5}], token=USER_TOKEN)
        e = self.call({"op": "event", "id": ev})[1]["event"]
        self.assertEqual((e["engagement"]["relevance_votes"], e["engagement"]["relevance_avg"]), (2, 3.5))

    def test_31_item_errors_do_not_sink_the_batch(self):
        ev = self.visible_event("category='event' AND date_year < 1900")
        body = self.engage([
            {"client_id": "bad-1", "event_id": ev, "kind": "relevance", "score": 9},
            {"client_id": "bad-2", "event_id": 999999999, "kind": "relevance", "score": 3},
            {"client_id": "bad-3", "event_id": ev, "kind": "nope"},
            {"client_id": "bad-4", "event_id": ev, "kind": "alt_date",
             "date": {"calendar": "western", "year": 1500, "month": 2, "day": 30, "precision": "day"},
             "source": {"title": "x"}},
            {"client_id": "bad-5", "event_id": ev, "kind": "alt_date",
             "date": {"calendar": "western", "year": 1500, "precision": "year"}},
            {"client_id": "bad-6", "event_id": ev, "kind": "verdict", "value": True,
             "source": {"title": "t", "url": "javascript:alert(1)"}},
            {"client_id": "bad-7", "event_id": ev, "kind": "translation", "lang": "Urdu!", "title": "x"},
            {"client_id": "ok-8", "event_id": ev, "kind": "translation", "lang": "ur", "title": "  عنوان  "},
        ])[1]
        errors = [r.get("error") for r in body["results"]]
        self.assertEqual(errors, ["field:score", "not_found", "field:kind", "field:date", "field:source",
                                  "field:source.url", "field:lang", None])
        self.assertEqual(body["results"][-1]["points"], 5)
        self.assertEqual(self.engage([{"event_id": ev, "kind": "relevance"}] * 51)[0], 400)

    def test_32_alt_dates_comments_caps(self):
        ev = self.visible_event("category='event' AND date_year < 1900 AND jdn IS NOT NULL")
        src = {"title": "Tarikh al-Tabari"}
        hijri = {"calendar": "hijri", "year": 300, "month": 7, "day": 15, "precision": "day"}
        r = self.engage([{"event_id": ev, "kind": "alt_date", "date": hijri, "source": src}])[1]
        self.assertEqual(r["results"][0]["points"], 10)
        # Same date again: no points; a 30th in a 29-day Hijri month is invalid.
        self.assertEqual(self.engage([{"event_id": ev, "kind": "alt_date", "date": hijri,
                                       "source": src}])[1]["points_awarded"], 0)
        bad = dict(hijri, month=2, day=30)
        self.assertEqual(self.engage([{"event_id": ev, "kind": "alt_date", "date": bad,
                                       "source": src}])[1]["results"][0]["error"], "field:date")
        same = self.sql(f"SELECT date_year, date_month, date_day FROM jdv_events WHERE id={ev}")[0]
        same_date = {"calendar": "western", "year": int(same["date_year"]), "month": int(same["date_month"]),
                     "day": int(same["date_day"]), "precision": "day"}
        self.assertEqual(self.engage([{"event_id": ev, "kind": "alt_date", "date": same_date,
                                       "source": src}])[1]["results"][0]["error"], "same_date")
        for y in (1001, 1002):
            self.engage([{"event_id": ev, "kind": "alt_date", "source": src,
                          "date": {"calendar": "western", "year": y, "precision": "year"}}])
        over = self.engage([{"event_id": ev, "kind": "alt_date", "source": src,
                             "date": {"calendar": "western", "year": 1003, "precision": "year"}}])[1]
        self.assertEqual(over["results"][0]["error"], "limit")
        # Comments: a retry with the same client_id lands once; 2 points each
        # up to the 20-a-day cap.
        c = {"client_id": "comment-0001", "event_id": ev, "kind": "comment", "text": "First!\n\n\n\nSecond line"}
        self.assertEqual(self.engage([c])[1]["points_awarded"], 2)
        self.assertEqual(self.engage([c])[1]["points_awarded"], 0)
        got = [self.engage([{"client_id": f"comment-{i:04d}", "event_id": ev, "kind": "comment",
                             "text": f"note {i}"}])[1]["points_awarded"] for i in range(2, 13)]
        self.assertEqual(sum(got), 18)  # 9 more paid, then the cap
        self.assertEqual(got[-2:], [0, 0])
        disc = self.call({"op": "discussion", "event_id": ev, "limit": 5}, token=None)[1]
        self.assertEqual(len(disc["items"]), 5)
        self.assertTrue(disc["more"])
        self.assertEqual(disc["items"][0]["text"], "note 12")
        self.assertNotIn("points", disc["items"][0])
        self.assertNotIn("client_id", disc["items"][0])
        last = disc["items"][-1]["id"]
        rest = self.call({"op": "discussion", "event_id": ev, "limit": 100, "before_id": last}, token=None)[1]
        texts = [i["text"] for i in rest["items"]]
        self.assertEqual(texts[-1], "First!\n\nSecond line")
        self.assertFalse(rest["more"])
        e = self.call({"op": "event", "id": ev})[1]["event"]
        self.assertEqual((e["engagement"]["comments"], e["engagement"]["alt_dates"]), (12, 3))

    def test_33_witness_only_recent(self):
        old = self.visible_event("category='event' AND date_year < 1900")
        recent = self.visible_event("category='event' AND date_year >= YEAR(CURDATE()) - 90")
        self.assertEqual(self.engage([{"event_id": old, "kind": "witness"}])[1]["results"][0]["error"],
                         "not_recent")
        r = self.engage([{"event_id": recent, "kind": "witness",
                          "testimony": "I was in the square that morning."}], token=USER_TOKEN)[1]
        self.assertEqual(r["results"][0]["points"], 10)
        # A re-send replaces the row (the app always sends the full state).
        self.assertEqual(self.engage([{"event_id": recent, "kind": "witness",
                                       "testimony": "I was in the square that morning."}],
                                     token=USER_TOKEN)[1]["points_awarded"], 0)
        e = self.call({"op": "event", "id": recent})[1]["event"]
        self.assertEqual(e["witness_count"], 1)
        disc = self.call({"op": "discussion", "event_id": recent})[1]["items"]
        self.assertEqual((disc[0]["kind"], disc[0]["testimony"]), ("witness", "I was in the square that morning."))
        self.assertIn("author", disc[0])
        # Ledger and profile agree.
        for uid in (1, 2):
            ledger = int(self.sql(f"SELECT COALESCE(SUM(points),0) AS p FROM jdv_points_ledger "
                                  f"WHERE user_id={uid}")[0]["p"])
            self.assertEqual(ledger, self.points(uid))

    def test_34_gated_event_cannot_be_engaged(self):
        gated = self.sql("SELECT id FROM jdv_events WHERE section='fatimid' LIMIT 1")
        self.assertTrue(gated)
        gid = int(gated[0]["id"])
        r = self.engage([{"event_id": gid, "kind": "relevance", "score": 3}])[1]
        self.assertEqual(r["results"][0]["error"], "not_found")
        self.assertEqual(self.call({"op": "discussion", "event_id": gid})[0], 404)
        self.assertEqual(self.call({"op": "myEngagements", "event_id": gid}, token=PLAIN_TOKEN)[0], 404)

    # ---- leaderboard ----

    HIDDEN_TOKEN = "9a" * 32

    def seed_board(self):
        self.sql(
            "DELETE FROM jdv_points_ledger; UPDATE jdv_profiles SET points = 0;"
            "DELETE FROM jdv_leaderboard_cache;"
            "INSERT IGNORE INTO users (id, google_sub, display_name) VALUES "
            "(10,'g-10','Fatema Saifuddin'),(11,'g-11','Husain Ali Bhai'),"
            "(12,'g-12','Hidden Person'),(13,'g-13','Old Timer');"
            f"INSERT IGNORE INTO auth_tokens (token, user_id) VALUES ('{self.HIDDEN_TOKEN}', 12);"
            "INSERT INTO jdv_profiles (user_id, leaderboard_visible) VALUES (10,1),(11,1),(12,0),(13,1),(2,1) "
            "ON DUPLICATE KEY UPDATE leaderboard_visible = VALUES(leaderboard_visible), alias = NULL;"
            "INSERT INTO jdv_points_ledger (user_id, kind, reason, points, created_at) VALUES "
            "(10,'translation','base',50,UTC_TIMESTAMP()),(11,'verdict','base',50,UTC_TIMESTAMP()),"
            "(12,'comment','base',500,UTC_TIMESTAMP()),(13,'comment','base',300,'2000-01-01 00:00:00'),"
            "(2,'relevance','base',5,UTC_TIMESTAMP());"
            "UPDATE jdv_profiles p SET points = (SELECT COALESCE(SUM(points),0) FROM jdv_points_ledger l "
            "WHERE l.user_id = p.user_id);")

    def board(self, token=None, **q):
        status, body = self.call({"op": "leaderboard", **q}, token=token)
        self.assertEqual(status, 200, body)
        return body

    def test_40_leaderboard_all_time(self):
        self.seed_board()
        b = self.board()
        rows = [(r["rank"], r["name"], r["points"]) for r in b["rows"]]
        self.assertEqual(rows, [(1, "Old T.", 300), (2, "Fatema S.", 50), (2, "Husain B.", 50), (4, "Plain", 5)])
        self.assertIsNone(b["me"])
        self.assertNotIn("user_id", b["rows"][0])
        # The caller is marked, and keeps their rank past the limit.
        b = self.board(token=PLAIN_TOKEN, limit=1)
        self.assertEqual(len(b["rows"]), 1)
        self.assertEqual((b["me"]["rank"], b["me"]["points"], b["me"]["visible"]), (4, 5, True))
        self.assertTrue(self.board(token=PLAIN_TOKEN)["rows"][3].get("me"))
        # Hidden: absent, no rank, but sees their own points.
        hid = self.board(token=self.HIDDEN_TOKEN)
        self.assertNotIn("Hidden P.", [r["name"] for r in hid["rows"]])
        self.assertEqual((hid["me"]["rank"], hid["me"]["visible"], hid["me"]["points"]), (None, False, 500))
        # An alias replaces the name.
        self.sql("UPDATE jdv_profiles SET alias = 'Kaatib' WHERE user_id = 10")
        self.assertIn("Kaatib", [r["name"] for r in self.board()["rows"]])
        self.assertEqual(self.call({"op": "leaderboard", "period": "year"})[0], 400)
        self.assertEqual(self.call({"op": "leaderboard", "kind": "nope"})[0], 400)

    def test_41_leaderboard_periods_and_kinds(self):
        self.seed_board()
        week = self.board(period="week")
        self.assertEqual([(r["name"], r["points"]) for r in week["rows"]],
                         [("Fatema S.", 50), ("Husain B.", 50), ("Plain", 5)])
        self.assertTrue(week["since"].endswith("T00:00:00Z"))
        self.assertEqual([r["name"] for r in self.board(period="month", kind="translators")["rows"]],
                         ["Fatema S."])
        self.assertEqual([r["name"] for r in self.board(period="all", kind="discussion")["rows"]], ["Old T."])
        self.assertEqual(self.board(period="week", kind="supporters")["rows"], [])
        me = self.board(token=PLAIN_TOKEN, period="week", kind="verifiers")["me"]
        self.assertEqual((me["rank"], me["points"]), (None, 0))
        # Totals ride along for the badge tier.
        self.assertEqual(week["rows"][0]["total"], 50)

    def test_42_leaderboard_cache(self):
        self.seed_board()
        cfg = self.root / "admin" / "db_config.php"
        text = cfg.read_text()
        cfg.write_text(text.replace("$JADAVIL_LEADERBOARD_TTL = 0;", "$JADAVIL_LEADERBOARD_TTL = 600;"))
        try:
            first = self.board(token=PLAIN_TOKEN)
            self.sql("INSERT INTO jdv_points_ledger (user_id, kind, reason, points, created_at) "
                     "VALUES (2,'relevance','bonus',995,UTC_TIMESTAMP());"
                     "UPDATE jdv_profiles SET points = points + 995 WHERE user_id = 2;")
            second = self.board(token=PLAIN_TOKEN)
            self.assertEqual(second["rows"], first["rows"], "top list comes from the cache")
            self.assertEqual(second["as_of"], first["as_of"])
            self.assertEqual((second["me"]["points"], second["me"]["rank"]), (1000, 1), "own row is live")
        finally:
            cfg.write_text(text)
        self.assertEqual(self.board()["rows"][0]["name"], "Plain")

    def test_43_public_names(self):
        self.seed_board()
        me = self.call({"op": "me"}, token=self.HIDDEN_TOKEN)[1]["user"]
        self.assertEqual(me["public_name"], "Hidden P.")
        ev = self.visible_event("category='event' AND date_year < 1900")
        self.engage([{"client_id": "pubname-1", "event_id": ev, "kind": "comment", "text": "hi"}],
                    token=self.HIDDEN_TOKEN)
        disc = self.call({"op": "discussion", "event_id": ev, "limit": 1})[1]["items"][0]
        self.assertEqual(disc["author"], "Hidden P.")

    # ---- my contributions ----

    def test_50_my_contributions(self):
        self.assertEqual(self.call({"op": "myContributions"}, token=None)[0], 401)
        self.sql("DELETE FROM jdv_points_ledger WHERE user_id = 12; DELETE FROM jdv_engagements WHERE user_id = 12;"
                 "UPDATE jdv_profiles SET points = 0 WHERE user_id = 12;")
        old = self.visible_event("category='event' AND date_year < 1900")
        other = self.visible_event(f"category='event' AND date_year < 1900 AND id <> {old}")
        tok = self.HIDDEN_TOKEN
        self.engage([{"event_id": old, "kind": "relevance", "score": 5},
                     {"event_id": old, "kind": "verdict", "value": True, "source": {"title": "Book"}},
                     {"client_id": "mc-comment-1", "event_id": other, "kind": "comment", "text": "Interesting"}],
                    token=tok)
        status, b = self.call({"op": "myContributions", "limit": 2}, token=tok)
        self.assertEqual(status, 200, b)
        self.assertEqual([i["kind"] for i in b["items"]], ["comment", "verdict"])
        self.assertTrue(b["more"])
        self.assertEqual(b["items"][0]["event"]["id"], other)
        self.assertTrue(b["items"][0]["event"]["available"])
        self.assertEqual((b["items"][1]["points"], b["items"][1]["value"]), (5, True))
        rest = self.call({"op": "myContributions", "before_id": b["items"][-1]["id"]}, token=tok)[1]
        self.assertEqual([i["kind"] for i in rest["items"]], ["relevance"])
        self.assertFalse(rest["more"])
        t = b["totals"]
        self.assertEqual((t["verdict"]["count"], t["verdict"]["points"], t["verdict"]["today"]), (1, 5, 5))
        self.assertEqual((t["comment"]["points"], t["comment"]["cap"]), (2, 20))
        self.assertEqual(b["user"]["points"], 1 + 5 + 2)
        only = self.call({"op": "myContributions", "kind": "relevance"}, token=tok)[1]["items"]
        self.assertEqual([i["kind"] for i in only], ["relevance"])
        self.assertEqual(self.call({"op": "myContributions", "kind": "x"}, token=tok)[0], 400)
        # A gated event keeps the row but hides its title.
        self.sql(f"UPDATE jdv_events SET section='fatimid' WHERE id={other}")
        try:
            gated = self.call({"op": "myContributions", "kind": "comment"}, token=tok)[1]["items"][0]
            self.assertEqual((gated["event"]["title"], gated["event"]["available"]), (None, False))
        finally:
            self.sql(f"UPDATE jdv_events SET section='general' WHERE id={other}")

    # ---- self-regulation (Phase 4) ----

    T10, T11, T13 = "a1" * 32, "a2" * 32, "a3" * 32

    def rules_setup(self):
        """Readers 2, 10, 11, 13 are a month old; 1 is an admin (full weight)."""
        self.seed_board()
        self.sql(f"INSERT IGNORE INTO auth_tokens (token, user_id) VALUES "
                 f"('{self.T10}',10),('{self.T11}',11),('{self.T13}',13);"
                 "INSERT IGNORE INTO jdv_profiles (user_id) VALUES (1);"
                 "UPDATE jdv_profiles SET created_at = NOW() - INTERVAL 30 DAY, points = 0;"
                 "DELETE FROM jdv_points_ledger;")
        return self.visible_event("category='event' AND jdn IS NOT NULL AND id NOT IN "
                                  "(SELECT event_id FROM jdv_engagements)")

    def ev(self, eid):
        return self.call({"op": "event", "id": eid})[1]["event"]

    def say(self, eid, value, token):
        r = self.engage([{"event_id": eid, "kind": "verdict", "value": value}], token=token)[1]
        self.assertTrue(r["results"][0]["ok"], r)

    def test_60_status_from_weighted_verdicts(self):
        eid = self.rules_setup()
        base = self.ev(eid)["status"]
        self.say(eid, True, PLAIN_TOKEN)
        self.assertEqual(self.ev(eid)["status"], base, "one reader is not enough")
        self.say(eid, True, self.T10)
        self.say(eid, True, self.T11)
        e = self.ev(eid)
        self.assertEqual(e["status"], "verified")
        # The client's refresh sees it.
        self.assertIn(eid, self.refresh_all()[0], "refresh carries the new status")
        # A brand-new account barely counts (0.25).
        self.sql("UPDATE jdv_profiles SET created_at = NOW() WHERE user_id = 13")
        self.say(eid, False, self.T13)
        self.assertEqual(self.ev(eid)["status"], "verified")
        # A heavyweight "not true" (admin, weight 5) disputes it.
        self.say(eid, False, USER_TOKEN)
        self.assertEqual(self.ev(eid)["status"], "disputed")
        # An admin override wins over the community.
        self.sql(f"UPDATE jdv_event_rules SET override_status = 'verified' WHERE event_id = {eid}")
        self.say(eid, False, self.T13)
        self.assertEqual(self.ev(eid)["status"], "verified")
        self.sql(f"UPDATE jdv_event_rules SET override_status = NULL WHERE event_id = {eid}")

    def test_61_translation_promotion(self):
        eid = self.rules_setup()
        r = self.engage([{"event_id": eid, "kind": "translation", "lang": "ur", "title": "پہلا ترجمہ"}],
                        token=self.T10)[1]
        self.assertTrue(r["results"][0]["ok"], r)
        props = self.call({"op": "proposals", "event_id": eid}, token=self.T11)[1]
        tr = props["translations"][0]
        self.assertEqual((tr["author"], tr["mine"], tr["shown"], tr["support"]), ("Fatema S.", False, False, 0.0))
        tid = tr["id"]
        self.assertEqual(self.call({"op": "vote", "engagement_id": tid}, token=self.T10)[1]["error"], "own")
        v = self.call({"op": "vote", "engagement_id": tid}, token=self.T11)[1]
        self.assertEqual(v["points"], 1)
        self.assertEqual(self.ev(eid)["translations"], {}, "one vote (weight 1.3) is below 2.0")
        self.call({"op": "vote", "engagement_id": tid}, token=self.T13)
        self.assertEqual(self.ev(eid)["translations"], {"ur": {"title": "پہلا ترجمہ", "summary": None}})
        bonus = self.sql(f"SELECT points FROM jdv_points_ledger WHERE engagement_id = {tid} AND reason = 'promoted'")
        self.assertEqual(int(bonus[0]["points"]), 10)
        # Voting again pays nothing; the author's history excludes voters' points.
        self.assertEqual(self.call({"op": "vote", "engagement_id": tid}, token=self.T13)[1]["points"], 0)
        mine = self.call({"op": "myEngagements", "event_id": eid}, token=self.T10)[1]["items"]
        self.assertEqual(mine[0]["points"], 5 + 10)
        # A better-supported translation replaces it.
        self.engage([{"event_id": eid, "kind": "translation", "lang": "ur", "title": "بہتر ترجمہ"}], token=PLAIN_TOKEN)
        better = [t for t in self.call({"op": "proposals", "event_id": eid})[1]["translations"]
                  if t["title"] == "بہتر ترجمہ"][0]
        for tok in (USER_TOKEN, self.T11):
            self.call({"op": "vote", "engagement_id": better["id"]}, token=tok)
        self.assertEqual(self.ev(eid)["translations"]["ur"]["title"], "بہتر ترجمہ")
        # Withdrawing votes un-promotes.
        for tok in (USER_TOKEN, self.T11):
            self.call({"op": "vote", "engagement_id": better["id"], "value": False}, token=tok)
        self.assertEqual(self.ev(eid)["translations"]["ur"]["title"], "پہلا ترجمہ")

    def test_62_other_date_from_older_apps_is_a_date_correction(self):
        eid = self.rules_setup()
        before = self.ev(eid)
        date = {"calendar": "western", "year": 1111, "precision": "year"}
        self.engage([{"event_id": eid, "kind": "alt_date", "date": date, "source": {"title": "Chronicle A"}}],
                    token=PLAIN_TOKEN)
        self.engage([{"event_id": eid, "kind": "correction", "field": "date", "date": date,
                      "source": {"title": "Chronicle B"}}], token=self.T10)
        self.assertEqual(self.ev(eid)["date"], before["date"], "two proposers (2.6) are below 3.0")
        props = self.call({"op": "proposals", "event_id": eid})[1]["corrections"]
        self.assertEqual(sorted(p["field"] for p in props), ["date", "date"])
        self.assertEqual(len({p["support"] for p in props}), 1, "one date, one group")
        self.assertLess(props[0]["support"], 3.0)
        old = [p for p in props if p["source"]["title"] == "Chronicle A"][0]
        self.call({"op": "vote", "engagement_id": old["id"]}, token=self.T13)
        e = self.ev(eid)
        self.assertEqual(e["status"], before["status"], "a correction is applied, not a dispute")
        self.assertEqual(e["alt_dates"], [])
        self.assertEqual((e["date"]["year"], e["date"]["precision"]), (1111, "year"))
        self.assertEqual(e["corrections"]["date"]["original"]["year"], before["date"]["year"])
        self.assertEqual(sorted(s["title"] for s in e["corrections"]["date"]["sources"]), ["Chronicle A", "Chronicle B"])

    def test_63_flags_hide_comments(self):
        eid = self.rules_setup()
        self.engage([{"client_id": "flagme-0001", "event_id": eid, "kind": "comment", "text": "buy pills"}],
                    token=PLAIN_TOKEN)
        cid = self.call({"op": "discussion", "event_id": eid})[1]["items"][0]["id"]
        self.assertEqual(self.call({"op": "flag", "engagement_id": cid}, token=PLAIN_TOKEN)[1]["error"], "own")
        self.assertEqual(self.call({"op": "flag", "engagement_id": cid, "reason": "nope"}, token=self.T10)[0], 400)
        self.assertFalse(self.call({"op": "flag", "engagement_id": cid}, token=self.T10)[1]["hidden"])
        self.assertFalse(self.call({"op": "flag", "engagement_id": cid, "reason": "abuse"}, token=self.T11)[1]["hidden"])
        self.assertTrue(self.call({"op": "flag", "engagement_id": cid}, token=self.T13)[1]["hidden"])
        self.assertEqual(self.call({"op": "discussion", "event_id": eid})[1]["items"], [])
        self.assertEqual(self.ev(eid)["engagement"]["comments"], 0)
        # Votes only go to translations / other dates.
        self.assertEqual(self.call({"op": "vote", "engagement_id": cid}, token=self.T10)[0], 404)


    # ---- corrections, chronology, grants, recent ----

    def correct(self, eid, token, **item):
        r = self.engage([{"event_id": eid, "kind": "correction", **item}], token=token)[1]
        return r["results"][0]

    def corrections(self, eid, token=None):
        return self.call({"op": "proposals", "event_id": eid}, token=token)[1]["corrections"]

    def test_64_title_corrections_apply_and_revert(self):
        eid = self.rules_setup()
        old = self.ev(eid)["title"]
        src = {"title": "Encyclopaedia of Islam", "url": "https://example.org/eoi"}
        self.assertEqual(self.correct(eid, PLAIN_TOKEN, field="title", title="A better title")["error"], "field:source")
        self.assertEqual(self.correct(eid, PLAIN_TOKEN, field="title", title=old, source=src)["error"], "same_value")
        self.assertEqual(self.correct(eid, PLAIN_TOKEN, field="colour", source=src)["error"], "field:field")
        r = self.correct(eid, PLAIN_TOKEN, field="title", title="A better title", source=src)
        self.assertEqual((r["ok"], r["points"]), (True, 5), r)
        # The same value written differently joins the same group.
        self.assertTrue(self.correct(eid, self.T10, field="title", title="  a BETTER   title ", source=src)["ok"])
        self.assertEqual(self.ev(eid)["title"], old, "2.6 is below 3.0")
        props = self.corrections(eid, token=self.T11)
        self.assertEqual(len(props), 2)
        self.assertEqual(props[0]["support"], props[1]["support"])
        self.assertFalse(props[0]["applied"])
        first = [p for p in props if p["value"]["title"] == "A better title"][0]
        self.call({"op": "vote", "engagement_id": first["id"]}, token=self.T11)
        e = self.ev(eid)
        self.assertEqual(e["title"], "A better title", "applied to the event itself")
        self.assertEqual(e["corrections"]["title"]["original"], old)
        self.assertIn(eid, self.refresh_all()[0], "refresh carries it")
        applied = self.sql(f"SELECT user_id, points FROM jdv_points_ledger WHERE reason = 'applied' AND event_id = {eid}")
        self.assertEqual(sorted((int(a["user_id"]), int(a["points"])) for a in applied), [(2, 15), (10, 15)])
        self.assertTrue(all(p["applied"] for p in self.corrections(eid)))
        # Search finds the new title.
        found = self.call({"op": "search", "q": "better title", "calendar": "western"})[1]["events"]
        self.assertIn(eid, [x["id"] for x in found])
        # An editor rejects the first proposal: its support (and its voter) goes, the original comes back.
        self.admin("jadavil_corrections.php", {"id": first["id"], "decision": "reject", "note": "no such source"})
        e = self.ev(eid)
        self.assertEqual((e["title"], dict(e["corrections"])), (old, {}))
        # Accepting the other one applies it on its own.
        second = [p for p in self.corrections(eid) if p["id"] != first["id"]][0]
        self.admin("jadavil_corrections.php", {"id": second["id"], "decision": "accept", "note": ""})
        e = self.ev(eid)
        self.assertEqual(e["title"], "a BETTER title")
        self.assertTrue(e["corrections"]["title"]["by_admin"])
        status, html = self.admin("jadavil_corrections.php", query="?view=all")
        self.assertIn("a BETTER title", html)
        # Clearing both decisions: back to the readers (1.3 + 1.3 + 1.3 passes again).
        for p in (first, second):
            self.admin("jadavil_corrections.php", {"id": p["id"], "decision": "clear", "note": ""})
        self.assertEqual(self.ev(eid)["title"], "A better title")
        self.assertEqual(self.log_actions()[-4:], ["proposal.reject", "proposal.accept", "proposal.clear", "proposal.clear"])

    def test_65_date_and_place_corrections(self):
        eid = self.rules_setup()
        before = self.ev(eid)
        new = {"calendar": "hijri", "year": 362, "month": 9, "day": 7, "precision": "day"}
        for tok in (PLAIN_TOKEN, self.T10, self.T11):
            self.assertTrue(self.correct(eid, tok, field="date", date=new, source={"title": "Itti'az"})["ok"])
        e = self.ev(eid)
        self.assertEqual(e["date"]["hijri"], {"y": 362, "m": 9, "d": 7})
        self.assertEqual(e["date"]["calendar_origin"], "hijri")
        self.assertEqual(e["corrections"]["date"]["original"]["jdn"], before["date"]["jdn"])
        # The event moved to its corrected day.
        h = self.call({"op": "today", "basis": "hijri", "month": 9, "day": 7})[1]["events"]
        self.assertIn(eid, [x["id"] for x in h])
        # Observances have no date to correct.
        obs = self.visible_event("recurring = 1")
        self.assertEqual(self.correct(obs, PLAIN_TOKEN, field="date", date=new, source={"title": "x"})["error"], "not_dated")

        # Adding a missing place: no source needed; the region comes from the country.
        pid = self.visible_event(f"category = 'event' AND id <> {eid} AND id NOT IN (SELECT event_id FROM jdv_engagements)")
        self.sql(f"UPDATE jdv_events SET place_id = NULL, needs_location = 1 WHERE id = {pid}")
        self.assertTrue(self.ev(pid)["needs_location"])
        for tok in (PLAIN_TOKEN, self.T10, self.T11):
            self.assertTrue(self.correct(pid, tok, field="place", place={"name": "Cairo", "country": "Egypt"})["ok"])
        e = self.ev(pid)
        self.assertFalse(e["needs_location"])
        self.assertEqual((e["place"]["name"], e["place"]["country"], e["place"]["region"]), ("Cairo", "Egypt", "Africa"))
        self.assertIsNone(e["corrections"]["place"]["original"])
        self.assertEqual(self.correct(pid, PLAIN_TOKEN, field="place", place={"name": "cairo", "country": "Egypt"})["error"],
                         "same_value")
        # My contributions shows the proposal.
        mine = self.call({"op": "myContributions", "kind": "correction"}, token=PLAIN_TOKEN)[1]
        self.assertEqual({i["field"] for i in mine["items"] if i["event"]["id"] in (eid, pid)}, {"date", "place"})
        self.assertGreaterEqual(mine["totals"]["correction"]["count"], 2)

    def test_66_chronology_topics_people_and_story_links(self):
        self.rules_setup()
        # Topics come from the candidates' linked pages (not people, not places).
        r = self.call({"op": "rebuildTopics", "limit": 2000})[1]
        self.assertGreater(r["topics"], 0, r)
        self.assertEqual(self.call({"op": "rebuildTopics"}, token=PLAIN_TOKEN)[0], 403)
        places = self.sql("SELECT COUNT(*) AS n FROM jdv_topics t JOIN jdv_places p ON p.name = t.title")
        self.assertEqual(int(places[0]["n"]), 0, "places are not topics")
        ids = [int(x["id"]) for x in self.sql(
            "SELECT id FROM jdv_events WHERE status <> 'removed' AND section = 'general' AND jdn IS NOT NULL "
            "AND recurring = 0 ORDER BY jdn LIMIT 4")]
        self.sql("INSERT INTO jdv_topics (topic_key, title, description) VALUES (SHA1('t:test war'), 'Test War', 'a war');"
                 + "".join(f"INSERT INTO jdv_event_topics (event_id, topic_id) SELECT {i}, id FROM jdv_topics "
                           f"WHERE title = 'Test War';" for i in ids[:3]))
        ch = self.call({"op": "chronology", "event_id": ids[1], "per_side": 1})[1]
        war = [t for t in ch["threads"] if t["title"] == "Test War"][0]
        self.assertEqual((war["kind"], war["total"], war["position"]), ("topic", 3, 1))
        self.assertEqual([x["id"] for x in war["events"]], ids[:3], "in time order, one each side")
        full = self.call({"op": "thread", "kind": "topic", "id": war["id"]})[1]
        self.assertEqual([x["id"] for x in full["events"]], ids[:3])
        # People: everyone sharing a person.
        self.sql("INSERT INTO jdv_people (person_key, name) VALUES (SHA1('name:test person'), 'Test Person');"
                 + "".join(f"INSERT INTO jdv_event_people (event_id, person_id) SELECT {i}, id FROM jdv_people "
                           f"WHERE name = 'Test Person';" for i in (ids[0], ids[3])))
        ch = self.call({"op": "chronology", "event_id": ids[3]})[1]
        person = [t for t in ch["threads"] if t["kind"] == "person" and t["title"] == "Test Person"][0]
        self.assertEqual(([x["id"] for x in person["events"]], person["position"]), ([ids[0], ids[3]], 1))
        # Story links: readers join events; 2.0 shows the link.
        link = lambda tok, a, b: self.engage([{"event_id": a, "kind": "link", "target_id": b}], token=tok)[1]["results"][0]
        self.assertEqual(link(PLAIN_TOKEN, ids[0], ids[0])["error"], "same_event")
        self.assertEqual(link(PLAIN_TOKEN, ids[0], 99999999)["error"], "not_found")
        self.assertTrue(link(PLAIN_TOKEN, ids[0], ids[2])["ok"])
        readers = lambda e: [t for t in self.call({"op": "chronology", "event_id": e})[1]["threads"] if t["kind"] == "readers"]
        self.assertEqual(readers(ids[0]), [], "1.3 is below 2.0")
        # Proposed from the other side, the same pair.
        self.assertTrue(link(self.T10, ids[2], ids[0])["ok"])
        self.assertEqual([x["id"] for x in readers(ids[2])[0]["events"]], [ids[0], ids[2]])
        props = self.call({"op": "proposals", "event_id": ids[0]}, token=self.T11)[1]["links"]
        self.assertTrue(props and all(p["shown"] for p in props))
        self.assertEqual({p["event"]["id"] for p in props}, {ids[2]})
        # A chain: ids[2] -> ids[3] accepted by an editor joins the story.
        self.assertTrue(link(self.T11, ids[2], ids[3])["ok"])
        lid = self.engagement_id(11, ids[2], "link")
        self.admin("jadavil_corrections.php", {"id": lid, "decision": "accept", "note": ""}, query="?tab=links")
        self.assertEqual([x["id"] for x in readers(ids[0])[0]["events"]], [ids[0], ids[2], ids[3]])
        st, html = self.admin("jadavil_corrections.php", query="?tab=links")
        self.assertIn("yes (", html)
        full = self.call({"op": "thread", "kind": "readers", "id": ids[3]})[1]
        self.assertEqual(full["total"], 3)
        # Rejecting both proposals of the first pair breaks it.
        for uid in (2, 10):
            gid = int(self.sql(f"SELECT id FROM jdv_engagements WHERE user_id = {uid} AND kind = 'link' "
                               f"AND event_id IN ({ids[0]}, {ids[2]}) ORDER BY id LIMIT 1")[0]["id"])
            self.admin("jadavil_corrections.php", {"id": gid, "decision": "reject", "note": ""}, query="?tab=links")
        self.assertEqual(readers(ids[0]), [])
        self.assertEqual(self.call({"op": "thread", "kind": "nope", "id": 1})[0], 400)
        self.assertEqual(self.call({"op": "chronology", "event_id": 99999999})[0], 404)

    def test_66a_source_threads_and_nearby(self):
        self.rules_setup()
        ids = [int(x["id"]) for x in self.sql(
            "SELECT id FROM jdv_events WHERE status <> 'removed' AND section = 'general' AND jdn IS NOT NULL "
            "AND recurring = 0 ORDER BY jdn LIMIT 5")]
        # Four events from one book (one gated), one from a parsed document.
        self.sql("".join(
            f"INSERT INTO jdv_sources (event_id, ord, kind, title, work, author) "
            f"VALUES ({i}, 90, 'book', 'عيون الأخبار', 'Uyun al-Akhbar', 'Idris Imaduddin');" for i in ids[:4])
            + f"INSERT INTO jdv_sources (event_id, ord, kind, title) VALUES ({ids[4]}, 90, 'document', 'notes.xlsx');"
            + f"UPDATE jdv_events SET section = 'fatimid' WHERE id = {ids[3]};")
        r = self.call({"op": "rebuildTopics", "limit": 2000})[1]
        self.assertGreaterEqual(r["sources"], 5, r)
        old = self.call({"op": "chronology", "event_id": ids[1], "per_side": 1})[1]
        self.assertEqual([t for t in old["threads"] if t["kind"] == "source"], [], "older apps don't get them")
        ch = self.call({"op": "chronology", "event_id": ids[1], "per_side": 1, "with_sources": True})[1]
        book = [t for t in ch["threads"] if t["kind"] == "source"]
        self.assertEqual(len(book), 1, ch)
        b = book[0]
        self.assertEqual((b["title"], b["subtitle"]), ("Uyun al-Akhbar", "عيون الأخبار · Idris Imaduddin"))
        self.assertEqual((b["total"], b["position"]), (3, 1), "the gated event is left out")
        self.assertEqual([x["id"] for x in b["events"]], ids[:3])
        full = self.call({"op": "thread", "kind": "source", "id": b["id"], "around": ids[2]})[1]
        self.assertEqual(([x["id"] for x in full["events"]], full["offset"]), (ids[:3], 0))
        self.assertEqual(self.call({"op": "thread", "kind": "source", "id": 99999999})[0], 404)
        # One event alone is no thread.
        self.assertEqual([t for t in self.call({"op": "chronology", "event_id": ids[4], "with_sources": True})[1]["threads"]
                          if t["kind"] == "source"], [])

        # nearby: the day before / same day / day after, by JDN.
        a, b2, c = ids[0], ids[1], ids[2]
        jdn = int(self.sql(f"SELECT jdn FROM jdv_events WHERE id = {a}")[0]["jdn"])
        self.sql(f"UPDATE jdv_events SET date_precision = 'day' WHERE id = {a};"
                 f"UPDATE jdv_events SET jdn = {jdn + 1}, date_precision = 'day' WHERE id = {b2};"
                 f"UPDATE jdv_events SET jdn = {jdn}, date_precision = 'day' WHERE id = {c};")
        nb = lambda e, st: self.call({"op": "nearby", "event_id": e, "step": st})[1]
        self.assertEqual(nb(a, 1)["unit"], "day")
        self.assertIn(b2, [x["id"] for x in nb(a, 1)["events"]])
        self.assertIn(c, [x["id"] for x in nb(a, 0)["events"]])
        self.assertNotIn(a, [x["id"] for x in nb(a, 0)["events"]], "not itself")
        self.assertIn(a, [x["id"] for x in nb(b2, -1)["events"]])
        self.assertEqual(self.call({"op": "nearby", "event_id": a, "step": 2})[0], 400)
        # A year-precise event looks at years instead.
        self.sql(f"UPDATE jdv_events SET date_precision = 'year' WHERE id = {a}")
        self.assertEqual(nb(a, 0)["unit"], "year")

    def test_67_admin_grants_points(self):
        self.rules_setup()
        before = self.points(2)
        st, html = self.admin("jadavil_readers.php", {"action": "grant", "user_id": 2, "points": 250,
                                                      "note": "The Ramadaniyya index sheet"}, query="?id=2")
        self.assertIn("Gave 250 point(s).", html)
        self.assertIn("The Ramadaniyya index sheet", html)
        self.assertEqual(self.points(2), before + 250)
        st, html = self.admin("jadavil_readers.php", {"action": "grant", "user_id": 2, "points": 5, "note": ""}, query="?id=2")
        self.assertIn("Not given", html)
        self.assertEqual(self.points(2), before + 250)
        mine = self.call({"op": "myContributions"}, token=PLAIN_TOKEN)[1]
        self.assertEqual((mine["grants"][0]["points"], mine["grants"][0]["note"], mine["grants_total"]),
                         (250, "The Ramadaniyya index sheet", 250))
        self.assertEqual(mine["user"]["points"], before + 250)
        led = self.sql("SELECT kind, reason FROM jdv_points_ledger WHERE user_id = 2 AND kind = 'grant'")
        self.assertEqual(led[0]["reason"][:6], "grant:")
        self.assertIn("reader.grant", self.log_actions())

    def test_68_recent_events(self):
        self.rules_setup()
        import datetime
        year = datetime.date.today().year
        ids = [int(x["id"]) for x in self.sql("SELECT id FROM jdv_events WHERE status <> 'removed' "
                                              "AND section = 'general' AND recurring = 0 AND jdn IS NOT NULL "
                                              "AND date_year >= " + str(year - 100))]
        st, r = self.call({"op": "recent", "limit": 300}, token=None)
        self.assertEqual(st, 200, r)
        self.assertEqual(r["from_year"], year - 100)
        got = [e["id"] for e in r["events"]]
        self.assertTrue(got, "the fixture day has events from the last century")
        self.assertEqual(sorted(got), sorted(ids))
        self.assertTrue(all(e["date"]["year"] >= year - 100 and not e["date"]["recurring"] for e in r["events"]))
        rel = [e["relevance"] for e in r["events"]]
        self.assertEqual(rel, sorted(rel, reverse=True))

    # ---- admin pages (Phase 4) ----

    def admin(self, page, form=None, *, auth=True, csrf=True, query=""):
        """GET (or POST `form` to) horizons/admin/<page>; returns (status, html)."""
        if not hasattr(self, "_jar"):
            self._jar = http.cookiejar.CookieJar()
        opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self._jar))
        url = f"http://127.0.0.1:{self.port}/admin/{page}{query}"
        headers = {}
        if auth:
            headers["Authorization"] = "Basic " + base64.b64encode(b"keeper:pw").decode()
        data = None
        if form is not None:
            form = list(form.items()) if isinstance(form, dict) else list(form)
            if csrf:
                html = self.admin(page, query=query)[1]
                m = re.search(r'name="csrf" value="([0-9a-f]+)"', html)
                assert m, html[-1500:]
                form.append(("csrf", m.group(1)))
            data = urllib.parse.urlencode(form).encode()
        req = urllib.request.Request(url, data=data, headers=headers)
        try:
            with opener.open(req, timeout=60) as r:
                return r.status, r.read().decode()
        except urllib.error.HTTPError as e:
            body = e.read().decode()
            e.close()
            return e.code, body

    def engagement_id(self, uid, eid, kind):
        return int(self.sql(f"SELECT id FROM jdv_engagements WHERE user_id = {uid} AND event_id = {eid} "
                            f"AND kind = '{kind}' ORDER BY id DESC LIMIT 1")[0]["id"])

    def log_actions(self):
        return [r["action"] for r in self.sql("SELECT action FROM jdv_admin_log ORDER BY id")]

    def test_69_people_and_places_picked_or_suggested(self):
        eid = self.rules_setup()
        # A known person, on another (general) event, and one only on a gated event.
        other = self.visible_event(f"id <> {eid}")
        gated = self.visible_event(f"id NOT IN ({eid}, {other})")
        self.sql("INSERT INTO jdv_people (person_key, name, description) VALUES (SHA1('name:al-muizz'), 'Al-Muizz', 'caliph');"
                 "INSERT INTO jdv_people (person_key, name) VALUES (SHA1('name:hidden one'), 'Hidden One');"
                 f"INSERT INTO jdv_event_people (event_id, person_id) SELECT {other}, id FROM jdv_people WHERE name = 'Al-Muizz';"
                 f"INSERT INTO jdv_event_people (event_id, person_id) SELECT {gated}, id FROM jdv_people WHERE name = 'Hidden One';"
                 f"UPDATE jdv_events SET section = 'fatimid' WHERE id = {gated}")
        muizz = int(self.sql("SELECT id FROM jdv_people WHERE name = 'Al-Muizz'")[0]["id"])
        hidden = int(self.sql("SELECT id FROM jdv_people WHERE name = 'Hidden One'")[0]["id"])
        found = self.call({"op": "people", "q": "muiz"})[1]["people"]
        self.assertEqual([(p["id"], p["events"]) for p in found], [(muizz, 1)])
        self.assertEqual(self.call({"op": "people", "q": "hidden"})[1]["people"], [], "gated people are not offered")
        self.assertEqual(self.call({"op": "people"})[0], 400)

        person = lambda tok, **p: self.correct(eid, tok, field="person", person=p)
        self.assertEqual(person(PLAIN_TOKEN, id=hidden)["error"], "field:person.id")
        # Picked from the search, by three readers: on the event, marked as added.
        for tok in (PLAIN_TOKEN, self.T10):
            self.assertTrue(person(tok, id=muizz)["ok"])
        self.assertNotIn(muizz, [p["id"] for p in self.ev(eid)["people"]], "2.6 is below 3")
        # Typed as a new name that is the known person: the same proposal group.
        self.assertTrue(person(self.T11, name="al-muizz")["ok"])
        people = {p["id"]: p for p in self.ev(eid)["people"]}
        self.assertIn(muizz, people)
        self.assertFalse(people[muizz]["added"]["by_admin"])
        self.assertEqual(person(PLAIN_TOKEN, name="Al-Muizz")["error"], "same_value")
        # A new person nobody knew: an editor accepts one proposal.
        self.assertTrue(person(PLAIN_TOKEN, name="Jawhar  al-Siqilli", description="general")["ok"])
        props = [c for c in self.corrections(eid) if c["field"] == "person"]
        jaw = [c for c in props if c["value"].get("name") == "Jawhar al-Siqilli"][0]
        self.assertNotIn("person_id", jaw["value"])
        self.admin("jadavil_corrections.php", {"id": jaw["id"], "decision": "accept", "note": ""})
        people = {p["name"]: p for p in self.ev(eid)["people"]}
        self.assertTrue(people["Jawhar al-Siqilli"]["added"]["by_admin"])
        self.assertEqual(people["Jawhar al-Siqilli"]["description"], "general")
        # Now known: the search finds them.
        self.assertEqual([p["name"] for p in self.call({"op": "people", "q": "jawhar"})[1]["people"]], ["Jawhar al-Siqilli"])
        # Rejecting takes them off again; seed people are never touched.
        seed = [p["id"] for p in self.ev(eid)["people"] if "added" not in p]
        self.admin("jadavil_corrections.php", {"id": jaw["id"], "decision": "reject", "note": "not there"})
        names = [p["name"] for p in self.ev(eid)["people"]]
        self.assertNotIn("Jawhar al-Siqilli", names)
        self.assertEqual([p["id"] for p in self.ev(eid)["people"] if "added" not in p], seed)
        # One reader, at most 10 people per event.
        for i in range(9):
            self.assertTrue(person(self.T10, name=f"Someone {i}")["ok"])
        self.assertEqual(person(self.T10, name="One too many")["error"], "limit")
        # The local key follows the pick.
        mine = self.call({"op": "myEngagements", "event_id": eid}, token=PLAIN_TOKEN)[1]["items"]
        self.assertIn(f"person:{muizz}", [m.get("ukey") for m in mine])
        self.assertIn("person:n:jawhar al-siqilli", [m.get("ukey") for m in mine])

        # Places: pick a known one, or a new one (a known name + country is that place).
        pl = self.ev(other)["place"]
        found = self.call({"op": "places", "q": pl["name"]})[1]["places"]
        self.assertIn(pl["id"], [p["id"] for p in found])
        self.assertIn("events", found[0])
        target = self.visible_event(f"category = 'event' AND id NOT IN ({eid}, {other}, {gated}) "
                                    "AND id NOT IN (SELECT event_id FROM jdv_engagements)")
        self.sql(f"UPDATE jdv_events SET place_id = NULL, needs_location = 1 WHERE id = {target}")
        place = lambda tok, **p: self.correct(target, tok, field="place", place=p)
        self.assertTrue(place(PLAIN_TOKEN, id=pl["id"])["ok"])
        self.assertTrue(place(self.T10, id=pl["id"])["ok"])
        self.assertTrue(place(self.T11, name=pl["name"], **({"country": pl["country"]} if pl["country"] else {}))["ok"])
        e = self.ev(target)
        self.assertEqual(e["place"]["id"], pl["id"], "the same jdv_places row")
        self.assertEqual(place(PLAIN_TOKEN, id=pl["id"])["error"], "same_value")
        self.assertEqual(place(PLAIN_TOKEN, id=99999999)["error"], "field:place.id")

    def test_69a_fixing_and_withdrawing_proposals(self):
        eid = self.rules_setup()
        person = lambda tok, **p: self.correct(eid, tok, field="person", person=p)
        mine = lambda tok: [c for c in self.corrections(eid, token=tok) if c["field"] == "person" and c["mine"]]

        # A reader fixes their own misspelling in place: same row, no new points.
        self.assertTrue(person(self.T10, name="Jawhar al-Siqqili")["ok"])
        before = self.points(10)
        p = mine(self.T10)[0]
        r = self.correct(eid, self.T10, field="person", person={"name": "Jawhar al-Siqilli"}, replaces=p["id"])
        self.assertTrue(r["ok"], r)
        self.assertEqual(r["points"], 0)
        self.assertEqual(self.points(10), before)
        fixed = mine(self.T10)
        self.assertEqual([(c["id"], c["value"]["name"]) for c in fixed], [(p["id"], "Jawhar al-Siqilli")])
        items = self.call({"op": "myEngagements", "event_id": eid}, token=self.T10)[1]["items"]
        self.assertIn("person:n:jawhar al-siqilli", [i.get("ukey") for i in items])
        # Not someone else's, and not into another field.
        self.assertEqual(self.correct(eid, PLAIN_TOKEN, field="person", person={"name": "X Y"}, replaces=p["id"])["error"],
                         "not_found")
        self.assertEqual(self.correct(eid, self.T10, field="title", title="A new title",
                                      source={"title": "s"}, replaces=p["id"])["error"], "field_changed")

        # Withdraw: the row and its points go; proposing again earns them again.
        self.assertTrue(person(self.T11, name="Someone Else")["ok"])
        sid = mine(self.T11)[0]["id"]
        with_it = self.points(11)
        st, w = self.call({"op": "withdraw", "engagement_id": sid}, token=self.T11)
        self.assertEqual((st, w["withdrawn"], w["points"]), (200, True, -5), w)
        self.assertEqual(self.points(11), with_it - 5)
        self.assertEqual(mine(self.T11), [])
        self.assertEqual(self.call({"op": "withdraw", "engagement_id": p["id"]}, token=self.T11)[0], 404, "not yours")
        self.assertTrue(person(self.T11, name="Someone Else")["ok"])
        self.assertEqual(self.points(11), with_it)

        # Three readers misspell the same new person: it is applied, misspelled.
        for tok in (PLAIN_TOKEN, self.T10, self.T13):
            self.assertTrue(person(tok, name="Badr al-Jamalli")["ok"])
        self.assertIn("Badr al-Jamalli", [x["name"] for x in self.ev(eid)["people"]])
        typo_id = int(self.sql("SELECT id FROM jdv_people WHERE name = 'Badr al-Jamalli'")[0]["id"])
        badr = [c for c in self.corrections(eid) if c["value"].get("name") == "Badr al-Jamalli"]
        self.assertEqual(len(badr), 3)
        # Applied: readers can't withdraw it any more.
        self.assertEqual(self.call({"op": "withdraw", "engagement_id": 0}, token=PLAIN_TOKEN)[1]["error"],
                         "field:engagement_id")
        own = [c for c in self.corrections(eid, token=PLAIN_TOKEN) if c["mine"] and c["value"].get("name") == "Badr al-Jamalli"][0]
        st, w = self.call({"op": "withdraw", "engagement_id": own["id"]}, token=PLAIN_TOKEN)
        self.assertEqual((st, w["error"]), (409, "applied"))
        # The editor fixes the spelling once: all three proposals follow, the
        # event shows the right name, and the misspelled person is gone.
        self.admin("jadavil_corrections.php", {"action": "edit", "id": badr[0]["id"],
                                               "name": "Badr al-Jamali", "description": "vizier"})
        names = [x["name"] for x in self.ev(eid)["people"]]
        self.assertIn("Badr al-Jamali", names)
        self.assertNotIn("Badr al-Jamalli", names)
        fixed = [c for c in self.corrections(eid) if c["value"].get("name") == "Badr al-Jamali"]
        self.assertEqual((len(fixed), {c["value"].get("description") for c in fixed}), (3, {"vizier"}))
        self.assertTrue(all(c["applied"] for c in fixed))
        self.assertEqual(self.sql(f"SELECT id FROM jdv_people WHERE id = {typo_id}"), [])
        self.assertEqual(self.log_actions()[-1], "proposal.edit")
        # Titles are edited the same way.
        other = self.visible_event(f"id <> {eid} AND category = 'event'")
        self.assertTrue(self.correct(other, self.T11, field="title", title="Another better title",
                                     source={"title": "s"})["ok"])
        title_id = [c for c in self.corrections(other, token=self.T11) if c["mine"]][0]["id"]
        self.admin("jadavil_corrections.php", {"action": "edit", "id": title_id, "title": "Another, better title"})
        self.assertEqual([c["value"]["title"] for c in self.corrections(other) if c["id"] == title_id],
                         ["Another, better title"])

    def test_70_admin_pages_need_the_password(self):
        status, body = self.admin("jadavil.php", auth=False)
        self.assertEqual(status, 403)
        self.assertIn("TRUST_HTACCESS", body)
        for page in ("jadavil.php", "jadavil_candidates.php", "jadavil_reports.php",
                     "jadavil_events.php", "jadavil_readers.php"):
            status, body = self.admin(page)
            self.assertEqual(status, 200, page)
            self.assertIn("Jadavil · Admin", body)
            self.assertNotIn("Warning", body, page)
            self.assertNotIn("Fatal", body, page)
        # A post without the form token changes nothing.
        status, _ = self.admin("jadavil_reports.php", {"action": "hide", "ids[]": "1"}, csrf=False)
        self.assertEqual(status, 400)

    def test_71_admin_seed_queue(self):
        picked = [copy.deepcopy(r) for r in self.rows if r["category"] == "event"][:3]
        for i, r in enumerate(picked):
            r["external_id"] = f"admin-queue:{i}"
        self.submit(picked)
        ids = [int(r["id"]) for r in self.sql(
            "SELECT id FROM jdv_seed_candidates WHERE external_id LIKE 'admin-queue:%' AND status = 'new' "
            "AND jdn IS NOT NULL ORDER BY id")]
        self.assertEqual(len(ids), 3)
        status, html = self.admin("jadavil_candidates.php", query="?month=12&day=26")
        self.assertEqual(status, 200)
        self.assertIn(f'value="{ids[0]}"', html)
        # Place by hand.
        self.sql(f"UPDATE jdv_seed_candidates SET needs_location = 1, place_name = NULL WHERE id = {ids[2]}")
        self.admin("jadavil_candidates.php", {"action": "place", "id": ids[2], "place_name": "Mandu",
                                              "place_country": "India", "place_area": ""})
        c = self.sql(f"SELECT place_name, needs_location, place_method FROM jdv_seed_candidates WHERE id = {ids[2]}")[0]
        self.assertEqual((c["place_name"], int(c["needs_location"]), c["place_method"]), ("Mandu", 0, "admin"))
        # Publish one as pending, one as verified; reject the third.
        self.admin("jadavil_candidates.php", [("action", "publish"), ("ids[]", ids[0])])
        status, html = self.admin("jadavil_candidates.php",
                                  [("action", "publish_verified"), ("ids[]", ids[1])])
        self.assertIn("Published as verified 1.", html, "flash after the redirect")
        self.admin("jadavil_candidates.php", [("action", "reject"), ("ids[]", ids[2])])
        rows = {int(r["id"]): r for r in self.sql(
            "SELECT c.id, c.status, e.status AS ev FROM jdv_seed_candidates c "
            f"LEFT JOIN jdv_events e ON e.id = c.merged_into WHERE c.id IN ({','.join(map(str, ids))})")}
        self.assertEqual(rows[ids[0]]["status"], "seeded")
        self.assertEqual(rows[ids[0]]["ev"], "verified", "published means verified")
        self.assertEqual((rows[ids[1]]["status"], rows[ids[1]]["ev"]), ("seeded", "verified"))
        self.assertEqual(rows[ids[2]]["status"], "rejected")
        log = self.log_actions()
        for a in ("candidate.place", "candidates.publish", "candidates.publish_verified", "candidates.reject"):
            self.assertIn(a, log)

    def test_72_admin_reports_and_clawback(self):
        eid = self.rules_setup()
        r = self.engage([{"event_id": eid, "kind": "comment", "client_id": "c0ffee00-0000-4000-8000-00000000spam", "text": "buy now"}],
                        token=self.T10)[1]
        self.assertTrue(r["results"][0]["ok"], r)
        gid = self.engagement_id(10, eid, "comment")
        self.assertEqual(self.call({"op": "flag", "engagement_id": gid, "reason": "spam"},
                                   token=PLAIN_TOKEN)[1]["hidden"], False)
        before = int(self.sql("SELECT points FROM jdv_profiles WHERE user_id = 10")[0]["points"])
        status, html = self.admin("jadavil_reports.php")
        self.assertIn("buy now", html)
        self.admin("jadavil_reports.php", [("action", "hide_clawback"), ("ids[]", gid)])
        after = int(self.sql("SELECT points FROM jdv_profiles WHERE user_id = 10")[0]["points"])
        self.assertEqual(after, before - 2)
        texts = [i.get("text") for i in self.call({"op": "discussion", "event_id": eid})[1]["items"]]
        self.assertNotIn("buy now", texts)
        # Twice takes nothing more.
        self.admin("jadavil_reports.php", [("action", "hide_clawback"), ("ids[]", gid)])
        self.assertEqual(int(self.sql("SELECT points FROM jdv_profiles WHERE user_id = 10")[0]["points"]), after)
        self.assertEqual(self.engage_stats(eid), 0)
        # Restore clears the reports.
        self.admin("jadavil_reports.php", [("action", "restore"), ("ids[]", gid)])
        texts = [i.get("text") for i in self.call({"op": "discussion", "event_id": eid})[1]["items"]]
        self.assertIn("buy now", texts)
        self.assertEqual(int(self.sql(f"SELECT COUNT(*) AS n FROM jdv_flags WHERE engagement_id = {gid} "
                                      "AND cleared = 0")[0]["n"]), 0)
        self.assertEqual(self.engage_stats(eid), 1)

    def engage_stats(self, eid):
        return self.ev(eid)["engagement"]["comments"]

    def test_73_admin_override(self):
        eid = self.rules_setup()
        self.say(eid, True, PLAIN_TOKEN)
        self.admin("jadavil_events.php", {"id": eid, "status": "verified", "note": "checked in two chronicles"},
                   query=f"?q={eid}")
        self.assertEqual(self.ev(eid)["status"], "verified")
        status, html = self.admin("jadavil_events.php", query="?view=overridden")
        self.assertIn("checked in two chronicles", html)
        # The community cannot move it while overridden.
        self.say(eid, False, USER_TOKEN)
        self.assertEqual(self.ev(eid)["status"], "verified")
        # Remove: gone from reads, tombstoned in refresh.
        self.admin("jadavil_events.php", {"id": eid, "status": "removed", "note": ""}, query=f"?q={eid}")
        self.assertEqual(self.call({"op": "event", "id": eid})[0], 404)
        self.assertIn(eid, self.refresh_all()[1])
        # Clear: back, and the community decides (the admin's 'not true' disputes it).
        self.admin("jadavil_events.php", {"id": eid, "status": "clear", "note": ""}, query=f"?q={eid}")
        self.assertEqual(self.ev(eid)["status"], "disputed")
        self.assertEqual(self.log_actions()[-3:], ["event.override", "event.override", "event.override_clear"])
        # Removed -> verified directly also brings it back.
        self.admin("jadavil_events.php", {"id": eid, "status": "removed", "note": ""}, query=f"?q={eid}")
        self.admin("jadavil_events.php", {"id": eid, "status": "verified", "note": ""}, query=f"?q={eid}")
        self.assertEqual(self.ev(eid)["status"], "verified")
        self.admin("jadavil_events.php", {"id": eid, "status": "clear", "note": ""}, query=f"?q={eid}")

    def test_74_admin_reader_reverse(self):
        eid = self.rules_setup()
        r = self.engage([{"event_id": eid, "kind": "verdict", "value": False,
                          "source": {"title": "Made up"}}], token=self.T11)[1]
        self.assertTrue(r["results"][0]["ok"], r)
        gid = self.engagement_id(11, eid, "verdict")
        self.assertEqual(int(self.sql("SELECT points FROM jdv_profiles WHERE user_id = 11")[0]["points"]), 5)
        status, html = self.admin("jadavil_readers.php", query="?q=11")
        self.assertIn('href="?id=11"', html)
        status, html = self.admin("jadavil_readers.php", query="?id=11")
        self.assertIn(f'value="{gid}"', html)
        status, html = self.admin("jadavil_readers.php", [("ids[]", gid)], query="?id=11")
        self.assertIn("took back 5 point(s)", html)
        self.assertEqual(int(self.sql("SELECT points FROM jdv_profiles WHERE user_id = 11")[0]["points"]), 0)
        self.assertEqual(self.ev(eid)["engagement"]["verdict_false"], 0)

    # ---- timeline (Phase 5) ----

    def range_(self, start, end, token=None, **kw):
        status, body = self.call({"op": "range", "start_jdn": start, "end_jdn": end, **kw}, token=token)
        self.assertEqual(status, 200, body)
        return body

    def test_80_range_orders_by_relevance_and_filters(self):
        self.rules_setup()
        whole = self.range_(0, 3000000, limit=300)
        items = whole["items"]
        self.assertGreater(len(items), 10)
        keys = [(-i["relevance"], not i["selected"], i["id"]) for i in items]
        self.assertEqual(keys, sorted(keys), "relevance desc, selected, id")
        self.assertTrue(all(i["category"] in ("event", "birth", "death") for i in items), "no observances")
        self.assertEqual(set(items[0]) >= {"id", "title", "jdn", "year", "precision", "relevance", "place"}, True)
        self.assertNotIn("summary", items[0], "compact rows")
        # Limit + more.
        top = self.range_(0, 3000000, limit=3)
        self.assertEqual([i["id"] for i in top["items"]], [i["id"] for i in items[:3]])
        self.assertTrue(top["more"])
        # A narrower window holds only its own events.
        mid = sorted(i["jdn"] for i in items)[len(items) // 2]
        part = self.range_(mid - 36525, mid + 36525, limit=300)["items"]
        self.assertTrue(part)
        self.assertTrue(all(mid - 36525 <= i["jdn"] <= mid + 36525 for i in part))
        # Category and place filters.
        births = self.range_(0, 3000000, limit=300, categories=["birth"])["items"]
        self.assertTrue(births and all(i["category"] == "birth" for i in births))
        placed = [i for i in items if i["place"] and i["place"]["country"]]
        country = placed[0]["place"]["country"]
        by_country = self.range_(0, 3000000, limit=300, countries=[country])["items"]
        self.assertTrue(by_country and all(i["place"]["country"] == country for i in by_country))
        region = next(i["place"]["region"] for i in items if i["place"] and i["place"]["region"])
        by_region = self.range_(0, 3000000, limit=300, regions=[region])["items"]
        self.assertTrue(all(i["place"]["region"] == region for i in by_region))
        self.assertEqual(self.call({"op": "range", "start_jdn": 5, "end_jdn": 1}, token=None)[0], 400)
        self.assertEqual(self.call({"op": "range", "start_jdn": 1, "end_jdn": 5, "regions": [""]},
                                   token=None)[0], 400)
        # Facets: regions with their countries, counts add up.
        facets = self.call({"op": "placeFacets"}, token=None)[1]["regions"]
        names = [r["name"] for r in facets]
        self.assertIn(region, names)
        for r in facets:
            if r["countries"]:
                self.assertGreaterEqual(r["count"], sum(c["count"] for c in r["countries"]))

    def test_81_readers_move_relevance(self):
        eid = self.rules_setup()
        base = float(self.sql(f"SELECT relevance_baseline AS b FROM jdv_events WHERE id = {eid}")[0]["b"])
        for tok in (PLAIN_TOKEN, self.T10, self.T11, self.T13, USER_TOKEN):
            self.engage([{"event_id": eid, "kind": "relevance", "score": 5}], token=tok)
        # Five marks of 5: half of the full shift (0.5 * 5/10).
        self.assertAlmostEqual(self.ev(eid)["relevance"], base + 0.25, places=3)
        for tok in (PLAIN_TOKEN, self.T10, self.T11, self.T13, USER_TOKEN):
            self.engage([{"event_id": eid, "kind": "relevance", "score": 1}], token=tok)
        self.assertAlmostEqual(self.ev(eid)["relevance"], max(0.0, base - 0.25), places=3)
        for tok in (PLAIN_TOKEN, self.T10, self.T11, self.T13, USER_TOKEN):
            self.engage([{"event_id": eid, "kind": "relevance", "score": 3}], token=tok)
        self.assertAlmostEqual(self.ev(eid)["relevance"], base, places=3)

    # ---- submissions + support (Phase 6) ----

    def submission(self, cid="sub-00000001", **over):
        b = {"op": "submitEvent", "client_id": cid, "category": "event",
             "title": "Founding of the Jamea in Surat", "summary": "A seminary is founded.",
             "date": {"calendar": "hijri", "year": 1229, "month": 5, "day": 10, "precision": "day"},
             "place": {"name": "Surat", "country": "India"},
             "people": ["Syedna Abdeali Saifuddin"],
             "sources": [{"title": "A family chronicle", "url": "https://example.org/c"}]}
        b.update(over)
        return b

    def points_of(self, uid):
        return int(self.sql(f"SELECT points FROM jdv_profiles WHERE user_id = {uid}")[0]["points"])

    def test_90_submit_review_publish(self):
        self.rules_setup()
        st, r = self.call(self.submission(), token=self.T10)
        self.assertEqual(st, 200, r)
        self.assertEqual((r["points"], r["already"], r["user"]["points"]), (10, False, 10))
        # A retry is the same submission, no more points.
        st, again = self.call(self.submission(), token=self.T10)
        self.assertEqual((again["submission_id"], again["points"], again["already"]),
                         (r["submission_id"], 0, True))
        cand = self.sql("SELECT id, origin, date_year, date_month, date_day, date_calendar, jdn, hijri_year, "
                        "hijri_month, hijri_day, place_name, submitted_by, status FROM jdv_seed_candidates "
                        "WHERE external_id = 'reader:10:sub-00000001'")[0]
        self.assertEqual((cand["origin"], cand["date_calendar"], cand["submitted_by"], cand["status"]),
                         ("reader", "hijri", "user:10", "new"))
        self.assertEqual((int(cand["hijri_year"]), int(cand["hijri_month"]), int(cand["hijri_day"])), (1229, 5, 10))
        self.assertEqual(int(cand["date_year"]), 1814)
        mine = self.call({"op": "mySubmissions"}, token=self.T10)[1]["items"]
        self.assertEqual((mine[0]["state"], mine[0]["title"], mine[0]["event_id"]),
                         ("waiting", "Founding of the Jamea in Surat", None))
        self.assertEqual(self.call({"op": "mySubmissions"}, token=self.T11)[1]["items"], [], "only your own")
        # Validation.
        bad = {
            "date_invalid": self.submission("sub-bad00001", date={"calendar": "hijri", "year": 1229, "month": 2,
                                                                  "day": 30, "precision": "day"}),
            "date_future": self.submission("sub-bad00002", date={"calendar": "western", "year": 2999, "month": 1,
                                                                 "day": 1, "precision": "day"}),
            "field:sources": self.submission("sub-bad00003", sources=[]),
            "field:place": self.submission("sub-bad00004", place=None),
            "field:category": self.submission("sub-bad00005", category="observance"),
        }
        for err, body in bad.items():
            st, b = self.call(body, token=self.T10)
            self.assertEqual((st, b.get("error")), (400, err), err)
        self.assertEqual(self.call(self.submission("sub-anon0001"), token=None)[0], 401)
        # The admin publishes it: +25 once, and it is an event.
        status, html = self.admin("jadavil_candidates.php", query="?origin=reader")
        self.assertIn("Founding of the Jamea in Surat", html)
        self.assertIn("reader 10", html)
        self.admin("jadavil_candidates.php", [("action", "publish"), ("ids[]", cand["id"])])
        self.assertEqual(self.points_of(10), 35)
        self.admin("jadavil_candidates.php", [("action", "publish"), ("ids[]", cand["id"])])
        self.assertEqual(self.points_of(10), 35, "the bonus is paid once")
        mine = self.call({"op": "mySubmissions"}, token=self.T10)[1]["items"][0]
        self.assertEqual(mine["state"], "published")
        ev = self.ev(mine["event_id"])
        self.assertEqual((ev["date"]["calendar_origin"], ev["place"]["name"], ev["people"][0]["name"]),
                         ("hijri", "Surat", "Syedna Abdeali Saifuddin"))
        self.assertEqual((ev["place"]["country"], ev["place"]["region"]), ("India", "Asia"),
                         "a reader's place gets the region of its country")
        # A rejected one carries the note back.
        st, r2 = self.call(self.submission("sub-00000002", title="Something unsourced"), token=self.T10)
        cid2 = self.sql("SELECT id FROM jdv_seed_candidates WHERE external_id = 'reader:10:sub-00000002'")[0]["id"]
        self.admin("jadavil_candidates.php", [("action", "reject"), ("ids[]", cid2), ("note", "Needs a published source")])
        rej = [m for m in self.call({"op": "mySubmissions"}, token=self.T10)[1]["items"] if m["title"] == "Something unsourced"][0]
        self.assertEqual((rej["state"], rej["note"]), ("rejected", "Needs a published source"))
        self.assertEqual(self.points_of(10), 45, "submit points stay; no bonus")
        # Daily cap: 50 a day from submitting (the approval bonus is outside it).
        for i in range(3, 8):
            self.call(self.submission(f"sub-0000000{i}", title=f"Event {i}"), token=self.T10)
        self.assertEqual(self.points_of(10), 50 + 25)
        # Regions (and the stored country name) come from the country as typed.
        def placed(cid, place):
            st, _ = self.call(self.submission(cid, title=f"Place test {cid}", place=place), token=self.T10)
            self.assertEqual(st, 200)
            return self.sql("SELECT place_name, place_country, place_region, place_precision FROM jdv_seed_candidates "
                            f"WHERE external_id = 'reader:10:{cid}'")[0]
        self.assertEqual(placed("sub-place001", {"name": "Cairo", "country": " egypt "}),
                         {"place_name": "Cairo", "place_country": "Egypt", "place_region": "Africa", "place_precision": "city"})
        self.assertEqual(placed("sub-place002", {"name": "Egypt"}),
                         {"place_name": "Egypt", "place_country": "Egypt", "place_region": "Africa", "place_precision": "country"})
        self.assertEqual(placed("sub-place003", {"name": "Leeds", "country": "England"})["place_region"], "Europe")
        self.assertEqual(placed("sub-place004", {"name": "Poseidonis", "country": "Atlantis"})["place_region"], None,
                         "unknown countries stay without a region")
        self.sql("DELETE FROM jdv_seed_candidates WHERE external_id LIKE 'reader:10:sub-place%'")
        # Places published before this get their region from the overview page.
        self.sql("UPDATE jdv_places SET region = NULL WHERE country = 'India';"
                 "UPDATE jdv_seed_candidates SET place_region = NULL WHERE external_id = 'reader:10:sub-00000001'")
        before = self.sql(f"SELECT updated_at FROM jdv_events WHERE id = {mine['event_id']}")[0]["updated_at"]
        status, html = self.admin("jadavil.php")
        self.assertIn("Fill missing regions", html)
        self.admin("jadavil.php", [("action", "fill_regions")])
        self.assertEqual(self.ev(mine["event_id"])["place"]["region"], "Asia")
        after = self.sql(f"SELECT updated_at FROM jdv_events WHERE id = {mine['event_id']}")[0]["updated_at"]
        self.assertGreater(str(after), str(before), "the event syncs again")
        self.assertNotIn("Fill missing regions", self.admin("jadavil.php")[1])
        self.assertTrue(self.sql("SELECT 1 FROM jdv_admin_log WHERE action = 'places.regions'"))

    def set_support_mode(self, mode):
        cfg = self.root / "admin" / "db_config.php"
        text = cfg.read_text()
        text = re.sub(r"\n\$JADAVIL_SUPPORT_MODE = '[a-z]+';", "", text)
        if mode is not None:
            text += f"\n$JADAVIL_SUPPORT_MODE = '{mode}';"
        cfg.write_text(text)

    def test_91_support(self):
        self.rules_setup()
        try:
            info = self.call({"op": "supportInfo"}, token=None)[1]
            self.assertEqual((info["mode"], info["mine"]), ("off", None))
            self.assertEqual([t["points"] for t in info["tiers"]], [100, 600, 2500])
            buy = {"op": "supportPurchase", "tier": "support_5", "provider": "mock", "order_id": "mock-order-0001"}
            self.assertEqual(self.call(buy, token=self.T11)[1]["error"], "support_off")
            self.set_support_mode("mock")
            st, r = self.call(buy, token=self.T11)
            self.assertEqual((st, r["points"], r["already"], r["user"]["points"]), (200, 600, False, 600))
            st, r = self.call(buy, token=self.T11)
            self.assertEqual((r["points"], r["already"]), (0, True), "same order pays once")
            st, r = self.call(buy, token=self.T13)
            self.assertEqual((st, r["error"]), (409, "order_used"))
            self.assertEqual(self.call(dict(buy, provider="play"), token=self.T11)[1]["error"], "field:provider")
            self.assertEqual(self.call(dict(buy, tier="support_9"), token=self.T11)[1]["error"], "field:tier")
            info = self.call({"op": "supportInfo"}, token=self.T11)[1]
            self.assertEqual(info["mine"], {"count": 1, "points": 600})
            board = self.call({"op": "leaderboard", "period": "week", "kind": "supporters"}, token=self.T11)[1]
            self.assertEqual(board["rows"][0]["points"], 600)
            self.assertTrue(board["rows"][0].get("me"))
        finally:
            self.set_support_mode(None)

    # ---- document parser (Phase 7) ----

    def parsed_rows(self, text):
        tmp = Path(tempfile.mkdtemp())
        (tmp / "chronicle.txt").write_text(text, encoding="utf-8")
        p = subprocess.run([sys.executable, "-I", str(TOOLS / "parser" / "jadavil_parse.py"), str(tmp / "chronicle.txt"),
                            "--out", str(tmp / "c.jsonl")], capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        return [json.loads(l) for l in (tmp / "c.jsonl").read_text(encoding="utf-8").splitlines()]

    def test_93_guest_accounts(self):
        ev = self.rules_setup()
        secret = "s" * 43
        bad = self.call({"op": "authGuest", "secret": "short"}, token=None)
        self.assertEqual((bad[0], bad[1]["error"]), (400, "field:secret"))
        st, g = self.call({"op": "authGuest", "secret": secret}, token=None)
        self.assertEqual(st, 200, g)
        gid, gtok = g["user"]["id"], g["token"]
        self.assertTrue(g["user"]["guest"])
        self.assertEqual((g["user"]["leaderboard_visible"], g["user"]["rank"], g["user"]["has_google"]),
                         (False, None, False))
        self.assertEqual(self.sql(f"SELECT secret_hash FROM jdv_guests WHERE user_id = {gid}")[0]["secret_hash"],
                         hashlib.sha256(secret.encode()).hexdigest(), "only the hash is stored")
        # The same secret signs the same guest in again.
        again = self.call({"op": "authGuest", "secret": secret}, token=None)[1]
        self.assertEqual(again["user"]["id"], gid)
        # A guest engages and earns points, but weighs little and stays off the board.
        r = self.engage([{"event_id": ev, "kind": "relevance", "score": 5}], token=gtok)[1]
        self.assertTrue(r["results"][0]["ok"], r)
        self.assertGreater(self.points_of(gid), 0)
        self.assertTrue(self.sql(f"SELECT 1 FROM jdv_profiles WHERE user_id = {gid} AND leaderboard_visible = 0"))
        self.sql(f"UPDATE jdv_profiles SET created_at = NOW() - INTERVAL 90 DAY WHERE user_id = {gid}")
        self.say(ev, False, gtok)
        self.assertNotEqual(self.ev(ev)["status"], "disputed", "a guest alone cannot dispute")
        for body in ({"op": "updateProfile", "leaderboard_visible": True},
                     {"op": "requestFatimidAccess", "its_id": "12345678", "alumnus": False},
                     {"op": "supportPurchase", "tier": "ink", "provider": "mock", "order_id": "g-1"}):
            st, b = self.call(body, token=gtok)
            self.assertEqual((st, b.get("error")), (403, "guest"), body["op"])
        # Linking Google from the guest keeps the account and its points.
        pts = self.points_of(gid)
        st, linked = self.call({"op": "authGoogle", "idToken": "g-new"}, token=gtok)
        self.assertEqual(st, 200, linked)
        self.assertTrue(linked.get("linked"))
        self.assertEqual((linked["user"]["id"], linked["user"]["guest"], linked["user"]["has_google"],
                          linked["user"]["points"], linked["user"]["email"]),
                         (gid, False, True, pts, "guest-linked@example.com"))
        self.assertEqual(self.call({"op": "updateProfile", "leaderboard_visible": True},
                                   token=linked["token"])[0], 200)
        # Google alone now finds that account; the device secret no longer does.
        self.assertEqual(self.call({"op": "authGoogle", "idToken": "g-new"}, token=None)[1]["user"]["id"], gid)
        st, b = self.call({"op": "authGuest", "secret": secret}, token=None)
        self.assertEqual((st, b["error"]), (409, "guest_linked"))
        # A second guest whose Google account already exists: that account
        # signs in, and the guest's points stay with the guest.
        st, g2 = self.call({"op": "authGuest", "secret": "t" * 43}, token=None)
        self.engage([{"event_id": ev, "kind": "relevance", "score": 4}], token=g2["token"])
        st, other = self.call({"op": "authGoogle", "idToken": "g-new"}, token=g2["token"])
        self.assertEqual((other["user"]["id"], "linked" in other), (gid, False))
        self.assertEqual(other["guest_left"]["points"], self.points_of(g2["user"]["id"]))
        self.assertTrue(self.call({"op": "me"}, token=g2["token"])[1]["user"]["guest"])
        # New guests per address are limited.
        self.sql("DELETE FROM jdv_guests WHERE user_id NOT IN "
                 f"({gid}, {g2['user']['id']}); UPDATE jdv_guests SET created_at = NOW()")
        codes = [self.call({"op": "authGuest", "secret": f"{i:043d}"}, token=None)[0] for i in range(10)]
        self.assertEqual(codes[:8], [200] * 8)
        self.assertEqual(codes[8:], [429, 429])
        self.sql("UPDATE jdv_guests SET created_at = NOW() - INTERVAL 2 DAY")

    def test_94_latest(self):
        self.rules_setup()
        visible = self.sql("SELECT id FROM jdv_events WHERE status <> 'removed' AND section = 'general' "
                           "ORDER BY id DESC LIMIT 7")
        newest = [int(r["id"]) for r in visible]
        st, a = self.call({"op": "latest", "limit": 3}, token=None)
        self.assertEqual(st, 200, a)
        self.assertEqual([e["id"] for e in a["events"]], newest[:3], "newest first, no date filter")
        self.assertTrue(a["more"])
        b = self.call({"op": "latest", "limit": 3, "before_id": a["before_id"]}, token=None)[1]
        self.assertEqual([e["id"] for e in b["events"]], newest[3:6], "the next page continues")
        births = self.call({"op": "latest", "limit": 5, "categories": ["birth"]}, token=None)[1]["events"]
        self.assertTrue(births and all(e["category"] == "birth" for e in births))
        # Gated rows stay out without access, like every read op.
        self.sql(f"UPDATE jdv_events SET section = 'fatimid' WHERE id = {newest[0]}")
        try:
            ids = [e["id"] for e in self.call({"op": "latest", "limit": 3}, token=None)[1]["events"]]
            self.assertNotIn(newest[0], ids)
        finally:
            self.sql(f"UPDATE jdv_events SET section = 'general' WHERE id = {newest[0]}")
        self.assertEqual(self.call({"op": "latest", "limit": 0}, token=None)[0], 400)

    def test_95_parsed_documents_reach_the_queue_and_publish(self):
        self.rules_setup()
        rows = self.parsed_rows(
            "Imam al-Mustansir Billah died on 18 Zilhaj 487 AH in Cairo.\n\n"
            "Al-Azhar was founded in 359 AH (970 CE).\n\n"
            "On 30 Muharram 1400 AH nothing happened.\n")
        self.assertEqual(len(rows), 3)
        st, r = self.call({"op": "submitCandidates", "origin": "document_parser", "rows": rows})
        self.assertEqual((st, r["accepted"], r["rejected_count"]), (200, 3, 0), r)
        cands = {c["title"]: c for c in self.sql(
            "SELECT id, title, jdn, hijri_year, hijri_month, hijri_day, date_precision, date_calendar, status "
            "FROM jdv_seed_candidates WHERE origin = 'document_parser'")}
        died = cands["Imam al-Mustansir Billah died in Cairo"]
        self.assertEqual((int(died["hijri_year"]), int(died["hijri_month"]), int(died["hijri_day"])), (487, 12, 18),
                         "the server's calendar agrees with the parser's")
        status, html = self.admin("jadavil_candidates.php", query="?origin=document")
        self.assertIn("Imam al-Mustansir Billah died in Cairo", html)
        self.assertIn("jadavil_candidate.php?id=", html)
        # The check page shows the excerpt; save a correction (Hijri date, as written).
        cid = int(died["id"])
        status, html = self.admin("jadavil_candidate.php", query=f"?id={cid}")
        self.assertEqual(status, 200)
        self.assertIn("18 Zilhaj 487 AH in Cairo", html, "the source excerpt")
        form = {"title": "Death of Imam al-Mustansir", "summary": "The Imam died in Cairo.", "category": "death",
                "section": "fatimid", "calendar": "hijri", "day": "18", "month": "12", "year": "487",
                "precision": "day", "place_name": "Cairo", "place_area": "", "place_country": "Egypt",
                "people": "Imam al-Mustansir Billah\n", "action": "save"}
        status, html = self.admin("jadavil_candidate.php", form, query=f"?id={cid}")
        self.assertIn("Saved as checked.", html)
        c = self.sql(f"SELECT status, section, title, jdn, people_json FROM jdv_seed_candidates WHERE id = {cid}")[0]
        self.assertEqual((c["status"], c["section"], c["title"]), ("verified", "fatimid", "Death of Imam al-Mustansir"))
        self.assertEqual(int(c["jdn"]), int(died["jdn"]))
        # A bad date is refused with a message.
        status, html = self.admin("jadavil_candidate.php", dict(form, day="30", month="12", year="1400"),
                                  query=f"?id={cid}")
        self.assertIn("does not exist", html)
        # A re-upload never overwrites a checked row.
        self.call({"op": "submitCandidates", "origin": "document_parser", "rows": rows})
        self.assertEqual(self.sql(f"SELECT title FROM jdv_seed_candidates WHERE id = {cid}")[0]["title"],
                         "Death of Imam al-Mustansir")
        # Year-precision: publish it; the timeline has it, a day's cards do not.
        azhar = cands["Al-Azhar was founded"]
        self.assertEqual((azhar["date_precision"], azhar["date_calendar"]), ("year", "hijri"))
        self.admin("jadavil_candidates.php", [("action", "publish"), ("ids[]", azhar["id"])])
        ev = self.sql(f"SELECT id, jdn, date_month, date_day FROM jdv_events WHERE candidate_id = {azhar['id']}")[0]
        today = self.call({"op": "today", "month": int(ev["date_month"]), "day": int(ev["date_day"])}, token=None)[1]
        self.assertNotIn(int(ev["id"]), [e["id"] for e in today["events"]])
        rng = self.range_(int(ev["jdn"]) - 10, int(ev["jdn"]) + 10)["items"]
        self.assertIn(int(ev["id"]), [i["id"] for i in rng])
        # Saved and published from the check page: a verified event.
        self.admin("jadavil_candidate.php", dict(form, section="general", action="publish"), query=f"?id={cid}")
        ev2 = self.sql(f"SELECT status, category FROM jdv_events WHERE candidate_id = {cid}")[0]
        self.assertEqual((ev2["status"], ev2["category"]), ("verified", "death"))

    def horizons_rows(self, dump):
        tmp = Path(tempfile.mkdtemp())
        sheet = os.environ.get("JDV_HORIZONS_SHEET")  # with JDV_HORIZONS_DUMP: the editors' sheet, locally only
        p = subprocess.run([sys.executable, "-I", str(TOOLS / "horizons_import" / "import_horizons.py"), str(dump),
                            "--out", str(tmp / "c.jsonl")] + (["--sheet", sheet] if sheet else []),
                           capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        return [json.loads(l) for l in (tmp / "c.jsonl").read_text(encoding="utf-8").splitlines()]

    def test_95b_horizons_import_reaches_the_queue(self):
        # JDV_HORIZONS_DUMP: the real export, checked locally only (never committed).
        dump = os.environ.get("JDV_HORIZONS_DUMP") or TOOLS / "horizons_import" / "tests" / "sample_dump.sql"
        rows = self.horizons_rows(dump)
        accepted, rejected = 0, []
        for i in range(0, len(rows), 500):
            st, r = self.call({"op": "submitCandidates", "origin": "horizons", "rows": rows[i:i + 500]})
            self.assertEqual(st, 200, r)
            accepted += r["accepted"]
            rejected += r["rejected"]
        self.assertEqual((accepted, rejected), (len(rows), []), "every importer row passes the server's checks")
        try:
            self.assertEqual(self.sql("SELECT COUNT(*) AS n FROM jdv_seed_candidates "
                                      "WHERE origin = 'horizons' AND section <> 'fatimid'")[0]["n"], "0")
            status, html = self.admin("jadavil_candidates.php", query="?origin=horizons")
            self.assertEqual(status, 200)
            if not os.environ.get("JDV_HORIZONS_DUMP"):
                self.assertIn("وقعة بدر الكبرى", html)
                c = self.sql("SELECT id FROM jdv_seed_candidates WHERE external_id = 'horizons:4'")[0]
                self.admin("jadavil_candidates.php", [("action", "publish"), ("ids[]", c["id"])])
                ev = self.sql(f"SELECT id, section, status FROM jdv_events WHERE candidate_id = {c['id']}")[0]
                self.assertEqual((ev["section"], ev["status"]), ("fatimid", "verified"))
                src = self.sql(f"SELECT kind, title, work, author FROM jdv_sources WHERE event_id = {ev['id']} "
                               "ORDER BY ord")
                self.assertEqual([s["work"] for s in src], ["Uyun al-Akhbar", "Muntaza al-Akhbar"])
                # Gated: a reader without access never gets it.
                st, r = self.call({"op": "event", "id": int(ev["id"])}, token=None)
                self.assertEqual(st, 404)
                self.sql(f"UPDATE jdv_events SET status = 'removed' WHERE id = {ev['id']}")
        finally:
            self.sql("DELETE FROM jdv_seed_candidates WHERE origin = 'horizons' AND status = 'new'")

    def test_95c_seeded_translations(self):
        self.rules_setup()
        eid = self.visible_event("category='event'")
        ev = self.sql(f"SELECT external_id, title, summary FROM jdv_events WHERE id={eid}")[0]
        sha = hashlib.sha1((ev["title"] + "\n" + ev["summary"]).encode()).hexdigest()
        row = {"external_id": ev["external_id"], "title": "Zeitschlacht", "summary": "Kurz gesagt", "source_sha": sha}
        def send(rows, **kw):
            return self.call({"op": "submitTranslations", "lang": "de", "rows": rows}, **kw)
        try:
            self.assertEqual(send([row], token=PLAIN_TOKEN)[0], 403)
            self.assertEqual(self.call({"op": "submitTranslations", "lang": "German", "rows": []})[0], 400)
            before = self.ev(eid)
            st, r = send([row, dict(row, external_id="nope"), dict(row, source_sha="0" * 40), dict(row, title=" ")])
            self.assertEqual((st, r["inserted"], [x["error"] for x in r["rejected"]]),
                             (200, 1, ["not_found", "source_changed", "field:title"]), r)
            after = self.ev(eid)
            self.assertEqual(after["translations"],
                             {"de": {"title": "Zeitschlacht", "summary": "Kurz gesagt", "seeded": True}})
            self.assertGreater(after["updated_at"], before["updated_at"], "synced clients fetch it again")
            self.assertEqual(send([row])[1]["unchanged"], 1)
            self.assertEqual(self.ev(eid)["updated_at"], after["updated_at"])
            self.assertEqual(send([dict(row, title="Schlacht")])[1]["updated"], 1)
            found = self.call({"op": "search", "q": "kurz gesagt"})[1]["events"]
            self.assertEqual([e["id"] for e in found], [eid], "found by its translated words")
            # Readers' own promoted translation wins.
            self.sql(f"""INSERT IGNORE INTO jdv_event_rules (event_id, base_status) VALUES ({eid}, 'verified');
                         UPDATE jdv_event_rules SET translations='{{"de":{{"title":"Leser","summary":null}}}}' WHERE event_id={eid}""")
            self.assertEqual(self.ev(eid)["translations"], {"de": {"title": "Leser", "summary": None}})
            self.sql(f"UPDATE jdv_event_rules SET translations=NULL WHERE event_id={eid}")
            # Not shown once the original has changed.
            self.sql(f"UPDATE jdv_events SET title=CONCAT(title, '!') WHERE id={eid}")
            self.assertEqual(self.ev(eid)["translations"], {})
            self.sql(f"UPDATE jdv_events SET title=LEFT(title, CHAR_LENGTH(title)-1) WHERE id={eid}")
        finally:
            self.sql("DELETE FROM jdv_event_translations")

    # ---- gated Fatimi section (Phase 8) ----

    def access(self, token, **body):
        return self.call(dict({"op": "requestFatimidAccess"}, **body), token=token)

    def test_96_fatimid_access_request_and_gate(self):
        self.rules_setup()
        gated = self.visible_event("category='event' AND jdn IS NOT NULL AND date_precision='day'")
        ev = self.sql(f"SELECT date_month, date_day, jdn FROM jdv_events WHERE id={gated}")[0]
        self.sql(f"UPDATE jdv_events SET section='fatimid' WHERE id={gated}; DELETE FROM jdv_access_requests;"
                 "UPDATE jdv_profiles SET fatimid_access='none';")
        try:
            def sees(token):
                ids = {"today": [e["id"] for e in self.call({"op": "today", "month": int(ev["date_month"]),
                                                             "day": int(ev["date_day"]), "limit": 500}, token=token)[1]["events"]],
                       "event": self.call({"op": "event", "id": gated}, token=token)[0] == 200,
                       "range": [i["id"] for i in self.range_(int(ev["jdn"]), int(ev["jdn"]), token=token)["items"]],
                       "refresh": self.refresh_all(token=token)[0]}
                return {k: (v if isinstance(v, bool) else gated in v) for k, v in ids.items()}
            nothing = {"today": False, "event": False, "range": False, "refresh": False}
            self.assertEqual(sees(self.T10), nothing)
            st, a = self.call({"op": "fatimidAccess"}, token=self.T10)
            self.assertEqual((st, a["access"]["status"], a["access"]["can_request"]), (200, "none", True))
            self.assertEqual(self.call({"op": "fatimidAccess"}, token=None)[0], 401)
            # Validation names the field, never echoes the value.
            for body, err in [({"its_id": "1234567", "alumnus": False}, "field:its_id"),
                              ({"its_id": "1234567a", "alumnus": False}, "field:its_id"),
                              ({"its_id": 12345678, "alumnus": False}, "field:its_id"),
                              ({"its_id": "30412345", "alumnus": True}, "field:tr_no"),
                              ({"its_id": "30412345", "alumnus": True, "tr_no": "<b>"}, "field:tr_no"),
                              ({"its_id": "30412345", "alumnus": "yes"}, "field:alumnus")]:
                st, r = self.access(self.T10, **body)
                self.assertEqual((st, r["error"]), (400, err), body)
                self.assertNotIn("30412345", json.dumps(r))
            st, r = self.access(self.T10, its_id="30412345", alumnus=True, tr_no="TR-1442/77", note="Batch of 1442")
            self.assertEqual((st, r["access"]["status"], r["access"]["alumnus"], r["user"]["fatimid_access"]),
                             (200, "pending", True, "pending"))
            self.assertNotIn("30412345", json.dumps(r))
            self.assertNotIn("1442/77", json.dumps(r))
            self.assertEqual(sees(self.T10), nothing, "pending is not access")
            # Stored encrypted: neither number is in the table in clear.
            row = self.sql("SELECT * FROM jdv_access_requests WHERE user_id=10")[0]
            dump = json.dumps(row)
            self.assertNotIn("30412345", dump)
            self.assertNotIn("1442/77", dump)
            self.assertTrue(row["its_enc"].startswith("v1:") and row["tr_enc"].startswith("v1:"))
            # Another account with the same ITS ID; nothing in me / fatimidAccess / errors carries it.
            self.access(self.T11, its_id="30412345", alumnus=False)
            for op in ("me", "fatimidAccess"):
                self.assertNotIn("30412345", json.dumps(self.call({"op": op}, token=self.T10)[1]))
            # The admin page decrypts and flags the shared ID; numbers fold behind <details>.
            status, html = self.admin("jadavil_access.php")
            self.assertEqual(status, 200)
            self.assertIn("<code>30412345</code>", html)
            self.assertIn("<code>TR-1442/77</code>", html)
            self.assertIn("also on 1 other account", html)
            rid10 = int(row["id"])
            rid11 = int(self.sql("SELECT id FROM jdv_access_requests WHERE user_id=11")[0]["id"])
            self.admin("jadavil_access.php", [("action", "approve"), ("ids[]", rid10), ("note", "")])
            self.admin("jadavil_access.php", [("action", "reject"), ("ids[]", rid11), ("note", "ITS ID belongs to another reader")])
            self.assertEqual(sees(self.T10), {"today": True, "event": True, "range": True, "refresh": True})
            self.assertEqual(sees(self.T11), nothing)
            self.assertEqual(self.call({"op": "me"}, token=self.T10)[1]["user"]["fatimid_access"], "approved")
            rej = self.call({"op": "fatimidAccess"}, token=self.T11)[1]["access"]
            self.assertEqual((rej["status"], rej["note"]), ("rejected", "ITS ID belongs to another reader"))
            r11 = self.sql("SELECT its_enc, its_hash, tr_enc FROM jdv_access_requests WHERE user_id=11")[0]
            self.assertEqual((r11["its_enc"], r11["its_hash"], r11["tr_enc"]), (None, None, None), "rejecting wipes the numbers")
            log = json.dumps(self.sql("SELECT * FROM jdv_admin_log WHERE action LIKE 'access.%'"))
            self.assertIn("access.approve", log)
            self.assertNotIn("30412345", log)
            # An approved reader cannot re-request; the section filter narrows; a gated reader may engage.
            self.assertEqual(self.access(self.T10, its_id="30412345", alumnus=False)[0], 409)
            only = self.call({"op": "today", "month": int(ev["date_month"]), "day": int(ev["date_day"]),
                              "sections": ["fatimid"]}, token=self.T10)[1]["events"]
            self.assertTrue(only and all(e["section"] == "fatimid" for e in only))
            self.assertEqual(self.call({"op": "today", "month": 1, "day": 1, "sections": ["fatimid"]},
                                       token=self.T11)[1]["events"], [], "asking for a gated section gives nothing")
            r = self.engage([{"event_id": gated, "kind": "relevance", "score": 4}], token=self.T10)[1]
            self.assertTrue(r["results"][0]["ok"], r)
            # Revoke: access ends, numbers wiped.
            self.admin("jadavil_access.php", [("action", "revoke"), ("ids[]", rid10), ("note", "Left the programme")], query="?status=approved")
            self.assertEqual(sees(self.T10), nothing)
            a = self.call({"op": "fatimidAccess"}, token=self.T10)[1]["access"]
            self.assertEqual((a["status"], a["note"]), ("revoked", "Left the programme"))
            self.assertIsNone(self.sql("SELECT its_enc FROM jdv_access_requests WHERE user_id=10")[0]["its_enc"])
            # Ask again, then withdraw: back to none, numbers gone.
            self.access(self.T10, its_id="30412345", alumnus=False)
            st, w = self.call({"op": "withdrawFatimidAccess"}, token=self.T10)
            self.assertEqual((st, w["access"]["status"], w["user"]["fatimid_access"]), (200, "none", "none"))
            self.assertIsNone(self.sql("SELECT its_enc FROM jdv_access_requests WHERE user_id=10")[0]["its_enc"])
            self.assertTrue(self.call({"op": "adminCheck"})[1]["access_key"])
        finally:
            self.sql(f"UPDATE jdv_events SET section='general' WHERE id={gated};"
                     "DELETE FROM jdv_access_requests; UPDATE jdv_profiles SET fatimid_access='none';")

    def search(self, token=None, **kw):
        status, body = self.call({"op": "search", **kw}, token=token)
        self.assertEqual(status, 200, body)
        return body

    def test_99_search(self):
        self.rules_setup()
        def chrono(evs):
            keys = [(-2147483647 if e["date"]["jdn"] is None else e["date"]["jdn"], e["id"]) for e in evs]
            self.assertEqual(keys, sorted(keys), "oldest first, observances first")
        # Validation.
        self.assertEqual(self.call({"op": "search"}, token=None)[1]["error"], "empty_search")
        self.assertEqual(self.call({"op": "search", "q": "   "}, token=None)[1]["error"], "empty_search")
        for body, err in [({"q": 5}, "field:q"), ({"q": "x" * 101}, "field:q"), ({"year": 0}, "field:year"),
                          ({"month": 13}, "field:month"), ({"calendar": "julian", "q": "a"}, "field:calendar"),
                          ({"calendar": "hijri", "day": 31}, "field:day"), ({"q": "a", "cursor": "x"}, "field:cursor"),
                          ({"q": "a", "limit": 101}, "field:limit")]:
            st, r = self.call({"op": "search", **body}, token=None)
            self.assertEqual((st, r.get("error")), (400, err), body)
        # A word from a title; every word must match.
        ev = self.sql("SELECT id, title, jdn, date_display_year, date_month, date_day, hijri_year, hijri_month, place_id "
                      "FROM jdv_events WHERE status <> 'removed' AND section='general' AND recurring=0 AND jdn IS NOT NULL "
                      "AND date_precision='day' AND place_id IS NOT NULL ORDER BY id LIMIT 1")[0]
        word = max(ev["title"].split(), key=len).strip(".,;:()'\"")
        r = self.search(q=word, limit=100)
        self.assertIn(int(ev["id"]), [e["id"] for e in r["events"]])
        self.assertTrue(all(word.lower() in (e["title"] + e["summary"] + (e["details"] or "")).lower() for e in r["events"]))
        chrono(r["events"])
        self.assertEqual(self.search(q=f"{word} zzqqxx")["total"], 0, "all words must match")
        self.assertEqual(self.search(q="%")["total"],
                         int(self.sql("SELECT COUNT(*) n FROM jdv_events WHERE status<>'removed' AND section='general' "
                                      "AND (title LIKE '%\\%%' OR summary LIKE '%\\%%' OR details LIKE '%\\%%')")[0]["n"]),
                         "% is literal")
        # Person, place, source.
        person = self.sql("SELECT p.name, ep.event_id FROM jdv_people p JOIN jdv_event_people ep ON ep.person_id=p.id "
                          "JOIN jdv_events e ON e.id=ep.event_id WHERE e.status<>'removed' AND e.section='general' "
                          "ORDER BY ep.event_id LIMIT 1")[0]
        r = self.search(person=person["name"], limit=100)
        self.assertIn(int(person["event_id"]), [e["id"] for e in r["events"]])
        self.assertTrue(all(any(person["name"].lower() in p["name"].lower() for p in e["people"]) for e in r["events"]))
        country = self.sql(f"SELECT country FROM jdv_places WHERE id={ev['place_id']}")[0]["country"]
        if country:
            wide = self.search(place=country, limit=100)
            chrono(wide["events"])
            r = self.search(place=country, year=int(ev["date_display_year"]), limit=100)
            self.assertIn(int(ev["id"]), [e["id"] for e in r["events"]])
            self.assertLessEqual(r["total"], wide["total"], "criteria combine with AND")
        src = self.search(source="Wikipedia", limit=100)
        self.assertGreater(src["total"], 0)
        chrono(src["events"])
        # Paging in time order gives the same rows as one page.
        pages, cursor = [], ""
        while True:
            body = {"source": "Wikipedia", "limit": 40}
            if cursor:
                body["cursor"] = cursor
            page = self.search(**body)
            pages += page["events"]
            if not page["more"]:
                self.assertIsNone(page["cursor"])
                break
            cursor = page["cursor"]
        self.assertEqual([e["id"] for e in pages][:len(src["events"])], [e["id"] for e in src["events"]])
        self.assertEqual(len(pages), src["total"])
        self.assertEqual(len({e["id"] for e in pages}), len(pages), "no row twice")
        chrono(pages)
        # Dates: Western year; month + day equals the day's cards; Hijri year + month.
        r = self.search(year=int(ev["date_display_year"]), limit=100)
        self.assertIn(int(ev["id"]), [e["id"] for e in r["events"]])
        self.assertTrue(all(e["date"]["display_year"] == int(ev["date_display_year"]) for e in r["events"]))
        day = self.search(month=int(ev["date_month"]), day=int(ev["date_day"]), limit=100)
        today = self.call({"op": "today", "month": int(ev["date_month"]), "day": int(ev["date_day"]), "limit": 500}, token=None)[1]
        self.assertEqual(day["total"], today["total"])
        h = self.search(calendar="hijri", year=int(ev["hijri_year"]), month=int(ev["hijri_month"]), limit=100)
        self.assertIn(int(ev["id"]), [e["id"] for e in h["events"]])
        self.assertTrue(all(e["date"]["hijri"]["y"] == int(ev["hijri_year"]) for e in h["events"]))
        # Gated rows only for approved readers; and on the timeline they come first.
        gated = int(ev["id"])
        self.sql(f"UPDATE jdv_events SET section='fatimid' WHERE id={gated}; UPDATE jdv_profiles SET fatimid_access='none';")
        try:
            self.assertNotIn(gated, [e["id"] for e in self.search(q=word, limit=100)["events"]])
            self.assertNotIn(gated, [e["id"] for e in self.search(token=self.T10, q=word, limit=100)["events"]])
            self.sql("UPDATE jdv_profiles SET fatimid_access='approved' WHERE user_id=10")
            self.assertIn(gated, [e["id"] for e in self.search(token=self.T10, q=word, limit=100)["events"]])
            only = self.search(token=self.T10, q=word, sections=["fatimid"], limit=100)["events"]
            self.assertIn(gated, [e["id"] for e in only])
            self.assertTrue(all(e["section"] == "fatimid" for e in only))
            jdn = int(ev["jdn"])
            items = self.range_(jdn - 4000, jdn + 4000, token=self.T10, limit=50)["items"]
            self.assertEqual(items[0]["id"], gated, "Fatimi history first")
        finally:
            self.sql(f"UPDATE jdv_events SET section='general' WHERE id={gated}; UPDATE jdv_profiles SET fatimid_access='none';")

    def test_97_fatimid_requests_closed_without_key(self):
        self.rules_setup()
        cfg = self.root / "admin" / "db_config.php"
        text = cfg.read_text()
        cfg.write_text(text.replace(ACCESS_KEY, "short"))
        try:
            self.assertFalse(self.call({"op": "fatimidAccess"}, token=self.T13)[1]["access"]["can_request"])
            st, r = self.access(self.T13, its_id="30412345", alumnus=False)
            self.assertEqual((st, r["error"]), (503, "access_closed"))
            self.assertEqual(self.sql("SELECT COUNT(*) AS n FROM jdv_access_requests WHERE user_id=13")[0]["n"], "0")
        finally:
            cfg.write_text(text)

    # ---- Google Play Billing (Phase 9) ----

    def set_play(self, *, account=True, allow_test=False):
        cfg = self.root / "admin" / "db_config.php"
        text = re.sub(r"\n// play-begin.*?// play-end", "", cfg.read_text(), flags=re.S)
        idp = f"http://127.0.0.1:{self.idp.server_address[1]}"
        block = "\n// play-begin\n$JADAVIL_SUPPORT_MODE = 'play';\n"
        block += f"$JADAVIL_PLAY_API_BASE = {php_str(idp)};\n"
        if account:
            sa = {"type": "service_account", "client_email": f"billing-{self.play_run}@jadavil-test.iam.gserviceaccount.com",
                  "private_key": self.apple["pem"], "token_uri": idp + "/token"}
            block += f"$JADAVIL_PLAY_SERVICE_ACCOUNT_JSON = {php_str(json.dumps(sa))};\n"
        if allow_test:
            block += "$JADAVIL_PLAY_ALLOW_TEST = true;\n"
        cfg.write_text(text + block + "// play-end")

    def clear_play(self):
        cfg = self.root / "admin" / "db_config.php"
        cfg.write_text(re.sub(r"\n// play-begin.*?// play-end", "", cfg.read_text(), flags=re.S))

    def play_buy(self, token, tier="support_5", user=None):
        return self.call({"op": "supportPurchase", "tier": tier, "provider": "play", "purchase_token": token},
                         token=user or self.T11)

    def test_98_play_billing(self):
        self.rules_setup()
        self.play_run = secrets.token_hex(4)  # fresh access-token cache per run
        tag11 = hashlib.sha256(b"jadavil-reader:11").hexdigest()[:40]
        PLAY_PURCHASES.clear()
        PLAY_VOIDED.clear()
        ok = {"purchaseState": 0, "consumptionState": 1, "orderId": "GPA.3301-0001",
              "obfuscatedExternalAccountId": tag11}
        PLAY_PURCHASES.update({
            "tok-good-000001": ("support_5", ok),
            "tok-pending-0001": ("support_1", {"purchaseState": 2, "obfuscatedExternalAccountId": tag11}),
            "tok-cancel-00001": ("support_1", {"purchaseState": 1}),
            "tok-tester-00001": ("support_1", {"purchaseState": 0, "purchaseType": 0, "orderId": "GPA.3301-0002"}),
            "tok-someone-0001": ("support_1", {"purchaseState": 0, "orderId": "GPA.3301-0003",
                                               "obfuscatedExternalAccountId": "f" * 40}),
            "tok-noorder-0001": ("support_20", {"purchaseState": 0, "obfuscatedExternalAccountId": tag11}),
        })
        try:
            self.set_play(account=False)
            self.assertEqual(self.call({"op": "supportInfo"}, token=self.T11)[1]["mode"], "off",
                             "play without a service account stays off")
            self.set_play()
            info = self.call({"op": "supportInfo"}, token=self.T11)[1]
            self.assertEqual((info["mode"], info["account_tag"]), ("play", tag11))
            self.assertNotIn("account_tag", self.call({"op": "supportInfo"}, token=None)[1])
            check = self.call({"op": "adminCheck"})[1]
            self.assertTrue(check["play_ready"] and check["tables"]["jdv_play_purchases"])
            before = self.points_of(11)
            st, r = self.play_buy("tok-good-000001")
            self.assertEqual((st, r["points"], r["already"]), (200, 600, False), r)
            self.assertEqual(self.points_of(11), before + 600)
            self.assertEqual(self.play_buy("tok-good-000001")[1]["already"], True, "a retry pays once")
            st, r = self.play_buy("tok-good-000001", user=self.T13)
            self.assertEqual((st, r["error"], r["final"]), (409, "order_used", True))
            row = self.sql("SELECT s.order_id, s.provider, p.product_id FROM jdv_support s "
                           "JOIN jdv_play_purchases p ON p.support_id = s.id WHERE s.user_id = 11")[0]
            self.assertEqual((row["order_id"], row["provider"], row["product_id"]), ("GPA.3301-0001", "play", "support_5"))
            for token, tier, code, err, final in [
                    ("tok-pending-0001", "support_1", 409, "play_pending", False),
                    ("tok-cancel-00001", "support_1", 400, "play_canceled", True),
                    ("tok-tester-00001", "support_1", 400, "play_test", True),
                    ("tok-someone-0001", "support_1", 400, "play_other_account", True),
                    ("tok-good-000001x", "support_5", 400, "play_invalid", True),
                    ("tok-noorder-0001", "support_1", 400, "play_invalid", True)]:
                st, r = self.play_buy(token, tier)
                self.assertEqual((st, r["error"], r["final"]), (code, err, final), token)
            self.assertEqual(self.play_buy("bad token!")[1]["error"], "field:purchase_token")
            self.assertEqual(self.call({"op": "supportPurchase", "tier": "support_1", "provider": "mock",
                                        "order_id": "mock-order-9999"}, token=self.T11)[1]["error"], "field:provider")
            # No order id (some test purchases): keyed on the token.
            st, r = self.play_buy("tok-noorder-0001", "support_20")
            self.assertEqual((st, r["points"]), (200, 2500))
            # License testers earn points only when allowed.
            self.set_play(allow_test=True)
            st, r = self.play_buy("tok-tester-00001", "support_1")
            self.assertEqual((st, r["points"]), (200, 100), r)
            self.assertEqual(PLAY_CALLS["token"] >= 1 and PLAY_CALLS["token"] <= 2, True,
                             f"access token cached ({PLAY_CALLS['token']} token calls)")
            # Refunds: points come back off once; unknown tokens are skipped; paging followed.
            PLAY_VOIDED.extend([{"purchaseToken": "tok-good-000001", "orderId": "GPA.3301-0001", "voidedReason": 1},
                                {"purchaseToken": "tok-not-ours-01", "voidedReason": 7}])
            mid = self.points_of(11)
            st, r = self.call({"op": "playRefunds"})
            self.assertEqual((st, r["checked"], r["refunded"], r["points_taken"], r["unknown"]), (200, 2, 1, 600, 1), r)
            self.assertEqual(self.points_of(11), mid - 600)
            self.assertEqual(self.call({"op": "playRefunds"})[1]["refunded"], 0, "once per purchase")
            self.assertEqual(self.call({"op": "playRefunds"}, token=self.T11)[0], 403)
            ledger = int(self.sql("SELECT COALESCE(SUM(points),0) AS p FROM jdv_points_ledger WHERE user_id=11")[0]["p"])
            self.assertEqual(ledger, self.points_of(11), "ledger and profile agree")
            status, html = self.admin("jadavil_support.php")
            self.assertEqual(status, 200)
            self.assertIn("refunded · remorse", html)
            self.assertIn("GPA.3301-0001", html)
            status, html = self.admin("jadavil_support.php", {"x": "1"})
            self.assertIn("Checked 2 voided purchase(s): 0 new refund(s)", html)
        finally:
            self.clear_play()

    def test_90_rescore_keeps_the_readers_marks(self):
        self.rules_setup()
        ev = self.sql("SELECT e.id, e.external_id, e.relevance_baseline AS b FROM jdv_events e "
                      "WHERE e.origin='wikipedia_onthisday' AND e.status='verified' AND e.section='general' "
                      "AND e.id NOT IN (SELECT event_id FROM jdv_engagements) ORDER BY e.id LIMIT 2")
        marked, plain = ev
        self.engage([{"event_id": int(marked["id"]), "kind": "relevance", "score": 5}], token=USER_TOKEN)

        def score(e):
            r = self.sql(f"SELECT relevance_baseline AS b, relevance_score AS s FROM jdv_events WHERE id={e['id']}")[0]
            return float(r["b"]), float(r["s"])
        b, s = score(marked)
        shift = s - b
        self.assertGreater(shift, 0)
        rows = [{"external_id": e["external_id"], "relevance_baseline": 0.123} for e in ev]
        rows.append({"external_id": "wiki:nowhere", "relevance_baseline": 0.5})
        req = {"op": "rescoreEvents", "origin": "wikipedia_onthisday", "rows": rows}
        st, r = self.call(req)
        self.assertEqual((st, r["events"], r["candidates"]), (200, 2, 2), r)
        self.assertEqual(score(plain), (0.123, 0.123))
        self.assertAlmostEqual(score(marked)[1], 0.123 + shift, places=3)
        self.assertEqual(self.call(req)[1]["events"], 0, "unchanged rows are not touched")
        self.assertEqual(self.call(req, token=PLAIN_TOKEN)[0], 403)
        bad = dict(req, rows=[{"external_id": "x", "relevance_baseline": 2}])
        self.assertEqual(self.call(bad)[1]["error"], "field:relevance_baseline")


if __name__ == "__main__":
    unittest.main()
