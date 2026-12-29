<?php
// Readers' event submissions (Phase 6). Deploy to horizons/admin/.
//
// A submission becomes a seed candidate (origin 'reader') in the admin
// seed queue; jdv_submissions links it to its author. 10 points on submit
// (daily cap), 25 more when an admin publishes it. Rejected submissions
// carry the admin's note back to the author.

declare(strict_types=1);

const SUBMIT_CATEGORIES = ['event', 'birth', 'death'];
const SUBMIT_TEXT_MAX = ['title' => 255, 'summary' => 2000, 'place' => 255, 'country' => 128, 'person' => 120];
const SUBMIT_PEOPLE_MAX = 8;
const SUBMIT_SOURCES_MAX = 5;

class SubmitError extends Exception {}

function sub_text($v, string $field, int $max, bool $required): ?string {
    try {
        $t = jdv_clean_text($v, $field, $required, $max);
    } catch (EngageError $e) {
        throw new SubmitError($e->getMessage());
    }
    return $t;
}

/**
 * Build the candidate row for a submission. The date comes in the
 * calendar the reader used (western or hijri) and is stored as Western
 * day/month/year + jdn like every other row.
 */
function jdv_submission_candidate(array $user, array $b): array {
    $cid = $b['client_id'] ?? null;
    if (!is_string($cid) || !preg_match('/^[A-Za-z0-9-]{8,64}$/', $cid)) throw new SubmitError('field:client_id');
    $category = $b['category'] ?? 'event';
    if (!in_array($category, SUBMIT_CATEGORIES, true)) throw new SubmitError('field:category');
    $title = sub_text($b['title'] ?? null, 'title', SUBMIT_TEXT_MAX['title'], true);
    $summary = sub_text($b['summary'] ?? null, 'summary', SUBMIT_TEXT_MAX['summary'], true);

    $d = $b['date'] ?? null;
    if (!is_array($d)) throw new SubmitError('field:date');
    $cal = $d['calendar'] ?? 'western';
    $y = $d['year'] ?? null; $m = $d['month'] ?? null; $dd = $d['day'] ?? null;
    if (!is_int($y) || !is_int($m) || !is_int($dd) || $m < 1 || $m > 12 || $dd < 1 || $dd > 31) {
        throw new SubmitError('field:date');
    }
    $precision = $d['precision'] ?? 'day';
    if (!in_array($precision, ['day', 'approximate'], true)) throw new SubmitError('field:date.precision');
    if ($cal === 'hijri') {
        if ($y < -5000 || $y > 2000) throw new SubmitError('field:date.year');
        $jdn = jdv_hijri_to_jdn($y, $m, $dd);
        if (jdv_jdn_to_hijri($jdn) !== [$y, $m, $dd]) throw new SubmitError('date_invalid');
    } elseif ($cal === 'western') {
        if ($y < -5000 || $y > 3000 || !jdv_is_valid_western($y, $m, $dd)) throw new SubmitError('date_invalid');
        $jdn = jdv_western_to_jdn($y, $m, $dd);
    } else {
        throw new SubmitError('field:date.calendar');
    }
    $todayJdn = jdv_gregorian_to_jdn((int)gmdate('Y'), (int)gmdate('n'), (int)gmdate('j'));
    if ($jdn > $todayJdn + 1) throw new SubmitError('date_future');
    [$wy, $wm, $wd] = jdv_jdn_to_western($jdn);

    $p = $b['place'] ?? null;
    if (!is_array($p)) throw new SubmitError('field:place');
    $placeName = sub_text($p['name'] ?? null, 'place.name', SUBMIT_TEXT_MAX['place'], true);
    $country = sub_text($p['country'] ?? null, 'place.country', SUBMIT_TEXT_MAX['country'], false);
    $area = sub_text($p['area'] ?? null, 'place.area', SUBMIT_TEXT_MAX['place'], false);
    // The region (continent) comes from the country, as for the seed rows, so
    // the timeline's region filter and lanes find readers' events too. A
    // place that is itself a country counts as its country.
    $info = jdv_country_info($country) ?? ($country === null ? jdv_country_info($placeName) : null);
    $isCountry = $country === null ? $info !== null : ($country === $placeName);
    if ($info !== null) $country = $info[0];
    $region = $info[1] ?? null;

    $people = [];
    $rawPeople = $b['people'] ?? [];
    if (!is_array($rawPeople) || count($rawPeople) > SUBMIT_PEOPLE_MAX) throw new SubmitError('field:people');
    foreach ($rawPeople as $name) {
        $n = sub_text($name, 'people', SUBMIT_TEXT_MAX['person'], true);
        $people[] = ['name' => $n, 'confidence' => 0.6, 'method' => 'reader'];
    }
    $rawSources = $b['sources'] ?? null;
    if (!is_array($rawSources) || $rawSources === [] || count($rawSources) > SUBMIT_SOURCES_MAX) {
        throw new SubmitError('field:sources');
    }
    $sources = [];
    foreach ($rawSources as $s) {
        try {
            $c = jdv_clean_source($s, true);
        } catch (EngageError $e) {
            throw new SubmitError($e->getMessage());
        }
        $sources[] = ['kind' => 'reader'] + $c;
    }

    $norm = mb_strtolower(preg_replace('/\W+/u', ' ', $title), 'UTF-8');
    return [
        'external_id' => 'reader:' . (int)$user['id'] . ':' . $cid,
        'category' => $category,
        'lang' => 'en',
        'title' => $title,
        'summary' => $summary,
        'date' => [
            'year' => $wy, 'display_year' => $wy <= 0 ? $wy - 1 : $wy, 'month' => $wm, 'day' => $wd,
            'precision' => $precision, 'calendar_origin' => $cal, 'recurring' => false,
        ],
        'place' => array_filter([
            'name' => $placeName, 'country' => $country, 'area' => $area, 'region' => $region,
            'precision' => $isCountry ? 'country' : 'city',
            'confidence' => 0.6, 'method' => 'reader',
        ], function ($v) { return $v !== null; }),
        'people' => $people,
        'sources' => $sources,
        'relevance_baseline' => 0.3,
        'confidence' => 0.5,
        'dedupe_key' => substr(sha1($jdn . '|' . trim($norm)), 0, 40),
    ];
}

