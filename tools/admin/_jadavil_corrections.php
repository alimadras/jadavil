<?php
// Readers' corrections (title, date, place) and the editors' decisions on
// them. Deploy to horizons/admin/_jadavil_corrections.php.
//
// A reader proposes a corrected value (engagement kind 'correction', one
// per reader per field; older apps' 'alt_date' rows count as date
// corrections). Proposals of the same value form a group; its support is
// the weight of everyone behind it: proposers and readers who agree
// (jdv_votes), each counted once. A group whose support reaches
// JDV_RULES['correction']['min_weight'] is APPLIED: written into the
// event's own columns, so today / range / search follow it, while
// jdv_event_corrections keeps the original. An editor can accept a
// proposal (applied whatever its support) or reject it (never counts).
// When nothing passes any more, the original comes back.
//
// Everything is recomputed for the one event touched, from jdv_apply_rules.

declare(strict_types=1);

const CORRECTION_FIELDS = ['title', 'date', 'place'];
const CORRECTION_TEXT_MAX = ['title' => 255, 'place' => 255, 'country' => 128];
const DECISIONS = ['accept', 'reject'];

// The event columns a correction can change (and that `original` keeps).
const CORRECTION_COLUMNS = ['title', 'date_year', 'date_display_year', 'date_month', 'date_day',
    'date_precision', 'date_calendar', 'jdn', 'hijri_year', 'hijri_month', 'hijri_day',
    'place_id', 'needs_location'];

/** Lower-case, single-spaced: two spellings of one value group together. */
function jdv_norm_key(string $s): string {
    return mb_strtolower(trim(preg_replace('/\s+/u', ' ', $s)), 'UTF-8');
}

