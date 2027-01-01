<?php
// Engagements (relevance, verdict, alternate date, translation, comment,
// "I was there") and the points they earn. Deploy to horizons/admin/.
//
// Points are awarded here only, never by the client. Every award is a
// jdv_points_ledger row keyed (engagement_id, reason), so a retried or
// repeated engagement never pays twice, and changing a relevance mark or
// verdict later earns nothing more. Daily caps per kind stop farming: past
// the cap the ledger row is written with 0 points.

declare(strict_types=1);

/**
 * The single table of point rules. The app mirrors it in
 * lib/data/point_rules.dart for its optimistic "+N"; this one is the truth.
 *   base    points for the first engagement of that kind on that key
 *   bonus   extra points, once, for a source / testimony
 *   cap     most points per user per UTC day from this kind
 */
const POINT_RULES = [
    'relevance'   => ['base' => 1,  'cap' => 50],
    'verdict'     => ['base' => 2,  'bonus' => 3, 'cap' => 100],   // bonus: with a source
    'alt_date'    => ['base' => 10, 'cap' => 50],
    'translation' => ['base' => 5,  'cap' => 100],
    'comment'     => ['base' => 2,  'cap' => 20],
    'witness'     => ['base' => 5,  'bonus' => 5, 'cap' => 50],    // bonus: with a testimony
    'vote'        => ['base' => 1,  'cap' => 20],                  // agreeing with a translation / correction / link
    'correction'  => ['base' => 5,  'cap' => 50],                  // + JDV_RULES['correction']['applied_bonus'] once applied
    'link'        => ['base' => 2,  'cap' => 30],                  // + JDV_RULES['link']['applied_bonus'] once it passes
    'submit'      => ['base' => 10, 'bonus' => 25, 'cap' => 50],   // bonus: published by an admin (uncapped)
];
const ENGAGE_KINDS = ['relevance', 'verdict', 'alt_date', 'translation', 'comment', 'witness', 'correction', 'link'];
// What readers' marks and witnesses add to an event's baseline (stats row s,
// which may be missing). Binds: max_shift, full_votes, full_votes,
// per_witness, max_witness (types d i i d d) from JDV_RULES['relevance'].
const JDV_READER_SHIFT_SQL =
    "IF(COALESCE(s.relevance_votes, 0) = 0, 0,
        (s.relevance_sum / s.relevance_votes - 3) / 2 * ? * LEAST(s.relevance_votes, ?) / ?)
     + LEAST(COALESCE(s.witnesses, 0) * ?, ?)";
const ENGAGE_BATCH_MAX = 50;
const ALT_DATES_PER_EVENT_MAX = 3;
const TEXT_MAX = ['comment' => 1000, 'testimony' => 1000, 'title' => 300, 'summary' => 2000,
                  'source_title' => 300, 'source_url' => 500, 'source_note' => 500];
const ENGAGE_PRECISIONS = ['day', 'month', 'year', 'approximate'];

/** Years back from now that still count as "recent" for I-was-there. */
function jdv_witness_years(): int {
    global $JADAVIL_WITNESS_YEARS;
    return isset($JADAVIL_WITNESS_YEARS) ? max(1, (int)$JADAVIL_WITNESS_YEARS) : 100;
}

/** Thrown for one bad item; the batch carries on. */
class EngageError extends Exception {}

function jdv_clean_text($v, string $field, bool $required, int $max): ?string {
    if ($v === null || $v === '') {
        if ($required) throw new EngageError("field:$field");
        return null;
    }
    if (!is_string($v)) throw new EngageError("field:$field");
    // Drop control characters except newlines and tabs; trim; collapse
    // runs of blank lines.
    $v = preg_replace('/[^\P{C}\n\t]/u', '', $v);
    if ($v === null) throw new EngageError("field:$field");
    $v = trim(preg_replace("/\n{3,}/", "\n\n", str_replace("\r", '', $v)));
    if ($v === '') {
        if ($required) throw new EngageError("field:$field");
        return null;
    }
    if (mb_strlen($v, 'UTF-8') > $max) throw new EngageError("field:$field");
    return $v;
}

