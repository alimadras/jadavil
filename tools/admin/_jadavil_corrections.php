<?php
// Readers' corrections (title, date, place, people) and the editors' decisions on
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
// Places and people are picked from those already in Jadavil (by id) or
// suggested new (by name). A person is ADDED (one proposal per person, many
// can pass); every other field has one value per reader.
//
// Everything is recomputed for the one event touched, from jdv_apply_rules.

declare(strict_types=1);

const CORRECTION_FIELDS = ['title', 'date', 'place', 'person'];
const CORRECTION_TEXT_MAX = ['title' => 255, 'place' => 255, 'country' => 128, 'person' => 255, 'description' => 500];
// People one reader may propose for one event.
const PERSON_PROPOSALS_MAX = 10;
// jdv_event_people.method of a person readers added (only those are taken away again).
const READER_PERSON_METHOD = 'reader';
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
function jdv_clean_correction(array $it, array $ev, ?array $user = null, int $exceptId = 0): array {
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
        case 'place':
            [$value, $key] = jdv_clean_place_value($it['place'] ?? null, $cur, $user);
            // Adding a missing place needs no book: readers often just know it.
            $src = jdv_clean_source($it['source'] ?? null, false);
            break;
        default:  // person
            [$value, $key, $ukey] = jdv_clean_person_value($it['person'] ?? null, (int)$ev['id'], $user);
            $src = jdv_clean_source($it['source'] ?? null, false);
            break;
    }
    if ($field === 'person') {
        $uid = (int)($user['id'] ?? 0);
        $n = db()->prepare("SELECT COUNT(*) AS n FROM jdv_engagements
                             WHERE user_id = ? AND event_id = ? AND kind = 'correction'
                               AND ukey LIKE 'person:%' AND ukey <> ? AND id <> ?");
        $eid = (int)$ev['id'];
        $n->bind_param('iisi', $uid, $eid, $ukey, $exceptId);
        if ((int)(fetch_one($n)['n'] ?? 0) >= PERSON_PROPOSALS_MAX) throw new EngageError('limit');
    }
    $f['extra'] = array_filter(['field' => $field, 'key' => $key, 'value' => $value, 'source' => $src],
        function ($v) { return $v !== null; });
    return [$field === 'person' ? $ukey : $field, $f];
}

/**
 * A place: {id} of one in Jadavil, or a new {name, country?, area?}. A new
 * one with the name and country of a place readers can see is that place.
 * Returns [value, group key].
 */
function jdv_clean_place_value($p, array $cur, ?array $user): array {
    if (!is_array($p)) throw new EngageError('field:place');
    if (isset($p['id'])) {
        if (!is_int($p['id']) && !ctype_digit((string)$p['id'])) throw new EngageError('field:place.id');
        $row = jdv_visible_place((int)$p['id'], null, null, $user);
        if ($row === null) throw new EngageError('field:place.id');
    } else {
        $name = jdv_clean_text($p['name'] ?? null, 'place.name', true, CORRECTION_TEXT_MAX['place']);
        $name = preg_replace('/\s+/u', ' ', $name);
        $country = jdv_clean_text($p['country'] ?? null, 'place.country', false, CORRECTION_TEXT_MAX['country']);
        $area = jdv_clean_text($p['area'] ?? null, 'place.area', false, CORRECTION_TEXT_MAX['place']);
        $info = jdv_country_info($country) ?? ($country === null ? jdv_country_info($name) : null);
        if ($info !== null && $country !== null) $country = $info[0];
        $row = jdv_visible_place(null, $name, $country, $user);
        if ($row === null) {
            if ($cur['place_id'] !== null && jdv_same_place((int)$cur['place_id'], $name, $country)) {
                throw new EngageError('same_value');
            }
            $value = array_filter(['name' => $name, 'country' => $country, 'area' => $area,
                                   'region' => $info[1] ?? null], function ($v) { return $v !== null; });
            return [$value, 'p:' . sha1(jdv_norm_key($name) . '|' . jdv_norm_key((string)$country))];
        }
    }
    $pid = (int)$row['id'];
    if ($cur['place_id'] !== null && (int)$cur['place_id'] === $pid) throw new EngageError('same_value');
    $value = array_filter(['place_id' => $pid, 'name' => $row['name'], 'country' => $row['country'],
                           'area' => $row['area'], 'region' => $row['region']], function ($v) { return $v !== null; });
    return [$value, 'pl:' . $pid];
}