/** op submitEvent. Idempotent on (user, client_id): a retry returns the same row. */
function jdv_submit_event(array $user, array $b): array {
    $uid = (int)$user['id'];
    $row = jdv_submission_candidate($user, $b);
    $cid = $b['client_id'];
    $have = db()->prepare("SELECT id FROM jdv_submissions WHERE user_id = ? AND client_id = ?");
    $have->bind_param('is', $uid, $cid);
    $prev = fetch_one($have);
    if ($prev !== null) return ['submission_id' => (int)$prev['id'], 'points' => 0, 'already' => true];

    try {
        $n = normalize_candidate($row, ORIGIN_USER, 'user:' . $uid);
    } catch (CandidateError $e) {
        throw new SubmitError('invalid: ' . $e->getMessage());
    }
    db()->begin_transaction();
    try {
        $stmt = db()->prepare(candidate_upsert_sql());
        jdv_bind($stmt, implode('', CANDIDATE_COLUMNS),
                 array_map(function ($c) use ($n) { return $n[$c]; }, array_keys(CANDIDATE_COLUMNS)));
        $stmt->execute();
        $stmt->close();
        $get = db()->prepare("SELECT id FROM jdv_seed_candidates WHERE external_id = ?");
        $ext = $n['external_id'];
        $get->bind_param('s', $ext);
        $candId = (int)fetch_one($get)['id'];
        $ins = db()->prepare("INSERT INTO jdv_submissions (user_id, client_id, candidate_id, paid_submit) VALUES (?, ?, ?, 1)");
        $ins->bind_param('isi', $uid, $cid, $candId);
        $ins->execute();
        $subId = (int)db()->insert_id;
        $ins->close();
        $pts = jdv_ledger_add($uid, 'submit', null, 'base', jdv_capped($uid, 'submit', POINT_RULES['submit']['base']));
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    return ['submission_id' => $subId, 'points' => $pts, 'already' => false];
}

/**
 * After an admin publishes candidates: pay each reader submission's
 * approval bonus once. Returns how many were paid.
 */
function jdv_pay_approved_submissions(array $candidateIds): int {
    if ($candidateIds === []) return 0;
    $ph = jdv_placeholders(count($candidateIds));
    $stmt = db()->prepare(
        "SELECT s.id, s.user_id, c.merged_into FROM jdv_submissions s
           JOIN jdv_seed_candidates c ON c.id = s.candidate_id
          WHERE s.candidate_id IN ($ph) AND s.paid_approved = 0 AND c.status = 'seeded'");
    jdv_bind($stmt, str_repeat('i', count($candidateIds)), $candidateIds);
    $n = 0;
    foreach (fetch_all($stmt) as $r) {
        $flip = db()->prepare("UPDATE jdv_submissions SET paid_approved = 1 WHERE id = ? AND paid_approved = 0");
        $sid = (int)$r['id'];
        $flip->bind_param('i', $sid);
        $flip->execute();
        $won = $flip->affected_rows === 1;
        $flip->close();
        if (!$won) continue;
        jdv_ledger_add((int)$r['user_id'], 'submit', jdv_int_or_null($r['merged_into']), 'approved',
                       POINT_RULES['submit']['bonus']);
        $n++;
    }
    return $n;
}

/** The admin's reason for rejecting, shown to the author. */
function jdv_note_submissions(array $candidateIds, string $note): void {
    $note = mb_substr(trim($note), 0, 500);
    if ($candidateIds === [] || $note === '') return;
    $ph = jdv_placeholders(count($candidateIds));
    $stmt = db()->prepare("UPDATE jdv_submissions SET note = ? WHERE candidate_id IN ($ph)");
    jdv_bind($stmt, 's' . str_repeat('i', count($candidateIds)), array_merge([$note], $candidateIds));
    $stmt->execute();
    $stmt->close();
}

/** op mySubmissions: the caller's submissions, newest first. */
function jdv_my_submissions(array $user): array {
    $uid = (int)$user['id'];
    $stmt = db()->prepare(
        "SELECT s.id, s.client_id, s.note, DATE_FORMAT(s.created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at,
                c.title, c.category, c.status, c.merged_into, c.date_display_year, c.date_month, c.date_day,
                c.place_name, e.status AS event_status
           FROM jdv_submissions s
           JOIN jdv_seed_candidates c ON c.id = s.candidate_id
           LEFT JOIN jdv_events e ON e.id = c.merged_into
          WHERE s.user_id = ? ORDER BY s.id DESC LIMIT 200");
    $stmt->bind_param('i', $uid);
    $out = [];
    foreach (fetch_all($stmt) as $r) {
        $state = $r['status'] === 'rejected' ? 'rejected'
            : ($r['status'] === 'seeded' && $r['event_status'] !== null && $r['event_status'] !== 'removed'
                ? 'published' : ($r['status'] === 'seeded' ? 'removed' : 'waiting'));
        $out[] = [
            'id' => (int)$r['id'],
            'client_id' => $r['client_id'],
            'title' => $r['title'],
            'category' => $r['category'],
            'year' => jdv_int_or_null($r['date_display_year']),
            'month' => (int)$r['date_month'],
            'day' => (int)$r['date_day'],
            'place' => $r['place_name'],
            'state' => $state,
            'event_id' => $state === 'published' ? (int)$r['merged_into'] : null,
            'note' => $state === 'rejected' ? $r['note'] : null,
            'created_at' => $r['created_at'],
        ];
    }
    return ['items' => $out];
}
