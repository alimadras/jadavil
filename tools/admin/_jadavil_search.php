<?php
// Search (key only; a bearer widens the sections like every read op).
// Deploy to horizons/admin/_jadavil_search.php.
//
// search {q?, person?, place?, source?, calendar: western|hijri, year?,
//         month?, day?, categories?, sections?, cursor?, limit <= 100}
//   -> {total, events[], cursor, more}
//
// Every given criterion must match (AND). A source matches on its title,
// author, work, publisher, kind ("wikipedia", "citation:book") or link; words in q must each appear in the
// title, summary or details. Results run oldest to newest (observances,
// which have no year, first), keyset-paged on (jdn, id), so a reader can step
// to the previous / next result in time.

declare(strict_types=1);

const SEARCH_LIMIT_MAX = 100;
const SEARCH_TEXT_MAX = 100;
const SEARCH_WORDS_MAX = 6;
// Sort key for rows without a JDN (recurring observances): before any date.
const SEARCH_NO_JDN = -2147483647;

/** A LIKE pattern matching $s anywhere, with %, _ and \ taken literally. */
function jdv_like(string $s): string {
    return '%' . str_replace(['\\', '%', '_'], ['\\\\', '\\%', '\\_'], $s) . '%';
}

/** Trimmed text field or null; 400 field:<k> when not a short string. */
function jdv_search_text(array $b, string $k): ?string {
    $v = $b[$k] ?? null;
    if ($v === null) return null;
    if (!is_string($v)) fail(400, "field:$k");
    $v = trim(preg_replace('/[\x00-\x1F\x7F]+/u', ' ', $v) ?? '');
    if ($v === '') return null;
    if (mb_strlen($v) > SEARCH_TEXT_MAX) fail(400, "field:$k");
    return $v;
}

/** Parse and validate the op's body. */
function jdv_search_query(array $b): array {
    $calendar = $b['calendar'] ?? 'western';
    if ($calendar !== 'western' && $calendar !== 'hijri') fail(400, 'field:calendar');
    $year = $b['year'] ?? null;
    if ($year !== null && (!is_int($year) || $year === 0 || $year < -20000 || $year > 20000)) fail(400, 'field:year');
    $month = $b['month'] ?? null;
    if ($month !== null && (!is_int($month) || $month < 1 || $month > 12)) fail(400, 'field:month');
    $day = $b['day'] ?? null;
    if ($day !== null && (!is_int($day) || $day < 1 || $day > ($calendar === 'hijri' ? 30 : 31))) fail(400, 'field:day');
    $cursor = $b['cursor'] ?? '';
    if (!is_string($cursor) || ($cursor !== '' && !preg_match('/^-?\d{1,10}\|\d{1,20}$/', $cursor))) {
        fail(400, 'field:cursor');
    }
    $q = [
        'q' => jdv_search_text($b, 'q'),
        'person' => jdv_search_text($b, 'person'),
        'place' => jdv_search_text($b, 'place'),
        'source' => jdv_search_text($b, 'source'),
        'calendar' => $calendar,
        'year' => $year,
        'month' => $month,
        'day' => $day,
        'cursor' => $cursor,
    ];
    if ($q['q'] === null && $q['person'] === null && $q['place'] === null && $q['source'] === null
        && $year === null && $month === null && $day === null) {
        fail(400, 'empty_search');
    }
    return $q;
}

