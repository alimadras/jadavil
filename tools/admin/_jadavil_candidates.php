<?php
// Seed-candidate validation + upsert for jadavil_api.php (op submitCandidates).
// Deploy to horizons/admin/_jadavil_candidates.php.
//
// Contract: rows are the candidates.jsonl objects written by
// tools/wiki_seed (see its README). Each row is validated on its own; a bad
// row is reported in `rejected` and never blocks the rest of the batch.
//
// Re-submits are safe:
//   * upsert key is external_id;
//   * a row whose normalised payload is unchanged is a no-op;
//   * a row an admin has already reviewed (status != 'new') is NEVER
//     overwritten, so a re-scrape cannot undo verification work.
//
// The server recomputes jdn and the Hijri date from (year, month, day); a
// row whose numbers disagree is rejected (that would be a tool bug).

declare(strict_types=1);

require_once __DIR__ . '/_jadavil_calendar.php';

const CANDIDATE_ORIGINS = ['wikipedia_onthisday', 'document_parser', 'horizons'];
// Readers' submissions (op submitEvent) land in the same queue, but never through submitCandidates.
const ORIGIN_USER = 'reader';
const CANDIDATE_BATCH_MAX = 500;
const CANDIDATE_CATEGORIES = ['event', 'birth', 'death', 'observance'];
const CANDIDATE_SECTIONS = ['general', 'fatimid'];
const DATE_PRECISIONS = ['day', 'month', 'year', 'approximate'];
const PLACE_PRECISIONS = ['exact', 'city', 'region', 'country'];
const JSON_FIELD_MAX = 65536;

/** Columns written by submit, in bind order, with their mysqli types. */
const CANDIDATE_COLUMNS = [
    'external_id' => 's', 'origin' => 's', 'category' => 's', 'section' => 's',
    'selected' => 'i', 'lang' => 's', 'title' => 's', 'summary' => 's', 'details' => 's',
    'date_year' => 'i', 'date_display_year' => 'i', 'date_month' => 'i', 'date_day' => 'i',
    'date_precision' => 's', 'date_calendar' => 's', 'recurring' => 'i', 'jdn' => 'i',
    'hijri_year' => 'i', 'hijri_month' => 'i', 'hijri_day' => 'i', 'date_error' => 's',
    'place_name' => 's', 'place_area' => 's', 'place_country' => 's', 'place_region' => 's',
    'place_lat' => 'd', 'place_lng' => 'd', 'place_precision' => 's', 'place_wikidata' => 's',
    'place_confidence' => 'd', 'place_method' => 's', 'needs_location' => 'i',
    'people_json' => 's', 'sources_json' => 's', 'pages_json' => 's',
    'relevance_baseline' => 'd', 'confidence' => 'd', 'dedupe_key' => 's',
    'wikitext_matched' => 'i', 'payload_hash' => 's', 'submitted_by' => 's',
];

final class CandidateError extends Exception {}

function cand_str($v, string $field, int $max, bool $required = true): ?string {
    if ($v === null || $v === '') {
        if ($required) throw new CandidateError("$field: required");
        return null;
    }
    if (!is_string($v)) throw new CandidateError("$field: not a string");
    if (!mb_check_encoding($v, 'UTF-8')) throw new CandidateError("$field: not UTF-8");
    if (mb_strlen($v, 'UTF-8') > $max) throw new CandidateError("$field: longer than $max");
    return $v;
}

function cand_int($v, string $field, int $min, int $max, bool $required = true): ?int {
    if ($v === null) {
        if ($required) throw new CandidateError("$field: required");
        return null;
    }
    if (!is_int($v)) throw new CandidateError("$field: not an integer");
    if ($v < $min || $v > $max) throw new CandidateError("$field: out of range");
    return $v;
}

function cand_num($v, string $field, float $min, float $max, bool $required = true): ?float {
    if ($v === null) {
        if ($required) throw new CandidateError("$field: required");
        return null;
    }
    if (!is_int($v) && !is_float($v)) throw new CandidateError("$field: not a number");
    $f = (float)$v;
    if (is_nan($f) || $f < $min || $f > $max) throw new CandidateError("$field: out of range");
    return $f;
}

