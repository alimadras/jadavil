<?php
// Google Play Billing: verify purchase tokens on the server, record them,
// and take points back for refunds. Deploy to horizons/admin/_jadavil_play.php.
//
// Config (db_config.php):
//   $JADAVIL_SUPPORT_MODE = 'play';
//   $JADAVIL_PLAY_PACKAGE = 'com.musaaid.jadavil';
//   $JADAVIL_PLAY_SERVICE_ACCOUNT_JSON = <<<'JSON' ... JSON;  (the key file's
//       contents, pasted into db_config.php: never a .json file in the web root)
//   $JADAVIL_PLAY_ALLOW_TEST = false;  (true: license-tester purchases earn points)
// Product ids in Play Console = the tier ids (support_1, support_5, support_20),
// as consumable in-app products.

declare(strict_types=1);

const PLAY_SCOPE = 'https://www.googleapis.com/auth/androidpublisher';
const PLAY_TOKEN_PATTERN = '/^[A-Za-z0-9._:-]{10,1024}$/';

class PlayError extends Exception {
    /** @var bool whether the app should finish the purchase (no retry) */
    public $final;
    public function __construct(string $code, bool $final) {
        parent::__construct($code);
        $this->final = $final;
    }
}

function jdv_play_package(): string {
    global $JADAVIL_PLAY_PACKAGE;
    return isset($JADAVIL_PLAY_PACKAGE) && is_string($JADAVIL_PLAY_PACKAGE) && $JADAVIL_PLAY_PACKAGE !== ''
        ? $JADAVIL_PLAY_PACKAGE : 'com.musaaid.jadavil';
}

function jdv_play_service_account(): ?array {
    global $JADAVIL_PLAY_SERVICE_ACCOUNT_JSON;
    if (!isset($JADAVIL_PLAY_SERVICE_ACCOUNT_JSON) || !is_string($JADAVIL_PLAY_SERVICE_ACCOUNT_JSON)) return null;
    $sa = json_decode($JADAVIL_PLAY_SERVICE_ACCOUNT_JSON, true);
    if (!is_array($sa) || !isset($sa['client_email'], $sa['private_key'])) return null;
    $sa['token_uri'] = $sa['token_uri'] ?? 'https://oauth2.googleapis.com/token';
    return $sa;
}

function jdv_play_api_base(): string {
    global $JADAVIL_PLAY_API_BASE;
    return isset($JADAVIL_PLAY_API_BASE) && is_string($JADAVIL_PLAY_API_BASE)
        ? rtrim($JADAVIL_PLAY_API_BASE, '/') : 'https://androidpublisher.googleapis.com';
}

function jdv_play_allow_test(): bool {
    global $JADAVIL_PLAY_ALLOW_TEST;
    return isset($JADAVIL_PLAY_ALLOW_TEST) && $JADAVIL_PLAY_ALLOW_TEST === true;
}

/** Whether play mode can work: a service account that parses and openssl. */
function jdv_play_ready(): bool {
    return jdv_play_service_account() !== null && function_exists('openssl_sign');
}

/** The tag the app sets as the purchase's obfuscated account id, to bind it to this reader. */
function jdv_play_account_tag(int $userId): string {
    return substr(hash('sha256', 'jadavil-reader:' . $userId), 0, 40);
}

/** [status, decoded body or null]; status 0 = no answer. */
function jdv_play_http(string $method, string $url, array $headers, ?string $body = null): array {
    $ctx = stream_context_create(['http' => [
        'method' => $method, 'timeout' => 10, 'ignore_errors' => true,
        'header' => implode("\r\n", $headers), 'content' => $body ?? '',
    ]]);
    $raw = @file_get_contents($url, false, $ctx);
    $status = 0;
    foreach ($http_response_header ?? [] as $h) {
        if (preg_match('#^HTTP/\S+\s+(\d{3})#', $h, $m)) $status = (int)$m[1];
    }
    if ($raw === false) return [$status, null];
    $j = json_decode($raw, true);
    return [$status, is_array($j) ? $j : null];
}

function jdv_b64url(string $s): string {
    return rtrim(strtr(base64_encode($s), '+/', '-_'), '=');
}

