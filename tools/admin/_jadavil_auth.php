<?php
// Sign-in for Jadavil: Google / Apple ID-token verification, the shared
// users + auth_tokens tables (same as Lisanish, so one account works in
// both apps), and the Jadavil profile (jdv_profiles).
// Deploy to horizons/admin/_jadavil_auth.php.
//
// Config (db_config.php):
//   $JADAVIL_GOOGLE_OAUTH_CLIENT_IDS  accepted `aud` values for Google ID
//                                     tokens (the Web client id the app passes
//                                     as serverClientId, plus the iOS one).
//                                     Falls back to Lisanish's
//                                     $GOOGLE_OAUTH_CLIENT_IDS when unset.
//   $JADAVIL_APPLE_OAUTH_CLIENT_IDS   accepted `aud` for Apple (the bundle id
//                                     com.musaaid.jadavil, plus a Services ID
//                                     if web/Android Apple sign-in is set up).
// Test-only overrides: $JADAVIL_GOOGLE_TOKENINFO_URL, $JADAVIL_APPLE_JWKS_URL.

declare(strict_types=1);

const FATIMID_ACCESS_STATES = ['none', 'pending', 'approved', 'rejected'];
const ALIAS_MAX = 40;

function jdv_google_client_ids(): array {
    global $JADAVIL_GOOGLE_OAUTH_CLIENT_IDS, $GOOGLE_OAUTH_CLIENT_IDS;
    if (isset($JADAVIL_GOOGLE_OAUTH_CLIENT_IDS) && is_array($JADAVIL_GOOGLE_OAUTH_CLIENT_IDS)
        && $JADAVIL_GOOGLE_OAUTH_CLIENT_IDS !== []) {
        return $JADAVIL_GOOGLE_OAUTH_CLIENT_IDS;
    }
    return isset($GOOGLE_OAUTH_CLIENT_IDS) && is_array($GOOGLE_OAUTH_CLIENT_IDS) ? $GOOGLE_OAUTH_CLIENT_IDS : [];
}

function jdv_apple_client_ids(): array {
    global $JADAVIL_APPLE_OAUTH_CLIENT_IDS;
    return isset($JADAVIL_APPLE_OAUTH_CLIENT_IDS) && is_array($JADAVIL_APPLE_OAUTH_CLIENT_IDS)
        ? $JADAVIL_APPLE_OAUTH_CLIENT_IDS : [];
}

/** GET a URL with a short timeout; returns the body or null. */
function jdv_http_get(string $url): ?string {
    $ctx = stream_context_create(['http' => ['timeout' => 6, 'ignore_errors' => true]]);
    $raw = @file_get_contents($url, false, $ctx);
    return $raw === false ? null : $raw;
}

// ---- Google ----------------------------------------------------------------

/** Verify a Google ID token via tokeninfo. Returns its claims or aborts 401. */
function jdv_verify_google(string $idToken): array {
    global $JADAVIL_GOOGLE_TOKENINFO_URL;
    $ids = jdv_google_client_ids();
    if ($ids === []) fail(500, 'server_config', ['missing' => 'JADAVIL_GOOGLE_OAUTH_CLIENT_IDS']);
    $base = isset($JADAVIL_GOOGLE_TOKENINFO_URL) && is_string($JADAVIL_GOOGLE_TOKENINFO_URL)
        ? $JADAVIL_GOOGLE_TOKENINFO_URL : 'https://oauth2.googleapis.com/tokeninfo';
    $raw = jdv_http_get($base . '?id_token=' . urlencode($idToken));
    if ($raw === null) fail(401, 'google_verify_network');
    $data = json_decode($raw, true);
    if (!is_array($data) || !isset($data['sub'], $data['aud'])) fail(401, 'google_verify_shape');
    if (!in_array($data['aud'], $ids, true)) fail(401, 'google_verify_aud');
    if (!in_array($data['iss'] ?? '', ['accounts.google.com', 'https://accounts.google.com'], true)) {
        fail(401, 'google_verify_iss');
    }
    if (!isset($data['exp']) || (int)$data['exp'] < time()) fail(401, 'google_verify_expired');
    return $data;
}

// ---- Apple -----------------------------------------------------------------

function jdv_b64url_decode(string $s) {
    return base64_decode(strtr($s, '-_', '+/') . str_repeat('=', (4 - strlen($s) % 4) % 4), true);
}

function jdv_asn1_len(int $n): string {
    if ($n < 128) return chr($n);
    $bytes = '';
    while ($n > 0) { $bytes = chr($n & 0xff) . $bytes; $n >>= 8; }
    return chr(0x80 | strlen($bytes)) . $bytes;
}

