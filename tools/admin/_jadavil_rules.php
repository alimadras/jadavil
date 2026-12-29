<?php
// Self-regulation (Phase 4): reader weights, event status from weighted
// verdicts, translation promotion, other dates that pass, hidden comments.
// Deploy to horizons/admin/_jadavil_rules.php.
//
// Everything is recomputed on write, for the one event (or engagement)
// touched: no cron. Every threshold lives in JDV_RULES.

declare(strict_types=1);

const JDV_RULES = [
    // A reader's weight: new accounts count little; points and Jadavil
    // account age raise it, up to a cap. Admins count at the cap.
    'weight' => [
        'new_days' => 3, 'new_weight' => 0.25,
        // Guests (no Google / Apple account yet) always count this little,
        // so a pile of throwaway guests cannot verify or dispute events.
        'guest' => 0.1,
        'base' => 1.0, 'per_point' => 0.002, 'per_day' => 0.01, 'max' => 5.0,
    ],
    // Verified: enough weight and mostly "true". Disputed: enough weight and
    // a large "not true" share, or an other date that passed.
    // Every published event is verified; it turns disputed when readers'
    // "not true" weight reaches min_weight and disputed_ratio of all verdicts.
    'verdict' => ['min_weight' => 3.0, 'disputed_ratio' => 0.40],
    // A witness counts as a "true" verdict at this share of their weight,
    // unless they also said "not true".
    'witness_factor' => 1.0,
    // An other date shows on the card once its supporters (proposers of the
    // same date + readers who agree) weigh this much.
    'alt_date' => ['min_weight' => 3.0],
    // A translation becomes the one readers see once other readers' votes
    // weigh this much (the author's own does not count); best one wins.
    'translation' => ['min_weight' => 2.0, 'promotion_bonus' => 10],
    // A comment or testimony is hidden once flags weigh this much.
    'flag' => ['hide_weight' => 3.0],
    // Relevance (timeline level of detail) = the seed baseline (0..1) moved
    // by readers' 1-5 marks: an average of 5 adds max_shift, 1 takes it
    // away, at full strength from full_votes marks. Each witness adds
    // per_witness, up to max_witness.
    'relevance' => ['max_shift' => 0.5, 'full_votes' => 10, 'per_witness' => 0.02, 'max_witness' => 0.2],
];

const FLAG_REASONS = ['spam', 'abuse', 'off_topic', 'false'];