/** An OAuth access token for the service account, cached until shortly before it expires. */
function jdv_play_access_token(): string {
    $sa = jdv_play_service_account();
    if ($sa === null) throw new PlayError('play_config', false);
    $cache = sys_get_temp_dir() . '/jdv_play_token_' . substr(hash('sha256', $sa['client_email'] . $sa['token_uri']), 0, 16);
    $c = json_decode((string)@file_get_contents($cache), true);
    if (is_array($c) && isset($c['token'], $c['exp']) && $c['exp'] > time() + 60) return $c['token'];

    $now = time();
    $head = jdv_b64url(json_encode(['alg' => 'RS256', 'typ' => 'JWT']));
    $claims = jdv_b64url(json_encode(['iss' => $sa['client_email'], 'scope' => PLAY_SCOPE, 'aud' => $sa['token_uri'],
                                      'iat' => $now, 'exp' => $now + 3600]));
    $key = openssl_pkey_get_private($sa['private_key']);
    if ($key === false || !openssl_sign("$head.$claims", $sig, $key, OPENSSL_ALGO_SHA256)) {
        throw new PlayError('play_config', false);
    }
    [$st, $j] = jdv_play_http('POST', $sa['token_uri'], ['Content-Type: application/x-www-form-urlencoded'],
        http_build_query(['grant_type' => 'urn:ietf:params:oauth:grant-type:jwt-bearer',
                          'assertion' => "$head.$claims." . jdv_b64url($sig)]));
    if ($st !== 200 || !isset($j['access_token'])) {
        throw new PlayError($st === 0 || $st >= 500 ? 'play_unreachable' : 'play_auth', false);
    }
    $exp = $now + (int)($j['expires_in'] ?? 3600);
    @file_put_contents($cache, json_encode(['token' => $j['access_token'], 'exp' => $exp]), LOCK_EX);
    @chmod($cache, 0600);
    return $j['access_token'];
}

/** GET/POST on the Android Publisher API; one retry with a fresh token on 401. */
function jdv_play_api(string $method, string $path, ?array $query = null): array {
    $url = jdv_play_api_base() . $path . ($query ? '?' . http_build_query($query) : '');
    for ($try = 0; $try < 2; $try++) {
        [$st, $j] = jdv_play_http($method, $url, ['Authorization: Bearer ' . jdv_play_access_token(),
                                                  'Content-Type: application/json'], $method === 'POST' ? '{}' : null);
        if ($st !== 401) return [$st, $j];
        $sa = jdv_play_service_account();
        @unlink(sys_get_temp_dir() . '/jdv_play_token_' . substr(hash('sha256', $sa['client_email'] . $sa['token_uri']), 0, 16));
    }
    return [$st, $j];
}

/**
 * Check a purchase token for a product with Google. Returns the purchase
 * (orderId, purchaseType, ...) or throws PlayError: final ones mean the
 * app should finish (consume) the purchase without points; the others are
 * worth retrying later.
 */
function jdv_play_verify(string $productId, string $token, int $userId): array {
    $path = '/androidpublisher/v3/applications/' . rawurlencode(jdv_play_package())
          . '/purchases/products/' . rawurlencode($productId) . '/tokens/' . rawurlencode($token);
    [$st, $p] = jdv_play_api('GET', $path);
    if ($st === 0 || $st >= 500 || $st === 429) throw new PlayError('play_unreachable', false);
    if ($st === 400 || $st === 404 || $st === 410) throw new PlayError('play_invalid', true);
    if ($st !== 200 || $p === null) throw new PlayError('play_auth', false);
    $state = (int)($p['purchaseState'] ?? -1);
    if ($state === 2) throw new PlayError('play_pending', false);
    if ($state !== 0) throw new PlayError('play_canceled', true);
    $tag = $p['obfuscatedExternalAccountId'] ?? null;
    if ($tag !== null && $tag !== '' && !hash_equals(jdv_play_account_tag($userId), (string)$tag)) {
        throw new PlayError('play_other_account', true);
    }
    // purchaseType: absent = real purchase, 0 = license tester, 1 = promo code, 2 = rewarded.
    if (isset($p['purchaseType']) && (int)$p['purchaseType'] === 0 && !jdv_play_allow_test()) {
        throw new PlayError('play_test', true);
    }
    return $p;
}

/**
 * op supportPurchase with provider 'play': {tier, provider: 'play',
 * purchase_token}. The token is the purchase's identity: one token pays
 * once, for the reader whose purchase it is.
 */