/** RSA public key (raw n, e) -> PEM SubjectPublicKeyInfo. */
function jdv_rsa_pem(string $n, string $e): string {
    $int = function (string $b): string {
        if (ord($b[0]) >= 0x80) $b = "\x00" . $b;
        return "\x02" . jdv_asn1_len(strlen($b)) . $b;
    };
    $seq = $int($n) . $int($e);
    $rsa = "\x30" . jdv_asn1_len(strlen($seq)) . $seq;
    $bits = "\x03" . jdv_asn1_len(strlen($rsa) + 1) . "\x00" . $rsa;
    $alg = "\x30\x0d\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01\x05\x00";
    $spki = "\x30" . jdv_asn1_len(strlen($alg . $bits)) . $alg . $bits;
    return "-----BEGIN PUBLIC KEY-----\n" . chunk_split(base64_encode($spki), 64, "\n")
        . "-----END PUBLIC KEY-----\n";
}

/** Verify an Apple identity token (RS256 JWT against Apple's JWKS). */
function jdv_verify_apple(string $idToken): array {
    global $JADAVIL_APPLE_JWKS_URL;
    $ids = jdv_apple_client_ids();
    if ($ids === []) fail(500, 'server_config', ['missing' => 'JADAVIL_APPLE_OAUTH_CLIENT_IDS']);
    $parts = explode('.', $idToken);
    if (count($parts) !== 3) fail(401, 'apple_verify_shape');
    [$h64, $p64, $s64] = $parts;
    $header = json_decode((string)jdv_b64url_decode($h64), true);
    $payload = json_decode((string)jdv_b64url_decode($p64), true);
    $sig = jdv_b64url_decode($s64);
    if (!is_array($header) || !is_array($payload) || $sig === false
        || ($header['alg'] ?? '') !== 'RS256' || empty($header['kid'])) {
        fail(401, 'apple_verify_header');
    }

    $jwksUrl = isset($JADAVIL_APPLE_JWKS_URL) && is_string($JADAVIL_APPLE_JWKS_URL)
        ? $JADAVIL_APPLE_JWKS_URL : 'https://appleid.apple.com/auth/keys';
    $cache = sys_get_temp_dir() . '/jdv_jwks_' . sha1($jwksUrl) . '.json';
    $find = function ($jwks, string $kid) {
        if (!is_array($jwks) || !isset($jwks['keys']) || !is_array($jwks['keys'])) return null;
        foreach ($jwks['keys'] as $k) if (($k['kid'] ?? '') === $kid) return $k;
        return null;
    };
    $jwk = null;
    if (is_file($cache) && time() - (int)filemtime($cache) < 86400) {
        $jwk = $find(json_decode((string)@file_get_contents($cache), true), $header['kid']);
    }
    if ($jwk === null) {  // unknown kid: Apple rotated keys, refetch
        $raw = jdv_http_get($jwksUrl);
        if ($raw === null) fail(401, 'apple_verify_jwks_fetch');
        @file_put_contents($cache, $raw);
        $jwk = $find(json_decode($raw, true), $header['kid']);
        if ($jwk === null) fail(401, 'apple_verify_kid');
    }
    $n = jdv_b64url_decode((string)($jwk['n'] ?? ''));
    $e = jdv_b64url_decode((string)($jwk['e'] ?? ''));
    if (!$n || !$e) fail(401, 'apple_verify_kid');
    if (openssl_verify("$h64.$p64", $sig, jdv_rsa_pem($n, $e), OPENSSL_ALGO_SHA256) !== 1) {
        fail(401, 'apple_verify_sig');
    }
    if (($payload['iss'] ?? '') !== 'https://appleid.apple.com') fail(401, 'apple_verify_iss');
    if (!in_array($payload['aud'] ?? '', $ids, true)) fail(401, 'apple_verify_aud');
    if (!isset($payload['exp']) || (int)$payload['exp'] < time()) fail(401, 'apple_verify_expired');
    if (empty($payload['sub']) || !is_string($payload['sub'])) fail(401, 'apple_verify_sub');
    return $payload;
}

// ---- users + tokens ----------------------------------------------------------

