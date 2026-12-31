<?php
// Published events: promotion from candidates (admin) and the app's read ops
// (today / event / refresh). Deploy to horizons/admin/_jadavil_events.php.
//
// Read ops share one payload shape (event_payloads) so a card, a detail
// page and a sync row are the same JSON. Gated sections are filtered here,
// in SQL, so a client never receives a row it is not entitled to.

declare(strict_types=1);

require_once __DIR__ . '/_jadavil_countries.php';
require_once __DIR__ . '/_jadavil_translations.php';

const EVENT_STATUSES_VISIBLE = ['pending', 'verified', 'disputed'];
const TODAY_LIMIT_MAX = 500;
const REFRESH_LIMIT_MAX = 1000;
const PROMOTE_LIMIT_MAX = 1000;

// jdv_allowed_sections($user) lives in _jadavil_access.php (Phase 8).

/** "?, ?, ?" for an IN list. */
function jdv_placeholders(int $n): string {
    return implode(', ', array_fill(0, $n, '?'));
}

/**
 * Seconds refresh stays behind "now". A row written by a transaction that
 * commits after a client's poll could otherwise carry an updated_at the
 * client has already passed and be missed forever.
 */
function jdv_refresh_lag(): int {
    global $JADAVIL_REFRESH_LAG;
    return isset($JADAVIL_REFRESH_LAG) ? max(0, (int)$JADAVIL_REFRESH_LAG) : 30;
}

// ---- payloads --------------------------------------------------------------

const EVENT_SELECT =
    "SELECT e.id, e.category, e.section, e.selected, e.lang, e.title, e.summary, e.details,
            e.date_year, e.date_display_year, e.date_month, e.date_day, e.date_precision,
            e.date_calendar, e.recurring, e.jdn, e.hijri_year, e.hijri_month, e.hijri_day,
            e.place_id, e.needs_location, e.relevance_score, e.witness_count, e.status,
            DATE_FORMAT(e.updated_at, '%Y-%m-%d %H:%i:%s.%f') AS updated_at,
            s.relevance_votes, s.relevance_sum, s.verdict_true, s.verdict_false,
            s.alt_dates, s.translations, s.comments,
            r.translations AS shown_translations, r.alt_dates AS shown_alt_dates,
            c.original AS corr_original, c.applied AS corr_applied
       FROM jdv_events e LEFT JOIN jdv_event_stats s ON s.event_id = e.id
       LEFT JOIN jdv_event_rules r ON r.event_id = e.id
       LEFT JOIN jdv_event_corrections c ON c.event_id = e.id";

function jdv_int_or_null($v): ?int { return $v === null ? null : (int)$v; }
function jdv_float_or_null($v): ?float { return $v === null ? null : (float)$v; }

