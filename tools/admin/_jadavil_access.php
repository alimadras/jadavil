<?php
// Gated Fatimid section: access requests, the section gate, and the
// admin's review of requests. Deploy to horizons/admin/_jadavil_access.php.
//
// The ITS ID and the Jamea TR number are sensitive community identifiers:
//  - stored only in jdv_access_requests, encrypted (AES-256-GCM with
//    $JADAVIL_ACCESS_KEY, bound to the user and the field);
//  - never returned by any API op, never written to a log, never put in an
//    error message;
//  - wiped when a request is rejected, revoked or withdrawn;
//  - decrypted only by the admin page (jdv_access_admin_list).

declare(strict_types=1);

const ACCESS_STATUSES = ['pending', 'approved', 'rejected', 'revoked', 'withdrawn'];
const ITS_PATTERN = '/^[0-9]{8}$/';
const TR_PATTERN = '/^[A-Za-z0-9][A-Za-z0-9\/ -]{0,19}$/';
const ACCESS_NOTE_MAX = 500;

class AccessError extends Exception {}

// ---- the gate ----------------------------------------------------------------

/**
 * Sections the caller may read: 'general' for everyone, plus 'fatimid' for
 * a reader whose request was approved (admins too: no automatic access). Applied in
 * SQL by every read op, so gated rows never reach other clients.
 */
function jdv_allowed_sections(?array $user): array {
    static $cache = [];
    if ($user === null || !isset($user['id'])) return ['general'];
    $id = (int)$user['id'];
    if (!array_key_exists($id, $cache)) {
        $s = db()->prepare("SELECT fatimid_access FROM jdv_profiles WHERE user_id = ?");
        $s->bind_param('i', $id);
        $p = fetch_one($s);
        $cache[$id] = $p !== null && $p['fatimid_access'] === 'approved' ? ['general', 'fatimid'] : ['general'];
    }
    return $cache[$id];
}

/**
 * The allowed sections narrowed to the ones asked for (none asked = all
 * allowed). Asking only for a section you may not read gives no rows,
 * not an error: the answer looks the same as an empty section.
 */
function jdv_sections_for(?array $user, array $asked): array {
    $allowed = jdv_allowed_sections($user);
    if ($asked === []) return $allowed;
    $both = array_values(array_intersect($allowed, $asked));
    return $both === [] ? ['-none-'] : $both;
}

// ---- encryption ----------------------------------------------------------------

/** The raw 32-byte key, or null when it is not configured. */
function jdv_access_key(): ?string {
    global $JADAVIL_ACCESS_KEY;
    $hex = isset($JADAVIL_ACCESS_KEY) && is_string($JADAVIL_ACCESS_KEY) ? strtolower(trim($JADAVIL_ACCESS_KEY)) : '';
    if (!preg_match('/^[0-9a-f]{64}$/', $hex)) return null;
    return hex2bin($hex);
}

function jdv_access_require_key(): string {
    $k = jdv_access_key();
    if ($k === null || !function_exists('openssl_encrypt')) throw new AccessError('server_config');
    return $k;
}

/** Sub-keys, so the encryption key and the lookup key are never the same bytes. */
function jdv_access_subkey(string $purpose): string {
    return hash_hmac('sha256', 'jadavil-access:' . $purpose, jdv_access_require_key(), true);
}

function jdv_access_encrypt(string $plain, int $userId, string $field): string {
    $iv = random_bytes(12);
    $tag = '';
    $ct = openssl_encrypt($plain, 'aes-256-gcm', jdv_access_subkey('enc'), OPENSSL_RAW_DATA, $iv, $tag,
                          "jdv:$userId:$field", 16);
    if ($ct === false) throw new AccessError('server_config');
    return 'v1:' . base64_encode($iv . $tag . $ct);
}

/** null if the value is missing, the key is wrong, or it belongs to another user/field. */
function jdv_access_decrypt(?string $stored, int $userId, string $field): ?string {
    if ($stored === null || strncmp($stored, 'v1:', 3) !== 0 || jdv_access_key() === null) return null;
    $raw = base64_decode(substr($stored, 3), true);
    if ($raw === false || strlen($raw) < 29) return null;
    $plain = openssl_decrypt(substr($raw, 28), 'aes-256-gcm', jdv_access_subkey('enc'), OPENSSL_RAW_DATA,
                             substr($raw, 0, 12), substr($raw, 12, 16), "jdv:$userId:$field");
    return $plain === false ? null : $plain;
}

