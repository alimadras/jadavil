<?php
// Leaderboard: top readers by points, per period and contribution kind.
// Deploy to horizons/admin/_jadavil_leaderboard.php.
//
// Hidden readers (jdv_profiles.leaderboard_visible = 0) never appear and
// have no rank. Names are public names only (jdv_public_name). Top lists
// are cached in jdv_leaderboard_cache for $JADAVIL_LEADERBOARD_TTL seconds
// (default 600); the caller's own row is always computed live.

declare(strict_types=1);

const LEADERBOARD_PERIODS = ['week', 'month', 'all'];
/** Board kind -> ledger kinds (null = every kind). */
const LEADERBOARD_KINDS = [
    'all' => null,
    'verifiers' => ['verdict', 'alt_date', 'correction', 'link'],
    'translators' => ['translation'],
    'witnesses' => ['witness'],
    'discussion' => ['comment'],
    'supporters' => ['support'],   // Phase 6
];
const LEADERBOARD_TOP = 100;

function jdv_leaderboard_ttl(): int {
    global $JADAVIL_LEADERBOARD_TTL;
    return isset($JADAVIL_LEADERBOARD_TTL) ? max(0, (int)$JADAVIL_LEADERBOARD_TTL) : 600;
}

/** Start of the period in UTC ('Y-m-d H:i:s'), null for all time. Weeks start Monday. */
function jdv_period_start(string $period, ?int $now = null): ?string {
    $now = $now ?? time();
    if ($period === 'week') {
        $dow = (int)gmdate('N', $now);  // 1 = Monday
        return gmdate('Y-m-d 00:00:00', $now - ($dow - 1) * 86400);
    }
    if ($period === 'month') return gmdate('Y-m-01 00:00:00', $now);
    return null;
}

/** "... AND l.kind IN (?, ?)" plus its binds, for a board kind. */
function jdv_kind_filter(string $kind): array {
    $kinds = LEADERBOARD_KINDS[$kind];
    if ($kinds === null) return ['', '', []];
    return [' AND l.kind IN (' . jdv_placeholders(count($kinds)) . ')', str_repeat('s', count($kinds)), $kinds];
}