function jdv_weights(array $userIds): array {
    global $JADAVIL_ADMIN_USER_IDS;
    $userIds = array_values(array_unique(array_map('intval', $userIds)));
    if ($userIds === []) return [];
    $w = JDV_RULES['weight'];
    $admins = isset($JADAVIL_ADMIN_USER_IDS) && is_array($JADAVIL_ADMIN_USER_IDS)
        ? array_map('intval', $JADAVIL_ADMIN_USER_IDS) : [];
    $stmt = db()->prepare(
        "SELECT p.user_id, p.points, TIMESTAMPDIFF(DAY, p.created_at, NOW()) AS days,
                (g.user_id IS NOT NULL AND g.linked_at IS NULL) AS guest
           FROM jdv_profiles p LEFT JOIN jdv_guests g ON g.user_id = p.user_id
          WHERE p.user_id IN (" . jdv_placeholders(count($userIds)) . ")");
    jdv_bind($stmt, str_repeat('i', count($userIds)), $userIds);
    $out = array_fill_keys($userIds, $w['new_weight']);
    foreach (fetch_all($stmt) as $r) {
        $uid = (int)$r['user_id'];
        $days = max(0, (int)$r['days']);
        if (in_array($uid, $admins, true)) {
            $out[$uid] = $w['max'];
        } elseif ((int)$r['guest'] === 1) {
            $out[$uid] = $w['guest'];
        } elseif ($days < $w['new_days']) {
            $out[$uid] = $w['new_weight'];
        } else {
            $out[$uid] = min($w['max'], $w['base'] + max(0, (int)$r['points']) * $w['per_point'] + $days * $w['per_day']);
        }
    }
    return $out;
}

function jdv_weight(int $userId): float {
    return jdv_weights([$userId])[$userId];
}

function jdv_json($v): string {
    return json_encode($v, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
}

/** Sum of weights of the voters (value = 1) on each engagement id. */
function jdv_vote_support(array $engagementIds, array $excludeUsers = []): array {
    if ($engagementIds === []) return [];
    $stmt = db()->prepare(
        "SELECT engagement_id, user_id FROM jdv_votes
          WHERE value = 1 AND engagement_id IN (" . jdv_placeholders(count($engagementIds)) . ")");
    jdv_bind($stmt, str_repeat('i', count($engagementIds)), $engagementIds);
    $rows = fetch_all($stmt);
    $weights = jdv_weights(array_column($rows, 'user_id'));
    $out = array_fill_keys($engagementIds, 0.0);
    foreach ($rows as $r) {
        $out[(int)$r['engagement_id']] += $weights[(int)$r['user_id']];
    }
    return $out;
}

/**
 * Recompute everything community-driven about one event: status, the
 * translations readers see, the other dates that passed. Writes
 * jdv_event_rules / jdv_event_translations / jdv_event_alt_dates and bumps
 * the event's updated_at when the payload changes. Returns the new status.
 */
function jdv_apply_rules(int $eventId): string {
    $ev = db()->prepare("SELECT status FROM jdv_events WHERE id = ?");
    $ev->bind_param('i', $eventId);
    $row = fetch_one($ev);
    if ($row === null) return 'removed';
    $current = $row['status'];

    // First visit: remember the status the event was published with.
    $ins = db()->prepare("INSERT IGNORE INTO jdv_event_rules (event_id, base_status) VALUES (?, ?)");
    $ins->bind_param('is', $eventId, $current);
    $ins->execute();
    $ins->close();
    $get = db()->prepare("SELECT base_status, override_status FROM jdv_event_rules WHERE event_id = ?");
    $get->bind_param('i', $eventId);
    $rules = fetch_one($get);

    $all = db()->prepare(
        "SELECT id, user_id, kind, ukey, score, body, lang, alt_jdn, extra, status
           FROM jdv_engagements WHERE event_id = ? AND status = 'visible'
            AND kind IN ('verdict', 'witness', 'translation', 'alt_date')");
    $all->bind_param('i', $eventId);
    $rows = fetch_all($all);
    $weights = jdv_weights(array_column($rows, 'user_id'));

    // ---- verdicts ----
    $saidFalse = [];
    $true = 0.0; $false = 0.0;
    foreach ($rows as $r) {
        if ($r['kind'] !== 'verdict') continue;
        $w = $weights[(int)$r['user_id']];
        if ((int)$r['score'] === 1) $true += $w;
        else { $false += $w; $saidFalse[(int)$r['user_id']] = true; }
    }
    $voted = [];
    foreach ($rows as $r) if ($r['kind'] === 'verdict') $voted[(int)$r['user_id']] = true;
    foreach ($rows as $r) {
        // A witness who gave no verdict counts as "true".
        if ($r['kind'] === 'witness' && !isset($voted[(int)$r['user_id']])) {
            $true += $weights[(int)$r['user_id']] * JDV_RULES['witness_factor'];
        }
    }

    // ---- other dates: group by date, support = proposers + agreeing votes ----
    $groups = [];
    $altIds = [];
    foreach ($rows as $r) {
        if ($r['kind'] !== 'alt_date') continue;
        $altIds[] = (int)$r['id'];
        $extra = json_decode((string)$r['extra'], true) ?: [];
        $g = &$groups[$r['ukey']];
        $g['users'][(int)$r['user_id']] = true;
        $g['ids'][] = (int)$r['id'];
        $g['date'] = $extra['date'] ?? null;
        if (isset($extra['source'])) $g['sources'][] = $extra['source'];
        unset($g);
    }
    $altVotes = jdv_vote_support($altIds);
    $altPassed = false;
    $shownAlt = [];
    foreach ($groups as $ukey => $g) {
        $support = 0.0;
        foreach (array_keys($g['users']) as $uid) $support += $weights[$uid];
        foreach ($g['ids'] as $id) $support += $altVotes[$id] ?? 0.0;
        if ($support >= JDV_RULES['alt_date']['min_weight']) {
            $altPassed = true;
            $shownAlt[] = ['ukey' => (string)$ukey, 'date' => $g['date'], 'sources' => array_slice($g['sources'] ?? [], 0, 5),
                           'support' => round($support, 2)];
        }
    }

    // ---- translations: per language, best promoted one ----
    $trIds = [];
    foreach ($rows as $r) if ($r['kind'] === 'translation' && $r['status'] === 'visible') $trIds[] = (int)$r['id'];
    $trVotes = [];
    if ($trIds !== []) {
        // The author's own vote never counts.
        $stmt = db()->prepare(
            "SELECT v.engagement_id, v.user_id FROM jdv_votes v JOIN jdv_engagements g ON g.id = v.engagement_id
              WHERE v.value = 1 AND v.user_id <> g.user_id
                AND v.engagement_id IN (" . jdv_placeholders(count($trIds)) . ")");
        jdv_bind($stmt, str_repeat('i', count($trIds)), $trIds);
        $vr = fetch_all($stmt);
        $vw = jdv_weights(array_column($vr, 'user_id'));
        foreach ($vr as $v) $trVotes[(int)$v['engagement_id']] = ($trVotes[(int)$v['engagement_id']] ?? 0.0) + $vw[(int)$v['user_id']];
    }
    $best = [];
    foreach ($rows as $r) {
        if ($r['kind'] !== 'translation' || $r['status'] !== 'visible') continue;
        $s = $trVotes[(int)$r['id']] ?? 0.0;
        if ($s < JDV_RULES['translation']['min_weight']) continue;
        $lang = (string)$r['lang'];
        if (!isset($best[$lang]) || $s > $best[$lang]['support']
            || ($s === $best[$lang]['support'] && (int)$r['id'] < $best[$lang]['id'])) {
            $extra = json_decode((string)$r['extra'], true) ?: [];
            $best[$lang] = ['id' => (int)$r['id'], 'user_id' => (int)$r['user_id'], 'title' => $r['body'],
                            'summary' => $extra['summary'] ?? null, 'support' => $s];
        }
    }
    foreach ($best as $b) {
        // The author earns the promotion bonus once (outside the daily cap).
        jdv_award($b['user_id'], 'translation', $eventId, $b['id'], 'promoted',
                  JDV_RULES['translation']['promotion_bonus'], false);
    }

    // ---- status ----
    $v = JDV_RULES['verdict'];
    $total = $true + $false;
    if ($rules['override_status'] !== null) {
        $status = $rules['override_status'];
    } elseif ($total >= $v['min_weight'] && $false / $total >= $v['disputed_ratio']) {
        $status = 'disputed';
    } elseif ($altPassed) {
        $status = 'disputed';
    } else {
        // Verified by default: true until shown untrue.
        $status = 'verified';
    }

    // ---- write, and bump the event only if what readers see changed ----
    $trJson = jdv_json(array_map(function ($b) {
        return ['title' => $b['title'], 'summary' => $b['summary']];
    }, $best));
    $altJson = jdv_json(array_map(function ($a) { unset($a['ukey']); return $a; }, $shownAlt));
    $prev = db()->prepare("SELECT translations, alt_dates FROM jdv_event_rules WHERE event_id = ?");
    $prev->bind_param('i', $eventId);
    $p = fetch_one($prev);
    $changed = $status !== $current || $p['translations'] !== $trJson || $p['alt_dates'] !== $altJson;
    $up = db()->prepare(
        "UPDATE jdv_event_rules SET true_weight = ?, false_weight = ?, translations = ?, alt_dates = ?,
                computed_at = UTC_TIMESTAMP() WHERE event_id = ?");
    $up->bind_param('ddssi', $true, $false, $trJson, $altJson, $eventId);
    $up->execute();
    $up->close();
    if ($changed && $current !== 'removed') {
        $e = db()->prepare("UPDATE jdv_events SET status = ?, updated_at = CURRENT_TIMESTAMP(3) WHERE id = ?");
        $e->bind_param('si', $status, $eventId);
        $e->execute();
        $e->close();
    }
    return $current === 'removed' ? 'removed' : $status;
}

/** Event ids an engagement id belongs to. */
function jdv_engagement_row(int $id): ?array {
    $stmt = db()->prepare("SELECT id, user_id, event_id, kind, status FROM jdv_engagements WHERE id = ?");
    $stmt->bind_param('i', $id);
    return fetch_one($stmt);
}

/**
 * op vote {engagement_id, value}: agree with someone else's translation
 * or other date (value false withdraws). 1 point, once per target.
 */
function jdv_vote(array $user, int $engagementId, bool $value): array {
    $uid = (int)$user['id'];
    $g = jdv_engagement_row($engagementId);
    if ($g === null || !in_array($g['kind'], ['translation', 'alt_date'], true) || $g['status'] !== 'visible') {
        fail(404, 'not_found');
    }
    try {
        jdv_engage_event((int)$g['event_id'], $user);
    } catch (EngageError $e) {
        fail(404, 'not_found');
    }
    if ((int)$g['user_id'] === $uid) fail(400, 'own');
    db()->begin_transaction();
    try {
        jdv_profile($uid);
        $v = $value ? 1 : 0;
        $stmt = db()->prepare(
            "INSERT INTO jdv_votes (user_id, engagement_id, value) VALUES (?, ?, ?)
             ON DUPLICATE KEY UPDATE value = VALUES(value)");
        $stmt->bind_param('iii', $uid, $engagementId, $v);
        $stmt->execute();
        $stmt->close();
        $points = $value ? jdv_award($uid, 'vote', (int)$g['event_id'], $engagementId, 'v' . $uid, POINT_RULES['vote']['base']) : 0;
        $status = jdv_apply_rules((int)$g['event_id']);
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    return ['points' => $points, 'status' => $status, 'user' => jdv_user_public($uid)];
}

/** op flag {engagement_id, reason}: report a comment or testimony. */
function jdv_flag(array $user, int $engagementId, string $reason): array {
    $uid = (int)$user['id'];
    $g = jdv_engagement_row($engagementId);
    if ($g === null || !in_array($g['kind'], ['comment', 'witness'], true)) fail(404, 'not_found');
    try {
        jdv_engage_event((int)$g['event_id'], $user);
    } catch (EngageError $e) {
        fail(404, 'not_found');
    }
    if ((int)$g['user_id'] === $uid) fail(400, 'own');
    db()->begin_transaction();
    try {
        jdv_profile($uid);
        $stmt = db()->prepare(
            "INSERT INTO jdv_flags (user_id, engagement_id, reason) VALUES (?, ?, ?)
             ON DUPLICATE KEY UPDATE reason = VALUES(reason)");
        $stmt->bind_param('iis', $uid, $engagementId, $reason);
        $stmt->execute();
        $stmt->close();
        $f = db()->prepare("SELECT user_id FROM jdv_flags WHERE engagement_id = ? AND cleared = 0");
        $f->bind_param('i', $engagementId);
        $flaggers = array_column(fetch_all($f), 'user_id');
        $weight = array_sum(jdv_weights($flaggers));
        $hidden = $g['status'] === 'hidden';
        if (!$hidden && $weight >= JDV_RULES['flag']['hide_weight']) {
            $h = db()->prepare("UPDATE jdv_engagements SET status = 'hidden' WHERE id = ?");
            $h->bind_param('i', $engagementId);
            $h->execute();
            $h->close();
            $hidden = true;
            jdv_refresh_event_stats((int)$g['event_id']);
        }
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    return ['hidden' => $hidden];
}

/**
 * op proposals {event_id}: everyone's translations and other dates on an
 * event, with their support, so readers can vote. Authors by public name.
 */
function jdv_proposals(?array $user, int $eventId): array {
    jdv_engage_event($eventId, $user ?? ['id' => 0]);
    $uid = $user === null ? 0 : (int)$user['id'];
    $stmt = db()->prepare(
        "SELECT g.id, g.user_id, g.kind, g.ukey, g.lang, g.body, g.extra,
                DATE_FORMAT(g.created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at, p.alias, u.display_name,
                (SELECT v.value FROM jdv_votes v WHERE v.engagement_id = g.id AND v.user_id = ?) AS my_vote
           FROM jdv_engagements g JOIN users u ON u.id = g.user_id
           LEFT JOIN jdv_profiles p ON p.user_id = g.user_id
          WHERE g.event_id = ? AND g.kind IN ('translation', 'alt_date') AND g.status = 'visible'
          ORDER BY g.id");
    $stmt->bind_param('ii', $uid, $eventId);
    $rows = fetch_all($stmt);
    $support = jdv_vote_support(array_map('intval', array_column($rows, 'id')));
    $weights = jdv_weights(array_column($rows, 'user_id'));
    $canon = db()->prepare("SELECT translations FROM jdv_event_rules WHERE event_id = ?");
    $canon->bind_param('i', $eventId);
    $c = fetch_one($canon);
    $shown = $c === null ? [] : (json_decode((string)$c['translations'], true) ?: []);
    $translations = [];
    $alt = [];
    foreach ($rows as $r) {
        $extra = json_decode((string)$r['extra'], true) ?: [];
        $base = [
            'id' => (int)$r['id'],
            'author' => jdv_public_name($r['alias'], $r['display_name']),
            'mine' => (int)$r['user_id'] === $uid,
            'my_vote' => $r['my_vote'] === null ? null : (int)$r['my_vote'] === 1,
            'support' => round($support[(int)$r['id']] ?? 0.0, 2),
            'created_at' => $r['created_at'],
        ];
        if ($r['kind'] === 'translation') {
            $t = $shown[$r['lang']] ?? null;
            $translations[] = $base + ['lang' => $r['lang'], 'title' => $r['body'], 'summary' => $extra['summary'] ?? null,
                'shown' => $t !== null && $t['title'] === $r['body'],
                'needed' => JDV_RULES['translation']['min_weight']];
        } else {
            $alt[] = $base + ['date' => $extra['date'] ?? null, 'source' => $extra['source'] ?? null,
                'note' => $r['body'], 'support' => round(($support[(int)$r['id']] ?? 0.0) + $weights[(int)$r['user_id']], 2),
                'needed' => JDV_RULES['alt_date']['min_weight']];
        }
    }
    return ['translations' => $translations, 'alt_dates' => $alt,
            'my_weight' => $user === null ? null : round(jdv_weight($uid), 2)];
}