function events_search(array $q, ?array $user): array {
    $sections = jdv_sections_for($user, $q['sections'] ?? []);
    $where = ["e.status IN (" . jdv_placeholders(count(EVENT_STATUSES_VISIBLE)) . ")",
              "e.section IN (" . jdv_placeholders(count($sections)) . ")"];
    $types = str_repeat('s', count(EVENT_STATUSES_VISIBLE) + count($sections));
    $vals = array_merge(EVENT_STATUSES_VISIBLE, $sections);
    $add = function (string $sql, string $t, array $v) use (&$where, &$types, &$vals) {
        $where[] = $sql;
        $types .= $t;
        $vals = array_merge($vals, $v);
    };

    if ($q['q'] !== null) {
        $words = array_slice(preg_split('/\s+/u', $q['q']) ?: [], 0, SEARCH_WORDS_MAX);
        foreach ($words as $w) {
            $p = jdv_like($w);
            $add('(e.title LIKE ? OR e.summary LIKE ? OR e.details LIKE ?
                   OR EXISTS (SELECT 1 FROM jdv_event_translations tr WHERE tr.event_id = e.id
                               AND (tr.title LIKE ? OR tr.summary LIKE ?)))', 'sssss', [$p, $p, $p, $p, $p]);
        }
    }
    if ($q['person'] !== null) {
        $p = jdv_like($q['person']);
        $add('EXISTS (SELECT 1 FROM jdv_event_people ep JOIN jdv_people pp ON pp.id = ep.person_id
                       WHERE ep.event_id = e.id AND (pp.name LIKE ? OR pp.name_ar LIKE ?))', 'ss', [$p, $p]);
    }
    if ($q['place'] !== null) {
        $p = jdv_like($q['place']);
        $add('EXISTS (SELECT 1 FROM jdv_places pl WHERE pl.id = e.place_id
                       AND (pl.name LIKE ? OR pl.name_ar LIKE ? OR pl.area LIKE ? OR pl.country LIKE ? OR pl.region LIKE ?))',
            'sssss', [$p, $p, $p, $p, $p]);
    }
    if ($q['source'] !== null) {
        $p = jdv_like($q['source']);
        $add('EXISTS (SELECT 1 FROM jdv_sources so WHERE so.event_id = e.id
                       AND (so.title LIKE ? OR so.author LIKE ? OR so.work LIKE ? OR so.publisher LIKE ?
                            OR so.kind LIKE ? OR so.url LIKE ?))',
            'ssssss', [$p, $p, $p, $p, $p, $p]);
    }
    // Dates: the year as people write it (negative = BCE / BH).
    if ($q['calendar'] === 'hijri') {
        if ($q['year'] !== null) {
            // Stored Hijri years are astronomical: N BH is 1 - N.
            $add('e.hijri_year = ? AND e.recurring = 0', 'i', [$q['year'] > 0 ? $q['year'] : 1 + $q['year']]);
        }
        if ($q['month'] !== null) $add('e.hijri_month = ?', 'i', [$q['month']]);
        if ($q['day'] !== null) $add('e.hijri_day = ?', 'i', [$q['day']]);
    } else {
        if ($q['year'] !== null) $add('e.date_display_year = ? AND e.recurring = 0', 'i', [$q['year']]);
        if ($q['month'] !== null) $add('e.date_month = ?', 'i', [$q['month']]);
        if ($q['day'] !== null) $add('e.date_day = ?', 'i', [$q['day']]);
    }
    // A stored day (or month) that is only a placeholder must not match.
    if ($q['day'] !== null) {
        $where[] = "e.date_precision IN ('day', 'approximate')";
    } elseif ($q['month'] !== null) {
        $where[] = "e.date_precision IN ('day', 'month', 'approximate')";
    }
    if (($q['categories'] ?? []) !== []) {
        $add('e.category IN (' . jdv_placeholders(count($q['categories'])) . ')',
            str_repeat('s', count($q['categories'])), $q['categories']);
    }
    $whereSql = implode(' AND ', $where);

    $stmt = db()->prepare("SELECT COUNT(*) AS n FROM jdv_events e WHERE $whereSql");
    jdv_bind($stmt, $types, $vals);
    $total = (int)fetch_one($stmt)['n'];

    $sk = 'COALESCE(e.jdn, ' . SEARCH_NO_JDN . ')';
    $pageWhere = $whereSql;
    $pageTypes = $types;
    $pageVals = $vals;
    if ($q['cursor'] !== '') {
        [$cj, $ci] = array_map('intval', explode('|', $q['cursor']));
        $pageWhere .= " AND ($sk > ? OR ($sk = ? AND e.id > ?))";
        $pageTypes .= 'iii';
        $pageVals = array_merge($pageVals, [$cj, $cj, $ci]);
    }
    $limit = $q['limit'];
    $stmt = db()->prepare(EVENT_SELECT . " WHERE $pageWhere ORDER BY $sk, e.id LIMIT ?");
    jdv_bind($stmt, $pageTypes . 'i', array_merge($pageVals, [$limit + 1]));
    $rows = fetch_all($stmt);
    $more = count($rows) > $limit;
    if ($more) array_pop($rows);
    $cursor = null;
    if ($rows !== []) {
        $last = $rows[count($rows) - 1];
        $cursor = ($last['jdn'] === null ? SEARCH_NO_JDN : (int)$last['jdn']) . '|' . (int)$last['id'];
    }
    return ['total' => $total, 'events' => event_payloads($rows), 'cursor' => $more ? $cursor : null, 'more' => $more];
}
