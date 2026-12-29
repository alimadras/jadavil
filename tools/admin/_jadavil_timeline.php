<?php
// Timeline reads (Phase 5): the most relevant events in a JDN range, in a
// compact shape, and the place facets for the filter sheet. Deploy to
// horizons/admin/_jadavil_timeline.php.
//
// The app asks for "tiles" (aligned power-of-two day ranges) and keeps the
// top N of each by relevance; zooming in asks for smaller tiles, so less
// relevant events appear as the range narrows. Ordering must match the
// app's level-of-detail code: relevance desc, then selected, then id.

declare(strict_types=1);

const RANGE_LIMIT_MAX = 300;
const TIMELINE_CATEGORIES = ['event', 'birth', 'death'];  // observances have no year

/** Compact timeline rows: enough to draw a node and label it. */
function timeline_item(array $r): array {
    return [
        'id' => (int)$r['id'],
        'category' => $r['category'],
        'title' => $r['title'],
        'jdn' => (int)$r['jdn'],
        'year' => jdv_int_or_null($r['date_display_year']),
        'precision' => $r['date_precision'],
        'relevance' => round((float)$r['relevance_score'], 3),
        'selected' => (int)$r['selected'] === 1,
        'status' => $r['status'],
        'section' => $r['section'],
        'place' => $r['place_name'] === null ? null : [
            'name' => $r['place_name'], 'country' => $r['country'], 'region' => $r['region'],
        ],
    ];
}

/**
 * op range {start_jdn, end_jdn, limit, categories?, regions?, countries?}.
 * Region/country filters match the event's place; several values are ORed,
 * and a region plus a country match either.
 */
function timeline_range(array $q, ?array $user): array {
    $sections = jdv_sections_for($user, $q['sections'] ?? []);
    $where = ["e.jdn BETWEEN ? AND ?", "e.recurring = 0",
              "e.status IN (" . jdv_placeholders(count(EVENT_STATUSES_VISIBLE)) . ")",
              "e.section IN (" . jdv_placeholders(count($sections)) . ")"];
    $types = 'ii' . str_repeat('s', count(EVENT_STATUSES_VISIBLE) + count($sections));
    $vals = array_merge([$q['start'], $q['end']], EVENT_STATUSES_VISIBLE, $sections);
    $cats = $q['categories'] === [] ? TIMELINE_CATEGORIES : $q['categories'];
    $where[] = 'e.category IN (' . jdv_placeholders(count($cats)) . ')';
    $types .= str_repeat('s', count($cats));
    $vals = array_merge($vals, $cats);
    $placeOr = [];
    if ($q['regions'] !== []) {
        $placeOr[] = 'p.region IN (' . jdv_placeholders(count($q['regions'])) . ')';
        $types .= str_repeat('s', count($q['regions']));
        $vals = array_merge($vals, $q['regions']);
    }
    if ($q['countries'] !== []) {
        $placeOr[] = 'p.country IN (' . jdv_placeholders(count($q['countries'])) . ')';
        $types .= str_repeat('s', count($q['countries']));
        $vals = array_merge($vals, $q['countries']);
    }
    if ($placeOr !== []) $where[] = '(' . implode(' OR ', $placeOr) . ')';
    $w = implode(' AND ', $where);

    $stmt = db()->prepare(
        "SELECT e.id, e.category, e.title, e.jdn, e.date_display_year, e.date_precision, e.relevance_score,
                e.selected, e.status, e.section, p.name AS place_name, p.country, p.region
           FROM jdv_events e LEFT JOIN jdv_places p ON p.id = e.place_id
          WHERE $w
          ORDER BY (e.section = 'fatimid') DESC, e.relevance_score DESC, e.selected DESC, e.id LIMIT ?");
    jdv_bind($stmt, $types . 'i', array_merge($vals, [$q['limit'] + 1]));
    $rows = fetch_all($stmt);
    $more = count($rows) > $q['limit'];
    return ['items' => array_map('timeline_item', array_slice($rows, 0, $q['limit'])), 'more' => $more];
}

/** op placeFacets: regions (continents) with their countries and counts. */
function timeline_place_facets(?array $user): array {
    $sections = jdv_allowed_sections($user);
    $stmt = db()->prepare(
        "SELECT COALESCE(p.region, '') AS region, COALESCE(p.country, '') AS country, COUNT(*) AS n
           FROM jdv_events e JOIN jdv_places p ON p.id = e.place_id
          WHERE e.jdn IS NOT NULL AND e.recurring = 0
            AND e.status IN (" . jdv_placeholders(count(EVENT_STATUSES_VISIBLE)) . ")
            AND e.section IN (" . jdv_placeholders(count($sections)) . ")
          GROUP BY p.region, p.country");
    jdv_bind($stmt, str_repeat('s', count(EVENT_STATUSES_VISIBLE) + count($sections)),
             array_merge(EVENT_STATUSES_VISIBLE, $sections));
    $regions = [];
    foreach (fetch_all($stmt) as $r) {
        $name = $r['region'] === '' ? 'Elsewhere' : $r['region'];
        $regions[$name]['name'] = $name;
        $regions[$name]['count'] = ($regions[$name]['count'] ?? 0) + (int)$r['n'];
        if ($r['country'] !== '') {
            $regions[$name]['countries'][] = ['name' => $r['country'], 'count' => (int)$r['n']];
        }
    }
    $out = [];
    foreach ($regions as $reg) {
        $c = $reg['countries'] ?? [];
        usort($c, function ($a, $b) { return $b['count'] <=> $a['count'] ?: strcmp($a['name'], $b['name']); });
        $out[] = ['name' => $reg['name'], 'count' => $reg['count'], 'countries' => $c];
    }
    usort($out, function ($a, $b) { return $b['count'] <=> $a['count']; });
    return ['regions' => $out];
}
