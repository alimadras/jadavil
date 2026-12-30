<?php
// People and places readers can pick when they add one to an event (a
// `correction` with field person / place). Deploy to
// horizons/admin/_jadavil_lookup.php.
//
// Only people and places that appear on an event the caller can see are
// offered or matched, so the search never reveals gated (Fatimid) content.

declare(strict_types=1);

const LOOKUP_LIMIT_MAX = 20;

/** SQL (and binds) limiting `e` to events the caller can see. */
function jdv_visible_event_sql(?array $user): array {
    $sections = jdv_allowed_sections($user);
    $sql = "e.status IN (" . jdv_placeholders(count(EVENT_STATUSES_VISIBLE)) . ")
            AND e.section IN (" . jdv_placeholders(count($sections)) . ")";
    return [$sql, str_repeat('s', count(EVENT_STATUSES_VISIBLE) + count($sections)),
            array_merge(EVENT_STATUSES_VISIBLE, $sections)];
}

/** `people {q, limit}`: people whose name has every word of q, most-used first. */
function jdv_search_people(string $q, int $limit, ?array $user): array {
    [$vis, $vt, $vv] = jdv_visible_event_sql($user);
    $where = [];
    $types = '';
    $vals = [];
    foreach (array_slice(preg_split('/\s+/u', trim($q)) ?: [], 0, SEARCH_WORDS_MAX) as $w) {
        if ($w === '') continue;
        $where[] = '(p.name LIKE ? OR p.name_ar LIKE ?)';
        $types .= 'ss';
        array_push($vals, jdv_like($w), jdv_like($w));
    }
    if ($where === []) return ['people' => []];
    $stmt = db()->prepare(
        "SELECT p.id, p.name, p.name_ar, p.description, p.wiki_url, COUNT(DISTINCT e.id) AS events
           FROM jdv_people p
           JOIN jdv_event_people ep ON ep.person_id = p.id
           JOIN jdv_events e ON e.id = ep.event_id
          WHERE " . implode(' AND ', $where) . " AND $vis
          GROUP BY p.id, p.name, p.name_ar, p.description, p.wiki_url
          ORDER BY events DESC, p.name LIMIT ?");
    jdv_bind($stmt, $types . $vt . 'i', array_merge($vals, $vv, [$limit]));
    $out = [];
    foreach (fetch_all($stmt) as $r) {
        $out[] = ['id' => (int)$r['id'], 'name' => $r['name'], 'name_ar' => $r['name_ar'],
                  'description' => $r['description'], 'wiki_url' => $r['wiki_url'], 'events' => (int)$r['events']];
    }
    return ['people' => $out];
}

/** `places {q, limit}`: places whose name, area or country has every word of q. */
function jdv_search_places(string $q, int $limit, ?array $user): array {
    [$vis, $vt, $vv] = jdv_visible_event_sql($user);
    $where = [];
    $types = '';
    $vals = [];
    foreach (array_slice(preg_split('/\s+/u', trim($q)) ?: [], 0, SEARCH_WORDS_MAX) as $w) {
        if ($w === '') continue;
        $where[] = '(pl.name LIKE ? OR pl.name_ar LIKE ? OR pl.area LIKE ? OR pl.country LIKE ?)';
        $types .= 'ssss';
        $p = jdv_like($w);
        array_push($vals, $p, $p, $p, $p);
    }
    if ($where === []) return ['places' => []];
    $stmt = db()->prepare(
        "SELECT pl.id, pl.name, pl.name_ar, pl.area, pl.country, pl.region, COUNT(DISTINCT e.id) AS events
           FROM jdv_places pl JOIN jdv_events e ON e.place_id = pl.id
          WHERE " . implode(' AND ', $where) . " AND $vis
          GROUP BY pl.id, pl.name, pl.name_ar, pl.area, pl.country, pl.region
          ORDER BY events DESC, pl.name LIMIT ?");
    jdv_bind($stmt, $types . $vt . 'i', array_merge($vals, $vv, [$limit]));
    $out = [];
    foreach (fetch_all($stmt) as $r) {
        $out[] = ['id' => (int)$r['id'], 'name' => $r['name'], 'name_ar' => $r['name_ar'], 'area' => $r['area'],
                  'country' => $r['country'], 'region' => $r['region'], 'events' => (int)$r['events']];
    }
    return ['places' => $out];
}

/** A person the caller can see (on a visible event), by id or by exact name. */
function jdv_visible_person(?int $id, ?string $name, ?array $user): ?array {
    [$vis, $vt, $vv] = jdv_visible_event_sql($user);
    [$cond, $t, $v] = $id !== null ? ['p.id = ?', 'i', [$id]] : ['p.name = ?', 's', [(string)$name]];
    $stmt = db()->prepare(
        "SELECT p.id, p.name, p.description FROM jdv_people p
           JOIN jdv_event_people ep ON ep.person_id = p.id JOIN jdv_events e ON e.id = ep.event_id
          WHERE $cond AND $vis ORDER BY p.id LIMIT 1");
    jdv_bind($stmt, $t . $vt, array_merge($v, $vv));
    return fetch_one($stmt);
}

/** A place the caller can see, by id or by exact name (+ country). */
function jdv_visible_place(?int $id, ?string $name, ?string $country, ?array $user): ?array {
    [$vis, $vt, $vv] = jdv_visible_event_sql($user);
    if ($id !== null) {
        [$cond, $t, $v] = ['pl.id = ?', 'i', [$id]];
    } else {
        [$cond, $t, $v] = ['pl.name = ? AND COALESCE(pl.country, \'\') = ?', 'ss', [(string)$name, (string)$country]];
    }
    $stmt = db()->prepare(
        "SELECT pl.id, pl.name, pl.area, pl.country, pl.region FROM jdv_places pl
           JOIN jdv_events e ON e.place_id = pl.id
          WHERE $cond AND $vis ORDER BY pl.id LIMIT 1");
    jdv_bind($stmt, $t . $vt, array_merge($v, $vv));
    return fetch_one($stmt);
}
