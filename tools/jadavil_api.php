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
//   submitCandidates  -> upsert seed candidates (admin)
//   candidateStats    -> counts by status/category/origin (admin)

declare(strict_types=1);

require_once __DIR__ . '/admin/_jadavil_db.php';

header('Content-Type: application/json; charset=utf-8');
header('Access-Control-Allow-Origin: *');
header('Access-Control-Allow-Methods: POST, OPTIONS');
header('Access-Control-Allow-Headers: Content-Type, X-Api-Key, Authorization');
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

/** Authorization: Bearer <64 hex>, or null. */
function bearer_token(): ?string {
    $auth = $_SERVER['HTTP_AUTHORIZATION'] ?? $_SERVER['REDIRECT_HTTP_AUTHORIZATION'] ?? '';
    if (!is_string($auth) || strncmp($auth, 'Bearer ', 7) !== 0) return null;
    $t = substr($auth, 7);
    return (strlen($t) === 64 && ctype_xdigit($t)) ? strtolower($t) : null;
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

// ---- auth + parse ----------------------------------------------------------

global $JADAVIL_API_KEY;
$provided = $_SERVER['HTTP_X_API_KEY'] ?? '';
if (!is_string($JADAVIL_API_KEY) || $JADAVIL_API_KEY === ''
    || !is_string($provided) || !hash_equals($JADAVIL_API_KEY, $provided)) {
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

try {
    switch ($op) {
    case 'ping':
        ok(['server_time' => gmdate('c')]);

    case 'submitCandidates': {
        $admin = require_admin();
        $origin = is_string($body['origin'] ?? null) ? $body['origin'] : '';
        if (!in_array($origin, CANDIDATE_ORIGINS, true)) fail(400, 'origin');
        $rows = $body['rows'] ?? null;
        if (!is_array($rows) || !jdv_is_list($rows)) fail(400, 'rows');
        if (count($rows) > CANDIDATE_BATCH_MAX) fail(400, 'batch', ['max' => CANDIDATE_BATCH_MAX]);
        ok(submit_candidates($rows, $origin, $admin['by']));
    }

    case 'candidateStats': {
        require_admin();
        ok(['stats' => candidate_stats()]);
    }

    default:
        fail(400, 'op');
    }
} catch (mysqli_sql_exception $e) {
    error_log('jadavil_api ' . $op . ': ' . $e->getMessage());
    fail(500, 'db');
}