/** Turn jdv_events rows into client payloads, with place, people and sources. */
function event_payloads(array $rows): array {
    if ($rows === []) return [];
    $ids = array_map(function ($r) { return (int)$r['id']; }, $rows);
    $placeIds = array_values(array_unique(array_merge(array_filter(array_map(
        function ($r) { return $r['place_id'] === null ? null : (int)$r['place_id']; }, $rows)),
        jdv_original_place_ids($rows))));

    $places = [];
    if ($placeIds !== []) {
        $stmt = db()->prepare(
            "SELECT id, name, name_ar, area, country, region, lat, lng, `precision`, wikidata
               FROM jdv_places WHERE id IN (" . jdv_placeholders(count($placeIds)) . ")");
        jdv_bind($stmt, str_repeat('i', count($placeIds)), $placeIds);
        foreach (fetch_all($stmt) as $p) {
            $places[(int)$p['id']] = [
                'id' => (int)$p['id'], 'name' => $p['name'], 'name_ar' => $p['name_ar'],
                'area' => $p['area'], 'country' => $p['country'], 'region' => $p['region'],
                'lat' => jdv_float_or_null($p['lat']), 'lng' => jdv_float_or_null($p['lng']),
                'precision' => $p['precision'], 'wikidata' => $p['wikidata'],
            ];
        }
    }

    // People readers added: event id => person id => {sources, support, by_admin}.
    $added = [];
    foreach ($rows as $r) {
        $a = json_decode((string)($r['corr_applied'] ?? ''), true);
        foreach (is_array($a) ? ($a['people'] ?? []) : [] as $p) {
            $added[(int)$r['id']][(int)($p['person_id'] ?? 0)] = [
                'sources' => $p['sources'] ?? [], 'support' => $p['support'] ?? 0, 'by_admin' => (bool)($p['by_admin'] ?? false)];
        }
    }
    $people = [];
    $ph = jdv_placeholders(count($ids));
    $stmt = db()->prepare(
        "SELECT ep.event_id, ep.role, ep.method, p.id, p.name, p.name_ar, p.description, p.wikidata, p.wiki_url
           FROM jdv_event_people ep JOIN jdv_people p ON p.id = ep.person_id
          WHERE ep.event_id IN ($ph) ORDER BY ep.event_id, ep.ord");
    jdv_bind($stmt, str_repeat('i', count($ids)), $ids);
    foreach (fetch_all($stmt) as $p) {
        $eid = (int)$p['event_id'];
        $row = [
            'id' => (int)$p['id'], 'name' => $p['name'], 'name_ar' => $p['name_ar'],
            'description' => $p['description'], 'wikidata' => $p['wikidata'],
            'wiki_url' => $p['wiki_url'], 'role' => $p['role'] === '' ? null : $p['role'],
        ];
        if ($p['method'] === READER_PERSON_METHOD) {
            $row['added'] = $added[$eid][(int)$p['id']] ?? ['sources' => [], 'support' => 0, 'by_admin' => false];
        }
        $people[$eid][] = $row;
    }

    $sources = [];
    $stmt = db()->prepare(
        "SELECT event_id, kind, title, url, revision, license, attribution, author, publisher,
                pub_date, page, isbn, work, chapter
           FROM jdv_sources WHERE event_id IN ($ph) ORDER BY event_id, ord");
    jdv_bind($stmt, str_repeat('i', count($ids)), $ids);
    foreach (fetch_all($stmt) as $s) {
        $eid = (int)$s['event_id'];
        unset($s['event_id']);
        $s['date'] = $s['pub_date'];
        unset($s['pub_date']);
        $sources[$eid][] = array_filter($s, function ($v) { return $v !== null; });
    }

    $seeded = jdv_seeded_translations($rows);
    $out = [];
    foreach ($rows as $r) {
        $id = (int)$r['id'];
        $hy = jdv_int_or_null($r['hijri_year']);
        $out[] = [
            'id' => $id,
            'category' => $r['category'],
            'section' => $r['section'],
            'selected' => (int)$r['selected'] === 1,
            'lang' => $r['lang'],
            'title' => $r['title'],
            'summary' => $r['summary'],
            'details' => $r['details'],
            'date' => [
                'year' => jdv_int_or_null($r['date_year']),
                'display_year' => jdv_int_or_null($r['date_display_year']),
                'month' => (int)$r['date_month'],
                'day' => (int)$r['date_day'],
                'precision' => $r['date_precision'],
                'calendar_origin' => $r['date_calendar'],
                'recurring' => (int)$r['recurring'] === 1,
                'jdn' => jdv_int_or_null($r['jdn']),
                'hijri' => $hy === null ? null
                    : ['y' => $hy, 'm' => (int)$r['hijri_month'], 'd' => (int)$r['hijri_day']],
            ],
            'place' => $r['place_id'] === null ? null : ($places[(int)$r['place_id']] ?? null),
            'needs_location' => (int)$r['needs_location'] === 1,
            'people' => $people[$id] ?? [],
            'sources' => $sources[$id] ?? [],
            'relevance' => (float)$r['relevance_score'],
            'witness_count' => (int)$r['witness_count'],
            'engagement' => [
                'relevance_votes' => (int)($r['relevance_votes'] ?? 0),
                'relevance_avg' => (int)($r['relevance_votes'] ?? 0) > 0
                    ? round((int)$r['relevance_sum'] / (int)$r['relevance_votes'], 2) : null,
                'verdict_true' => (int)($r['verdict_true'] ?? 0),
                'verdict_false' => (int)($r['verdict_false'] ?? 0),
                'alt_dates' => (int)($r['alt_dates'] ?? 0),
                'translations' => (int)($r['translations'] ?? 0),
                'comments' => (int)($r['comments'] ?? 0),
            ],
            // Translations {lang: {title, summary, seeded?}}: the ones readers
            // promoted, else the seeded ones (_jadavil_translations.php); and the
            // other dates that passed [{date, sources[], support}].
            'translations' => (object)((json_decode((string)($r['shown_translations'] ?? ''), true) ?: [])
                + ($seeded[$id] ?? [])),
            'alt_dates' => json_decode((string)($r['shown_alt_dates'] ?? ''), true) ?: [],
            // Readers' corrections in force {title|date|place: {original,
            // sources, support, by_admin}}: what the event said before.
            'corrections' => (object)jdv_corrections_payload($r['corr_original'] ?? null, $r['corr_applied'] ?? null, $places),
            'status' => $r['status'],
            'updated_at' => $r['updated_at'],
        ];
    }
    return $out;
}

// ---- read ops --------------------------------------------------------------

/**
 * Events on a day of the year. basis 'western' matches the Western
 * month/day and includes recurring observances; 'hijri' matches the tabular
 * Hijri month/day (the client sends the Hijri day of its adjusted "today").
 */
function events_today(array $q, ?array $user): array {
    $basis = $q['basis'];
    $sections = jdv_sections_for($user, $q['sections'] ?? []);
    $where = ["e.status IN (" . jdv_placeholders(count(EVENT_STATUSES_VISIBLE)) . ")",
              "e.section IN (" . jdv_placeholders(count($sections)) . ")"];
    $types = str_repeat('s', count(EVENT_STATUSES_VISIBLE) + count($sections));
    $vals = array_merge(EVENT_STATUSES_VISIBLE, $sections);
    if ($basis === 'hijri') {
        $where[] = 'e.hijri_month = ? AND e.hijri_day = ?';
    } else {
        $where[] = 'e.date_month = ? AND e.date_day = ?';
    }
    // A year- or month-only date has no day to be remembered on (its stored
    // day is a placeholder): such events live on the timeline only.
    $where[] = "e.date_precision IN ('day', 'approximate')";
    $types .= 'ii';
    $vals[] = $q['month'];
    $vals[] = $q['day'];
    if ($q['categories'] !== []) {
        $where[] = 'e.category IN (' . jdv_placeholders(count($q['categories'])) . ')';
        $types .= str_repeat('s', count($q['categories']));
        $vals = array_merge($vals, $q['categories']);
    }
    $whereSql = implode(' AND ', $where);

    $stmt = db()->prepare("SELECT COUNT(*) AS n FROM jdv_events e WHERE $whereSql");
    jdv_bind($stmt, $types, $vals);
    $total = (int)fetch_one($stmt)['n'];

    $stmt = db()->prepare(EVENT_SELECT . " WHERE $whereSql
        ORDER BY e.selected DESC, e.relevance_score DESC, e.id LIMIT ? OFFSET ?");
    jdv_bind($stmt, $types . 'ii', array_merge($vals, [$q['limit'], $q['offset']]));
    return ['total' => $total, 'events' => event_payloads(fetch_all($stmt)),
            'cursor' => jdv_cursor_now()];
}

/**
 * op latest: the newest published events, newest first (by id: events are
 * numbered as they are published), with no date filter. Keyset on id.
 * Gated sections are filtered like every read op.
 */
function events_latest(array $q, ?array $user): array {
    $sections = jdv_sections_for($user, $q['sections'] ?? []);
    $where = ["e.status IN (" . jdv_placeholders(count(EVENT_STATUSES_VISIBLE)) . ")",
              "e.section IN (" . jdv_placeholders(count($sections)) . ")"];
    $types = str_repeat('s', count(EVENT_STATUSES_VISIBLE) + count($sections));
    $vals = array_merge(EVENT_STATUSES_VISIBLE, $sections);
    if ($q['categories'] !== []) {
        $where[] = 'e.category IN (' . jdv_placeholders(count($q['categories'])) . ')';
        $types .= str_repeat('s', count($q['categories']));
        $vals = array_merge($vals, $q['categories']);
    }
    if ($q['before_id'] !== null) {
        $where[] = 'e.id < ?';
        $types .= 'i';
        $vals[] = $q['before_id'];
    }
    $limit = $q['limit'];
    $stmt = db()->prepare(EVENT_SELECT . " WHERE " . implode(' AND ', $where) . " ORDER BY e.id DESC LIMIT ?");
    jdv_bind($stmt, $types . 'i', array_merge($vals, [$limit + 1]));
    $rows = fetch_all($stmt);
    $more = count($rows) > $limit;
    $rows = array_slice($rows, 0, $limit);
    $last = $rows === [] ? null : (int)end($rows)['id'];
    return ['events' => event_payloads($rows), 'more' => $more, 'before_id' => $more ? $last : null];
}

/**
 * op recent {limit ≤ 300, sections?}: dated events from the years readers
 * can have lived through (jdv_witness_years, as for "I was there"), most
 * relevant first. The app ranks them for the reader (Latest page).
 */
function events_recent(array $q, ?array $user): array {
    $sections = jdv_sections_for($user, $q['sections'] ?? []);
    $from = (int)gmdate('Y') - jdv_witness_years();
    $stmt = db()->prepare(EVENT_SELECT . "
        WHERE e.status IN (" . jdv_placeholders(count(EVENT_STATUSES_VISIBLE)) . ")
          AND e.section IN (" . jdv_placeholders(count($sections)) . ")
          AND e.recurring = 0 AND e.category <> 'observance' AND e.jdn IS NOT NULL AND e.date_year >= ?
        ORDER BY e.relevance_score DESC, e.id DESC LIMIT ?");
    jdv_bind($stmt, str_repeat('s', count(EVENT_STATUSES_VISIBLE) + count($sections)) . 'ii',
        array_merge(EVENT_STATUSES_VISIBLE, $sections, [$from, $q['limit']]));
    return ['events' => event_payloads(fetch_all($stmt)), 'from_year' => $from];
}

/**
 * A refresh cursor for "now" (minus the lag). A client that starts caching
 * from a `today` response stores this, so its first refresh only streams
 * changes made after that point instead of the whole table.
 */
function jdv_cursor_now(): string {
    $stmt = db()->prepare("SELECT DATE_FORMAT(NOW(3) - INTERVAL ? SECOND, '%Y-%m-%d %H:%i:%s.%f') AS c");
    $lag = jdv_refresh_lag();
    $stmt->bind_param('i', $lag);
    return fetch_one($stmt)['c'] . '|0';
}

function event_by_id(int $id, ?array $user): ?array {
    $sections = jdv_allowed_sections($user);
    $stmt = db()->prepare(EVENT_SELECT . " WHERE e.id = ?
        AND e.status IN (" . jdv_placeholders(count(EVENT_STATUSES_VISIBLE)) . ")
        AND e.section IN (" . jdv_placeholders(count($sections)) . ")");
    jdv_bind($stmt, 'i' . str_repeat('s', count(EVENT_STATUSES_VISIBLE) + count($sections)),
        array_merge([$id], EVENT_STATUSES_VISIBLE, $sections));
    $row = fetch_one($stmt);
    return $row === null ? null : event_payloads([$row])[0];
}

/**
 * Incremental sync. Keyset pagination on (updated_at, id); the cursor is
 * opaque to the client ("<updated_at>|<id>", or '' for a full pull).
 * Removed events come back as tombstones {id, status: 'removed'} so the
 * client can delete its copy. Rows of sections the caller may not read are
 * never returned.
 */
function events_refresh(string $cursor, int $limit, ?array $user): array {
    $since = '1000-01-01 00:00:00.000';
    $afterId = 0;
    if ($cursor !== '') {
        if (!preg_match('/^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}(?:\.\d{1,6})?)\|(\d+)$/', $cursor, $m)) {
            fail(400, 'cursor');
        }
        $since = $m[1];
        $afterId = (int)$m[2];
    }
    $sections = jdv_allowed_sections($user);
    $lag = jdv_refresh_lag();
    $stmt = db()->prepare(EVENT_SELECT . "
        WHERE (e.updated_at > ? OR (e.updated_at = ? AND e.id > ?))
          AND e.updated_at <= NOW(3) - INTERVAL ? SECOND
          AND e.section IN (" . jdv_placeholders(count($sections)) . ")
        ORDER BY e.updated_at, e.id LIMIT ?");
    jdv_bind($stmt, 'ssii' . str_repeat('s', count($sections)) . 'i',
        array_merge([$since, $since, $afterId, $lag], $sections, [$limit + 1]));
    $rows = fetch_all($stmt);
    $more = count($rows) > $limit;
    if ($more) array_pop($rows);

    $visible = [];
    $tombstones = [];
    foreach ($rows as $r) {
        if (in_array($r['status'], EVENT_STATUSES_VISIBLE, true)) $visible[] = $r;
        else $tombstones[] = ['id' => (int)$r['id'], 'status' => 'removed', 'updated_at' => $r['updated_at']];
    }
    $last = $rows === [] ? null : $rows[count($rows) - 1];
    return [
        'events' => event_payloads($visible),
        'removed' => $tombstones,
        'cursor' => $last === null ? $cursor : $last['updated_at'] . '|' . (int)$last['id'],
        'more' => $more,
    ];
}

// ---- promotion (admin) -------------------------------------------------------

function jdv_place_id(array $c): ?int {
    if ($c['place_name'] === null) return null;
    // Reader submissions and places typed by an editor carry a country but no
    // region: take it from the country (the same continent the seed uses).
    if (($c['place_region'] ?? null) === null) {
        $info = jdv_country_info($c['place_country'] ?? null)
            ?? (($c['place_precision'] ?? null) === 'country' ? jdv_country_info($c['place_name']) : null);
        if ($info !== null) $c['place_region'] = $info[1];
    }
    $lat = $c['place_lat'] === null ? '' : number_format((float)$c['place_lat'], 3, '.', '');
    $lng = $c['place_lng'] === null ? '' : number_format((float)$c['place_lng'], 3, '.', '');
    $key = $c['place_wikidata'] !== null
        ? sha1('wd:' . $c['place_wikidata'])
        : sha1(implode('|', [mb_strtolower($c['place_name'], 'UTF-8'), (string)$c['place_country'],
                             (string)$c['place_precision'], $lat, $lng]));
    $stmt = db()->prepare(
        "INSERT INTO jdv_places (place_key, name, area, country, region, lat, lng, `precision`, wikidata)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON DUPLICATE KEY UPDATE id = LAST_INSERT_ID(id),
           area = COALESCE(area, VALUES(area)), country = COALESCE(country, VALUES(country)),
           region = COALESCE(region, VALUES(region)),
           lat = COALESCE(lat, VALUES(lat)), lng = COALESCE(lng, VALUES(lng))");
    $prec = $c['place_precision'] ?? 'exact';
    $stmt->bind_param('sssssddss', $key, $c['place_name'], $c['place_area'], $c['place_country'],
        $c['place_region'], $c['place_lat'], $c['place_lng'], $prec, $c['place_wikidata']);
    $stmt->execute();
    $stmt->close();
    return (int)db()->insert_id;
}

function jdv_person_id(array $p): ?int {
    $name = is_string($p['name'] ?? null) ? trim($p['name']) : '';
    if ($name === '') return null;
    $wd = is_string($p['wikidata'] ?? null) && preg_match('/^Q[0-9]+$/', $p['wikidata']) ? $p['wikidata'] : null;
    $key = $wd !== null ? sha1('wd:' . $wd) : sha1('name:' . mb_strtolower($name, 'UTF-8'));
    $desc = is_string($p['description'] ?? null) ? mb_substr($p['description'], 0, 500, 'UTF-8') : null;
    $url = is_string($p['wiki_url'] ?? null) ? mb_substr($p['wiki_url'], 0, 500, 'UTF-8') : null;
    $name = mb_substr($name, 0, 255, 'UTF-8');
    $stmt = db()->prepare(
        "INSERT INTO jdv_people (person_key, name, description, wikidata, wiki_url)
         VALUES (?, ?, ?, ?, ?)
         ON DUPLICATE KEY UPDATE id = LAST_INSERT_ID(id),
           description = COALESCE(description, VALUES(description)),
           wiki_url = COALESCE(wiki_url, VALUES(wiki_url))");
    $stmt->bind_param('sssss', $key, $name, $desc, $wd, $url);
    $stmt->execute();
    $stmt->close();
    return (int)db()->insert_id;
}

function jdv_src_str(array $s, string $k, int $max): ?string {
    $v = $s[$k] ?? null;
    if ($v === null || is_array($v)) return null;
    $v = (string)$v;
    return $v === '' ? null : mb_substr($v, 0, $max, 'UTF-8');
}

/** Copy one candidate row into jdv_events (+ children). Returns the event id. */
function promote_one(array $c): int {
    // Published means verified: an event stays verified until readers say
    // "not true" (JDV_RULES['verdict']), or an editor overrides it.
    $status = 'verified';
    $stmt = db()->prepare(
        "INSERT INTO jdv_events
           (external_id, candidate_id, origin, category, section, selected, lang, title, summary, details,
            date_year, date_display_year, date_month, date_day, date_precision, date_calendar, recurring,
            jdn, hijri_year, hijri_month, hijri_day, place_id, needs_location,
            relevance_baseline, relevance_score, status)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON DUPLICATE KEY UPDATE id = LAST_INSERT_ID(id),
           candidate_id = VALUES(candidate_id), category = VALUES(category), section = VALUES(section),
           selected = VALUES(selected), lang = VALUES(lang), title = VALUES(title),
           summary = VALUES(summary), details = VALUES(details), date_year = VALUES(date_year),
           date_display_year = VALUES(date_display_year), date_month = VALUES(date_month),
           date_day = VALUES(date_day), date_precision = VALUES(date_precision),
           date_calendar = VALUES(date_calendar), recurring = VALUES(recurring), jdn = VALUES(jdn),
           hijri_year = VALUES(hijri_year), hijri_month = VALUES(hijri_month),
           hijri_day = VALUES(hijri_day), place_id = VALUES(place_id),
           needs_location = VALUES(needs_location), relevance_baseline = VALUES(relevance_baseline),
           updated_at = NOW(3)");
    $placeId = jdv_place_id($c);
    $vals = [
        $c['external_id'], (int)$c['id'], $c['origin'], $c['category'], $c['section'],
        (int)$c['selected'], $c['lang'], $c['title'], $c['summary'], $c['details'],
        jdv_int_or_null($c['date_year']), jdv_int_or_null($c['date_display_year']),
        (int)$c['date_month'], (int)$c['date_day'], $c['date_precision'], $c['date_calendar'],
        (int)$c['recurring'], jdv_int_or_null($c['jdn']), jdv_int_or_null($c['hijri_year']),
        jdv_int_or_null($c['hijri_month']), jdv_int_or_null($c['hijri_day']), $placeId,
        $placeId === null && $c['category'] !== 'observance' ? 1 : 0,
        (float)$c['relevance_baseline'], (float)$c['relevance_baseline'], $status,
    ];
    jdv_bind($stmt, 'sisssissss' . 'iiii' . 'ss' . 'iiiiiii' . 'dds', $vals);
    $stmt->execute();
    $stmt->close();
    $eventId = (int)db()->insert_id;

    // Children are rebuilt so a re-promotion reflects the candidate exactly.
    foreach (['jdv_event_people', 'jdv_sources'] as $t) {
        $del = db()->prepare("DELETE FROM `$t` WHERE event_id = ?");
        $del->bind_param('i', $eventId);
        $del->execute();
        $del->close();
    }

    $link = db()->prepare(
        "INSERT IGNORE INTO jdv_event_people (event_id, person_id, role, ord, confidence, method)
         VALUES (?, ?, ?, ?, ?, ?)");
    foreach (json_decode($c['people_json'], true) ?: [] as $ord => $p) {
        if (!is_array($p)) continue;
        $pid = jdv_person_id($p);
        if ($pid === null) continue;
        $role = is_string($p['role'] ?? null) ? mb_substr($p['role'], 0, 32, 'UTF-8') : '';
        $conf = isset($p['confidence']) && is_numeric($p['confidence']) ? (float)$p['confidence'] : null;
        $method = is_string($p['method'] ?? null) ? mb_substr($p['method'], 0, 32, 'UTF-8') : null;
        $link->bind_param('iisids', $eventId, $pid, $role, $ord, $conf, $method);
        $link->execute();
    }
    $link->close();

    $src = db()->prepare(
        "INSERT INTO jdv_sources (event_id, ord, kind, title, url, revision, license, attribution,
                                  author, publisher, pub_date, page, isbn, work, chapter)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)");
    foreach (json_decode($c['sources_json'], true) ?: [] as $ord => $s) {
        if (!is_array($s)) continue;
        $kind = jdv_src_str($s, 'kind', 32) ?? 'unknown';
        $vals = [$eventId, $ord, $kind,
            jdv_src_str($s, 'title', 500), jdv_src_str($s, 'url', 1000), jdv_src_str($s, 'revision', 32),
            jdv_src_str($s, 'license', 64), jdv_src_str($s, 'attribution', 500),
            jdv_src_str($s, 'author', 500), jdv_src_str($s, 'publisher', 255),
            jdv_src_str($s, 'date', 64), jdv_src_str($s, 'page', 128), jdv_src_str($s, 'isbn', 32),
            jdv_src_str($s, 'work', 500), jdv_src_str($s, 'chapter', 500)];
        jdv_bind($src, 'iis' . str_repeat('s', 12), $vals);
        $src->execute();
    }
    $src->close();
    jdv_rebuild_topics($eventId, $c);
    // Readers' corrections stay on top of what the candidate now says.
    jdv_corrections_after_promote($eventId);
    return $eventId;
}

/**
 * Promote candidates into jdv_events. Either explicit `ids`, or a filter.
 * Rows without a usable date (date_error) are never promoted. Promoted
 * candidates become status 'seeded' with merged_into = the event id, so a
 * re-scrape cannot overwrite them.
 */
function promote_candidates(array $q, array $admin): array {
    $where = ["(c.jdn IS NOT NULL OR c.recurring = 1)"];
    $types = '';
    $vals = [];
    if ($q['ids'] !== []) {
        $where[] = 'c.id IN (' . jdv_placeholders(count($q['ids'])) . ')';
        $types .= str_repeat('i', count($q['ids']));
        $vals = array_merge($vals, $q['ids']);
    } else {
        $where[] = 'c.confidence >= ?';
        $types .= 'd';
        $vals[] = $q['min_confidence'];
        if ($q['require_place']) $where[] = "(c.place_name IS NOT NULL OR c.category = 'observance')";
        if ($q['origin'] !== null) { $where[] = 'c.origin = ?'; $types .= 's'; $vals[] = $q['origin']; }
        if ($q['categories'] !== []) {
            $where[] = 'c.category IN (' . jdv_placeholders(count($q['categories'])) . ')';
            $types .= str_repeat('s', count($q['categories']));
            $vals = array_merge($vals, $q['categories']);
        }
        if ($q['month'] !== null) {
            $where[] = 'c.date_month = ? AND c.date_day = ?';
            $types .= 'ii';
            $vals[] = $q['month'];
            $vals[] = $q['day'];
        }
    }
    $where[] = 'c.status IN (' . jdv_placeholders(count($q['statuses'])) . ')';
    $types .= str_repeat('s', count($q['statuses']));
    $vals = array_merge($vals, $q['statuses']);

    $stmt = db()->prepare("SELECT c.* FROM jdv_seed_candidates c WHERE " . implode(' AND ', $where)
        . " ORDER BY c.id LIMIT ?");
    jdv_bind($stmt, $types . 'i', array_merge($vals, [$q['limit']]));
    $cands = fetch_all($stmt);

    $promoted = 0;
    db()->begin_transaction();
    try {
        $mark = db()->prepare(
            "UPDATE jdv_seed_candidates
                SET status = 'seeded', merged_into = ?, reviewed_by = ?, reviewed_at = NOW()
              WHERE id = ?");
        foreach ($cands as $c) {
            $eventId = promote_one($c);
            $cid = (int)$c['id'];
            $by = $admin['user_id'];
            $mark->bind_param('iii', $eventId, $by, $cid);
            $mark->execute();
            $promoted++;
        }
        $mark->close();
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    return ['promoted' => $promoted, 'more' => count($cands) === $q['limit']];
}