/** The top list, uncached: [{user_id, name, points, total}], best first. */
function jdv_leaderboard_compute(string $period, string $kind, ?string $start): array {
    if ($start === null && $kind === 'all') {
        $stmt = db()->prepare(
            "SELECT p.user_id, p.points AS pts, p.points AS total, p.alias, u.display_name
               FROM jdv_profiles p JOIN users u ON u.id = p.user_id
              WHERE p.leaderboard_visible = 1 AND p.points > 0
              ORDER BY p.points DESC, p.user_id LIMIT " . LEADERBOARD_TOP);
    } else {
        [$sql, $types, $binds] = jdv_kind_filter($kind);
        $where = $start === null ? '1 = 1' : 'l.created_at >= ?';
        $stmt = db()->prepare(
            "SELECT l.user_id, SUM(l.points) AS pts, p.points AS total, p.alias, u.display_name
               FROM jdv_points_ledger l
               JOIN jdv_profiles p ON p.user_id = l.user_id AND p.leaderboard_visible = 1
               JOIN users u ON u.id = l.user_id
              WHERE $where $sql
              GROUP BY l.user_id, p.points, p.alias, u.display_name
             HAVING pts > 0
              ORDER BY pts DESC, l.user_id LIMIT " . LEADERBOARD_TOP);
        $allBinds = $start === null ? $binds : array_merge([$start], $binds);
        if ($allBinds !== []) jdv_bind($stmt, ($start === null ? '' : 's') . $types, $allBinds);
    }
    $out = [];
    foreach (fetch_all($stmt) as $r) {
        $out[] = ['user_id' => (int)$r['user_id'], 'name' => jdv_public_name($r['alias'], $r['display_name']),
                  'points' => (int)$r['pts'], 'total' => (int)$r['total']];
    }
    return $out;
}

/** Competition ranks (1, 2, 2, 4) over a best-first list. */
function jdv_rank(array $rows): array {
    $rank = 0;
    $prev = null;
    foreach ($rows as $i => &$r) {
        if ($prev === null || $r['points'] < $prev) $rank = $i + 1;
        $r['rank'] = $rank;
        $prev = $r['points'];
    }
    unset($r);
    return $rows;
}

/** The cached top list (and when it was computed). */
function jdv_leaderboard_top(string $period, string $kind, ?string $start): array {
    $window = $start ?? '';
    $ttl = jdv_leaderboard_ttl();
    if ($ttl > 0) {
        $get = db()->prepare(
            "SELECT payload, DATE_FORMAT(computed_at, '%Y-%m-%dT%H:%i:%sZ') AS at
               FROM jdv_leaderboard_cache
              WHERE period = ? AND kind = ? AND window_start = ?
                AND computed_at >= UTC_TIMESTAMP() - INTERVAL ? SECOND");
        $get->bind_param('sssi', $period, $kind, $window, $ttl);
        $hit = fetch_one($get);
        if ($hit !== null) return [json_decode($hit['payload'], true), $hit['at']];
    }
    $rows = jdv_rank(jdv_leaderboard_compute($period, $kind, $start));
    $at = gmdate('Y-m-d\TH:i:s\Z');
    if ($ttl > 0) {
        $json = json_encode($rows, JSON_UNESCAPED_UNICODE);
        $put = db()->prepare(
            "INSERT INTO jdv_leaderboard_cache (period, kind, window_start, computed_at, payload)
             VALUES (?, ?, ?, UTC_TIMESTAMP(), ?)
             ON DUPLICATE KEY UPDATE window_start = VALUES(window_start),
                                     computed_at = VALUES(computed_at), payload = VALUES(payload)");
        $put->bind_param('ssss', $period, $kind, $window, $json);
        $put->execute();
        $put->close();
    }
    return [$rows, $at];
}

/**
 * The caller's points and rank on this board, always live (the top list
 * may be up to the cache TTL old). in_top: whether the cached list has them.
 */
function jdv_leaderboard_me(array $user, string $kind, ?string $start, array $top): array {
    $uid = (int)$user['id'];
    $p = jdv_profile($uid);
    $visible = (int)$p['leaderboard_visible'] === 1;
    $inTop = false;
    foreach ($top as $r) {
        if ($r['user_id'] === $uid) $inTop = true;
    }
    [$sql, $types, $binds] = jdv_kind_filter($kind);
    if ($start === null && $kind === 'all') {
        $mine = (int)$p['points'];
    } else {
        $where = $start === null ? '' : ' AND l.created_at >= ?';
        $stmt = db()->prepare("SELECT COALESCE(SUM(l.points), 0) AS s FROM jdv_points_ledger l
                                WHERE l.user_id = ?$where$sql");
        $vals = array_merge([$uid], $start === null ? [] : [$start], $binds);
        jdv_bind($stmt, 'i' . ($start === null ? '' : 's') . $types, $vals);
        $mine = (int)fetch_one($stmt)['s'];
    }
    if (!$visible || $mine <= 0) return ['rank' => null, 'points' => $mine, 'visible' => $visible, 'in_top' => false];
    if ($start === null && $kind === 'all') {
        $stmt = db()->prepare("SELECT COUNT(*) AS n FROM jdv_profiles WHERE leaderboard_visible = 1 AND points > ?");
        $stmt->bind_param('i', $mine);
    } else {
        $where = $start === null ? '1 = 1' : 'l.created_at >= ?';
        $stmt = db()->prepare(
            "SELECT COUNT(*) AS n FROM (
                SELECT l.user_id FROM jdv_points_ledger l
                  JOIN jdv_profiles p ON p.user_id = l.user_id AND p.leaderboard_visible = 1
                 WHERE $where $sql GROUP BY l.user_id HAVING SUM(l.points) > ?) t");
        $vals = array_merge($start === null ? [] : [$start], $binds, [$mine]);
        jdv_bind($stmt, ($start === null ? '' : 's') . $types . 'i', $vals);
    }
    return ['rank' => (int)fetch_one($stmt)['n'] + 1, 'points' => $mine, 'visible' => true, 'in_top' => $inTop];
}

/** op leaderboard {period, kind, limit}. */
function jdv_leaderboard(?array $user, string $period, string $kind, int $limit): array {
    $start = jdv_period_start($period);
    [$top, $at] = jdv_leaderboard_top($period, $kind, $start);
    $uid = $user === null ? null : (int)$user['id'];
    $rows = [];
    foreach (array_slice($top, 0, $limit) as $r) {
        $row = ['rank' => $r['rank'], 'name' => $r['name'], 'points' => $r['points'], 'total' => $r['total']];
        if ($r['user_id'] === $uid) $row['me'] = true;
        $rows[] = $row;
    }
    return [
        'period' => $period,
        'kind' => $kind,
        'since' => $start === null ? null : str_replace(' ', 'T', $start) . 'Z',
        'as_of' => $at,
        'rows' => $rows,
        'me' => $user === null ? null : jdv_leaderboard_me($user, $kind, $start, $top),
    ];
}