function jdv_its_hash(string $its): string {
    return hash_hmac('sha256', 'its:' . $its, jdv_access_subkey('lookup'));
}

// ---- reader ops ----------------------------------------------------------------

function jdv_access_row(int $userId): ?array {
    $s = db()->prepare("SELECT * FROM jdv_access_requests WHERE user_id = ?");
    $s->bind_param('i', $userId);
    return fetch_one($s);
}

/** What the reader may know about their request. Never the numbers. */
function jdv_access_status(int $userId): array {
    $r = jdv_access_row($userId);
    if ($r === null || $r['status'] === 'withdrawn') {
        return ['status' => 'none', 'alumnus' => false, 'submitted_at' => null, 'reviewed_at' => null, 'note' => null,
                'can_request' => jdv_access_key() !== null];
    }
    $iso = function ($t) { return $t === null ? null : str_replace(' ', 'T', (string)$t) . 'Z'; };
    return [
        'status' => $r['status'],
        'alumnus' => (int)$r['alumnus'] === 1,
        'submitted_at' => $iso($r['submitted_at']),
        'reviewed_at' => $iso($r['reviewed_at']),
        // The editor's reason is shown when a request was turned down or access ended.
        'note' => in_array($r['status'], ['rejected', 'revoked'], true) ? $r['admin_note'] : null,
        'can_request' => jdv_access_key() !== null,
    ];
}

function jdv_set_profile_access(int $userId, string $status): void {
    jdv_profile($userId);
    $s = db()->prepare("UPDATE jdv_profiles SET fatimid_access = ? WHERE user_id = ?");
    $s->bind_param('si', $status, $userId);
    $s->execute();
    $s->close();
}

/**
 * op requestFatimidAccess {its_id, alumnus, tr_no?, note?}. A pending,
 * rejected or revoked request is replaced; an approved one is refused.
 * Errors name the field only, never its value.
 */
