<?php
// Supporting the app with money (Phase 6). Deploy to horizons/admin/.
//
// $JADAVIL_SUPPORT_MODE in db_config.php: 'off' (default: no purchases),
// 'mock' (test purchases: no money moves, points are real; for testing
// only), 'play' (Google Play purchase tokens verified on the server, see
// _jadavil_play.php; falls back to 'off' until the service account is set).
// Points per tier are SUPPORT_TIERS; the app mirrors them only for display.

declare(strict_types=1);

const SUPPORT_TIERS = [
    'support_1'  => ['cents' => 100,  'points' => 100,  'label' => 'Ink'],
    'support_5'  => ['cents' => 500,  'points' => 600,  'label' => 'Quill'],
    'support_20' => ['cents' => 2000, 'points' => 2500, 'label' => 'Manuscript'],
];

function jdv_support_mode(): string {
    global $JADAVIL_SUPPORT_MODE;
    $m = isset($JADAVIL_SUPPORT_MODE) && is_string($JADAVIL_SUPPORT_MODE) ? $JADAVIL_SUPPORT_MODE : 'off';
    if ($m === 'play') return jdv_play_ready() ? 'play' : 'off';
    return $m === 'mock' ? 'mock' : 'off';
}

/** op supportInfo: mode, tiers, and (signed in) the caller's support total. */
function jdv_support_info(?array $user): array {
    $tiers = [];
    foreach (SUPPORT_TIERS as $id => $t) {
        $tiers[] = ['id' => $id, 'label' => $t['label'], 'cents' => $t['cents'], 'currency' => 'USD', 'points' => $t['points']];
    }
    $mine = null;
    if ($user !== null) {
        $uid = (int)$user['id'];
        $s = db()->prepare("SELECT COUNT(*) AS n, COALESCE(SUM(points), 0) AS p FROM jdv_support WHERE user_id = ?");
        $s->bind_param('i', $uid);
        $r = fetch_one($s);
        $mine = ['count' => (int)$r['n'], 'points' => (int)$r['p']];
    }
    $out = ['mode' => jdv_support_mode(), 'tiers' => $tiers, 'mine' => $mine];
    // The app sets this as the Play purchase's obfuscated account id, so the
    // server can tell the purchase is this reader's.
    if ($user !== null) $out['account_tag'] = jdv_play_account_tag((int)$user['id']);
    return $out;
}

/**
 * op supportPurchase {tier, provider, order_id} (mock) or {tier, provider:
 * 'play', purchase_token}. Idempotent on the order / token. Play errors
 * carry `final`: true means the app should finish the purchase and stop
 * retrying it.
 */
function jdv_support_purchase(array $user, array $b): array {
    $mode = jdv_support_mode();
    if ($mode === 'off') fail(403, 'support_off');
    $tier = $b['tier'] ?? null;
    if (!is_string($tier) || !isset(SUPPORT_TIERS[$tier])) fail(400, 'field:tier');
    $provider = $b['provider'] ?? null;
    if ($provider !== $mode) fail(400, 'field:provider');
    if ($mode === 'play') return jdv_play_purchase($user, $tier, $b);
    $order = $b['order_id'] ?? null;
    if (!is_string($order) || !preg_match('/^[A-Za-z0-9._:-]{8,128}$/', $order)) fail(400, 'field:order_id');

    $t = SUPPORT_TIERS[$tier];
    $uid = (int)$user['id'];
    db()->begin_transaction();
    try {
        $ins = db()->prepare(
            "INSERT IGNORE INTO jdv_support (user_id, tier, provider, order_id, amount_cents, points)
             VALUES (?, ?, ?, ?, ?, ?)");
        $ins->bind_param('isssii', $uid, $tier, $provider, $order, $t['cents'], $t['points']);
        $ins->execute();
        $new = $ins->affected_rows === 1;
        $supportId = (int)db()->insert_id;
        $ins->close();
        $pts = 0;
        if ($new) {
            $pts = jdv_ledger_add($uid, 'support', null, 'order:' . substr((string)$supportId, 0, 10), $t['points']);
        } else {
            $own = db()->prepare("SELECT user_id FROM jdv_support WHERE provider = ? AND order_id = ?");
            $own->bind_param('ss', $provider, $order);
            if ((int)fetch_one($own)['user_id'] !== $uid) {
                db()->rollback();
                fail(409, 'order_used');
            }
        }
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    return ['points' => $pts, 'already' => !$new, 'tier' => $tier];
}