/** {title, url?, note?} or null. A url must be http(s). */
function jdv_clean_source($s, bool $required): ?array {
    if ($s === null) {
        if ($required) throw new EngageError('field:source');
        return null;
    }
    if (!is_array($s)) throw new EngageError('field:source');
    $title = jdv_clean_text($s['title'] ?? null, 'source.title', true, TEXT_MAX['source_title']);
    $url = jdv_clean_text($s['url'] ?? null, 'source.url', false, TEXT_MAX['source_url']);
    if ($url !== null && !preg_match('#^https?://[^\s]+$#i', $url)) throw new EngageError('field:source.url');
    $note = jdv_clean_text($s['note'] ?? null, 'source.note', false, TEXT_MAX['source_note']);
    return array_filter(['title' => $title, 'url' => $url, 'note' => $note],
        function ($v) { return $v !== null; });
}

/**
 * An alternate date {calendar: western|hijri, year, month?, day?, precision}
 * -> [jdn, normalised date]. Month/day default to 1 for coarser precisions;
 * the precision says how much of it is meant.
 */
function jdv_clean_alt_date($d): array {
    if (!is_array($d)) throw new EngageError('field:date');
    $cal = $d['calendar'] ?? 'western';
    $prec = $d['precision'] ?? 'day';
    if (!in_array($cal, ['western', 'hijri'], true)) throw new EngageError('field:date.calendar');
    if (!in_array($prec, ENGAGE_PRECISIONS, true)) throw new EngageError('field:date.precision');
    $y = $d['year'] ?? null;
    if (!is_int($y) || $y < -9999 || $y > 9999) throw new EngageError('field:date.year');
    $needMonth = in_array($prec, ['day', 'month'], true);
    $m = $d['month'] ?? null;
    $day = $d['day'] ?? null;
    if ($needMonth && (!is_int($m) || $m < 1 || $m > 12)) throw new EngageError('field:date.month');
    if ($prec === 'day' && (!is_int($day) || $day < 1 || $day > 31)) throw new EngageError('field:date.day');
    $m = $needMonth ? $m : 1;
    $day = $prec === 'day' ? $day : 1;
    if ($cal === 'western') {
        if (!jdv_is_valid_western($y, $m, $day)) throw new EngageError('field:date');
        $jdn = jdv_western_to_jdn($y, $m, $day);
    } else {
        if ($y < 1 || $day > 30) throw new EngageError('field:date');
        $jdn = jdv_hijri_to_jdn($y, $m, $day);
        $h = array_values(jdv_jdn_to_hijri($jdn));  // round-trip rejects 30 in a 29-day month
        if ($h[0] !== $y || $h[1] !== $m || $h[2] !== $day) throw new EngageError('field:date');
    }
    return [$jdn, ['calendar' => $cal, 'year' => $y, 'month' => $needMonth ? $m : null,
                   'day' => $prec === 'day' ? $day : null, 'precision' => $prec]];
}

