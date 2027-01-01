<?php
// Jadavil client + tools API. Deploy at msbhorizons.com/horizons/jadavil_api.php
// (next to Lisanish's api.php), with tools/admin/_jadavil_db.php at
// horizons/admin/_jadavil_db.php.
//
// Same contract style as Lisanish: every call is a POST of JSON {op, ...};
// a closed set of ops; prepared statements only; clients never send SQL or
// table names.
//
// Auth layers:
//   1. X-Api-Key (app-level) on every request, hash_equals against
//      $JADAVIL_API_KEY.
//   2. Admin ops additionally need "Authorization: Bearer <64 hex>": either
//      $JADAVIL_SEED_TOKEN (service token for seed tools) or the auth_tokens
//      token of a user listed in $JADAVIL_ADMIN_USER_IDS.
//
// Ops so far:
//   ping              -> {ok, server_time}
//   adminCheck        -> deploy check: auth path + tables present (admin)
//   submitCandidates  -> upsert seed candidates (admin)
//   submitTranslations -> upsert seeded translations of published events (admin)
//   rescoreEvents     -> new relevance baselines, published events too (admin)
//   candidateStats    -> counts by status/category/origin (admin)
//   promoteCandidates -> copy candidates into jdv_events (admin)
//   today             -> events on a Western or Hijri day of the year
//   event             -> one event
//   refresh           -> incremental sync (keyset cursor + tombstones)
//   authGoogle/authApple -> verify ID token, return {token, user}
//   me / updateProfile / signOut -> signed-in user (bearer)
//   engage {items[]}  -> relevance / verdict / alt_date / translation /
//                        comment / witness; awards points (bearer)
//   myEngagements     -> the caller's engagements on one event (bearer)
//   myContributions   -> the caller's history, totals, today vs caps (bearer)
//   discussion        -> public comments + testimonies of one event
//   leaderboard       -> top readers per period / kind (+ the caller's rank)
//   proposals         -> everyone's translations + other dates, with support
//   vote / flag       -> agree with a proposal / report a comment (bearer)
//   latest            -> newest published events, newest first (before_id keyset)
//   authGuest         -> guest account from a device secret; Google / Apple link it later
//   search            -> words, person, place, source, year/month/day; in time order

declare(strict_types=1);

require_once __DIR__ . '/admin/_jadavil_db.php';

header('Content-Type: application/json; charset=utf-8');
header('Access-Control-Allow-Origin: *');
header('Access-Control-Allow-Methods: POST, OPTIONS');
header('Access-Control-Allow-Headers: Content-Type, X-Api-Key, Authorization, X-Auth-Token');
header('Access-Control-Max-Age: 86400');

if (($_SERVER['REQUEST_METHOD'] ?? '') === 'OPTIONS') {
    http_response_code(204);
    exit;
}

// ---- helpers -------------------------------------------------------------

function fail(int $code, string $error, array $extra = []): void {
    http_response_code($code);
    exit(json_encode(['ok' => false, 'error' => $error] + $extra));
}

function ok(array $extra = []): void {
    echo json_encode(['ok' => true] + $extra, JSON_UNESCAPED_UNICODE);
    exit;
}

/**
 * The caller's 64-hex token, or null. Read from `Authorization: Bearer`
 * and, because many Apache + PHP-FPM/CGI hosts (msbhorizons among them)
 * strip the Authorization header before PHP sees it, also from
 * `X-Auth-Token`, which passes through like X-Api-Key. Clients send both.
 */
function bearer_token(): ?string {
    $t = null;
    $auth = $_SERVER['HTTP_AUTHORIZATION'] ?? $_SERVER['REDIRECT_HTTP_AUTHORIZATION'] ?? '';
    if (is_string($auth) && strncmp($auth, 'Bearer ', 7) === 0) {
        $t = substr($auth, 7);
    } elseif (is_string($_SERVER['HTTP_X_AUTH_TOKEN'] ?? null)) {
        $t = $_SERVER['HTTP_X_AUTH_TOKEN'];
    }
    return ($t !== null && strlen($t) === 64 && ctype_xdigit($t)) ? strtolower($t) : null;
}

