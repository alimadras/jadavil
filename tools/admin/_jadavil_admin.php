<?php
// Admin page logic (Phase 4). The pages (jadavil*.php) only render and
// dispatch; every change goes through a function here and is written to
// jdv_admin_log. Deploy to horizons/admin/.
//
// horizons/admin/ is shared with Lisanish (its .htaccess asks for Basic
// auth), so every Jadavil admin file is prefixed "jadavil". As a second
// guard the pages refuse to run unless the web server authenticated the
// request. Some hosts run PHP so that it cannot see the Basic-auth user
// even though Apache checked the password: there, once you have seen the
// password prompt work, set $JADAVIL_ADMIN_TRUST_HTACCESS = true.

declare(strict_types=1);

require_once __DIR__ . '/db_config.php';
require_once __DIR__ . '/_jadavil_db.php';
require_once __DIR__ . '/_jadavil_calendar.php';
require_once __DIR__ . '/_jadavil_access.php';
require_once __DIR__ . '/_jadavil_events.php';
require_once __DIR__ . '/_jadavil_auth.php';
require_once __DIR__ . '/_jadavil_engage.php';
require_once __DIR__ . '/_jadavil_rules.php';
require_once __DIR__ . '/_jadavil_corrections.php';
require_once __DIR__ . '/_jadavil_chronology.php';
require_once __DIR__ . '/_jadavil_lookup.php';
require_once __DIR__ . '/_jadavil_candidates.php';
require_once __DIR__ . '/_jadavil_submit.php';
require_once __DIR__ . '/_jadavil_support.php';
require_once __DIR__ . '/_jadavil_play.php';

const ADMIN_PAGE = 50;
const OVERRIDE_STATUSES = ['verified', 'disputed', 'pending', 'removed'];

/** Who is acting (the Basic-auth user), or a 403. */
function jdv_admin_actor(): string {
    global $JADAVIL_ADMIN_TRUST_HTACCESS;
    // Before any output: the flash and CSRF token live in the session.
    if (session_status() === PHP_SESSION_NONE) session_start();
    header('X-Frame-Options: DENY');
    header('Cache-Control: no-store');
    foreach (['PHP_AUTH_USER', 'REMOTE_USER', 'REDIRECT_REMOTE_USER'] as $k) {
        $v = $_SERVER[$k] ?? '';
        if (is_string($v) && $v !== '') return mb_substr($v, 0, 32);
    }
    if (!empty($JADAVIL_ADMIN_TRUST_HTACCESS)) return 'admin';
    http_response_code(403);
    exit('Forbidden: no admin password was checked for this request. The page must sit behind '
       . 'horizons/admin/.htaccess. If the password prompt does appear and you still see this, '
       . 'set $JADAVIL_ADMIN_TRUST_HTACCESS = true; in db_config.php.');
}

function jdv_admin_log(string $actor, string $action, string $target, array $detail = []): void {
    $d = jdv_json($detail);
    $stmt = db()->prepare("INSERT INTO jdv_admin_log (actor, action, target, detail) VALUES (?, ?, ?, ?)");
    $stmt->bind_param('ssss', $actor, $action, $target, $d);
    $stmt->execute();
    $stmt->close();
}

// ---- CSRF (own session key: the session is shared with Lisanish admin) ----

function jdv_csrf_token(): string {
    if (session_status() === PHP_SESSION_NONE) session_start();
    if (empty($_SESSION['jdv_csrf'])) $_SESSION['jdv_csrf'] = bin2hex(random_bytes(32));
    return $_SESSION['jdv_csrf'];
}

function jdv_csrf_field(): string {
    return '<input type="hidden" name="csrf" value="' . htmlspecialchars(jdv_csrf_token()) . '">';
}

function jdv_csrf_check(): void {
    $sent = $_POST['csrf'] ?? '';
    if (!is_string($sent) || !hash_equals(jdv_csrf_token(), $sent)) {
        http_response_code(400);
        exit('Bad or expired form token. Go back, reload the page and try again.');
    }
}

function jdv_post_ids(): array {
    $ids = $_POST['ids'] ?? [];
    if (!is_array($ids)) $ids = [$ids];
    return array_values(array_unique(array_filter(array_map('intval', $ids), function ($i) { return $i > 0; })));
}

// ---- dashboard ----