/** The event row an engagement targets, if this user may see it. */
function jdv_engage_event(int $eventId, array $user): array {
    static $cache = [];
    if (isset($cache[$eventId])) return $cache[$eventId];
    $sections = jdv_allowed_sections($user);
    $stmt = db()->prepare(
        "SELECT id, category, recurring, date_year, jdn FROM jdv_events
          WHERE id = ? AND status IN (" . jdv_placeholders(count(EVENT_STATUSES_VISIBLE)) . ")
            AND section IN (" . jdv_placeholders(count($sections)) . ")");
    jdv_bind($stmt, 'i' . str_repeat('s', count(EVENT_STATUSES_VISIBLE) + count($sections)),
        array_merge([$eventId], EVENT_STATUSES_VISIBLE, $sections));
    $row = fetch_one($stmt);
    if ($row === null) throw new EngageError('not_found');
    return $cache[$eventId] = $row;
}

function jdv_witness_allowed(array $ev): bool {
    if ((int)$ev['recurring'] === 1 || $ev['date_year'] === null || $ev['category'] === 'observance') {
        return false;
    }
    return (int)$ev['date_year'] >= (int)gmdate('Y') - jdv_witness_years();
}

/**
 * Award `reason` for an engagement once. Returns the points actually given
 * (0 when already awarded or the daily cap is used up). $capped = false
 * skips the daily cap (e.g. a translation's promotion bonus).
 */
function jdv_award(int $userId, string $kind, int $eventId, int $engagementId, string $reason, int $points,
                   bool $capped = true): int {
    $give = $capped ? jdv_capped($userId, $kind, $points) : $points;
    $ins = db()->prepare(
        "INSERT IGNORE INTO jdv_points_ledger (user_id, kind, event_id, engagement_id, reason, points, created_at)
         VALUES (?, ?, ?, ?, ?, ?, UTC_TIMESTAMP())");
    $ins->bind_param('isiisi', $userId, $kind, $eventId, $engagementId, $reason, $give);
    $ins->execute();
    $new = $ins->affected_rows === 1;
    $ins->close();
    if (!$new) return 0;
    if ($give > 0) {
        $up = db()->prepare("UPDATE jdv_profiles SET points = points + ? WHERE user_id = ?");
        $up->bind_param('ii', $give, $userId);
        $up->execute();
        $up->close();
    }
    return $give;
}

/** $points cut to what is left of the kind's daily cap today (UTC). */
function jdv_capped(int $userId, string $kind, int $points): int {
    $cap = POINT_RULES[$kind]['cap'];
    $today = db()->prepare(
        "SELECT COALESCE(SUM(points), 0) AS p FROM jdv_points_ledger
          WHERE user_id = ? AND kind = ? AND reason NOT IN ('promoted', 'approved', 'applied') AND created_at >= UTC_DATE()");
    $today->bind_param('is', $userId, $kind);
    $used = (int)fetch_one($today)['p'];
    return max(0, min($points, $cap - $used));
}

/**
 * A ledger row not tied to an engagement (submissions, support). The
 * caller guarantees once-only (a flag it flips atomically first).
 */
function jdv_ledger_add(int $userId, string $kind, ?int $eventId, string $reason, int $points): int {
    $ins = db()->prepare(
        "INSERT INTO jdv_points_ledger (user_id, kind, event_id, engagement_id, reason, points, created_at)
         VALUES (?, ?, ?, NULL, ?, ?, UTC_TIMESTAMP())");
    $ins->bind_param('isisi', $userId, $kind, $eventId, $reason, $points);
    $ins->execute();
    $ins->close();
    if ($points !== 0) {
        $up = db()->prepare("UPDATE jdv_profiles SET points = points + ? WHERE user_id = ?");
        $up->bind_param('ii', $points, $userId);
        $up->execute();
        $up->close();
    }
    return $points;
}

/**
 * Upsert one engagement row on (user, event, kind, ukey). Returns
 * [id, created, previous row or null].
 */
function jdv_upsert_engagement(int $userId, int $eventId, string $kind, string $ukey, array $f): array {
    $get = db()->prepare(
        "SELECT id, score, body, extra FROM jdv_engagements
          WHERE user_id = ? AND event_id = ? AND kind = ? AND ukey = ? FOR UPDATE");
    $get->bind_param('iiss', $userId, $eventId, $kind, $ukey);
    $prev = fetch_one($get);
    $score = $f['score'] ?? null;
    $body = $f['body'] ?? null;
    $lang = $f['lang'] ?? null;
    $altJdn = $f['alt_jdn'] ?? null;
    $extra = isset($f['extra']) ? json_encode($f['extra'], JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES) : null;
    if ($prev === null) {
        $ins = db()->prepare(
            "INSERT INTO jdv_engagements (user_id, event_id, kind, ukey, score, body, lang, alt_jdn, extra)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)");
        $ins->bind_param('iississis', $userId, $eventId, $kind, $ukey, $score, $body, $lang, $altJdn, $extra);
        $ins->execute();
        $id = (int)db()->insert_id;
        $ins->close();
        return [$id, true, null];
    }
    $id = (int)$prev['id'];
    $upd = db()->prepare(
        "UPDATE jdv_engagements SET score = ?, body = ?, lang = ?, alt_jdn = ?, extra = ? WHERE id = ?");
    $upd->bind_param('issisi', $score, $body, $lang, $altJdn, $extra, $id);
    $upd->execute();
    $upd->close();
    return [$id, false, $prev];
}

/**
 * Take back every point an engagement earned its author, once per
 * $reason: a negative ledger row, and the profile total follows. Returns
 * the points taken.
 */
function jdv_take_back_points(int $engagementId, string $reason): int {
    $g = db()->prepare("SELECT user_id, kind, event_id FROM jdv_engagements WHERE id = ?");
    $g->bind_param('i', $engagementId);
    $row = fetch_one($g);
    if ($row === null) return 0;
    $uid = (int)$row['user_id'];
    $s = db()->prepare("SELECT COALESCE(SUM(points), 0) AS p FROM jdv_points_ledger WHERE engagement_id = ? AND user_id = ?");
    $s->bind_param('ii', $engagementId, $uid);
    $earned = (int)fetch_one($s)['p'];
    if ($earned <= 0) return 0;
    $neg = -$earned;
    $kind = $row['kind'];
    $eid = (int)$row['event_id'];
    $ins = db()->prepare(
        "INSERT IGNORE INTO jdv_points_ledger (user_id, kind, event_id, engagement_id, reason, points, created_at)
         VALUES (?, ?, ?, ?, ?, ?, UTC_TIMESTAMP())");
    $ins->bind_param('isiisi', $uid, $kind, $eid, $engagementId, $reason, $neg);
    $ins->execute();
    $new = $ins->affected_rows === 1;
    $ins->close();
    if (!$new) return 0;
    $up = db()->prepare("UPDATE jdv_profiles SET points = points + ? WHERE user_id = ?");
    $up->bind_param('ii', $neg, $uid);
    $up->execute();
    $up->close();
    return $earned;
}

/** Recompute an event's engagement counters and push it to refresh. */
function jdv_refresh_event_stats(int $eventId): void {
    $stmt = db()->prepare(
        "INSERT INTO jdv_event_stats
              (event_id, relevance_votes, relevance_sum, verdict_true, verdict_false,
               alt_dates, translations, comments, witnesses)
         SELECT ?,
                COALESCE(SUM(kind = 'relevance'), 0),
                COALESCE(SUM(CASE WHEN kind = 'relevance' THEN score END), 0),
                COALESCE(SUM(kind = 'verdict' AND score = 1), 0),
                COALESCE(SUM(kind = 'verdict' AND score = 0), 0),
                COALESCE(SUM(kind = 'alt_date'), 0),
                COALESCE(SUM(kind = 'translation'), 0),
                COALESCE(SUM(kind = 'comment'), 0),
                COALESCE(SUM(kind = 'witness'), 0)
           FROM jdv_engagements WHERE event_id = ? AND status = 'visible'
         ON DUPLICATE KEY UPDATE
              relevance_votes = VALUES(relevance_votes), relevance_sum = VALUES(relevance_sum),
              verdict_true = VALUES(verdict_true), verdict_false = VALUES(verdict_false),
              alt_dates = VALUES(alt_dates), translations = VALUES(translations),
              comments = VALUES(comments), witnesses = VALUES(witnesses)");
    $stmt->bind_param('ii', $eventId, $eventId);
    $stmt->execute();
    $stmt->close();
    // Readers' marks and witnesses move the relevance the timeline uses.
    $rv = JDV_RULES['relevance'];
    $touch = db()->prepare(
        "UPDATE jdv_events e JOIN jdv_event_stats s ON s.event_id = e.id
            SET e.witness_count = s.witnesses,
                e.relevance_score = GREATEST(0, e.relevance_baseline + " . JDV_READER_SHIFT_SQL . "),
                e.updated_at = CURRENT_TIMESTAMP(3)
          WHERE e.id = ?");
    $full = (int)$rv['full_votes'];
    $touch->bind_param('diiddi', $rv['max_shift'], $full, $full, $rv['per_witness'], $rv['max_witness'], $eventId);
    $touch->execute();
    $touch->close();
}

/**
 * op rescoreEvents {origin, rows: [{external_id, relevance_baseline}]} (admin):
 * new baselines for candidates and published events, the readers' marks and
 * witnesses kept on top. Only rows that change are touched.
 */
function jdv_rescore_events(array $rows, string $origin): array {
    $clean = [];
    foreach ($rows as $r) {
        $id = is_array($r) ? ($r['external_id'] ?? null) : null;
        $b = is_array($r) ? ($r['relevance_baseline'] ?? null) : null;
        if (!is_string($id) || $id === '' || strlen($id) > 96) fail(400, 'field:external_id');
        if ((!is_int($b) && !is_float($b)) || $b < 0 || $b > 1) fail(400, 'field:relevance_baseline');
        $clean[] = [$id, (float)$b];
    }
    $rv = JDV_RULES['relevance'];
    $full = (int)$rv['full_votes'];
    $out = ['candidates' => 0, 'events' => 0];
    db()->begin_transaction();
    try {
        $cand = db()->prepare(
            "UPDATE jdv_seed_candidates SET relevance_baseline = ?
              WHERE external_id = ? AND origin = ? AND ABS(relevance_baseline - ?) > 0.0005");
        $ev = db()->prepare(
            "UPDATE jdv_events e LEFT JOIN jdv_event_stats s ON s.event_id = e.id
                SET e.relevance_score = GREATEST(0, ? + " . JDV_READER_SHIFT_SQL . "),
                    e.relevance_baseline = ?,
                    e.updated_at = CURRENT_TIMESTAMP(3)
              WHERE e.external_id = ? AND e.origin = ? AND ABS(e.relevance_baseline - ?) > 0.0005");
        foreach ($clean as [$id, $b]) {
            $cand->bind_param('dssd', $b, $id, $origin, $b);
            $cand->execute();
            $out['candidates'] += $cand->affected_rows;
            $ev->bind_param('ddiidddssd', $b, $rv['max_shift'], $full, $full, $rv['per_witness'],
                            $rv['max_witness'], $b, $id, $origin, $b);
            $ev->execute();
            $out['events'] += $ev->affected_rows;
        }
        $cand->close();
        $ev->close();
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    return $out;
}

/** Apply one engagement item. Returns ['points' => int, 'id' => int]. */
function jdv_engage_one(array $user, array $it): array {
    $userId = (int)$user['id'];
    $kind = $it['kind'] ?? null;
    if (!in_array($kind, ENGAGE_KINDS, true)) throw new EngageError('field:kind');
    $eventId = $it['event_id'] ?? null;
    if (!is_int($eventId) || $eventId < 1) throw new EngageError('field:event_id');
    $ev = jdv_engage_event($eventId, $user);
    $rule = POINT_RULES[$kind];
    $ukey = '';
    $f = [];
    $bonus = false;

    switch ($kind) {
        case 'relevance':
            $s = $it['score'] ?? null;
            if (!is_int($s) || $s < 1 || $s > 5) throw new EngageError('field:score');
            $f['score'] = $s;
            break;
        case 'verdict':
            if (!is_bool($it['value'] ?? null)) throw new EngageError('field:value');
            $f['score'] = $it['value'] ? 1 : 0;
            $src = jdv_clean_source($it['source'] ?? null, false);
            if ($src !== null) $f['extra'] = ['source' => $src];
            $bonus = $src !== null;
            break;
        case 'alt_date':
            [$jdn, $date] = jdv_clean_alt_date($it['date'] ?? null);
            if ($ev['jdn'] !== null && (int)$ev['jdn'] === $jdn) throw new EngageError('same_date');
            $ukey = $jdn . ':' . $date['precision'];
            $src = jdv_clean_source($it['source'] ?? null, true);
            $f['alt_jdn'] = $jdn;
            $f['extra'] = ['date' => $date, 'source' => $src];
            $f['body'] = jdv_clean_text($it['note'] ?? null, 'note', false, TEXT_MAX['source_note']);
            $n = db()->prepare(
                "SELECT COUNT(*) AS n FROM jdv_engagements
                  WHERE user_id = ? AND event_id = ? AND kind = 'alt_date' AND ukey <> ?");
            $n->bind_param('iis', $userId, $eventId, $ukey);
            if ((int)fetch_one($n)['n'] >= ALT_DATES_PER_EVENT_MAX) throw new EngageError('limit');
            break;
        case 'translation':
            $lang = $it['lang'] ?? null;
            if (!is_string($lang) || !preg_match('/^[a-z]{2,3}(-[A-Za-z0-9]{2,8})?$/', $lang)) {
                throw new EngageError('field:lang');
            }
            $ukey = $lang;
            $f['lang'] = $lang;
            $title = jdv_clean_text($it['title'] ?? null, 'title', true, TEXT_MAX['title']);
            $summary = jdv_clean_text($it['summary'] ?? null, 'summary', false, TEXT_MAX['summary']);
            $f['body'] = $title;
            $f['extra'] = ['summary' => $summary];
            break;
        case 'comment':
            $cid = $it['client_id'] ?? null;
            if (!is_string($cid) || !preg_match('/^[A-Za-z0-9-]{8,64}$/', $cid)) {
                throw new EngageError('field:client_id');
            }
            $ukey = $cid;  // a retried comment lands once
            $f['body'] = jdv_clean_text($it['text'] ?? null, 'text', true, TEXT_MAX['comment']);
            break;
        case 'correction':
            if (isset($it['replaces'])) return jdv_engage_replace($user, $it, $ev);
            [$ukey, $f] = jdv_clean_correction($it, $ev, $user);
            break;
        case 'link':
            [$ukey, $f] = jdv_clean_link($it, $ev, $user);
            break;
        case 'witness':
            if (!jdv_witness_allowed($ev)) throw new EngageError('not_recent');
            $f['body'] = jdv_clean_text($it['testimony'] ?? null, 'testimony', false, TEXT_MAX['testimony']);
            $bonus = $f['body'] !== null;
            break;
    }

    db()->begin_transaction();
    try {
        jdv_profile($userId);
        [$id, , ] = jdv_upsert_engagement($userId, $eventId, $kind, $ukey, $f);
        $points = jdv_award($userId, $kind, $eventId, $id, 'base', $rule['base']);
        if ($bonus && isset($rule['bonus'])) {
            $points += jdv_award($userId, $kind, $eventId, $id, 'bonus', $rule['bonus']);
        }
        jdv_refresh_event_stats($eventId);
        if (in_array($kind, ['verdict', 'witness', 'translation', 'alt_date', 'correction'], true)) {
            jdv_apply_rules($eventId);
        }
        if ($kind === 'link') jdv_apply_link_for($id);
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    return ['id' => $id, 'points' => $points];
}

/**
 * A correction item with `replaces: <engagement id>`: the reader fixes
 * their own proposal (say a misspelled person) in place, while it is not
 * in force. Same row, votes and points; nothing new is earned. Errors:
 * not_found, applied, field_changed, duplicate, plus the field's own.
 */
function jdv_engage_replace(array $user, array $it, array $ev): array {
    $rid = $it['replaces'];
    if (!is_int($rid) || $rid < 1) throw new EngageError('field:replaces');
    $row = jdv_proposal_row($rid);
    if ($row === null || $row['kind'] === 'link' || (int)$row['user_id'] !== (int)$user['id']
        || (int)$row['event_id'] !== (int)$ev['id'] || $row['status'] !== 'visible') {
        throw new EngageError('not_found');
    }
    $was = (json_decode((string)$row['extra'], true) ?: [])['field'] ?? ($row['kind'] === 'alt_date' ? 'date' : null);
    if (($it['field'] ?? null) !== $was) throw new EngageError('field_changed');
    db()->begin_transaction();
    try {
        if (jdv_proposal_applied($row)) throw new EngageError('applied');
        unset($it['replaces']);
        $fields = $it;
        unset($fields['kind'], $fields['event_id'], $fields['client_id']);
        if (!array_key_exists('source', $it)) unset($fields['source']);
        jdv_rewrite_correction(array_merge($row, ['body' => null, 'extra' => jdv_json(['field' => $was])]), $fields);
        jdv_proposal_recompute($row);
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    return ['id' => (int)$row['id'], 'points' => 0];
}

/**
 * op engage {items: [{client_id, event_id, kind, ...}]}. Each item is
 * applied on its own: results[] says ok/points or the item's error, and the
 * client drops an item from its queue once it has any result.
 */
function jdv_engage(array $user, array $items): array {
    if (!jdv_is_list($items) || $items === []) fail(400, 'field:items');
    if (count($items) > ENGAGE_BATCH_MAX) fail(400, 'batch_too_large', ['max' => ENGAGE_BATCH_MAX]);
    $results = [];
    $total = 0;
    foreach ($items as $it) {
        $cid = is_array($it) && is_string($it['client_id'] ?? null) ? $it['client_id'] : null;
        try {
            if (!is_array($it)) throw new EngageError('field:item');
            $r = jdv_engage_one($user, $it);
            $total += $r['points'];
            $results[] = ['client_id' => $cid, 'ok' => true, 'points' => $r['points']];
        } catch (EngageError $e) {
            $results[] = ['client_id' => $cid, 'ok' => false, 'error' => $e->getMessage()];
        }
    }
    return ['results' => $results, 'points_awarded' => $total, 'user' => jdv_user_public((int)$user['id'])];
}

/** The caller's own engagements on one event (to restore the engage bar). */
function jdv_my_engagements(array $user, int $eventId): array {
    jdv_engage_event($eventId, $user);
    $stmt = db()->prepare(
        "SELECT g.id, g.kind, g.ukey, g.score, g.body, g.lang, g.extra, g.status,
                DATE_FORMAT(g.created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at,
                COALESCE((SELECT SUM(l.points) FROM jdv_points_ledger l WHERE l.engagement_id = g.id AND l.user_id = g.user_id), 0) AS points
           FROM jdv_engagements g WHERE g.user_id = ? AND g.event_id = ? ORDER BY g.id");
    $uid = (int)$user['id'];
    $stmt->bind_param('ii', $uid, $eventId);
    $out = [];
    foreach (fetch_all($stmt) as $r) $out[] = jdv_engagement_public($r, true);
    return $out;
}

function jdv_engagement_public(array $r, bool $mine): array {
    $extra = $r['extra'] === null ? [] : (json_decode($r['extra'], true) ?: []);
    $e = ['id' => (int)$r['id'], 'kind' => $r['kind'], 'created_at' => $r['created_at']];
    switch ($r['kind']) {
        case 'relevance': $e['score'] = (int)$r['score']; break;
        case 'verdict':
            $e['value'] = (int)$r['score'] === 1;
            if (isset($extra['source'])) $e['source'] = $extra['source'];
            break;
        case 'alt_date':
            $e['date'] = $extra['date'] ?? null;
            $e['source'] = $extra['source'] ?? null;
            if ($r['body'] !== null) $e['note'] = $r['body'];
            break;
        case 'translation':
            $e['lang'] = $r['lang'];
            $e['title'] = $r['body'];
            $e['summary'] = $extra['summary'] ?? null;
            break;
        case 'comment': $e['text'] = $r['body']; break;
        case 'witness': $e['testimony'] = $r['body']; break;
        case 'correction':
            $e['field'] = $extra['field'] ?? null;
            // person:<id> | person:n:<name>; the app keys its local row by it.
            if (($extra['field'] ?? null) === 'person') $e['ukey'] = $r['ukey'] ?? null;
            $v = $extra['value'] ?? [];
            unset($v['jdn']);
            $e['value'] = $v;
            $e['source'] = $extra['source'] ?? null;
            if ($r['body'] !== null) $e['note'] = $r['body'];
            break;
        case 'link':
            $e['target_id'] = (int)($extra['target_id'] ?? 0);
            if ($r['body'] !== null) $e['note'] = $r['body'];
            break;
    }
    if ($mine) {
        $e['points'] = (int)$r['points'];
        $e['status'] = $r['status'];
        if ($r['kind'] === 'comment') $e['client_id'] = $r['ukey'];
    } elseif (array_key_exists('display_name', $r)) {
        $e['author'] = jdv_public_name($r['alias'], $r['display_name']);
    }
    return $e;
}

/**
 * Public discussion of an event: comments and witness testimonies, newest
 * first, keyset-paged by id. Authors appear by public name only
 * (jdv_public_name).
 */
function jdv_event_discussion(?array $user, int $eventId, int $limit, int $beforeId): array {
    jdv_engage_event($eventId, $user ?? ['id' => 0]);
    $stmt = db()->prepare(
        "SELECT g.id, g.user_id, g.kind, g.ukey, g.score, g.body, g.lang, g.extra, g.status,
                DATE_FORMAT(g.created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at,
                p.alias, u.display_name
           FROM jdv_engagements g
           JOIN users u ON u.id = g.user_id
           LEFT JOIN jdv_profiles p ON p.user_id = g.user_id
          WHERE g.event_id = ? AND g.status = 'visible' AND g.id < ?
            AND (g.kind = 'comment' OR (g.kind = 'witness' AND g.body IS NOT NULL))
          ORDER BY g.id DESC LIMIT ?");
    $lim = $limit + 1;
    $stmt->bind_param('iii', $eventId, $beforeId, $lim);
    $rows = fetch_all($stmt);
    $more = count($rows) > $limit;
    $out = [];
    $uid = $user === null ? 0 : (int)$user['id'];
    foreach (array_slice($rows, 0, $limit) as $r) {
        $out[] = jdv_engagement_public($r, false) + ['mine' => (int)$r['user_id'] === $uid];
    }
    return ['items' => $out, 'more' => $more];
}

/**
 * op myContributions {kind?, limit, before_id?}: the caller's engagements,
 * newest first (keyset on id), each with its event's title and the points
 * it earned, plus totals per kind and today's points against each cap.
 * An event the caller can no longer see (removed, or a gated section) keeps
 * the row but loses its title: gated text never leaks through history.
 */
function jdv_my_contributions(array $user, ?string $kind, int $limit, int $beforeId): array {
    $uid = (int)$user['id'];
    $sections = jdv_allowed_sections($user);
    $vis = "e.status IN (" . jdv_placeholders(count(EVENT_STATUSES_VISIBLE)) . ")
            AND e.section IN (" . jdv_placeholders(count($sections)) . ")";
    $kindSql = $kind === null ? '' : ' AND g.kind = ?';
    $stmt = db()->prepare(
        "SELECT g.id, g.event_id, g.kind, g.ukey, g.score, g.body, g.lang, g.extra, g.status,
                DATE_FORMAT(g.created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at,
                COALESCE((SELECT SUM(l.points) FROM jdv_points_ledger l WHERE l.engagement_id = g.id AND l.user_id = g.user_id), 0) AS points,
                CASE WHEN $vis THEN e.title END AS event_title,
                CASE WHEN $vis THEN e.date_display_year END AS event_year,
                CASE WHEN $vis THEN e.category END AS event_category
           FROM jdv_engagements g
           LEFT JOIN jdv_events e ON e.id = g.event_id
          WHERE g.user_id = ? AND g.id < ?$kindSql
          ORDER BY g.id DESC LIMIT ?");
    $visBinds = array_merge(EVENT_STATUSES_VISIBLE, $sections);
    $visTypes = str_repeat('s', count($visBinds));
    $binds = array_merge($visBinds, $visBinds, $visBinds, [$uid, $beforeId],
        $kind === null ? [] : [$kind], [$limit + 1]);
    jdv_bind($stmt, $visTypes . $visTypes . $visTypes . 'ii' . ($kind === null ? '' : 's') . 'i', $binds);
    $rows = fetch_all($stmt);
    $more = count($rows) > $limit;
    $items = [];
    foreach (array_slice($rows, 0, $limit) as $r) {
        $e = jdv_engagement_public($r, true);
        $e['event'] = [
            'id' => (int)$r['event_id'],
            'title' => $r['event_title'],
            'year' => $r['event_year'] === null ? null : (int)$r['event_year'],
            'category' => $r['event_category'],
            'available' => $r['event_title'] !== null,
        ];
        $items[] = $e;
    }

    $totals = [];
    foreach (ENGAGE_KINDS as $k) $totals[$k] = ['count' => 0, 'points' => 0, 'today' => 0, 'cap' => POINT_RULES[$k]['cap']];
    $c = db()->prepare("SELECT kind, COUNT(*) AS n FROM jdv_engagements WHERE user_id = ? GROUP BY kind");
    $c->bind_param('i', $uid);
    foreach (fetch_all($c) as $r) if (isset($totals[$r['kind']])) $totals[$r['kind']]['count'] = (int)$r['n'];
    $p = db()->prepare(
        "SELECT kind, SUM(points) AS p, SUM(CASE WHEN created_at >= UTC_DATE() THEN points ELSE 0 END) AS t
           FROM jdv_points_ledger WHERE user_id = ? GROUP BY kind");
    $p->bind_param('i', $uid);
    foreach (fetch_all($p) as $r) {
        if (!isset($totals[$r['kind']])) continue;
        $totals[$r['kind']]['points'] = (int)$r['p'];
        $totals[$r['kind']]['today'] = (int)$r['t'];
    }
    // Points the editors gave for contributed data (admin Readers page);
    // the first page carries them, with the note the editor wrote.
    $grants = [];
    $grantTotal = 0;
    if ($beforeId === PHP_INT_MAX) {
        $g = db()->prepare("SELECT id, points, note, DATE_FORMAT(created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at
                              FROM jdv_grants WHERE user_id = ? ORDER BY id DESC LIMIT 50");
        $g->bind_param('i', $uid);
        foreach (fetch_all($g) as $r) {
            $grants[] = ['id' => (int)$r['id'], 'points' => (int)$r['points'], 'note' => $r['note'],
                         'created_at' => $r['created_at']];
        }
        $t = db()->prepare("SELECT COALESCE(SUM(points), 0) AS p FROM jdv_grants WHERE user_id = ?");
        $t->bind_param('i', $uid);
        $grantTotal = (int)fetch_one($t)['p'];
    }
    return ['items' => $items, 'more' => $more, 'totals' => $totals, 'grants' => $grants,
            'grants_total' => $grantTotal, 'user' => jdv_user_public($uid)];
}