function jdv_access_request(int $userId, array $b): array {
    $its = $b['its_id'] ?? null;
    if (!is_string($its) || !preg_match(ITS_PATTERN, $its)) throw new AccessError('field:its_id');
    $alumnus = $b['alumnus'] ?? false;
    if (!is_bool($alumnus)) throw new AccessError('field:alumnus');
    $tr = null;
    if ($alumnus) {
        $tr = $b['tr_no'] ?? null;
        if (!is_string($tr)) throw new AccessError('field:tr_no');
        $tr = trim($tr);
        if (!preg_match(TR_PATTERN, $tr)) throw new AccessError('field:tr_no');
    }
    $note = $b['note'] ?? null;
    if ($note !== null) {
        if (!is_string($note)) throw new AccessError('field:note');
        $note = trim(preg_replace('/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/u', '', $note) ?? '');
        if (mb_strlen($note) > ACCESS_NOTE_MAX) throw new AccessError('field:note');
        if ($note === '') $note = null;
    }
    jdv_access_require_key();
    $cur = jdv_access_row($userId);
    if ($cur !== null && $cur['status'] === 'approved') throw new AccessError('already_approved');

    $itsEnc = jdv_access_encrypt($its, $userId, 'its');
    $hash = jdv_its_hash($its);
    $trEnc = $tr === null ? null : jdv_access_encrypt($tr, $userId, 'tr');
    $al = $alumnus ? 1 : 0;
    db()->begin_transaction();
    try {
        $s = db()->prepare(
            "INSERT INTO jdv_access_requests (user_id, status, its_enc, its_hash, alumnus, tr_enc, note, submitted_at)
             VALUES (?, 'pending', ?, ?, ?, ?, ?, NOW())
             ON DUPLICATE KEY UPDATE status = 'pending', its_enc = VALUES(its_enc), its_hash = VALUES(its_hash),
                alumnus = VALUES(alumnus), tr_enc = VALUES(tr_enc), note = VALUES(note), admin_note = NULL,
                reviewed_by = NULL, reviewed_at = NULL, submitted_at = NOW()");
        $s->bind_param('ississ', $userId, $itsEnc, $hash, $al, $trEnc, $note);
        $s->execute();
        $s->close();
        jdv_set_profile_access($userId, 'pending');
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    return jdv_access_status($userId);
}

/** op withdrawFatimidAccess: cancel a request or give up access; the numbers are wiped. */
function jdv_access_withdraw(int $userId): array {
    db()->begin_transaction();
    try {
        $s = db()->prepare("UPDATE jdv_access_requests SET status = 'withdrawn', its_enc = NULL, its_hash = NULL,
                                   tr_enc = NULL, note = NULL WHERE user_id = ?");
        $s->bind_param('i', $userId);
        $s->execute();
        $s->close();
        jdv_set_profile_access($userId, 'none');
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    return jdv_access_status($userId);
}

// ---- admin ---------------------------------------------------------------------

function jdv_access_counts(): array {
    $out = array_fill_keys(ACCESS_STATUSES, 0);
    foreach (fetch_all(db()->prepare("SELECT status, COUNT(*) AS n FROM jdv_access_requests GROUP BY status")) as $r) {
        $out[$r['status']] = (int)$r['n'];
    }
    return $out;
}

/**
 * Requests in one status for the admin page, oldest waiting first. Only
 * here are the numbers decrypted; 'shared_its' counts other accounts with
 * the same ITS ID (pending or approved).
 */
function jdv_access_admin_list(string $status, int $limit, int $offset): array {
    if (!in_array($status, ACCESS_STATUSES, true)) $status = 'pending';
    $s = db()->prepare(
        "SELECT r.*, u.email, u.display_name, p.alias, p.points,
                (SELECT COUNT(*) FROM jdv_access_requests o
                  WHERE o.its_hash = r.its_hash AND o.user_id <> r.user_id
                    AND o.status IN ('pending', 'approved')) AS shared_its
           FROM jdv_access_requests r
           JOIN users u ON u.id = r.user_id
           LEFT JOIN jdv_profiles p ON p.user_id = r.user_id
          WHERE r.status = ?
          ORDER BY " . ($status === 'pending' ? 'r.submitted_at ASC' : 'r.reviewed_at DESC, r.id DESC') . "
          LIMIT ? OFFSET ?");
    $s->bind_param('sii', $status, $limit, $offset);
    $rows = fetch_all($s);
    foreach ($rows as &$r) {
        $uid = (int)$r['user_id'];
        $r['its'] = jdv_access_decrypt($r['its_enc'], $uid, 'its');
        $r['tr'] = jdv_access_decrypt($r['tr_enc'], $uid, 'tr');
        $r['undecryptable'] = ($r['its_enc'] !== null && $r['its'] === null);
        unset($r['its_enc'], $r['tr_enc'], $r['its_hash']);
    }
    return $rows;
}

/**
 * approve (pending -> approved), reject (pending -> rejected), revoke
 * (approved -> revoked). Rejecting or revoking wipes the numbers. Returns
 * the number of requests changed. The admin log names the reader only.
 */
function jdv_access_decide(string $actor, string $action, array $ids, string $note): int {
    $map = ['approve' => ['pending', 'approved'], 'reject' => ['pending', 'rejected'], 'revoke' => ['approved', 'revoked']];
    if (!isset($map[$action]) || $ids === []) return 0;
    [$from, $to] = $map[$action];
    $note = trim(mb_substr($note, 0, ACCESS_NOTE_MAX));
    $note = $note === '' ? null : $note;
    $wipe = $to === 'approved' ? '' : ', its_enc = NULL, its_hash = NULL, tr_enc = NULL';
    $n = 0;
    foreach ($ids as $id) {
        $id = (int)$id;
        db()->begin_transaction();
        try {
            $s = db()->prepare("SELECT user_id FROM jdv_access_requests WHERE id = ? AND status = ? FOR UPDATE");
            $s->bind_param('is', $id, $from);
            $r = fetch_one($s);
            if ($r === null) {
                db()->rollback();
                continue;
            }
            $uid = (int)$r['user_id'];
            $u = db()->prepare("UPDATE jdv_access_requests SET status = ?, admin_note = ?, reviewed_by = ?,
                                       reviewed_at = NOW() $wipe WHERE id = ?");
            $u->bind_param('sssi', $to, $note, $actor, $id);
            $u->execute();
            $u->close();
            jdv_set_profile_access($uid, $to);
            db()->commit();
        } catch (Throwable $e) {
            db()->rollback();
            throw $e;
        }
        jdv_admin_log($actor, "access.$action", "user:$uid", $note === null ? [] : ['note' => $note]);
        $n++;
    }
    return $n;
}