function jdv_admin_counts(): array {
    $one = function (string $sql): int { return (int)db()->query($sql)->fetch_row()[0]; };
    return [
        'candidates' => $one("SELECT COUNT(*) FROM jdv_seed_candidates WHERE status IN ('new', 'verified')"),
        'candidates_reader' => $one("SELECT COUNT(*) FROM jdv_seed_candidates WHERE status IN ('new', 'verified') AND origin = 'reader'"),
        'candidates_no_place' => $one("SELECT COUNT(*) FROM jdv_seed_candidates WHERE status IN ('new', 'verified') AND needs_location = 1"),
        'reports' => $one("SELECT COUNT(DISTINCT engagement_id) FROM jdv_flags WHERE cleared = 0"),
        'disputed' => $one("SELECT COUNT(*) FROM jdv_events WHERE status = 'disputed'"),
        'overrides' => $one("SELECT COUNT(*) FROM jdv_event_rules WHERE override_status IS NOT NULL"),
        'events' => $one("SELECT COUNT(*) FROM jdv_events WHERE status <> 'removed'"),
        'readers' => $one("SELECT COUNT(*) FROM jdv_profiles"),
        'engagements_today' => $one("SELECT COUNT(*) FROM jdv_engagements WHERE created_at >= CURDATE()"),
        'access_pending' => $one("SELECT COUNT(*) FROM jdv_access_requests WHERE status = 'pending'"),
        // Events with correction proposals nothing has been applied for yet.
        'corrections_open' => $one("SELECT COUNT(DISTINCT g.event_id) FROM jdv_engagements g
                                     LEFT JOIN jdv_event_corrections c ON c.event_id = g.event_id
                                     WHERE g.kind = 'correction' AND g.status = 'visible' AND c.applied IS NULL"),
    ];
}

function jdv_admin_recent_log(int $limit = 20): array {
    $stmt = db()->prepare("SELECT actor, action, target, detail, DATE_FORMAT(at, '%Y-%m-%d %H:%i') AS at
                             FROM jdv_admin_log ORDER BY id DESC LIMIT ?");
    $stmt->bind_param('i', $limit);
    return fetch_all($stmt);
}

// ---- candidates (the seed review queue) ----

/**
 * Filters: category, month + day, place ('missing' | 'has' | ''),
 * max_confidence, q (title contains). Newest-scraped days first is not
 * meaningful, so: lowest confidence last, by date of year.
 */
function jdv_admin_candidates(array $f, int $offset): array {
    $where = ["c.status IN ('new', 'verified')"];
    $types = '';
    $vals = [];
    if (in_array($f['category'] ?? '', ['event', 'birth', 'death', 'observance'], true)) {
        $where[] = 'c.category = ?'; $types .= 's'; $vals[] = $f['category'];
    }
    if (($f['month'] ?? 0) >= 1 && ($f['month'] ?? 0) <= 12) {
        $where[] = 'c.date_month = ?'; $types .= 'i'; $vals[] = (int)$f['month'];
        if (($f['day'] ?? 0) >= 1 && ($f['day'] ?? 0) <= 31) {
            $where[] = 'c.date_day = ?'; $types .= 'i'; $vals[] = (int)$f['day'];
        }
    }
    if (($f['origin'] ?? '') === 'reader') $where[] = "c.origin = 'reader'";
    if (($f['origin'] ?? '') === 'seed') $where[] = "c.origin = 'wikipedia_onthisday'";
    if (($f['origin'] ?? '') === 'document') $where[] = "c.origin = 'document_parser'";
    if (($f['origin'] ?? '') === 'horizons') $where[] = "c.origin = 'horizons'";
    if (($f['place'] ?? '') === 'missing') $where[] = 'c.needs_location = 1';
    if (($f['place'] ?? '') === 'has') $where[] = 'c.needs_location = 0';
    if (isset($f['max_confidence']) && $f['max_confidence'] !== '' && is_numeric($f['max_confidence'])) {
        $where[] = 'c.confidence <= ?'; $types .= 'd'; $vals[] = (float)$f['max_confidence'];
    }
    if (($f['q'] ?? '') !== '') {
        $where[] = 'c.title LIKE ?'; $types .= 's';
        $vals[] = '%' . str_replace(['\\', '%', '_'], ['\\\\', '\\%', '\\_'], (string)$f['q']) . '%';
    }
    $w = implode(' AND ', $where);
    $count = db()->prepare("SELECT COUNT(*) AS n FROM jdv_seed_candidates c WHERE $w");
    if ($vals !== []) jdv_bind($count, $types, $vals);
    $total = (int)fetch_one($count)['n'];
    $stmt = db()->prepare(
        "SELECT c.id, c.category, c.title, c.summary, c.date_display_year, c.date_month, c.date_day,
                c.date_precision, c.date_error, c.place_name, c.place_country, c.needs_location,
                c.confidence, c.sources_json, c.origin, c.submitted_by, c.date_calendar, c.status
           FROM jdv_seed_candidates c WHERE $w
          ORDER BY c.date_month, c.date_day, c.confidence DESC, c.id LIMIT ? OFFSET ?");
    jdv_bind($stmt, $types . 'ii', array_merge($vals, [ADMIN_PAGE, $offset]));
    return ['rows' => fetch_all($stmt), 'total' => $total];
}

/**
 * publish: as a pending event (the community then verifies it).
 * publish_verified: as a verified event. reject: never published.
 * Returns [done, skipped]. Rows without a usable date are skipped.
 */
function jdv_admin_candidate_action(string $actor, string $action, array $ids, string $note = ''): array {
    if ($ids === []) return [0, 0];
    $ph = jdv_placeholders(count($ids));
    $types = str_repeat('i', count($ids));
    if ($action === 'reject') {
        $stmt = db()->prepare("UPDATE jdv_seed_candidates SET status = 'rejected', reviewed_at = NOW()
                                WHERE status IN ('new', 'verified') AND id IN ($ph)");
        jdv_bind($stmt, $types, $ids);
        $stmt->execute();
        $n = $stmt->affected_rows;
        $stmt->close();
        jdv_note_submissions($ids, $note);
        jdv_admin_log($actor, 'candidates.reject', count($ids) . ' ids', ['ids' => $ids, 'done' => $n, 'note' => $note]);
        return [$n, count($ids) - $n];
    }
    if (!in_array($action, ['publish', 'publish_verified'], true)) return [0, count($ids)];
    if ($action === 'publish_verified') {
        $stmt = db()->prepare("UPDATE jdv_seed_candidates SET status = 'verified' WHERE status = 'new' AND id IN ($ph)");
        jdv_bind($stmt, $types, $ids);
        $stmt->execute();
        $stmt->close();
    }
    $r = promote_candidates([
        'ids' => $ids, 'origin' => null, 'categories' => [], 'min_confidence' => 0.0,
        'require_place' => false, 'statuses' => ['new', 'verified'], 'month' => null, 'day' => null,
        'limit' => count($ids),
    ], ['user_id' => null]);
    $paid = jdv_pay_approved_submissions($ids);
    jdv_admin_log($actor, "candidates.$action", count($ids) . ' ids',
                  ['ids' => $ids, 'done' => $r['promoted'], 'reader_bonuses' => $paid]);
    return [$r['promoted'], count($ids) - $r['promoted']];
}

/** Give a candidate a place by hand (name + country, optional area). */
function jdv_admin_set_place(string $actor, int $id, string $name, string $country, string $area): bool {
    $name = trim($name); $country = trim($country); $area = trim($area);
    if ($name === '' || mb_strlen($name) > 255 || mb_strlen($country) > 128 || mb_strlen($area) > 255) return false;
    $country = $country === '' ? null : $country;
    $area = $area === '' ? null : $area;
    $precision = $name === $country ? 'country' : 'city';
    $info = jdv_country_info($country) ?? ($country === null ? jdv_country_info($name) : null);
    if ($info !== null && $country === null) $precision = 'country';
    if ($info !== null) $country = $info[0];
    $region = $info[1] ?? null;
    $stmt = db()->prepare(
        "UPDATE jdv_seed_candidates
            SET place_name = ?, place_country = ?, place_area = ?, place_region = ?, place_precision = ?, place_lat = NULL,
                place_lng = NULL, place_wikidata = NULL, place_confidence = 1.0, place_method = 'admin',
                needs_location = 0
          WHERE id = ? AND status IN ('new', 'verified')");
    $stmt->bind_param('sssssi', $name, $country, $area, $region, $precision, $id);
    $stmt->execute();
    $ok = $stmt->affected_rows === 1;
    $stmt->close();
    if ($ok) jdv_admin_log($actor, 'candidate.place', "candidate:$id", ['name' => $name, 'country' => $country]);
    return $ok;
}

/**
 * Places and waiting candidates that have a known country but no region (reader
 * submissions and hand-added places before regions were derived): how many.
 */
function jdv_admin_missing_regions(): array {
    $countries = function (string $sql): array {
        $out = [];
        foreach (db()->query($sql)->fetch_all(MYSQLI_ASSOC) as $r) {
            if (jdv_country_info($r['c']) !== null) $out[] = $r['c'];
        }
        return $out;
    };
    return [
        'places' => $countries("SELECT DISTINCT country AS c FROM jdv_places WHERE region IS NULL AND country IS NOT NULL"),
        'candidates' => $countries("SELECT DISTINCT place_country AS c FROM jdv_seed_candidates
                                    WHERE place_region IS NULL AND place_country IS NOT NULL AND status IN ('new', 'verified')"),
    ];
}

/** Fill those regions from the country; events at the filled places sync again. */
function jdv_admin_fill_regions(string $actor): array {
    $m = jdv_admin_missing_regions();
    $places = 0;
    $cands = 0;
    $events = 0;
    foreach ($m['places'] as $country) {
        [, $region] = jdv_country_info($country);
        if ($region === null) continue;
        $stmt = db()->prepare("UPDATE jdv_events e JOIN jdv_places p ON p.id = e.place_id
                                  SET e.updated_at = NOW(3) WHERE p.region IS NULL AND p.country = ?");
        $stmt->bind_param('s', $country);
        $stmt->execute();
        $events += $stmt->affected_rows;
        $stmt->close();
        $stmt = db()->prepare("UPDATE jdv_places SET region = ? WHERE region IS NULL AND country = ?");
        $stmt->bind_param('ss', $region, $country);
        $stmt->execute();
        $places += $stmt->affected_rows;
        $stmt->close();
    }
    foreach ($m['candidates'] as $country) {
        [, $region] = jdv_country_info($country);
        if ($region === null) continue;
        $stmt = db()->prepare("UPDATE jdv_seed_candidates SET place_region = ?
                                WHERE place_region IS NULL AND place_country = ? AND status IN ('new', 'verified')");
        $stmt->bind_param('ss', $region, $country);
        $stmt->execute();
        $cands += $stmt->affected_rows;
        $stmt->close();
    }
    $r = ['places' => $places, 'candidates' => $cands, 'events' => $events];
    if ($places + $cands > 0) jdv_admin_log($actor, 'places.regions', 'places', $r);
    return $r;
}

// ---- reported comments and testimonies ----

/** state: open (flags not cleared) | hidden (currently hidden). */
function jdv_admin_reports(string $state, int $offset): array {
    $where = $state === 'hidden' ? "g.status = 'hidden'" : "EXISTS (SELECT 1 FROM jdv_flags f WHERE f.engagement_id = g.id AND f.cleared = 0)";
    $stmt = db()->prepare(
        "SELECT g.id, g.user_id, g.event_id, g.kind, g.body, g.status,
                DATE_FORMAT(g.created_at, '%Y-%m-%d %H:%i') AS created_at, e.title AS event_title,
                p.alias, u.display_name, u.email,
                (SELECT COUNT(*) FROM jdv_flags f WHERE f.engagement_id = g.id AND f.cleared = 0) AS flags,
                (SELECT GROUP_CONCAT(DISTINCT f.reason) FROM jdv_flags f WHERE f.engagement_id = g.id AND f.cleared = 0) AS reasons
           FROM jdv_engagements g
           JOIN users u ON u.id = g.user_id
           LEFT JOIN jdv_profiles p ON p.user_id = g.user_id
           LEFT JOIN jdv_events e ON e.id = g.event_id
          WHERE g.kind IN ('comment', 'witness') AND $where
          ORDER BY flags DESC, g.id DESC LIMIT ? OFFSET ?");
    $lim = ADMIN_PAGE;
    $stmt->bind_param('ii', $lim, $offset);
    $rows = fetch_all($stmt);
    foreach ($rows as &$r) {
        $f = db()->prepare("SELECT user_id FROM jdv_flags WHERE engagement_id = ? AND cleared = 0");
        $gid = (int)$r['id'];
        $f->bind_param('i', $gid);
        $r['flag_weight'] = round(array_sum(jdv_weights(array_column(fetch_all($f), 'user_id'))), 2);
    }
    unset($r);
    return $rows;
}

/**
 * Take back every point an engagement earned its author (once): a
 * negative 'clawback' ledger row, and the profile total follows.
 */
function jdv_clawback(int $engagementId): int {
    $g = jdv_engagement_row($engagementId);
    if ($g === null) return 0;
    $uid = (int)$g['user_id'];
    $s = db()->prepare("SELECT COALESCE(SUM(points), 0) AS p FROM jdv_points_ledger
                         WHERE engagement_id = ? AND user_id = ? AND reason <> 'clawback'");
    $s->bind_param('ii', $engagementId, $uid);
    $earned = (int)fetch_one($s)['p'];
    if ($earned <= 0) return 0;
    $neg = -$earned;
    $kind = $g['kind'];
    $eid = (int)$g['event_id'];
    $ins = db()->prepare(
        "INSERT IGNORE INTO jdv_points_ledger (user_id, kind, event_id, engagement_id, reason, points, created_at)
         VALUES (?, ?, ?, ?, 'clawback', ?, UTC_TIMESTAMP())");
    $ins->bind_param('isiii', $uid, $kind, $eid, $engagementId, $neg);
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

function jdv_set_engagement_status(int $id, string $status): void {
    $stmt = db()->prepare("UPDATE jdv_engagements SET status = ? WHERE id = ?");
    $stmt->bind_param('si', $status, $id);
    $stmt->execute();
    $stmt->close();
}

/** restore | hide | hide_clawback, on reported engagements. */
function jdv_admin_report_action(string $actor, string $action, array $ids): int {
    $n = 0;
    foreach ($ids as $id) {
        $g = jdv_engagement_row($id);
        if ($g === null) continue;
        db()->begin_transaction();
        try {
            if ($action === 'restore') {
                jdv_set_engagement_status($id, 'visible');
                $c = db()->prepare("UPDATE jdv_flags SET cleared = 1 WHERE engagement_id = ?");
                $c->bind_param('i', $id);
                $c->execute();
                $c->close();
            } elseif ($action === 'hide' || $action === 'hide_clawback') {
                jdv_set_engagement_status($id, 'hidden');
                if ($action === 'hide_clawback') jdv_clawback($id);
            } else {
                db()->rollback();
                continue;
            }
            jdv_refresh_event_stats((int)$g['event_id']);
            jdv_apply_rules((int)$g['event_id']);
            db()->commit();
            $n++;
        } catch (Throwable $e) {
            db()->rollback();
            throw $e;
        }
    }
    jdv_admin_log($actor, "reports.$action", count($ids) . ' ids', ['ids' => $ids, 'done' => $n]);
    return $n;
}

// ---- events: disputed, contested, overridden ----

/** view: disputed | contested (votes both ways) | overridden; or one event by id. */
function jdv_admin_events(string $view, string $q, int $offset): array {
    $select = "SELECT e.id, e.title, e.status, e.category, e.date_display_year, e.date_month, e.date_day,
                      r.base_status, r.override_status, r.override_by, r.override_note,
                      DATE_FORMAT(r.override_at, '%Y-%m-%d') AS override_at,
                      r.true_weight, r.false_weight, c.applied AS corrections, s.relevance_votes, s.comments, e.witness_count
                 FROM jdv_events e
                 LEFT JOIN jdv_event_rules r ON r.event_id = e.id
                 LEFT JOIN jdv_event_corrections c ON c.event_id = e.id
                 LEFT JOIN jdv_event_stats s ON s.event_id = e.id";
    if (ctype_digit($q) && $q !== '') {
        $stmt = db()->prepare("$select WHERE e.id = ?");
        $id = (int)$q;
        $stmt->bind_param('i', $id);
        return fetch_all($stmt);
    }
    if ($view === 'overridden') $where = 'r.override_status IS NOT NULL';
    elseif ($view === 'contested') $where = "r.true_weight > 0 AND r.false_weight > 0 AND e.status <> 'removed'";
    else $where = "e.status = 'disputed'";
    $types = 'ii';
    $vals = [ADMIN_PAGE, $offset];
    if ($q !== '') {
        $where .= ' AND e.title LIKE ?';
        $types = 's' . $types;
        array_unshift($vals, '%' . str_replace(['\\', '%', '_'], ['\\\\', '\\%', '\\_'], $q) . '%');
    }
    $stmt = db()->prepare("$select WHERE $where ORDER BY (COALESCE(r.true_weight,0) + COALESCE(r.false_weight,0)) DESC, e.id
                           LIMIT ? OFFSET ?");
    jdv_bind($stmt, $types, $vals);
    return fetch_all($stmt);
}

/**
 * Set (or with $status null, clear) the admin override of an event's
 * status, with a note. 'removed' withdraws the event: clients drop it on
 * their next refresh. Clearing brings a removed event back.
 */
function jdv_admin_override(string $actor, int $eventId, ?string $status, string $note): bool {
    if ($status !== null && !in_array($status, OVERRIDE_STATUSES, true)) return false;
    $ev = db()->prepare("SELECT status FROM jdv_events WHERE id = ?");
    $ev->bind_param('i', $eventId);
    $row = fetch_one($ev);
    if ($row === null) return false;
    $note = mb_substr(trim($note), 0, 500);
    db()->begin_transaction();
    try {
        jdv_apply_rules($eventId);  // makes sure the rules row exists
        $stmt = db()->prepare(
            "UPDATE jdv_event_rules SET override_status = ?, override_by = ?, override_note = ?,
                    override_at = IF(? IS NULL, NULL, NOW()) WHERE event_id = ?");
        $by = $status === null ? null : $actor;
        $n = $status === null ? null : ($note === '' ? null : $note);
        $stmt->bind_param('ssssi', $status, $by, $n, $status, $eventId);
        $stmt->execute();
        $stmt->close();
        if ($row['status'] === 'removed' && $status !== 'removed') {
            // Bring it back: the rules then decide its status from scratch.
            $b = db()->prepare("UPDATE jdv_events e JOIN jdv_event_rules r ON r.event_id = e.id
                                   SET e.status = 'verified',
                                       e.updated_at = CURRENT_TIMESTAMP(3) WHERE e.id = ?");
            $b->bind_param('i', $eventId);
            $b->execute();
            $b->close();
        }
        jdv_apply_rules($eventId);
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    jdv_admin_log($actor, $status === null ? 'event.override_clear' : 'event.override', "event:$eventId",
                  ['status' => $status, 'note' => $note]);
    return true;
}

// ---- readers ----

function jdv_admin_find_readers(string $q): array {
    if ($q === '') return [];
    if (ctype_digit($q)) {
        $stmt = db()->prepare("SELECT u.id, u.email, u.display_name, p.alias, p.points, p.leaderboard_visible
                                 FROM users u JOIN jdv_profiles p ON p.user_id = u.id WHERE u.id = ?");
        $id = (int)$q;
        $stmt->bind_param('i', $id);
        return fetch_all($stmt);
    }
    $like = '%' . str_replace(['\\', '%', '_'], ['\\\\', '\\%', '\\_'], $q) . '%';
    $stmt = db()->prepare("SELECT u.id, u.email, u.display_name, p.alias, p.points, p.leaderboard_visible
                             FROM users u JOIN jdv_profiles p ON p.user_id = u.id
                            WHERE u.email LIKE ? OR u.display_name LIKE ? OR p.alias LIKE ?
                            ORDER BY p.points DESC LIMIT 50");
    $stmt->bind_param('sss', $like, $like, $like);
    return fetch_all($stmt);
}

/** A reader's points by kind and their latest engagements with points. */
function jdv_admin_reader(int $userId): ?array {
    $found = jdv_admin_find_readers((string)$userId);
    if ($found === []) return null;
    $byKind = db()->prepare("SELECT kind, SUM(points) AS points, COUNT(*) AS n FROM jdv_points_ledger
                              WHERE user_id = ? GROUP BY kind ORDER BY points DESC");
    $byKind->bind_param('i', $userId);
    $eng = db()->prepare(
        "SELECT g.id, g.event_id, g.kind, g.score, g.body, g.lang, g.status,
                DATE_FORMAT(g.created_at, '%Y-%m-%d %H:%i') AS created_at, e.title AS event_title,
                COALESCE((SELECT SUM(l.points) FROM jdv_points_ledger l
                           WHERE l.engagement_id = g.id AND l.user_id = g.user_id), 0) AS points
           FROM jdv_engagements g LEFT JOIN jdv_events e ON e.id = g.event_id
          WHERE g.user_id = ? ORDER BY g.id DESC LIMIT 200");
    $eng->bind_param('i', $userId);
    return ['reader' => $found[0], 'weight' => round(jdv_weight($userId), 2),
            'by_kind' => fetch_all($byKind), 'engagements' => fetch_all($eng),
            'grants' => jdv_grants_of($userId)];
}

const GRANT_MAX = 100000;

/**
 * Give a reader points for data they contributed (a book, a sheet, a list
 * the editors used). One jdv_grants row and one ledger row (kind 'grant',
 * reason 'grant:<id>'); the note is shown to the reader. Returns the grant
 * id, or null when the input is refused.
 */
function jdv_admin_grant(string $actor, int $userId, int $points, string $note): ?int {
    $note = mb_substr(trim(preg_replace('/[^\P{C}\n\t]/u', '', $note) ?? ''), 0, 500, 'UTF-8');
    if ($points < 1 || $points > GRANT_MAX || $note === '') return null;
    if (jdv_admin_find_readers((string)$userId) === []) return null;
    db()->begin_transaction();
    try {
        $ins = db()->prepare("INSERT INTO jdv_grants (user_id, points, note, actor) VALUES (?, ?, ?, ?)");
        $ins->bind_param('iiss', $userId, $points, $note, $actor);
        $ins->execute();
        $id = (int)db()->insert_id;
        $ins->close();
        jdv_ledger_add($userId, 'grant', null, 'grant:' . $id, $points);
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    jdv_admin_log($actor, 'reader.grant', "user:$userId", ['points' => $points, 'note' => $note, 'grant' => $id]);
    return $id;
}

/** A reader's grants, newest first. */
function jdv_grants_of(int $userId, int $limit = 50): array {
    $stmt = db()->prepare(
        "SELECT id, points, note, actor, DATE_FORMAT(created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at
           FROM jdv_grants WHERE user_id = ? ORDER BY id DESC LIMIT ?");
    $stmt->bind_param('ii', $userId, $limit);
    return fetch_all($stmt);
}

/** Reverse engagements as spam: hide them and take their points back. */
function jdv_admin_reverse(string $actor, array $engagementIds): array {
    $hidden = 0;
    $points = 0;
    foreach ($engagementIds as $id) {
        $g = jdv_engagement_row($id);
        if ($g === null) continue;
        db()->begin_transaction();
        try {
            jdv_set_engagement_status($id, 'hidden');
            $points += jdv_clawback($id);
            jdv_refresh_event_stats((int)$g['event_id']);
            jdv_apply_rules((int)$g['event_id']);
            db()->commit();
            $hidden++;
        } catch (Throwable $e) {
            db()->rollback();
            throw $e;
        }
    }
    jdv_admin_log($actor, 'reader.reverse', count($engagementIds) . ' engagements',
                  ['ids' => $engagementIds, 'points' => $points]);
    return [$hidden, $points];
}

// ---- one candidate: check and correct before publishing ----

const ADMIN_CATEGORIES = ['event', 'birth', 'death', 'observance'];

function jdv_admin_candidate(int $id): ?array {
    $stmt = db()->prepare("SELECT * FROM jdv_seed_candidates WHERE id = ?");
    $stmt->bind_param('i', $id);
    return fetch_one($stmt);
}

/** Published events on the same day (JDN) and candidates with the same dedupe key. */
function jdv_admin_possible_duplicates(array $c): array {
    $out = ['events' => [], 'candidates' => []];
    if ($c['jdn'] !== null) {
        $s = db()->prepare("SELECT id, title, status FROM jdv_events WHERE jdn = ? AND status <> 'removed' LIMIT 20");
        $j = (int)$c['jdn'];
        $s->bind_param('i', $j);
        $out['events'] = fetch_all($s);
    }
    $s = db()->prepare("SELECT id, title, status, origin FROM jdv_seed_candidates WHERE dedupe_key = ? AND id <> ? LIMIT 20");
    $id = (int)$c['id'];
    $s->bind_param('si', $c['dedupe_key'], $id);
    $out['candidates'] = fetch_all($s);
    return $out;
}

/**
 * Save an editor's corrections. The date is entered in its own calendar
 * (year as written: negative = BCE / BH) and recomputed here. A saved
 * row is "checked" (status verified): it publishes as a verified event,
 * and a re-upload of the source never overwrites it.
 * Returns null on success, or an error message.
 */
function jdv_admin_update_candidate(string $actor, int $id, array $p): ?string {
    $c = jdv_admin_candidate($id);
    if ($c === null || !in_array($c['status'], ['new', 'verified'], true)) return 'This row is no longer waiting.';
    $title = trim((string)($p['title'] ?? ''));
    $summary = trim((string)($p['summary'] ?? ''));
    if ($title === '' || mb_strlen($title) > 255) return 'A title (up to 255 characters) is needed.';
    if ($summary === '') $summary = $title;
    $category = (string)($p['category'] ?? '');
    if (!in_array($category, ADMIN_CATEGORIES, true)) return 'Pick a category.';
    $section = ($p['section'] ?? '') === 'fatimid' ? 'fatimid' : 'general';
    $cal = ($p['calendar'] ?? '') === 'hijri' ? 'hijri' : 'western';
    $precision = (string)($p['precision'] ?? 'day');
    if (!in_array($precision, DATE_PRECISIONS, true)) return 'Pick a precision.';
    $yWritten = (int)($p['year'] ?? 0);
    $m = (int)($p['month'] ?? 0);
    $d = (int)($p['day'] ?? 0);
    if ($yWritten === 0) return 'A year is needed (negative for BCE / before the Hijra).';
    if ($precision === 'year') { $m = $m ?: 1; $d = $d ?: 1; }
    if ($precision === 'month') { $d = $d ?: 1; }
    if ($m < 1 || $m > 12 || $d < 1 || $d > 31) return 'Month 1–12 and day 1–31.';
    $y = $yWritten < 0 ? $yWritten + 1 : $yWritten;  // astronomical
    if ($cal === 'hijri') {
        $jdn = jdv_hijri_to_jdn($y, $m, $d);
        if (jdv_jdn_to_hijri($jdn) !== [$y, $m, $d]) return 'That day does not exist in that Hijri month.';
    } else {
        if (!jdv_is_valid_western($y, $m, $d)) return 'That date does not exist.';
        $jdn = jdv_western_to_jdn($y, $m, $d);
    }
    [$wy, $wm, $wd] = jdv_jdn_to_western($jdn);
    [$hy, $hm, $hd] = jdv_jdn_to_hijri($jdn);
    $wDisplay = $wy <= 0 ? $wy - 1 : $wy;

    $placeName = trim((string)($p['place_name'] ?? ''));
    $country = trim((string)($p['place_country'] ?? ''));
    $area = trim((string)($p['place_area'] ?? ''));
    $samePlace = $placeName === (string)$c['place_name'] && $country === (string)$c['place_country'];
    $people = [];
    foreach (preg_split('/\R/', (string)($p['people'] ?? '')) as $line) {
        $n = trim($line);
        if ($n !== '' && mb_strlen($n) <= 255) $people[] = ['name' => $n, 'confidence' => 1.0, 'method' => 'admin'];
    }
    $peopleJson = jdv_json(array_slice($people, 0, 20));
    $nullIfEmpty = function (string $v) { return $v === '' ? null : $v; };
    $pn = $nullIfEmpty($placeName);
    $pc = $nullIfEmpty($country);
    $pa = $nullIfEmpty($area);
    $needs = $pn === null && $category !== 'observance' ? 1 : 0;
    $prec = $samePlace ? $c['place_precision'] : ($pn === null ? null : ($pn === $pc ? 'country' : 'city'));
    $method = $samePlace ? $c['place_method'] : ($pn === null ? null : 'admin');
    $conf = $samePlace ? $c['place_confidence'] : ($pn === null ? null : 1.0);
    $region = $samePlace ? $c['place_region'] : (jdv_country_info($pc)[1] ?? null);
    $lat = $samePlace ? $c['place_lat'] : null;
    $lng = $samePlace ? $c['place_lng'] : null;
    $wd2 = $samePlace ? $c['place_wikidata'] : null;

    $stmt = db()->prepare(
        "UPDATE jdv_seed_candidates SET
            title = ?, summary = ?, category = ?, section = ?,
            date_year = ?, date_display_year = ?, date_month = ?, date_day = ?, date_precision = ?, date_calendar = ?,
            recurring = 0, jdn = ?, hijri_year = ?, hijri_month = ?, hijri_day = ?, date_error = NULL,
            place_name = ?, place_area = ?, place_country = ?, place_region = ?, place_lat = ?, place_lng = ?,
            place_precision = ?, place_wikidata = ?, place_confidence = ?, place_method = ?, needs_location = ?,
            people_json = ?, status = 'verified', reviewed_at = NOW()
          WHERE id = ? AND status IN ('new', 'verified')");
    jdv_bind($stmt, 'ssss' . 'iiiiss' . 'iiii' . 'ssssdd' . 'ssdsi' . 's' . 'i', [
        $title, $summary, $category, $section,
        $wy, $wDisplay, $wm, $wd, $precision, $cal,
        $jdn, $hy, $hm, $hd,
        $pn, $pa, $pc, $region, $lat === null ? null : (float)$lat, $lng === null ? null : (float)$lng,
        $prec, $wd2, $conf === null ? null : (float)$conf, $method, $needs,
        $peopleJson, $id,
    ]);
    $stmt->execute();
    $stmt->close();
    jdv_admin_log($actor, 'candidate.edit', "candidate:$id", ['title' => $title, 'jdn' => $jdn, 'calendar' => $cal]);
    return null;
}

// ---- support purchases ----

function jdv_admin_support_summary(): array {
    $one = function (string $sql) { return db()->query($sql)->fetch_assoc(); };
    return [
        'all' => $one("SELECT COUNT(*) AS n, COALESCE(SUM(amount_cents), 0) AS cents, COALESCE(SUM(points), 0) AS points FROM jdv_support"),
        'play' => $one("SELECT COUNT(*) AS n, COALESCE(SUM(amount_cents), 0) AS cents FROM jdv_support WHERE provider = 'play'"),
        'refunds' => $one("SELECT COUNT(*) AS n, COALESCE(SUM(s.amount_cents), 0) AS cents FROM jdv_support_refunds r JOIN jdv_support s ON s.id = r.support_id"),
        'month' => $one("SELECT COUNT(*) AS n, COALESCE(SUM(amount_cents), 0) AS cents FROM jdv_support WHERE created_at >= DATE_FORMAT(NOW(), '%Y-%m-01')"),
    ];
}

function jdv_admin_support_list(int $offset): array {
    $limit = ADMIN_PAGE;
    $s = db()->prepare(
        "SELECT s.id, s.user_id, s.tier, s.provider, s.order_id, s.amount_cents, s.points,
                DATE_FORMAT(s.created_at, '%Y-%m-%d %H:%i') AS at, u.display_name, p.alias,
                pp.purchase_type, r.support_id IS NOT NULL AS refunded, r.voided_reason
           FROM jdv_support s
           JOIN users u ON u.id = s.user_id
           LEFT JOIN jdv_profiles p ON p.user_id = s.user_id
           LEFT JOIN jdv_play_purchases pp ON pp.support_id = s.id
           LEFT JOIN jdv_support_refunds r ON r.support_id = s.id
          ORDER BY s.id DESC LIMIT ? OFFSET ?");
    $s->bind_param('ii', $limit, $offset);
    return fetch_all($s);
}