function jdv_play_purchase(array $user, string $tier, array $b): array {
    $token = $b['purchase_token'] ?? null;
    if (!is_string($token) || !preg_match(PLAY_TOKEN_PATTERN, $token)) fail(400, 'field:purchase_token');
    $uid = (int)$user['id'];
    $hash = hash('sha256', $token);
    $seen = db()->prepare("SELECT p.user_id, s.tier FROM jdv_play_purchases p JOIN jdv_support s ON s.id = p.support_id
                            WHERE p.token_hash = ?");
    $seen->bind_param('s', $hash);
    $prev = fetch_one($seen);
    if ($prev !== null) {
        if ((int)$prev['user_id'] !== $uid) fail(409, 'order_used', ['final' => true]);
        return ['points' => 0, 'already' => true, 'tier' => $prev['tier']];
    }
    try {
        $p = jdv_play_verify($tier, $token, $uid);
    } catch (PlayError $e) {
        $m = $e->getMessage();
        $code = ['play_unreachable' => 502, 'play_pending' => 409, 'play_auth' => 502, 'play_config' => 503][$m] ?? 400;
        fail($code, $m, ['final' => $e->final]);
    }
    $order = isset($p['orderId']) && is_string($p['orderId']) && $p['orderId'] !== ''
        ? mb_substr($p['orderId'], 0, 128) : 'token:' . substr($hash, 0, 40);
    $t = SUPPORT_TIERS[$tier];
    $type = isset($p['purchaseType']) ? (int)$p['purchaseType'] : null;
    db()->begin_transaction();
    try {
        $ins = db()->prepare("INSERT IGNORE INTO jdv_support (user_id, tier, provider, order_id, amount_cents, points)
                              VALUES (?, ?, 'play', ?, ?, ?)");
        $ins->bind_param('issii', $uid, $tier, $order, $t['cents'], $t['points']);
        $ins->execute();
        $new = $ins->affected_rows === 1;
        $supportId = (int)db()->insert_id;
        $ins->close();
        if (!$new) {
            // Same order already counted (another token for it should not exist).
            db()->rollback();
            fail(409, 'order_used', ['final' => true]);
        }
        $pp = db()->prepare("INSERT INTO jdv_play_purchases (support_id, user_id, token_hash, purchase_token, product_id, purchase_type)
                             VALUES (?, ?, ?, ?, ?, ?)");
        $pp->bind_param('iisssi', $supportId, $uid, $hash, $token, $tier, $type);
        $pp->execute();
        $pp->close();
        $pts = jdv_ledger_add($uid, 'support', null, 'order:' . $supportId, $t['points']);
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        if ($e instanceof mysqli_sql_exception && $e->getCode() === 1062) {
            return ['points' => 0, 'already' => true, 'tier' => $tier];  // a parallel retry won
        }
        throw $e;
    }
    return ['points' => $pts, 'already' => false, 'tier' => $tier];
}

/**
 * Refunds and chargebacks: read Play's voided purchases since $days ago and
 * take back the points of each one we paid (once per purchase: a
 * jdv_support_refunds row). Returns counters. Run daily (admin op
 * playRefunds, the Support admin page, or the Play refunds workflow).
 */
function jdv_play_refunds(string $actor, int $days = 30): array {
    $out = ['checked' => 0, 'refunded' => 0, 'points_taken' => 0, 'unknown' => 0];
    $path = '/androidpublisher/v3/applications/' . rawurlencode(jdv_play_package()) . '/purchases/voidedpurchases';
    $q = ['startTime' => (string)((time() - $days * 86400) * 1000), 'type' => '0', 'maxResults' => '1000'];
    for ($page = 0; $page < 20; $page++) {
        [$st, $j] = jdv_play_api('GET', $path, $q);
        if ($st !== 200 || $j === null) throw new PlayError($st === 0 || $st >= 500 ? 'play_unreachable' : 'play_auth', false);
        foreach ($j['voidedPurchases'] ?? [] as $v) {
            $out['checked']++;
            $tok = (string)($v['purchaseToken'] ?? '');
            $hash = hash('sha256', $tok);
            $s = db()->prepare("SELECT s.id, s.user_id, s.points FROM jdv_play_purchases p JOIN jdv_support s ON s.id = p.support_id
                                 WHERE p.token_hash = ?");
            $s->bind_param('s', $hash);
            $row = fetch_one($s);
            if ($row === null) { $out['unknown']++; continue; }
            $sid = (int)$row['id'];
            $reason = (int)($v['voidedReason'] ?? -1);
            db()->begin_transaction();
            try {
                $r = db()->prepare("INSERT IGNORE INTO jdv_support_refunds (support_id, voided_reason) VALUES (?, ?)");
                $r->bind_param('ii', $sid, $reason);
                $r->execute();
                $fresh = $r->affected_rows === 1;
                $r->close();
                if ($fresh) {
                    $pts = -(int)$row['points'];
                    jdv_ledger_add((int)$row['user_id'], 'support', null, 'refund:' . $sid, $pts);
                    $out['refunded']++;
                    $out['points_taken'] += -$pts;
                }
                db()->commit();
            } catch (Throwable $e) {
                db()->rollback();
                throw $e;
            }
        }
        $next = $j['tokenPagination']['nextPageToken'] ?? null;
        if (!is_string($next) || $next === '') break;
        $q['token'] = $next;
    }
    if ($out['refunded'] > 0) {
        $d = json_encode($out);
        $l = db()->prepare("INSERT INTO jdv_admin_log (actor, action, target, detail) VALUES (?, 'support.refunds', 'play', ?)");
        $l->bind_param('ss', $actor, $d);
        $l->execute();
        $l->close();
    }
    return $out;
}