/** The event's current correctable columns. */
function jdv_correction_columns(int $eventId): ?array {
    $stmt = db()->prepare("SELECT " . implode(', ', CORRECTION_COLUMNS) . ", recurring, category
                             FROM jdv_events WHERE id = ?");
    $stmt->bind_param('i', $eventId);
    return fetch_one($stmt);
}

/**
 * Validate one correction item. Returns [ukey, fields for
 * jdv_upsert_engagement]. The value must differ from what the event shows.
 */
function jdv_clean_correction(array $it, array $ev): array {
    $field = $it['field'] ?? null;
    if (!in_array($field, CORRECTION_FIELDS, true)) throw new EngageError('field:field');
    $cur = jdv_correction_columns((int)$ev['id']);
    if ($cur === null) throw new EngageError('not_found');
    $note = jdv_clean_text($it['note'] ?? null, 'note', false, TEXT_MAX['source_note']);
    $f = ['body' => $note];
    switch ($field) {
        case 'title':
            $title = jdv_clean_text($it['title'] ?? null, 'title', true, CORRECTION_TEXT_MAX['title']);
            $title = preg_replace('/\s+/u', ' ', $title);
            if (mb_strlen($title, 'UTF-8') < 3) throw new EngageError('field:title');
            if (jdv_norm_key($title) === jdv_norm_key((string)$cur['title'])) throw new EngageError('same_value');
            $value = ['title' => $title];
            $key = 't:' . sha1(jdv_norm_key($title));
            $src = jdv_clean_source($it['source'] ?? null, true);
            break;
        case 'date':
            // An observance comes back every year: it has no date to correct.
            if ((int)$cur['recurring'] === 1) throw new EngageError('not_dated');
            [$jdn, $date] = jdv_clean_alt_date($it['date'] ?? null);
            if ($cur['jdn'] !== null && (int)$cur['jdn'] === $jdn && $cur['date_precision'] === $date['precision']) {
                throw new EngageError('same_value');
            }
            $value = ['date' => $date, 'jdn' => $jdn];
            $f['alt_jdn'] = $jdn;
            $key = 'd:' . $jdn . ':' . $date['precision'];
            $src = jdv_clean_source($it['source'] ?? null, true);
            break;
        default:  // place
            $p = $it['place'] ?? null;
            if (!is_array($p)) throw new EngageError('field:place');
            $name = jdv_clean_text($p['name'] ?? null, 'place.name', true, CORRECTION_TEXT_MAX['place']);
            $country = jdv_clean_text($p['country'] ?? null, 'place.country', false, CORRECTION_TEXT_MAX['country']);
            $area = jdv_clean_text($p['area'] ?? null, 'place.area', false, CORRECTION_TEXT_MAX['place']);
            $info = jdv_country_info($country) ?? ($country === null ? jdv_country_info($name) : null);
            if ($info !== null && $country !== null) $country = $info[0];
            $value = array_filter(['name' => $name, 'country' => $country, 'area' => $area,
                                   'region' => $info[1] ?? null], function ($v) { return $v !== null; });
            if ($cur['place_id'] !== null) {
                $pl = db()->prepare("SELECT name, country FROM jdv_places WHERE id = ?");
                $pid = (int)$cur['place_id'];
                $pl->bind_param('i', $pid);
                $now = fetch_one($pl);
                if ($now !== null && jdv_norm_key($now['name']) === jdv_norm_key($name)
                    && jdv_norm_key((string)$now['country']) === jdv_norm_key((string)$country)) {
                    throw new EngageError('same_value');
                }
            }
            $key = 'p:' . sha1(jdv_norm_key($name) . '|' . jdv_norm_key((string)$country));
            // Adding a missing place needs no book: readers often just know it.
            $src = jdv_clean_source($it['source'] ?? null, false);
            break;
    }
    $f['extra'] = array_filter(['field' => $field, 'key' => $key, 'value' => $value, 'source' => $src],
        function ($v) { return $v !== null; });
    return [$field, $f];
}

/** Decisions on these engagement ids: id => ['decision', 'decided_at']. */
function jdv_decisions_for(array $ids): array {
    if ($ids === []) return [];
    $stmt = db()->prepare("SELECT engagement_id, decision, DATE_FORMAT(decided_at, '%Y-%m-%d %H:%i:%s.%f') AS at
                             FROM jdv_decisions WHERE engagement_id IN (" . jdv_placeholders(count($ids)) . ")");
    jdv_bind($stmt, str_repeat('i', count($ids)), $ids);
    $out = [];
    foreach (fetch_all($stmt) as $r) $out[(int)$r['engagement_id']] = ['decision' => $r['decision'], 'at' => $r['at']];
    return $out;
}

/** Readers agreeing (value 1) with each engagement: id => [user ids]. */
function jdv_voters_for(array $ids): array {
    if ($ids === []) return [];
    $stmt = db()->prepare("SELECT engagement_id, user_id FROM jdv_votes
                            WHERE value = 1 AND engagement_id IN (" . jdv_placeholders(count($ids)) . ")");
    jdv_bind($stmt, str_repeat('i', count($ids)), $ids);
    $out = [];
    foreach (fetch_all($stmt) as $r) $out[(int)$r['engagement_id']][] = (int)$r['user_id'];
    return $out;
}

/**
 * One event's correction proposals, grouped by field and value:
 * [field => [key => group]], group = {key, field, value, ids[], users{},
 * sources[], support, accepted_at, first_id}. Rejected proposals are left
 * out. Old 'alt_date' rows are date corrections.
 */
function jdv_correction_groups(int $eventId): array {
    $stmt = db()->prepare(
        "SELECT id, user_id, kind, alt_jdn, extra FROM jdv_engagements
          WHERE event_id = ? AND status = 'visible' AND kind IN ('correction', 'alt_date') ORDER BY id");
    $stmt->bind_param('i', $eventId);
    $rows = fetch_all($stmt);
    $ids = array_map('intval', array_column($rows, 'id'));
    $decisions = jdv_decisions_for($ids);
    $voters = jdv_voters_for($ids);
    $groups = [];
    $everyone = [];
    foreach ($rows as $r) {
        $id = (int)$r['id'];
        if (($decisions[$id]['decision'] ?? null) === 'reject') continue;
        $extra = json_decode((string)$r['extra'], true) ?: [];
        if ($r['kind'] === 'alt_date') {
            $date = $extra['date'] ?? null;
            if (!is_array($date) || $r['alt_jdn'] === null) continue;
            $field = 'date';
            $key = 'd:' . (int)$r['alt_jdn'] . ':' . ($date['precision'] ?? 'day');
            $value = ['date' => $date, 'jdn' => (int)$r['alt_jdn']];
        } else {
            $field = $extra['field'] ?? null;
            $key = $extra['key'] ?? null;
            $value = $extra['value'] ?? null;
            if (!in_array($field, CORRECTION_FIELDS, true) || !is_string($key) || !is_array($value)) continue;
        }
        $g = &$groups[$field][$key];
        if (!isset($g['key'])) {
            $g = ['key' => $key, 'field' => $field, 'value' => $value, 'ids' => [], 'users' => [],
                  'sources' => [], 'support' => 0.0, 'accepted_at' => null, 'first_id' => $id];
        }
        $g['ids'][] = $id;
        $g['users'][(int)$r['user_id']] = true;
        $g['proposers'][(int)$r['user_id']] = $id;
        foreach ($voters[$id] ?? [] as $v) $g['users'][$v] = true;
        if (isset($extra['source'])) $g['sources'][] = $extra['source'];
        if (($decisions[$id]['decision'] ?? null) === 'accept') {
            $at = $decisions[$id]['at'];
            if ($g['accepted_at'] === null || $at > $g['accepted_at']) $g['accepted_at'] = $at;
        }
        foreach (array_keys($g['users']) as $u) $everyone[$u] = true;
        unset($g);
    }
    $weights = jdv_weights(array_keys($everyone));
    foreach ($groups as $field => $byKey) {
        foreach ($byKey as $key => $g) {
            $s = 0.0;
            foreach (array_keys($g['users']) as $u) $s += $weights[$u] ?? 0.0;
            $groups[$field][$key]['support'] = round($s, 3);
        }
    }
    return $groups;
}

/** The group each field applies, if any: an editor's accept, else the best that passed. */
function jdv_chosen_corrections(array $groups): array {
    $min = JDV_RULES['correction']['min_weight'];
    $chosen = [];
    foreach ($groups as $field => $byKey) {
        $best = null;
        foreach ($byKey as $g) {
            if ($g['accepted_at'] !== null) {
                if ($best === null || $best['accepted_at'] === null || $g['accepted_at'] > $best['accepted_at']) $best = $g;
                continue;
            }
            if ($best !== null && $best['accepted_at'] !== null) continue;
            if ($g['support'] < $min) continue;
            if ($best === null || $g['support'] > $best['support']
                || ($g['support'] === $best['support'] && $g['first_id'] < $best['first_id'])) {
                $best = $g;
            }
        }
        if ($best !== null) $chosen[$field] = $best;
    }
    return $chosen;
}

/** Event columns for a corrected date {date, jdn}. */
function jdv_date_columns(array $value): array {
    $jdn = (int)$value['jdn'];
    $d = $value['date'];
    [$wy, $wm, $wd] = jdv_jdn_to_western($jdn);
    [$hy, $hm, $hd] = array_values(jdv_jdn_to_hijri($jdn));
    return [
        'date_year' => $wy, 'date_display_year' => $wy <= 0 ? $wy - 1 : $wy,
        'date_month' => $wm, 'date_day' => $wd,
        'date_precision' => $d['precision'] ?? 'day', 'date_calendar' => $d['calendar'] ?? 'western',
        'jdn' => $jdn, 'hijri_year' => $hy, 'hijri_month' => $hm, 'hijri_day' => $hd,
    ];
}

/** The shared jdv_places row for a corrected place (deduped like every place). */
function jdv_correction_place_id(array $v): int {
    return jdv_place_id([
        'place_name' => $v['name'], 'place_country' => $v['country'] ?? null, 'place_area' => $v['area'] ?? null,
        'place_region' => $v['region'] ?? null, 'place_lat' => null, 'place_lng' => null,
        'place_precision' => ($v['country'] ?? null) !== null && jdv_norm_key($v['country']) === jdv_norm_key($v['name'])
            ? 'country' : 'city',
        'place_wikidata' => null,
    ]);
}

/**
 * Apply what passes to one event's columns, or put the original back.
 * Pays each proposer of an applied value once (reason 'applied', outside
 * the daily cap). Returns true when what readers see changed (the caller
 * bumps updated_at).
 */
function jdv_apply_corrections(int $eventId): bool {
    $cur = jdv_correction_columns($eventId);
    if ($cur === null) return false;
    $get = db()->prepare("SELECT original, applied FROM jdv_event_corrections WHERE event_id = ?");
    $get->bind_param('i', $eventId);
    $state = fetch_one($get);
    $original = $state === null ? null : json_decode((string)$state['original'], true);
    $prevApplied = $state === null ? [] : (json_decode((string)$state['applied'], true) ?: []);

    $chosen = jdv_chosen_corrections(jdv_correction_groups($eventId));
    if ($chosen === [] && $original === null) {
        if ($prevApplied !== []) jdv_write_corrections($eventId, null, null);
        return $prevApplied !== [];
    }
    if (!is_array($original)) {
        $original = [];
        foreach (CORRECTION_COLUMNS as $c) $original[$c] = $cur[$c];
    }

    $want = $original;
    $applied = [];
    foreach ($chosen as $field => $g) {
        $a = ['key' => $g['key'], 'value' => $g['value'], 'sources' => array_slice($g['sources'], 0, 5),
              'support' => $g['support'], 'by_admin' => $g['accepted_at'] !== null];
        if ($field === 'title') {
            $want['title'] = $g['value']['title'];
        } elseif ($field === 'date') {
            $want = array_merge($want, jdv_date_columns($g['value']));
        } else {
            $prev = $prevApplied['place'] ?? null;
            $a['place_id'] = is_array($prev) && ($prev['key'] ?? null) === $g['key'] && isset($prev['place_id'])
                ? (int)$prev['place_id'] : jdv_correction_place_id($g['value']);
            $want['place_id'] = $a['place_id'];
            $want['needs_location'] = 0;
        }
        $applied[$field] = $a;
        // Everyone who proposed this value earns the bonus once.
        foreach ($g['proposers'] ?? [] as $uid => $engId) {
            jdv_award((int)$uid, 'correction', $eventId, (int)$engId, 'applied',
                      JDV_RULES['correction']['applied_bonus'], false);
        }
    }

    $sets = [];
    $types = '';
    $vals = [];
    foreach (CORRECTION_COLUMNS as $c) {
        $w = $want[$c];
        $now = $cur[$c];
        if (($w === null) !== ($now === null) || (string)$w !== (string)$now) {
            $sets[] = "`$c` = ?";
            $isInt = !in_array($c, ['title', 'date_precision', 'date_calendar'], true);
            $types .= $isInt ? 'i' : 's';
            $vals[] = $w === null ? null : ($isInt ? (int)$w : (string)$w);
        }
    }
    if ($sets !== []) {
        $types .= 'i';
        $vals[] = $eventId;
        $up = db()->prepare("UPDATE jdv_events SET " . implode(', ', $sets) . ", updated_at = CURRENT_TIMESTAMP(3) WHERE id = ?");
        jdv_bind($up, $types, $vals);
        $up->execute();
        $up->close();
    }
    if ($chosen === []) {
        jdv_write_corrections($eventId, null, null);  // back to the original: forget it
    } else {
        jdv_write_corrections($eventId, $original, $applied);
    }
    return $sets !== [] || jdv_json($applied) !== jdv_json($prevApplied);
}

function jdv_write_corrections(int $eventId, ?array $original, ?array $applied): void {
    $o = $original === null ? null : jdv_json($original);
    $a = $applied === null ? null : jdv_json($applied);
    $stmt = db()->prepare(
        "INSERT INTO jdv_event_corrections (event_id, original, applied, computed_at) VALUES (?, ?, ?, UTC_TIMESTAMP())
         ON DUPLICATE KEY UPDATE original = VALUES(original), applied = VALUES(applied), computed_at = VALUES(computed_at)");
    $stmt->bind_param('iss', $eventId, $o, $a);
    $stmt->execute();
    $stmt->close();
}

/**
 * A re-promotion rewrote the event's columns from its candidate: what it
 * says now is the new original, and readers' corrections apply on top.
 */
function jdv_corrections_after_promote(int $eventId): void {
    $stmt = db()->prepare("SELECT 1 FROM jdv_event_corrections WHERE event_id = ? AND original IS NOT NULL");
    $stmt->bind_param('i', $eventId);
    if (fetch_one($stmt) === null) return;
    jdv_write_corrections($eventId, null, null);
    jdv_apply_corrections($eventId);
}

/**
 * The payload's `corrections`: per applied field, what the event said
 * before, the sources and the support. {} when nothing is corrected.
 * $originals: event id => decoded original; $places: place payloads by id.
 */
function jdv_corrections_payload(?string $originalJson, ?string $appliedJson, array $places): array {
    $applied = json_decode((string)$appliedJson, true) ?: [];
    $orig = json_decode((string)$originalJson, true) ?: [];
    $out = [];
    foreach ($applied as $field => $a) {
        $o = null;
        if ($field === 'title') {
            $o = $orig['title'] ?? null;
        } elseif ($field === 'date') {
            $o = [
                'year' => jdv_int_or_null($orig['date_year'] ?? null),
                'display_year' => jdv_int_or_null($orig['date_display_year'] ?? null),
                'month' => jdv_int_or_null($orig['date_month'] ?? null),
                'day' => jdv_int_or_null($orig['date_day'] ?? null),
                'precision' => $orig['date_precision'] ?? null,
                'calendar_origin' => $orig['date_calendar'] ?? null,
                'jdn' => jdv_int_or_null($orig['jdn'] ?? null),
            ];
        } elseif ($field === 'place') {
            $pid = $orig['place_id'] ?? null;
            $o = $pid === null ? null : ($places[(int)$pid] ?? null);
        }
        $out[$field] = ['original' => $o, 'sources' => $a['sources'] ?? [],
                        'support' => $a['support'] ?? 0, 'by_admin' => (bool)($a['by_admin'] ?? false)];
    }
    return $out;
}

/** Original place ids of these rows (so the payload can show them). */
function jdv_original_place_ids(array $rows): array {
    $ids = [];
    foreach ($rows as $r) {
        $o = json_decode((string)($r['corr_original'] ?? ''), true);
        $a = json_decode((string)($r['corr_applied'] ?? ''), true);
        if (is_array($o) && is_array($a) && isset($a['place']) && ($o['place_id'] ?? null) !== null) {
            $ids[] = (int)$o['place_id'];
        }
    }
    return $ids;
}

/** proposals' `corrections`: every proposal, with its group's support. */
function jdv_correction_proposals(int $eventId, int $uid, array $rows): array {
    $groups = jdv_correction_groups($eventId);
    $chosen = jdv_chosen_corrections($groups);
    $byId = [];
    foreach ($groups as $field => $byKey) {
        foreach ($byKey as $g) foreach ($g['ids'] as $id) $byId[$id] = $g;
    }
    $ids = array_map(function ($r) { return (int)$r['id']; }, $rows);
    $decisions = jdv_decisions_for($ids);
    $out = [];
    foreach ($rows as $r) {
        if (!in_array($r['kind'], ['correction', 'alt_date'], true)) continue;
        $id = (int)$r['id'];
        $extra = json_decode((string)$r['extra'], true) ?: [];
        $g = $byId[$id] ?? null;
        $field = $r['kind'] === 'alt_date' ? 'date' : ($extra['field'] ?? null);
        if ($r['kind'] === 'alt_date') {
            $value = ['date' => $extra['date'] ?? null];
        } else {
            $value = $extra['value'] ?? [];
            unset($value['jdn']);
        }
        $out[] = [
            'id' => $id, 'field' => $field, 'value' => $value,
            'source' => $extra['source'] ?? null, 'note' => $r['body'],
            'author' => jdv_public_name($r['alias'], $r['display_name']),
            'mine' => (int)$r['user_id'] === $uid,
            'my_vote' => $r['my_vote'] === null ? null : (int)$r['my_vote'] === 1,
            'support' => $g === null ? 0.0 : $g['support'],
            'needed' => JDV_RULES['correction']['min_weight'],
            'applied' => $g !== null && isset($chosen[$field]) && $chosen[$field]['key'] === $g['key'],
            'decision' => $decisions[$id]['decision'] ?? null,
            'created_at' => $r['created_at'],
        ];
    }
    return $out;
}

// ---- editors ----

/**
 * Accept or reject (or with null, clear the decision on) one proposal: a
 * correction, an other date or a story link. The rules then run again.
 */
function jdv_decide(string $actor, int $engagementId, ?string $decision, string $note): bool {
    if ($decision !== null && !in_array($decision, DECISIONS, true)) return false;
    $g = jdv_engagement_row($engagementId);
    if ($g === null || !in_array($g['kind'], ['correction', 'alt_date', 'link'], true)) return false;
    $note = mb_substr(trim($note), 0, 500);
    db()->begin_transaction();
    try {
        if ($decision === null) {
            $d = db()->prepare("DELETE FROM jdv_decisions WHERE engagement_id = ?");
            $d->bind_param('i', $engagementId);
        } else {
            $n = $note === '' ? null : $note;
            $d = db()->prepare(
                "INSERT INTO jdv_decisions (engagement_id, decision, actor, note) VALUES (?, ?, ?, ?)
                 ON DUPLICATE KEY UPDATE decision = VALUES(decision), actor = VALUES(actor), note = VALUES(note),
                                         decided_at = CURRENT_TIMESTAMP(3)");
            $d->bind_param('isss', $engagementId, $decision, $actor, $n);
        }
        $d->execute();
        $d->close();
        if ($g['kind'] === 'link') {
            jdv_apply_link_for((int)$g['id']);
        } else {
            jdv_apply_rules((int)$g['event_id']);
        }
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    jdv_admin_log($actor, $decision === null ? 'proposal.clear' : "proposal.$decision", "engagement:$engagementId",
                  ['event' => (int)$g['event_id'], 'kind' => $g['kind'], 'note' => $note]);
    return true;
}

/**
 * Admin list: events with correction proposals (view 'open': not applied
 * yet; 'applied'; 'all'), newest proposal first, each with its proposals.
 */
function jdv_admin_corrections(string $view, int $offset): array {
    $where = $view === 'applied' ? 'c.applied IS NOT NULL'
        : ($view === 'open' ? '(c.applied IS NULL OR c.event_id IS NULL)' : '1=1');
    $stmt = db()->prepare(
        "SELECT e.id, e.title, e.status, e.date_display_year, e.date_month, e.date_day, e.category,
                c.applied, MAX(g.id) AS last_id
           FROM jdv_engagements g JOIN jdv_events e ON e.id = g.event_id
           LEFT JOIN jdv_event_corrections c ON c.event_id = e.id
          WHERE g.kind IN ('correction', 'alt_date') AND g.status = 'visible' AND $where
          GROUP BY e.id, e.title, e.status, e.date_display_year, e.date_month, e.date_day, e.category, c.applied
          ORDER BY last_id DESC LIMIT ? OFFSET ?");
    $lim = ADMIN_PAGE;
    $stmt->bind_param('ii', $lim, $offset);
    $events = fetch_all($stmt);
    foreach ($events as &$e) {
        $p = db()->prepare(
            "SELECT g.id, g.user_id, g.kind, g.body, g.extra, DATE_FORMAT(g.created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at,
                    p.alias, u.display_name, NULL AS my_vote
               FROM jdv_engagements g JOIN users u ON u.id = g.user_id LEFT JOIN jdv_profiles p ON p.user_id = g.user_id
              WHERE g.event_id = ? AND g.kind IN ('correction', 'alt_date') AND g.status = 'visible' ORDER BY g.id");
        $eid = (int)$e['id'];
        $p->bind_param('i', $eid);
        $e['proposals'] = jdv_correction_proposals($eid, 0, fetch_all($p));
    }
    unset($e);
    return $events;
}

/** A proposal's value as one line of text (admin pages, My contributions). */
function jdv_correction_text(?string $field, array $value): string {
    if ($field === 'title') return (string)($value['title'] ?? '');
    if ($field === 'place') {
        return implode(', ', array_filter([$value['name'] ?? null, $value['area'] ?? null, $value['country'] ?? null]));
    }
    $d = $value['date'] ?? [];
    $y = $d['year'] ?? null;
    $cal = ($d['calendar'] ?? 'western') === 'hijri' ? ' AH' : '';
    if ($cal === '' && is_int($y) && $y <= 0) $y = (1 - $y) . ' BCE';
    return trim(implode(' ', array_filter([$d['day'] ?? null, $d['month'] ?? null, $y], function ($v) {
        return $v !== null;
    })) . $cal . (($d['precision'] ?? 'day') === 'approximate' ? ' (approx.)' : ''));
}