/** Upsert the shared users row for provider + subject; returns its id. */
function jdv_upsert_user(string $provider, string $sub, ?string $email, ?string $name): int {
    $col = $provider === 'apple' ? 'apple_sub' : 'google_sub';
    $find = db()->prepare("SELECT id FROM users WHERE `$col` = ?");
    $find->bind_param('s', $sub);
    $row = fetch_one($find);
    if ($row !== null) {
        $id = (int)$row['id'];
        // Apple sends the name only on the first sign-in: never clobber it.
        $upd = db()->prepare("UPDATE users SET email = COALESCE(?, email),
                                              display_name = COALESCE(?, display_name) WHERE id = ?");
        $upd->bind_param('ssi', $email, $name, $id);
        $upd->execute();
        $upd->close();
        return $id;
    }
    $ins = db()->prepare("INSERT INTO users (`$col`, email, display_name) VALUES (?, ?, ?)");
    $ins->bind_param('sss', $sub, $email, $name);
    $ins->execute();
    $id = (int)db()->insert_id;
    $ins->close();
    return $id;
}

function jdv_issue_token(int $userId): string {
    $token = bin2hex(random_bytes(32));
    $stmt = db()->prepare("INSERT INTO auth_tokens (token, user_id) VALUES (?, ?)");
    $stmt->bind_param('si', $token, $userId);
    $stmt->execute();
    $stmt->close();
    return $token;
}

function jdv_revoke_token(string $token): void {
    $stmt = db()->prepare("DELETE FROM auth_tokens WHERE token = ?");
    $stmt->bind_param('s', $token);
    $stmt->execute();
    $stmt->close();
}

/** The Jadavil profile row, created on first use. */
function jdv_profile(int $userId): array {
    $ins = db()->prepare("INSERT IGNORE INTO jdv_profiles (user_id) VALUES (?)");
    $ins->bind_param('i', $userId);
    $ins->execute();
    $ins->close();
    $get = db()->prepare("SELECT alias, leaderboard_visible, points, fatimid_access
                            FROM jdv_profiles WHERE user_id = ?");
    $get->bind_param('i', $userId);
    return fetch_one($get);
}

/**
 * The name other readers see: the alias, else the first name and the
 * initial of the last ("Ali M."), else "Reader". Never the full name or
 * the email.
 */
function jdv_public_name(?string $alias, ?string $displayName): string {
    if ($alias !== null && trim($alias) !== '') return trim($alias);
    $parts = preg_split('/\s+/u', trim((string)$displayName), -1, PREG_SPLIT_NO_EMPTY);
    if (!$parts) return 'Reader';
    $name = $parts[0];
    if (count($parts) > 1) $name .= ' ' . mb_strtoupper(mb_substr(end($parts), 0, 1, 'UTF-8'), 'UTF-8') . '.';
    return $name;
}

/** The signed-in user as the app sees it. Never includes provider subjects. */
function jdv_user_public(int $userId): array {
    $stmt = db()->prepare("SELECT id, email, display_name, google_sub, apple_sub FROM users WHERE id = ?");
    $stmt->bind_param('i', $userId);
    $u = fetch_one($stmt);
    $p = jdv_profile($userId);
    $points = (int)$p['points'];
    $visible = (int)$p['leaderboard_visible'] === 1;
    $rank = null;
    if ($visible) {
        $r = db()->prepare("SELECT COUNT(*) + 1 AS r FROM jdv_profiles
                             WHERE leaderboard_visible = 1 AND points > ?");
        $r->bind_param('i', $points);
        $rank = (int)fetch_one($r)['r'];
    }
    return [
        'id' => (int)$u['id'],
        'email' => $u['email'],
        'display_name' => $u['display_name'],
        'alias' => $p['alias'],
        'public_name' => jdv_public_name($p['alias'], $u['display_name']),
        'has_google' => $u['google_sub'] !== null,
        'has_apple' => $u['apple_sub'] !== null,
        'points' => $points,
        'rank' => $rank,
        'leaderboard_visible' => $visible,
        'fatimid_access' => $p['fatimid_access'],
        'guest' => jdv_is_guest($userId),
    ];
}

/**
 * Sign in with a verified identity: users row, profile, fresh token.
 *
 * $current is the caller's signed-in user (bearer), if any. When that is a
 * guest and the identity has no account yet, the identity is attached to the
 * guest's own row: the reader keeps every point and contribution. When the
 * identity already has an account, that account signs in and the answer
 * carries `guest_left` (the guest's points stay with the guest).
 */
function jdv_sign_in(string $provider, array $claims, ?string $nameOverride = null, ?array $current = null): array {
    $email = isset($claims['email']) && is_string($claims['email']) ? mb_substr($claims['email'], 0, 255) : null;
    $name = $nameOverride ?? (isset($claims['name']) && is_string($claims['name']) ? $claims['name'] : null);
    $name = $name === null || trim($name) === '' ? null : mb_substr(trim($name), 0, 128);
    $sub = (string)$claims['sub'];
    $extra = [];
    $guestId = $current !== null && jdv_is_guest((int)$current['id']) ? (int)$current['id'] : null;
    if ($guestId !== null) {
        $col = $provider === 'apple' ? 'apple_sub' : 'google_sub';
        $find = db()->prepare("SELECT id FROM users WHERE `$col` = ?");
        $find->bind_param('s', $sub);
        if (fetch_one($find) === null) {
            $upd = db()->prepare("UPDATE users SET `$col` = ?, email = COALESCE(?, email),
                                          display_name = COALESCE(?, display_name) WHERE id = ?");
            $upd->bind_param('sssi', $sub, $email, $name, $guestId);
            $upd->execute();
            $upd->close();
            $l = db()->prepare("UPDATE jdv_guests SET linked_at = NOW() WHERE user_id = ?");
            $l->bind_param('i', $guestId);
            $l->execute();
            $l->close();
            return ['token' => jdv_issue_token($guestId), 'user' => jdv_user_public($guestId), 'linked' => true];
        }
        $extra = ['guest_left' => ['points' => (int)jdv_profile($guestId)['points']]];
    }
    $userId = jdv_upsert_user($provider, $sub, $email, $name);
    return ['token' => jdv_issue_token($userId), 'user' => jdv_user_public($userId)] + $extra;
}

// ---- guests --------------------------------------------------------------------

const GUESTS_PER_IP_PER_DAY = 10;

/** A guest not yet linked to Google / Apple. */
function jdv_is_guest(int $userId): bool {
    $stmt = db()->prepare("SELECT 1 FROM jdv_guests WHERE user_id = ? AND linked_at IS NULL");
    $stmt->bind_param('i', $userId);
    return fetch_one($stmt) !== null;
}

/**
 * op authGuest {secret}: the guest account for this device secret, made on
 * first use. Guests stay off the leaderboard, cannot ask for Fatimid access
 * or buy support, and their votes weigh little (JDV_RULES['weight']['guest']).
 */
function jdv_guest_sign_in(string $secret, string $ip): array {
    global $JADAVIL_API_KEY;
    $hash = hash('sha256', $secret);
    $stmt = db()->prepare("SELECT user_id, linked_at FROM jdv_guests WHERE secret_hash = ?");
    $stmt->bind_param('s', $hash);
    $row = fetch_one($stmt);
    if ($row !== null) {
        // Linked: that account now signs in with Google / Apple only.
        if ($row['linked_at'] !== null) fail(409, 'guest_linked');
        $id = (int)$row['user_id'];
        return ['token' => jdv_issue_token($id), 'user' => jdv_user_public($id)];
    }
    $ipHash = hash_hmac('sha256', $ip, (string)$JADAVIL_API_KEY);
    $c = db()->prepare("SELECT COUNT(*) AS n FROM jdv_guests WHERE ip_hash = ? AND created_at > NOW() - INTERVAL 1 DAY");
    $c->bind_param('s', $ipHash);
    if ((int)fetch_one($c)['n'] >= GUESTS_PER_IP_PER_DAY) fail(429, 'too_many_guests');
    db()->begin_transaction();
    try {
        db()->query("INSERT INTO users (display_name) VALUES (NULL)");
        $id = (int)db()->insert_id;
        $g = db()->prepare("INSERT INTO jdv_guests (user_id, secret_hash, ip_hash) VALUES (?, ?, ?)");
        $g->bind_param('iss', $id, $hash, $ipHash);
        $g->execute();
        $g->close();
        $p = db()->prepare("INSERT INTO jdv_profiles (user_id, leaderboard_visible) VALUES (?, 0)");
        $p->bind_param('i', $id);
        $p->execute();
        $p->close();
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    return ['token' => jdv_issue_token($id), 'user' => jdv_user_public($id)];
}

/** Alias / leaderboard visibility. An alias is plain text, 2-40 chars. */
function jdv_update_profile(int $userId, array $b): array {
    jdv_profile($userId);
    if (array_key_exists('alias', $b)) {
        $alias = $b['alias'];
        if ($alias !== null) {
            if (!is_string($alias)) fail(400, 'field:alias');
            $alias = trim(preg_replace('/\s+/u', ' ', $alias));
            $len = mb_strlen($alias, 'UTF-8');
            if ($alias === '') {
                $alias = null;
            } elseif ($len < 2 || $len > ALIAS_MAX || preg_match('/[\p{C}<>]/u', $alias)) {
                fail(400, 'field:alias');
            }
        }
        $stmt = db()->prepare("UPDATE jdv_profiles SET alias = ? WHERE user_id = ?");
        $stmt->bind_param('si', $alias, $userId);
        $stmt->execute();
        $stmt->close();
    }
    if (array_key_exists('leaderboard_visible', $b)) {
        if (!is_bool($b['leaderboard_visible'])) fail(400, 'field:leaderboard_visible');
        if ($b['leaderboard_visible'] && jdv_is_guest($userId)) fail(403, 'guest');
        $v = $b['leaderboard_visible'] ? 1 : 0;
        $stmt = db()->prepare("UPDATE jdv_profiles SET leaderboard_visible = ? WHERE user_id = ?");
        $stmt->bind_param('ii', $v, $userId);
        $stmt->execute();
        $stmt->close();
    }
    return jdv_user_public($userId);
}