function cand_enum($v, string $field, array $allowed, ?string $default = null): string {
    if ($v === null && $default !== null) return $default;
    if (!is_string($v) || !in_array($v, $allowed, true)) throw new CandidateError("$field: invalid");
    return $v;
}

function cand_bool($v, string $field): int {
    if ($v === null) return 0;
    if (!is_bool($v)) throw new CandidateError("$field: not a boolean");
    return $v ? 1 : 0;
}

/** A list of objects, re-encoded compactly; null -> '[]'. */
function cand_json_list($v, string $field, bool $nullable = false): ?string {
    if ($v === null) return $nullable ? null : '[]';
    if (!is_array($v) || !jdv_is_list($v)) throw new CandidateError("$field: not a list");
    foreach ($v as $item) {
        if (!is_array($item) || ($item !== [] && jdv_is_list($item))) {
            throw new CandidateError("$field: items must be objects");
        }
    }
    $json = json_encode($v, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    if ($json === false) throw new CandidateError("$field: not encodable");
    if (strlen($json) > JSON_FIELD_MAX) throw new CandidateError("$field: too large");
    return $json;
}

/**
 * Validate one candidates.jsonl row and flatten it to CANDIDATE_COLUMNS.
 * @throws CandidateError
 */
function normalize_candidate($r, string $origin, string $submittedBy): array {
    if (!is_array($r) || jdv_is_list($r)) throw new CandidateError('row: not an object');

    $externalId = cand_str($r['external_id'] ?? null, 'external_id', 96);
    if (!preg_match('/^[A-Za-z0-9:_.\-]+$/', $externalId)) throw new CandidateError('external_id: bad characters');
    if (isset($r['origin']) && $r['origin'] !== $origin) throw new CandidateError('origin: differs from batch');

    $category = cand_enum($r['category'] ?? null, 'category', CANDIDATE_CATEGORIES);
    $lang = cand_str($r['lang'] ?? 'en', 'lang', 12);
    if (!preg_match('/^[a-z]{2,3}(-[A-Za-z0-9]{2,8})?$/', $lang)) throw new CandidateError('lang: invalid');

    // ---- date ----
    $date = $r['date'] ?? null;
    if (!is_array($date)) throw new CandidateError('date: required');
    $month = cand_int($date['month'] ?? null, 'date.month', 1, 12);
    $day = cand_int($date['day'] ?? null, 'date.day', 1, 31);
    $precision = cand_enum($date['precision'] ?? null, 'date.precision', DATE_PRECISIONS, 'day');
    $calendar = cand_enum($date['calendar_origin'] ?? null, 'date.calendar_origin', ['western', 'hijri'], 'western');
    $recurring = cand_bool($date['recurring'] ?? null, 'date.recurring');
    $dateError = cand_str($r['date_error'] ?? null, 'date_error', 255, false);
    $year = $displayYear = $jdn = $hy = $hm = $hd = null;

    if (!$recurring && $dateError === null) {
        $year = cand_int($date['year'] ?? null, 'date.year', -9999, 9999);
        $displayYear = cand_int($date['display_year'] ?? null, 'date.display_year', -10000, 9999);
        $expectedDisplay = $year <= 0 ? $year - 1 : $year;
        if ($displayYear !== $expectedDisplay) throw new CandidateError('date.display_year: does not match year');
        if (!jdv_is_valid_western($year, $month, $day)) throw new CandidateError('date: not a real date');
        $jdn = jdv_western_to_jdn($year, $month, $day);
        if (isset($date['jdn']) && $date['jdn'] !== $jdn) throw new CandidateError("date.jdn: expected $jdn");
        [$hy, $hm, $hd] = jdv_jdn_to_hijri($jdn);
        $h = $date['hijri'] ?? null;
        if (is_array($h) && [($h['y'] ?? null), ($h['m'] ?? null), ($h['d'] ?? null)] !== [$hy, $hm, $hd]) {
            throw new CandidateError("date.hijri: expected $hy-$hm-$hd");
        }
    } elseif (!$recurring) {
        // Kept for review (e.g. "29 Feb 1900"), but never given a jdn.
        $year = cand_int($date['year'] ?? null, 'date.year', -9999, 9999, false);
        $displayYear = cand_int($date['display_year'] ?? null, 'date.display_year', -10000, 9999, false);
    }

    // ---- place ----
    $place = $r['place'] ?? null;
    if ($place !== null && (!is_array($place) || jdv_is_list($place))) throw new CandidateError('place: not an object');
    $p = static function (string $k) use ($place) { return is_array($place) ? ($place[$k] ?? null) : null; };
    $placeName = $place === null ? null : cand_str($p('name'), 'place.name', 255);
    $placeLat = $place === null ? null : cand_num($p('lat'), 'place.lat', -90, 90, false);
    $placeLng = $place === null ? null : cand_num($p('lng'), 'place.lng', -180, 180, false);
    if (($placeLat === null) !== ($placeLng === null)) throw new CandidateError('place: lat and lng go together');
    $placePrecision = $place === null ? null : cand_enum($p('precision'), 'place.precision', PLACE_PRECISIONS, 'exact');
    $placeWikidata = $place === null ? null : cand_str($p('wikidata'), 'place.wikidata', 16, false);
    if ($placeWikidata !== null && !preg_match('/^Q[0-9]+$/', $placeWikidata)) throw new CandidateError('place.wikidata: invalid');

    $row = [
        'external_id' => $externalId,
        'origin' => $origin,
        'category' => $category,
        'section' => cand_enum($r['section'] ?? null, 'section', CANDIDATE_SECTIONS, 'general'),
        'selected' => cand_bool($r['selected'] ?? null, 'selected'),
        'lang' => $lang,
        'title' => cand_str($r['title'] ?? null, 'title', 255),
        'summary' => cand_str($r['summary'] ?? null, 'summary', 20000),
        'details' => cand_str($r['details'] ?? null, 'details', 20000, false),
        'date_year' => $year,
        'date_display_year' => $displayYear,
        'date_month' => $month,
        'date_day' => $day,
        'date_precision' => $precision,
        'date_calendar' => $calendar,
        'recurring' => $recurring,
        'jdn' => $jdn,
        'hijri_year' => $hy,
        'hijri_month' => $hm,
        'hijri_day' => $hd,
        'date_error' => $dateError,
        'place_name' => $placeName,
        'place_area' => $place === null ? null : cand_str($p('area'), 'place.area', 255, false),
        'place_country' => $place === null ? null : cand_str($p('country'), 'place.country', 128, false),
        'place_region' => $place === null ? null : cand_str($p('region'), 'place.region', 64, false),
        'place_lat' => $placeLat,
        'place_lng' => $placeLng,
        'place_precision' => $placePrecision,
        'place_wikidata' => $placeWikidata,
        'place_confidence' => $place === null ? null : cand_num($p('confidence'), 'place.confidence', 0, 1, false),
        'place_method' => $place === null ? null : cand_str($p('method'), 'place.method', 32, false),
        // Recomputed, not trusted: an event without a place needs one.
        'needs_location' => ($place === null && $category !== 'observance') ? 1 : 0,
        'people_json' => cand_json_list($r['people'] ?? null, 'people'),
        'sources_json' => cand_json_list($r['sources'] ?? null, 'sources'),
        'pages_json' => cand_json_list($r['pages'] ?? null, 'pages', true),
        'relevance_baseline' => cand_num($r['relevance_baseline'] ?? 0, 'relevance_baseline', 0, 1),
        'confidence' => cand_num($r['confidence'] ?? 0, 'confidence', 0, 1),
        'dedupe_key' => cand_str($r['dedupe_key'] ?? null, 'dedupe_key', 96),
        'wikitext_matched' => cand_bool($r['wikitext_matched'] ?? null, 'wikitext_matched'),
        'payload_hash' => '',
        'submitted_by' => $submittedBy,
    ];
    if (json_decode($row['sources_json'], true) === []) throw new CandidateError('sources: at least one source is required');

    $hashable = $row;
    unset($hashable['payload_hash'], $hashable['submitted_by']);
    $row['payload_hash'] = sha1(json_encode($hashable, JSON_UNESCAPED_UNICODE | JSON_PRESERVE_ZERO_FRACTION));
    return $row;
}

/** Existing (status, payload_hash) for a set of external ids. */
function existing_candidates(array $externalIds): array {
    if ($externalIds === []) return [];
    $out = [];
    foreach (array_chunk($externalIds, 200) as $chunk) {
        $ph = implode(',', array_fill(0, count($chunk), '?'));
        $stmt = db()->prepare("SELECT external_id, status, payload_hash FROM jdv_seed_candidates WHERE external_id IN ($ph)");
        jdv_bind($stmt, str_repeat('s', count($chunk)), $chunk);
        foreach (fetch_all($stmt) as $row) $out[$row['external_id']] = $row;
    }
    return $out;
}

function candidate_upsert_sql(): string {
    $cols = array_keys(CANDIDATE_COLUMNS);
    $list = implode(', ', $cols);
    $ph = implode(', ', array_fill(0, count($cols), '?'));
    $sets = [];
    foreach ($cols as $c) {
        if ($c === 'external_id') continue;
        // Reviewed rows keep every column; only status = 'new' rows move.
        $sets[] = "`$c` = IF(status = 'new', VALUES(`$c`), `$c`)";
    }
    return "INSERT INTO jdv_seed_candidates ($list) VALUES ($ph) ON DUPLICATE KEY UPDATE " . implode(', ', $sets);
}

/**
 * Validate + upsert a batch. Returns counters and per-row rejections.
 */
function submit_candidates(array $rows, string $origin, string $submittedBy): array {
    $valid = [];
    $rejected = [];
    $seen = [];
    foreach ($rows as $i => $r) {
        try {
            $n = normalize_candidate($r, $origin, $submittedBy);
            if (isset($seen[$n['external_id']])) throw new CandidateError('external_id: repeated in batch');
            $seen[$n['external_id']] = true;
            $valid[] = $n;
        } catch (CandidateError $e) {
            $rejected[] = [
                'index' => $i,
                'external_id' => is_array($r) && is_string($r['external_id'] ?? null) ? $r['external_id'] : null,
                'error' => $e->getMessage(),
            ];
        }
    }

    $existing = existing_candidates(array_column($valid, 'external_id'));
    $counts = ['inserted' => 0, 'updated' => 0, 'unchanged' => 0, 'skipped_reviewed' => 0];
    $types = implode('', CANDIDATE_COLUMNS);

    db()->begin_transaction();
    try {
        $stmt = db()->prepare(candidate_upsert_sql());
        foreach ($valid as $row) {
            $prev = $existing[$row['external_id']] ?? null;
            if ($prev !== null && $prev['status'] !== 'new') { $counts['skipped_reviewed']++; continue; }
            if ($prev !== null && $prev['payload_hash'] === $row['payload_hash']) { $counts['unchanged']++; continue; }
            jdv_bind($stmt, $types, array_map(static function ($c) use ($row) { return $row[$c]; }, array_keys(CANDIDATE_COLUMNS)));
            $stmt->execute();
            $counts[$prev === null ? 'inserted' : 'updated']++;
        }
        $stmt->close();
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }

    return ['accepted' => count($valid), 'rejected_count' => count($rejected), 'rejected' => array_slice($rejected, 0, 50)] + $counts;
}

function candidate_stats(): array {
    $stmt = db()->prepare(
        "SELECT origin, category, status, COUNT(*) AS n,
                SUM(needs_location) AS needs_location,
                ROUND(AVG(confidence), 3) AS avg_confidence
           FROM jdv_seed_candidates
          GROUP BY origin, category, status
          ORDER BY origin, category, status");
    $rows = fetch_all($stmt);
    foreach ($rows as &$r) {
        $r['n'] = (int)$r['n'];
        $r['needs_location'] = (int)$r['needs_location'];
        $r['avg_confidence'] = (float)$r['avg_confidence'];
    }
    return $rows;
}