/** Signed-in user row for the bearer token, or null. Touches last_used_at. */
function current_user_row(): ?array {
    static $done = false, $user = null;
    if ($done) return $user;
    $done = true;
    $token = bearer_token();
    if ($token === null) return null;
    $stmt = db()->prepare(
        "SELECT u.id, u.email, u.display_name
           FROM auth_tokens t JOIN users u ON u.id = t.user_id
          WHERE t.token = ?");
    $stmt->bind_param('s', $token);
    $user = fetch_one($stmt);
    if ($user !== null) {
        $touch = db()->prepare("UPDATE auth_tokens SET last_used_at = CURRENT_TIMESTAMP WHERE token = ?");
        $touch->bind_param('s', $token);
        $touch->execute();
        $touch->close();
    }
    return $user;
}

/**
 * Admin gate. Returns ['by' => 'seed-token' | 'user:<id>', 'user_id' => ?int].
 * The seed token is checked first so tools work before any user signs in.
 */
function require_admin(): array {
    global $JADAVIL_SEED_TOKEN, $JADAVIL_ADMIN_USER_IDS;
    $token = bearer_token();
    if ($token === null) fail(401, 'unauthorized');
    if (is_string($JADAVIL_SEED_TOKEN) && strlen($JADAVIL_SEED_TOKEN) === 64
        && hash_equals(strtolower($JADAVIL_SEED_TOKEN), $token)) {
        return ['by' => 'seed-token', 'user_id' => null];
    }
    $u = current_user_row();
    $admins = is_array($JADAVIL_ADMIN_USER_IDS) ? array_map('intval', $JADAVIL_ADMIN_USER_IDS) : [];
    if ($u !== null && in_array((int)$u['id'], $admins, true)) {
        return ['by' => 'user:' . (int)$u['id'], 'user_id' => (int)$u['id']];
    }
    fail(403, 'forbidden');
}

/** Integer field with bounds; $default when absent (null = required). */
function in_int(array $b, string $k, int $min, int $max, ?int $default = null): int {
    $v = $b[$k] ?? null;
    if ($v === null) {
        if ($default === null) fail(400, "field:$k");
        return $default;
    }
    if (!is_int($v) || $v < $min || $v > $max) fail(400, "field:$k");
    return $v;
}

/** Optional list of strings, each from $allowed. */
function in_enum_list(array $b, string $k, array $allowed): array {
    $v = $b[$k] ?? [];
    if (!is_array($v) || !jdv_is_list($v)) fail(400, "field:$k");
    foreach ($v as $x) {
        if (!is_string($x) || !in_array($x, $allowed, true)) fail(400, "field:$k");
    }
    return array_values(array_unique($v));
}

// ---- auth + parse ----------------------------------------------------------

global $JADAVIL_API_KEY;
// A missing key is a deploy problem, not a client one: say so (500
// server_config) instead of a 401 that looks like a wrong client key.
// Common causes: the Jadavil block was not appended to
// horizons/admin/db_config.php, or it sits after a `return` or after a
// closing PHP tag (anything after that tag is plain text, not code).
if (!isset($JADAVIL_API_KEY) || !is_string($JADAVIL_API_KEY) || $JADAVIL_API_KEY === '') {
    fail(500, 'server_config', ['missing' => 'JADAVIL_API_KEY']);
}
$provided = $_SERVER['HTTP_X_API_KEY'] ?? '';
if (!is_string($provided) || !hash_equals($JADAVIL_API_KEY, $provided)) {
    fail(401, 'auth');
}
if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') fail(405, 'method');

const MAX_BODY_BYTES = 8 * 1024 * 1024;
$raw = file_get_contents('php://input', false, null, 0, MAX_BODY_BYTES + 1);
if ($raw === false || strlen($raw) > MAX_BODY_BYTES) fail(413, 'too_large');
$body = json_decode($raw, true);
if (!is_array($body)) fail(400, 'json');
$op = is_string($body['op'] ?? null) ? $body['op'] : '';

require_once __DIR__ . '/admin/_jadavil_candidates.php';
require_once __DIR__ . '/admin/_jadavil_access.php';
require_once __DIR__ . '/admin/_jadavil_events.php';
require_once __DIR__ . '/admin/_jadavil_auth.php';
require_once __DIR__ . '/admin/_jadavil_engage.php';
require_once __DIR__ . '/admin/_jadavil_leaderboard.php';
require_once __DIR__ . '/admin/_jadavil_rules.php';
require_once __DIR__ . '/admin/_jadavil_corrections.php';
require_once __DIR__ . '/admin/_jadavil_chronology.php';
require_once __DIR__ . '/admin/_jadavil_lookup.php';
require_once __DIR__ . '/admin/_jadavil_timeline.php';
require_once __DIR__ . '/admin/_jadavil_submit.php';
require_once __DIR__ . '/admin/_jadavil_support.php';
require_once __DIR__ . '/admin/_jadavil_play.php';
require_once __DIR__ . '/admin/_jadavil_search.php';

/** Signed-in user row or 401. */
/** A list of short strings (at most 20), e.g. place names to filter on. */
function in_string_list(array $b, string $k, int $maxLen): array {
    $v = $b[$k] ?? [];
    if (!is_array($v) || count($v) > 20) fail(400, "field:$k");
    $out = [];
    foreach ($v as $s) {
        if (!is_string($s) || $s === '' || mb_strlen($s) > $maxLen) fail(400, "field:$k");
        $out[] = $s;
    }
    return array_values(array_unique($out));
}

function require_user(): array {
    $u = current_user_row();
    if ($u === null) fail(401, 'unauthorized');
    return $u;
}

try {
    switch ($op) {
    case 'ping':
        ok(['server_time' => gmdate('c')]);

    case 'adminCheck': {
        // Deploy check: proves the key, the bearer header and the DB all work.
        // A 401 'unauthorized' means no token arrived at all (neither header).
        $admin = require_admin();
        $tables = [];
        foreach (['jdv_seed_candidates', 'jdv_events', 'jdv_places', 'jdv_people',
                  'jdv_profiles', 'jdv_engagements', 'jdv_points_ledger', 'jdv_event_stats',
                  'jdv_leaderboard_cache', 'jdv_event_rules', 'jdv_votes', 'jdv_flags', 'jdv_admin_log',
                  'jdv_submissions', 'jdv_support', 'jdv_access_requests', 'jdv_play_purchases',
                  'jdv_support_refunds', 'jdv_guests', 'jdv_event_corrections', 'jdv_decisions',
                  'jdv_topics', 'jdv_event_topics', 'jdv_event_links', 'jdv_grants',
                  'jdv_source_threads', 'jdv_event_source_threads', 'jdv_event_translations'] as $t) {
            $stmt = db()->prepare("SELECT COUNT(*) AS n FROM information_schema.tables
                                    WHERE table_schema = DATABASE() AND table_name = ?");
            $stmt->bind_param('s', $t);
            $tables[$t] = (int)fetch_one($stmt)['n'] === 1;
        }
        ok(['by' => $admin['by'], 'tables' => $tables, 'php' => PHP_VERSION,
            'access_key' => jdv_access_key() !== null && function_exists('openssl_encrypt'),
            'support_mode' => jdv_support_mode(), 'play_ready' => jdv_play_ready()]);
    }

    case 'submitCandidates': {
        $admin = require_admin();
        $origin = is_string($body['origin'] ?? null) ? $body['origin'] : '';
        if (!in_array($origin, CANDIDATE_ORIGINS, true)) fail(400, 'origin');
        $rows = $body['rows'] ?? null;
        if (!is_array($rows) || !jdv_is_list($rows)) fail(400, 'rows');
        if (count($rows) > CANDIDATE_BATCH_MAX) fail(400, 'batch', ['max' => CANDIDATE_BATCH_MAX]);
        ok(submit_candidates($rows, $origin, $admin['by']));
    }

    case 'submitTranslations': {
        $admin = require_admin();
        $lang = $body['lang'] ?? null;
        if (!is_string($lang) || !preg_match('/^[a-z]{2,3}(-[A-Za-z0-9]{2,8})?$/', $lang)) fail(400, 'field:lang');
        $rows = $body['rows'] ?? null;
        if (!is_array($rows) || !jdv_is_list($rows)) fail(400, 'rows');
        if (count($rows) > TRANSLATION_BATCH_MAX) fail(400, 'batch', ['max' => TRANSLATION_BATCH_MAX]);
        ok(submit_translations($rows, $lang, $admin['by']));
    }

    case 'rescoreEvents': {
        require_admin();
        $origin = $body['origin'] ?? null;
        if (!in_array($origin, CANDIDATE_ORIGINS, true)) fail(400, 'field:origin');
        $rows = $body['rows'] ?? null;
        if (!is_array($rows) || !jdv_is_list($rows)) fail(400, 'rows');
        if (count($rows) > CANDIDATE_BATCH_MAX) fail(400, 'batch', ['max' => CANDIDATE_BATCH_MAX]);
        ok(jdv_rescore_events($rows, $origin));
    }

    case 'candidateStats': {
        require_admin();
        ok(['stats' => candidate_stats()]);
    }

    case 'promoteCandidates': {
        $admin = require_admin();
        $ids = $body['ids'] ?? [];
        if (!is_array($ids) || !jdv_is_list($ids) || count($ids) > PROMOTE_LIMIT_MAX) fail(400, 'field:ids');
        foreach ($ids as $id) if (!is_int($id) || $id < 1) fail(400, 'field:ids');
        $month = isset($body['month']) ? in_int($body, 'month', 1, 12) : null;
        $day = $month === null ? null : in_int($body, 'day', 1, 31);
        $conf = $body['min_confidence'] ?? 0;
        if (!is_int($conf) && !is_float($conf)) fail(400, 'field:min_confidence');
        $origin = $body['origin'] ?? null;
        if ($origin !== null && !in_array($origin, CANDIDATE_ORIGINS, true)) fail(400, 'field:origin');
        $statuses = in_enum_list($body, 'statuses', ['new', 'verified']);
        ok(promote_candidates([
            'ids' => $ids,
            'origin' => $origin,
            'categories' => in_enum_list($body, 'categories', CANDIDATE_CATEGORIES),
            'min_confidence' => (float)$conf,
            'require_place' => ($body['require_place'] ?? true) !== false,
            'statuses' => $statuses === [] ? ['new', 'verified'] : $statuses,
            'month' => $month,
            'day' => $day,
            'limit' => $ids !== [] ? count($ids) : in_int($body, 'limit', 1, PROMOTE_LIMIT_MAX, 500),
        ], $admin));
    }

    // ---- sign-in ----

    case 'authGoogle': {
        $idToken = $body['idToken'] ?? '';
        if (!is_string($idToken) || $idToken === '' || strlen($idToken) > 4096) fail(400, 'field:idToken');
        // Signed in as a guest: Google links to that account (points kept).
        ok(jdv_sign_in('google', jdv_verify_google($idToken), null, current_user_row()));
    }

    case 'authGuest': {
        $secret = $body['secret'] ?? '';
        if (!is_string($secret) || !preg_match('/^[A-Za-z0-9_-]{43,128}$/', $secret)) fail(400, 'field:secret');
        ok(jdv_guest_sign_in($secret, (string)($_SERVER['REMOTE_ADDR'] ?? '')));
    }

    case 'authApple': {
        $idToken = $body['idToken'] ?? '';
        if (!is_string($idToken) || $idToken === '' || strlen($idToken) > 4096) fail(400, 'field:idToken');
        $name = $body['name'] ?? null;
        if ($name !== null && (!is_string($name) || mb_strlen($name) > 128)) fail(400, 'field:name');
        ok(jdv_sign_in('apple', jdv_verify_apple($idToken), $name, current_user_row()));
    }

    case 'me': {
        $u = require_user();
        ok(['user' => jdv_user_public((int)$u['id'])]);
    }

    // ---- gated Fatimi section (bearer). The ITS ID / TR number go in and
    // never come back out: no op returns them, and errors name the field only.

    case 'fatimidAccess': {
        $u = require_user();
        ok(['access' => jdv_access_status((int)$u['id'])]);
    }

    case 'requestFatimidAccess': {
        $u = require_user();
        if (jdv_is_guest((int)$u['id'])) fail(403, 'guest');
        try {
            ok(['access' => jdv_access_request((int)$u['id'], $body), 'user' => jdv_user_public((int)$u['id'])]);
        } catch (AccessError $e) {
            $m = $e->getMessage();
            fail($m === 'server_config' ? 503 : ($m === 'already_approved' ? 409 : 400),
                 $m === 'server_config' ? 'access_closed' : $m);
        }
    }

    case 'withdrawFatimidAccess': {
        $u = require_user();
        ok(['access' => jdv_access_withdraw((int)$u['id']), 'user' => jdv_user_public((int)$u['id'])]);
    }

    case 'updateProfile': {
        $u = require_user();
        ok(['user' => jdv_update_profile((int)$u['id'], $body)]);
    }

    // ---- engagements (bearer; points are awarded here only) ----

    case 'engage': {
        $u = require_user();
        ok(jdv_engage($u, is_array($body['items'] ?? null) ? $body['items'] : []));
    }

    case 'myEngagements': {
        $u = require_user();
        $id = in_int($body, 'event_id', 1, PHP_INT_MAX);
        try {
            ok(['items' => jdv_my_engagements($u, $id)]);
        } catch (EngageError $e) {
            fail(404, 'not_found');
        }
    }

    case 'myContributions': {
        $u = require_user();
        $kind = $body['kind'] ?? null;
        if ($kind !== null && !in_array($kind, ENGAGE_KINDS, true)) fail(400, 'field:kind');
        ok(jdv_my_contributions($u, $kind, in_int($body, 'limit', 1, 100, 50),
            in_int($body, 'before_id', 1, PHP_INT_MAX, PHP_INT_MAX)));
    }

    case 'submitEvent': {
        $u = require_user();
        try {
            $r = jdv_submit_event($u, $body);
        } catch (SubmitError $e) {
            fail(400, $e->getMessage());
        }
        ok($r + ['user' => jdv_user_public((int)$u['id'])]);
    }

    case 'mySubmissions':
        ok(jdv_my_submissions(require_user()));

    case 'supportInfo':
        ok(jdv_support_info(current_user_row()));

    case 'supportPurchase': {
        $u = require_user();
        // A guest account lives on one phone: money needs an account that can come back.
        if (jdv_is_guest((int)$u['id'])) fail(403, 'guest');
        ok(jdv_support_purchase($u, $body) + ['user' => jdv_user_public((int)$u['id'])]);
    }

    case 'playRefunds': {
        // Daily: take back points of refunded Play purchases (admin; the
        // Play refunds workflow calls it).
        $admin = require_admin();
        if (!jdv_play_ready()) fail(503, 'play_config');
        try {
            ok(jdv_play_refunds($admin['by'], in_int($body, 'days', 1, 60, 30)));
        } catch (PlayError $e) {
            fail(502, $e->getMessage());
        }
    }

    case 'withdraw': {
        $user = require_user();
        $id = $body['engagement_id'] ?? null;
        if (!is_int($id) || $id < 1) fail(400, 'field:engagement_id');
        try {
            ok(jdv_withdraw($user, $id));
        } catch (EngageError $e) {
            $code = $e->getMessage();
            fail($code === 'not_found' ? 404 : 409, $code);
        }
    }

    case 'vote': {
        $u = require_user();
        if (!is_bool($body['value'] ?? true)) fail(400, 'field:value');
        ok(jdv_vote($u, in_int($body, 'engagement_id', 1, PHP_INT_MAX), (bool)($body['value'] ?? true)));
    }

    case 'flag': {
        $u = require_user();
        $reason = $body['reason'] ?? 'spam';
        if (!in_array($reason, FLAG_REASONS, true)) fail(400, 'field:reason');
        ok(jdv_flag($u, in_int($body, 'engagement_id', 1, PHP_INT_MAX), $reason));
    }

    case 'proposals': {
        $id = in_int($body, 'event_id', 1, PHP_INT_MAX);
        try {
            ok(jdv_proposals(current_user_row(), $id));
        } catch (EngageError $e) {
            fail(404, 'not_found');
        }
    }

    case 'discussion': {
        $id = in_int($body, 'event_id', 1, PHP_INT_MAX);
        $limit = in_int($body, 'limit', 1, 100, 30);
        $before = in_int($body, 'before_id', 1, PHP_INT_MAX, PHP_INT_MAX);
        try {
            ok(jdv_event_discussion(current_user_row(), $id, $limit, $before));
        } catch (EngageError $e) {
            fail(404, 'not_found');
        }
    }

    case 'leaderboard': {
        $period = $body['period'] ?? 'all';
        $kind = $body['kind'] ?? 'all';
        if (!in_array($period, LEADERBOARD_PERIODS, true)) fail(400, 'field:period');
        if (!is_string($kind) || !array_key_exists($kind, LEADERBOARD_KINDS)) fail(400, 'field:kind');
        ok(jdv_leaderboard(current_user_row(), $period, $kind, in_int($body, 'limit', 1, LEADERBOARD_TOP, LEADERBOARD_TOP)));
    }

    case 'signOut': {
        $t = bearer_token();
        if ($t !== null) jdv_revoke_token($t);
        ok();
    }

    // ---- reads (API key; a bearer only widens the allowed sections) ----

    case 'today': {
        $basis = $body['basis'] ?? 'western';
        if ($basis !== 'western' && $basis !== 'hijri') fail(400, 'field:basis');
        $month = in_int($body, 'month', 1, 12);
        $day = in_int($body, 'day', 1, $basis === 'hijri' ? 30 : 31);
        ok(events_today([
            'basis' => $basis,
            'month' => $month,
            'day' => $day,
            'categories' => in_enum_list($body, 'categories', CANDIDATE_CATEGORIES),
            'limit' => in_int($body, 'limit', 1, TODAY_LIMIT_MAX, 200),
            'offset' => in_int($body, 'offset', 0, 1000000, 0),
            'sections' => in_enum_list($body, 'sections', ['general', 'fatimid']),
        ], current_user_row()));
    }

    case 'latest': {
        ok(events_latest([
            'limit' => in_int($body, 'limit', 1, 100, 50),
            'before_id' => isset($body['before_id']) ? in_int($body, 'before_id', 1, PHP_INT_MAX) : null,
            'categories' => in_enum_list($body, 'categories', CANDIDATE_CATEGORIES),
            'sections' => in_enum_list($body, 'sections', ['general', 'fatimid']),
        ], current_user_row()));
    }

    case 'recent': {
        ok(events_recent([
            'limit' => in_int($body, 'limit', 1, 300, 150),
            'sections' => in_enum_list($body, 'sections', ['general', 'fatimid']),
        ], current_user_row()));
    }

    case 'chronology':
        ok(jdv_chronology(current_user_row(), in_int($body, 'event_id', 1, PHP_INT_MAX),
                          in_int($body, 'per_side', 0, 10, 3), ($body['with_sources'] ?? false) === true));

    case 'thread': {
        $kind = $body['kind'] ?? null;
        if (!in_array($kind, ['topic', 'person', 'readers', 'source'], true)) fail(400, 'field:kind');
        ok(jdv_thread_full(current_user_row(), $kind, in_int($body, 'id', 1, PHP_INT_MAX),
                           in_int($body, 'around', 0, PHP_INT_MAX, 0)));
    }

    case 'nearby':
        ok(jdv_nearby(current_user_row(), in_int($body, 'event_id', 1, PHP_INT_MAX),
                      in_int($body, 'step', -1, 1, 0), in_int($body, 'limit', 1, NEARBY_LIMIT_MAX, 50)));


    case 'rebuildTopics': {
        require_admin();
        ok(jdv_rebuild_topics_batch(in_int($body, 'after_id', 0, PHP_INT_MAX, 0), in_int($body, 'limit', 1, 2000, 500)));
    }

    case 'event': {
        $e = event_by_id(in_int($body, 'id', 1, PHP_INT_MAX), current_user_row());
        if ($e === null) fail(404, 'not_found');
        ok(['event' => $e]);
    }

    case 'range': {
        $start = in_int($body, 'start_jdn', -10000000, 10000000);
        $end = in_int($body, 'end_jdn', -10000000, 10000000);
        if ($end < $start) fail(400, 'field:end_jdn');
        ok(timeline_range([
            'start' => $start, 'end' => $end,
            'limit' => in_int($body, 'limit', 1, RANGE_LIMIT_MAX, 150),
            'categories' => in_enum_list($body, 'categories', TIMELINE_CATEGORIES),
            'regions' => in_string_list($body, 'regions', 64),
            'countries' => in_string_list($body, 'countries', 128),
            'sections' => in_enum_list($body, 'sections', ['general', 'fatimid']),
        ], current_user_row()));
    }

    case 'search': {
        $q = jdv_search_query($body);
        $q['categories'] = in_enum_list($body, 'categories', CANDIDATE_CATEGORIES);
        $q['sections'] = in_enum_list($body, 'sections', ['general', 'fatimid']);
        $q['limit'] = in_int($body, 'limit', 1, SEARCH_LIMIT_MAX, 50);
        ok(events_search($q, current_user_row()));
    }

    case 'people':
    case 'places': {
        $q = jdv_search_text($body, 'q');
        if ($q === null) fail(400, 'field:q');
        $limit = in_int($body, 'limit', 1, LOOKUP_LIMIT_MAX, 10);
        ok($op === 'people' ? jdv_search_people($q, $limit, current_user_row())
                            : jdv_search_places($q, $limit, current_user_row()));
    }

    case 'placeFacets':
        ok(timeline_place_facets(current_user_row()));

    case 'refresh': {
        $cursor = $body['cursor'] ?? '';
        if (!is_string($cursor) || strlen($cursor) > 64) fail(400, 'field:cursor');
        ok(events_refresh($cursor, in_int($body, 'limit', 1, REFRESH_LIMIT_MAX, 500), current_user_row()));
    }

    default:
        fail(400, 'op');
    }
} catch (mysqli_sql_exception $e) {
    error_log('jadavil_api ' . $op . ': ' . $e->getMessage());
    fail(500, 'db');
}