function jdv_same_place(int $placeId, string $name, ?string $country): bool {
    $pl = db()->prepare("SELECT name, country FROM jdv_places WHERE id = ?");
    $pl->bind_param('i', $placeId);
    $now = fetch_one($pl);
    return $now !== null && jdv_norm_key($now['name']) === jdv_norm_key($name)
        && jdv_norm_key((string)$now['country']) === jdv_norm_key((string)$country);
}

/**
 * A person to add: {id} of one in Jadavil, or a new {name, description?}. A
 * new name readers can already see is that person. Returns [value, group
 * key, ukey]. The ukey follows what the reader picked (`person:<id>`,
 * `person:n:<name>`), which the app can compute too.
 */
function jdv_clean_person_value($p, int $eventId, ?array $user): array {
    if (!is_array($p)) throw new EngageError('field:person');
    if (isset($p['id'])) {
        if (!is_int($p['id']) && !ctype_digit((string)$p['id'])) throw new EngageError('field:person.id');
        $row = jdv_visible_person((int)$p['id'], null, $user);
        if ($row === null) throw new EngageError('field:person.id');
        $ukey = 'person:' . (int)$row['id'];
        $desc = null;
    } else {
        $name = jdv_clean_text($p['name'] ?? null, 'person.name', true, CORRECTION_TEXT_MAX['person']);
        $name = preg_replace('/\s+/u', ' ', $name);
        if (mb_strlen($name, 'UTF-8') < 2) throw new EngageError('field:person.name');
        $desc = jdv_clean_text($p['description'] ?? null, 'person.description', false, CORRECTION_TEXT_MAX['description']);
        $row = jdv_visible_person(null, $name, $user);
        $ukey = 'person:n:' . mb_substr(jdv_norm_key($name), 0, 55, 'UTF-8');
    }
    if ($row !== null) {
        $pid = (int)$row['id'];
        $on = db()->prepare("SELECT 1 FROM jdv_event_people WHERE event_id = ? AND person_id = ?");
        $on->bind_param('ii', $eventId, $pid);
        if (fetch_one($on) !== null) throw new EngageError('same_value');
        $value = array_filter(['person_id' => $pid, 'name' => $row['name'], 'description' => $row['description']],
            function ($v) { return $v !== null; });
        return [$value, 'h:' . $pid, $ukey];
    }
    $value = array_filter(['name' => $name, 'description' => $desc], function ($v) { return $v !== null; });
    return [$value, 'hn:' . sha1(jdv_norm_key($name)), $ukey];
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
        if ($field === 'person') {
            // People are added, not replaced: every one that passes (or an editor accepted).
            $pass = [];
            foreach ($byKey as $g) {
                if ($g['accepted_at'] !== null || $g['support'] >= $min) $pass[] = $g;
            }
            usort($pass, function ($a, $b) { return $a['first_id'] <=> $b['first_id']; });
            if ($pass !== []) $chosen['person'] = $pass;
            continue;
        }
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
    if (isset($v['place_id'])) return (int)$v['place_id'];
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
    [$people, $peopleChanged] = jdv_apply_people($eventId, $chosen['person'] ?? [], $prevApplied['people'] ?? []);
    unset($chosen['person']);
    if ($peopleChanged) jdv_bump_event($eventId);
    if ($chosen === [] && $original === null) {
        $applied = $people === [] ? null : ['people' => $people];
        if ($applied !== null || $prevApplied !== []) jdv_write_corrections($eventId, null, $applied);
        return $peopleChanged || jdv_json($applied ?? []) !== jdv_json($prevApplied);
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
    if ($people !== []) $applied['people'] = $people;
    if ($chosen === []) {
        // Back to the original: forget it (people readers added stay recorded).
        jdv_write_corrections($eventId, null, $people === [] ? null : ['people' => $people]);
    } else {
        jdv_write_corrections($eventId, $original, $applied);
    }
    return $sets !== [] || $peopleChanged || jdv_json($applied) !== jdv_json($prevApplied);
}

function jdv_bump_event(int $eventId): void {
    $up = db()->prepare("UPDATE jdv_events SET updated_at = CURRENT_TIMESTAMP(3) WHERE id = ?");
    $up->bind_param('i', $eventId);
    $up->execute();
    $up->close();
}

/**
 * Put the people that passed on the event (jdv_event_people, method
 * 'reader') and take away the ones readers added that no longer pass.
 * People already on the event from the seed are never touched. Returns
 * [applied list, whether the event's people changed].
 */
function jdv_apply_people(int $eventId, array $groups, array $prev): array {
    $applied = [];
    $keep = [];
    $changed = false;
    foreach ($groups as $g) {
        $v = $g['value'];
        $pid = null;
        foreach ($prev as $p) {
            if (($p['key'] ?? null) === $g['key'] && isset($p['person_id'])) $pid = (int)$p['person_id'];
        }
        if ($pid === null) {
            $pid = isset($v['person_id']) ? (int)$v['person_id']
                : jdv_person_id(['name' => $v['name'], 'description' => $v['description'] ?? null]);
        }
        if ($pid === null) continue;
        $keep[$pid] = true;
        $on = db()->prepare("SELECT 1 FROM jdv_event_people WHERE event_id = ? AND person_id = ?");
        $on->bind_param('ii', $eventId, $pid);
        if (fetch_one($on) === null) {
            $ins = db()->prepare("INSERT IGNORE INTO jdv_event_people (event_id, person_id, role, ord, confidence, method)
                                  VALUES (?, ?, '', 1000, NULL, ?)");
            $m = READER_PERSON_METHOD;
            $ins->bind_param('iis', $eventId, $pid, $m);
            $ins->execute();
            $changed = $changed || $ins->affected_rows > 0;
            $ins->close();
        }
        $applied[] = ['key' => $g['key'], 'person_id' => $pid, 'sources' => array_slice($g['sources'], 0, 5),
                      'support' => $g['support'], 'by_admin' => $g['accepted_at'] !== null];
        foreach ($g['proposers'] ?? [] as $uid => $engId) {
            jdv_award((int)$uid, 'correction', $eventId, (int)$engId, 'applied',
                      JDV_RULES['correction']['applied_bonus'], false);
        }
    }
    foreach ($prev as $p) {
        $pid = (int)($p['person_id'] ?? 0);
        if ($pid === 0 || isset($keep[$pid])) continue;
        $del = db()->prepare("DELETE FROM jdv_event_people WHERE event_id = ? AND person_id = ? AND method = ?");
        $m = READER_PERSON_METHOD;
        $del->bind_param('iis', $eventId, $pid, $m);
        $del->execute();
        $changed = $changed || $del->affected_rows > 0;
        $del->close();
    }
    return [$applied, $changed];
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
    $stmt = db()->prepare("SELECT 1 FROM jdv_event_corrections
                            WHERE event_id = ? AND (original IS NOT NULL OR applied IS NOT NULL)");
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
        if ($field === 'people') continue;  // shown on the people themselves (`added`)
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
            'applied' => $g !== null && isset($chosen[$field]) && ($field === 'person'
                ? in_array($g['key'], array_column($chosen['person'], 'key'), true)
                : $chosen[$field]['key'] === $g['key']),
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
    if ($field === 'person') {
        return 'add ' . ($value['name'] ?? '?') . (isset($value['person_id']) ? '' : ' (new)')
            . (isset($value['description']) ? ' — ' . $value['description'] : '');
    }
    if ($field === 'place') {
        return implode(', ', array_filter([$value['name'] ?? null, $value['area'] ?? null, $value['country'] ?? null]))
            . (isset($value['place_id']) || !isset($value['name']) ? '' : ' (new)');
    }
    $d = $value['date'] ?? [];
    $y = $d['year'] ?? null;
    $cal = ($d['calendar'] ?? 'western') === 'hijri' ? ' AH' : '';
    if ($cal === '' && is_int($y) && $y <= 0) $y = (1 - $y) . ' BCE';
    return trim(implode(' ', array_filter([$d['day'] ?? null, $d['month'] ?? null, $y], function ($v) {
        return $v !== null;
    })) . $cal . (($d['precision'] ?? 'day') === 'approximate' ? ' (approx.)' : ''));
}

// ---- editing and withdrawing proposals ----

/** One proposal row (correction, alt_date or link) with what editing needs. */
function jdv_proposal_row(int $id): ?array {
    $stmt = db()->prepare("SELECT id, user_id, event_id, kind, ukey, body, extra, status
                             FROM jdv_engagements WHERE id = ? AND kind IN ('correction', 'alt_date', 'link')");
    $stmt->bind_param('i', $id);
    return fetch_one($stmt);
}

/** Whether this proposal is in force now: its value applied, or its story link shown. */
function jdv_proposal_applied(array $row): bool {
    $eventId = (int)$row['event_id'];
    if ($row['kind'] === 'link') {
        $t = (int)((json_decode((string)$row['extra'], true) ?: [])['target_id'] ?? 0);
        if ($t < 1) return false;
        [$a, $b] = jdv_link_pair($eventId, $t);
        $q = db()->prepare("SELECT 1 FROM jdv_event_links WHERE a_id = ? AND b_id = ?");
        $q->bind_param('ii', $a, $b);
        return fetch_one($q) !== null;
    }
    $groups = jdv_correction_groups($eventId);
    $chosen = jdv_chosen_corrections($groups);
    $id = (int)$row['id'];
    foreach ($chosen as $field => $c) {
        foreach ($field === 'person' ? $c : [$c] as $g) {
            if (in_array($id, $g['ids'], true)) return true;
        }
    }
    return false;
}

/** Recompute what a proposal touches once it changed or went away. */
function jdv_proposal_recompute(array $row): void {
    if ($row['kind'] === 'link') {
        $t = (int)((json_decode((string)$row['extra'], true) ?: [])['target_id'] ?? 0);
        if ($t > 0) {
            [$a, $b] = jdv_link_pair((int)$row['event_id'], $t);
            jdv_apply_link_pair($a, $b);
        }
        return;
    }
    jdv_refresh_event_stats((int)$row['event_id']);
    jdv_apply_rules((int)$row['event_id']);
}

/**
 * Rewrite a correction's value in place ($fields as an engage item gives
 * them: title, person or place), keeping its author, votes and points. The
 * ukey and group key are recomputed, so a fixed spelling joins the
 * proposals of that spelling. Throws EngageError: same_value, duplicate,
 * field:*.
 */
function jdv_rewrite_correction(array $row, array $fields): array {
    $ev = ['id' => (int)$row['event_id']];
    $author = ['id' => (int)$row['user_id']];
    $extra = json_decode((string)$row['extra'], true) ?: [];
    $item = array_merge(['field' => $extra['field'] ?? null, 'note' => $row['body']],
                        isset($extra['source']) ? ['source' => $extra['source']] : [], $fields);
    [$ukey, $f] = jdv_clean_correction($item, $ev, $author, (int)$row['id']);
    $id = (int)$row['id'];
    if ($ukey !== $row['ukey']) {
        $dup = db()->prepare("SELECT 1 FROM jdv_engagements
                               WHERE user_id = ? AND event_id = ? AND kind = 'correction' AND ukey = ? AND id <> ?");
        $uid = (int)$row['user_id'];
        $eid = (int)$row['event_id'];
        $dup->bind_param('iisi', $uid, $eid, $ukey, $id);
        if (fetch_one($dup) !== null) throw new EngageError('duplicate');
    }
    $json = jdv_json($f['extra']);
    $body = $f['body'] ?? null;
    $alt = $f['alt_jdn'] ?? null;
    $up = db()->prepare("UPDATE jdv_engagements SET kind = 'correction', ukey = ?, body = ?, alt_jdn = ?, extra = ? WHERE id = ?");
    $up->bind_param('ssisi', $ukey, $body, $alt, $json, $id);
    $up->execute();
    $up->close();
    return ['ukey' => $ukey, 'extra' => $f['extra']];
}

/** People readers added that are on no event any more: nobody can find them, so they go. */
function jdv_drop_orphan_people(array $personIds): void {
    foreach (array_unique($personIds) as $pid) {
        $del = db()->prepare("DELETE FROM jdv_people WHERE id = ?
                               AND NOT EXISTS (SELECT 1 FROM jdv_event_people WHERE person_id = ?)");
        $pid = (int)$pid;
        $del->bind_param('ii', $pid, $pid);
        $del->execute();
        $del->close();
    }
}

/** Person ids the event's readers' corrections put on it now. */
function jdv_applied_person_ids(int $eventId): array {
    $q = db()->prepare("SELECT applied FROM jdv_event_corrections WHERE event_id = ?");
    $q->bind_param('i', $eventId);
    $a = json_decode((string)(fetch_one($q)['applied'] ?? ''), true);
    return array_map(function ($p) { return (int)($p['person_id'] ?? 0); }, is_array($a) ? ($a['people'] ?? []) : []);
}

/**
 * An editor fixes a proposal before deciding: the title, or the name (and
 * description / country / area) of a person or place suggested new. A
 * proposal that picked one already in Jadavil can't be retyped (reject it).
 * Every proposal of the same value is fixed together (they are one group:
 * the support stays together). If it was applied, the event follows (a misspelled new person is taken
 * off and the corrected one put on). Returns null, or the error code.
 */
function jdv_admin_edit_proposal(string $actor, int $engagementId, array $in): ?string {
    $row = jdv_proposal_row($engagementId);
    if ($row === null || $row['kind'] !== 'correction') return 'not_found';
    $extra = json_decode((string)$row['extra'], true) ?: [];
    $field = $extra['field'] ?? null;
    $value = $extra['value'] ?? [];
    $t = function (string $k) use ($in): ?string {
        $v = trim((string)($in[$k] ?? ''));
        return $v === '' ? null : $v;
    };
    if ($field === 'title') {
        $fields = ['title' => $t('title')];
    } elseif ($field === 'person') {
        if (isset($value['person_id'])) return 'picked';
        $fields = ['person' => array_filter(['name' => $t('name'), 'description' => $t('description')],
            function ($v) { return $v !== null; })];
    } elseif ($field === 'place') {
        if (isset($value['place_id'])) return 'picked';
        $fields = ['place' => array_filter(['name' => $t('name'), 'country' => $t('country'), 'area' => $t('area')],
            function ($v) { return $v !== null; })];
    } else {
        return 'not_editable';
    }
    $before = jdv_correction_text($field, $value);
    $eventId = (int)$row['event_id'];
    db()->begin_transaction();
    try {
        $people = jdv_applied_person_ids($eventId);
        $new = jdv_rewrite_correction($row, $fields);
        // The rest of its group: the same value from other readers.
        foreach (jdv_correction_groups($eventId)[$field] ?? [] as $g) {
            if (($g['key'] ?? null) !== ($extra['key'] ?? null)) continue;
            foreach ($g['ids'] as $sid) {
                if ($sid === $engagementId) continue;
                $sib = jdv_proposal_row($sid);
                if ($sib === null) continue;
                try {
                    jdv_rewrite_correction($sib, $fields);
                } catch (EngageError $e) {
                    // That reader already proposed the fixed value: it keeps counting there.
                }
            }
        }
        jdv_proposal_recompute($row);
        jdv_drop_orphan_people($people);
        db()->commit();
    } catch (EngageError $e) {
        db()->rollback();
        return $e->getMessage();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    jdv_admin_log($actor, 'proposal.edit', "engagement:$engagementId",
                  ['event' => $eventId, 'field' => $field, 'before' => $before,
                   'after' => jdv_correction_text($field, $new['extra']['value'] ?? [])]);
    return null;
}

/**
 * op withdraw {engagement_id}: a reader takes back their own correction or
 * story link while it is not in force (else `applied`: ask the editors).
 * The row, its votes and decisions go, and so do the points it earned (a
 * 'withdrawn' ledger row), so proposing and withdrawing again earns
 * nothing.
 */
function jdv_withdraw(array $user, int $engagementId): array {
    $row = jdv_proposal_row($engagementId);
    if ($row === null || (int)$row['user_id'] !== (int)$user['id'] || $row['status'] !== 'visible') {
        throw new EngageError('not_found');
    }
    db()->begin_transaction();
    try {
        if (jdv_proposal_applied($row)) throw new EngageError('applied');
        $taken = jdv_take_back_points($engagementId, 'withdrawn');
        foreach (['jdv_votes', 'jdv_decisions'] as $t) {
            $d = db()->prepare("DELETE FROM `$t` WHERE engagement_id = ?");
            $d->bind_param('i', $engagementId);
            $d->execute();
            $d->close();
        }
        $d = db()->prepare("DELETE FROM jdv_engagements WHERE id = ?");
        $d->bind_param('i', $engagementId);
        $d->execute();
        $d->close();
        jdv_proposal_recompute($row);
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    return ['withdrawn' => true, 'points' => -$taken, 'user' => jdv_user_public((int)$user['id'])];
}

