<?php
// Chronology: follow an event's story through time. Deploy to
// horizons/admin/_jadavil_chronology.php.
//
// Threads come from three places:
//   - topics: the Wikipedia pages an event links to that are neither its
//     people nor places (a war, a dynasty, a battle). Every event linking
//     the same page is in that topic's thread. Filled at publishing
//     (jdv_rebuild_topics) and for older events by op rebuildTopics.
//   - people: every event sharing a person (jdv_event_people).
//   - readers: story links readers made ("part of the same story",
//     engagement kind 'link'), self-regulated like corrections; an editor
//     can accept or reject a link. The readers' thread of an event is every
//     event reachable through links that passed.
// A thread runs in time order (jdn, then id); undated events are left out.

declare(strict_types=1);

const THREAD_MAX = 500;            // events one thread returns at most
const THREAD_TOO_BROAD = 2000;     // a topic or person with more events is no story
const LINKS_PER_EVENT_MAX = 50;    // story links one reader proposes from one event
const SOURCE_THREAD_MAX = 5000;    // a book's thread: longer ones are still a chronology, up to this
const SOURCE_THREAD_KINDS = ['book', 'document'];  // jdv_sources kinds that make a thread
const NEARBY_LIMIT_MAX = 100;

/** Topic key: the wikidata id when there is one, else the title. */
function jdv_topic_key(?string $wikidata, string $title): string {
    return $wikidata !== null ? sha1('wd:' . $wikidata) : sha1('t:' . jdv_norm_key($title));
}

/**
 * The topics of one candidate: its linked pages, minus its people and any
 * page with coordinates (a place). [{key, wikidata, title, description}]
 */
function jdv_candidate_topics(array $c): array {
    $pages = json_decode((string)($c['pages_json'] ?? ''), true) ?: [];
    $people = json_decode((string)($c['people_json'] ?? ''), true) ?: [];
    $personQ = [];
    $personT = [];
    foreach ($people as $p) {
        if (!is_array($p)) continue;
        if (is_string($p['wikidata'] ?? null)) $personQ[$p['wikidata']] = true;
        if (is_string($p['name'] ?? null)) $personT[jdv_norm_key($p['name'])] = true;
    }
    $out = [];
    foreach ($pages as $pg) {
        if (!is_array($pg) || !is_string($pg['title'] ?? null)) continue;
        if (!empty($pg['coordinates'])) continue;  // a place, not a story
        $title = mb_substr(str_replace('_', ' ', $pg['title']), 0, 255, 'UTF-8');
        $wd = is_string($pg['wikidata'] ?? null) && preg_match('/^Q[0-9]+$/', $pg['wikidata']) ? $pg['wikidata'] : null;
        if (($wd !== null && isset($personQ[$wd])) || isset($personT[jdv_norm_key($title)])) continue;
        if (($c['place_name'] ?? null) !== null && jdv_norm_key($title) === jdv_norm_key((string)$c['place_name'])) continue;
        if (($c['place_country'] ?? null) !== null && jdv_norm_key($title) === jdv_norm_key((string)$c['place_country'])) continue;
        // Countries and their aliases are places too.
        if (jdv_country_info($title) !== null) continue;
        $key = jdv_topic_key($wd, $title);
        $desc = is_string($pg['description'] ?? null) ? mb_substr($pg['description'], 0, 500, 'UTF-8') : null;
        $out[$key] = ['key' => $key, 'wikidata' => $wd, 'title' => $title, 'description' => $desc];
    }
    return array_values($out);
}

/**
 * Rebuild one event's source threads from its jdv_sources rows: one per
 * book or parsed document, keyed by kind + the work's name (English when
 * known, else the title as written). Returns how many.
 */
function jdv_rebuild_source_threads(int $eventId): int {
    $del = db()->prepare("DELETE FROM jdv_event_source_threads WHERE event_id = ?");
    $del->bind_param('i', $eventId);
    $del->execute();
    $del->close();
    $q = db()->prepare("SELECT kind, title, work, author FROM jdv_sources
                         WHERE event_id = ? AND kind IN (" . jdv_placeholders(count(SOURCE_THREAD_KINDS)) . ")");
    jdv_bind($q, 'i' . str_repeat('s', count(SOURCE_THREAD_KINDS)), array_merge([$eventId], SOURCE_THREAD_KINDS));
    $n = 0;
    $seen = [];
    foreach (fetch_all($q) as $r) {
        $work = trim((string)($r['work'] ?? ''));
        $title = trim((string)($r['title'] ?? ''));
        $name = $work !== '' ? $work : $title;
        if ($name === '') continue;
        $key = sha1($r['kind'] . ':' . jdv_norm_key($name));
        if (isset($seen[$key])) continue;
        $seen[$key] = true;
        $show = mb_substr($name, 0, 500, 'UTF-8');
        $orig = $work !== '' && $title !== '' && $title !== $work ? mb_substr($title, 0, 500, 'UTF-8') : null;
        $author = $r['author'] === null || $r['author'] === '' ? null : mb_substr((string)$r['author'], 0, 500, 'UTF-8');
        $ins = db()->prepare(
            "INSERT INTO jdv_source_threads (source_key, title, original, author) VALUES (?, ?, ?, ?)
             ON DUPLICATE KEY UPDATE id = LAST_INSERT_ID(id), original = COALESCE(original, VALUES(original)),
                                     author = COALESCE(author, VALUES(author))");
        $ins->bind_param('ssss', $key, $show, $orig, $author);
        $ins->execute();
        $tid = (int)db()->insert_id;
        $ins->close();
        $link = db()->prepare("INSERT IGNORE INTO jdv_event_source_threads (event_id, thread_id) VALUES (?, ?)");
        $link->bind_param('ii', $eventId, $tid);
        $link->execute();
        $link->close();
        $n++;
    }
    return $n;
}

/** Rebuild one event's topics from its candidate row (and its source threads). */
function jdv_rebuild_topics(int $eventId, array $c): int {
    jdv_rebuild_source_threads($eventId);
    $del = db()->prepare("DELETE FROM jdv_event_topics WHERE event_id = ?");
    $del->bind_param('i', $eventId);
    $del->execute();
    $del->close();
    $topics = jdv_candidate_topics($c);
    if ($topics === []) return 0;
    $ins = db()->prepare(
        "INSERT INTO jdv_topics (topic_key, wikidata, title, description) VALUES (?, ?, ?, ?)
         ON DUPLICATE KEY UPDATE id = LAST_INSERT_ID(id), description = COALESCE(description, VALUES(description))");
    $link = db()->prepare("INSERT IGNORE INTO jdv_event_topics (event_id, topic_id) VALUES (?, ?)");
    foreach ($topics as $t) {
        $ins->bind_param('ssss', $t['key'], $t['wikidata'], $t['title'], $t['description']);
        $ins->execute();
        $tid = (int)db()->insert_id;
        $link->bind_param('ii', $eventId, $tid);
        $link->execute();
    }
    $ins->close();
    $link->close();
    return count($topics);
}

/**
 * op rebuildTopics {after_id?, limit} (admin): fill the topics of events
 * published before chronology existed, from their candidates. Re-call with
 * the returned after_id while `more`.
 */
function jdv_rebuild_topics_batch(int $afterId, int $limit): array {
    $stmt = db()->prepare(
        "SELECT e.id AS event_id, c.pages_json, c.people_json, c.place_name, c.place_country
           FROM jdv_events e JOIN jdv_seed_candidates c ON c.id = e.candidate_id
          WHERE e.id > ? ORDER BY e.id LIMIT ?");
    $stmt->bind_param('ii', $afterId, $limit);
    $rows = fetch_all($stmt);
    $topics = 0;
    $sources = 0;
    db()->begin_transaction();
    try {
        foreach ($rows as $r) $topics += jdv_rebuild_topics((int)$r['event_id'], $r);
        if ($rows !== []) {
            $ids = array_map(function ($r) { return (int)$r['event_id']; }, $rows);
            $c = db()->prepare("SELECT COUNT(*) AS n FROM jdv_event_source_threads
                                 WHERE event_id IN (" . jdv_placeholders(count($ids)) . ")");
            jdv_bind($c, str_repeat('i', count($ids)), $ids);
            $sources = (int)fetch_one($c)['n'];
        }
        db()->commit();
    } catch (Throwable $e) {
        db()->rollback();
        throw $e;
    }
    $last = $rows === [] ? $afterId : (int)end($rows)['event_id'];
    return ['events' => count($rows), 'topics' => $topics, 'sources' => $sources,
            'after_id' => $last, 'more' => count($rows) === $limit];
}

// ---- story links (readers) --------------------------------------------------

/** Validate one link item: [ukey, fields]. The target must be visible to the reader. */
function jdv_clean_link(array $it, array $ev, array $user): array {
    $target = $it['target_id'] ?? null;
    if (!is_int($target) || $target < 1) throw new EngageError('field:target_id');
    if ($target === (int)$ev['id']) throw new EngageError('same_event');
    jdv_engage_event($target, $user);  // not_found when the reader can't see it
    $uid = (int)$user['id'];
    $ukey = 'e' . $target;
    $eid = (int)$ev['id'];
    $n = db()->prepare("SELECT COUNT(*) AS n FROM jdv_engagements
                         WHERE user_id = ? AND event_id = ? AND kind = 'link' AND ukey <> ?");
    $n->bind_param('iis', $uid, $eid, $ukey);
    if ((int)fetch_one($n)['n'] >= LINKS_PER_EVENT_MAX) throw new EngageError('limit');
    $note = jdv_clean_text($it['note'] ?? null, 'note', false, TEXT_MAX['source_note']);
    return [$ukey, ['score' => null, 'body' => $note, 'extra' => ['target_id' => $target]]];
}

/** The pair (low id, high id) a link engagement joins. */
function jdv_link_pair(int $eventId, int $targetId): array {
    return [min($eventId, $targetId), max($eventId, $targetId)];
}

/**
 * Recompute whether events a and b are linked: proposals from either side
 * (minus rejected ones) and readers agreeing, each person counted once; an
 * editor's accept links them whatever the support.
 */
function jdv_apply_link_pair(int $a, int $b): bool {
    $sa = 'e' . $b;
    $sb = 'e' . $a;
    $stmt = db()->prepare(
        "SELECT id, user_id FROM jdv_engagements
          WHERE kind = 'link' AND status = 'visible'
            AND ((event_id = ? AND ukey = ?) OR (event_id = ? AND ukey = ?))");
    $stmt->bind_param('isis', $a, $sa, $b, $sb);
    $rows = fetch_all($stmt);
    $ids = array_map('intval', array_column($rows, 'id'));
    $decisions = jdv_decisions_for($ids);
    $voters = jdv_voters_for($ids);
    $users = [];
    $accepted = false;
    foreach ($rows as $r) {
        $id = (int)$r['id'];
        $d = $decisions[$id]['decision'] ?? null;
        if ($d === 'reject') continue;
        if ($d === 'accept') $accepted = true;
        $users[(int)$r['user_id']] = true;
        foreach ($voters[$id] ?? [] as $v) $users[$v] = true;
    }
    $support = array_sum(jdv_weights(array_keys($users)));
    $passes = $accepted || $support >= JDV_RULES['link']['min_weight'];
    if ($passes) {
        $by = $accepted ? 1 : 0;
        $up = db()->prepare("INSERT INTO jdv_event_links (a_id, b_id, support, by_admin) VALUES (?, ?, ?, ?)
                             ON DUPLICATE KEY UPDATE support = VALUES(support), by_admin = VALUES(by_admin)");
        $up->bind_param('iidi', $a, $b, $support, $by);
        $up->execute();
        $up->close();
        foreach ($rows as $r) {
            if (($decisions[(int)$r['id']]['decision'] ?? null) === 'reject') continue;
            jdv_award((int)$r['user_id'], 'link', $a, (int)$r['id'], 'applied', JDV_RULES['link']['applied_bonus'], false);
        }
    } else {
        $del = db()->prepare("DELETE FROM jdv_event_links WHERE a_id = ? AND b_id = ?");
        $del->bind_param('ii', $a, $b);
        $del->execute();
        $del->close();
    }
    return $passes;
}

/** Recompute the pair a link engagement belongs to. */
function jdv_apply_link_for(int $engagementId): void {
    $stmt = db()->prepare("SELECT event_id, extra FROM jdv_engagements WHERE id = ? AND kind = 'link'");
    $stmt->bind_param('i', $engagementId);
    $r = fetch_one($stmt);
    if ($r === null) return;
    $t = (int)((json_decode((string)$r['extra'], true) ?: [])['target_id'] ?? 0);
    if ($t < 1) return;
    [$a, $b] = jdv_link_pair((int)$r['event_id'], $t);
    jdv_apply_link_pair($a, $b);
}

/** proposals' `links`: the story links proposed from or to this event. */
function jdv_link_proposals(?array $user, int $eventId): array {
    $uid = $user === null ? 0 : (int)$user['id'];
    $ukey = 'e' . $eventId;
    $stmt = db()->prepare(
        "SELECT g.id, g.user_id, g.event_id, g.body, g.extra, DATE_FORMAT(g.created_at, '%Y-%m-%dT%H:%i:%sZ') AS created_at,
                p.alias, u.display_name,
                (SELECT v.value FROM jdv_votes v WHERE v.engagement_id = g.id AND v.user_id = ?) AS my_vote
           FROM jdv_engagements g JOIN users u ON u.id = g.user_id LEFT JOIN jdv_profiles p ON p.user_id = g.user_id
          WHERE g.kind = 'link' AND g.status = 'visible' AND (g.event_id = ? OR g.ukey = ?) ORDER BY g.id");
    $stmt->bind_param('iis', $uid, $eventId, $ukey);
    $rows = fetch_all($stmt);
    $ids = array_map('intval', array_column($rows, 'id'));
    $decisions = jdv_decisions_for($ids);
    $voters = jdv_voters_for($ids);
    $others = [];
    foreach ($rows as $r) {
        $t = (int)((json_decode((string)$r['extra'], true) ?: [])['target_id'] ?? 0);
        $others[(int)$r['id']] = (int)$r['event_id'] === $eventId ? $t : (int)$r['event_id'];
    }
    $items = jdv_thread_items(array_values(array_unique(array_values($others))), $user, false);
    $byId = [];
    foreach ($items as $i) $byId[$i['id']] = $i;
    $passed = [];
    if ($others !== []) {
        $ph = jdv_placeholders(count($others));
        $l = db()->prepare("SELECT a_id, b_id FROM jdv_event_links WHERE (a_id = ? AND b_id IN ($ph)) OR (b_id = ? AND a_id IN ($ph))");
        $o = array_values($others);
        jdv_bind($l, 'i' . str_repeat('i', count($o)) . 'i' . str_repeat('i', count($o)), array_merge([$eventId], $o, [$eventId], $o));
        foreach (fetch_all($l) as $p) $passed[(int)$p['a_id'] === $eventId ? (int)$p['b_id'] : (int)$p['a_id']] = true;
    }
    // Support per pair: proposers + voters, each once.
    $pairUsers = [];
    foreach ($rows as $r) {
        $id = (int)$r['id'];
        if (($decisions[$id]['decision'] ?? null) === 'reject') continue;
        $o = $others[$id];
        $pairUsers[$o][(int)$r['user_id']] = true;
        foreach ($voters[$id] ?? [] as $v) $pairUsers[$o][$v] = true;
    }
    $all = [];
    foreach ($pairUsers as $us) foreach (array_keys($us) as $u) $all[$u] = true;
    $w = jdv_weights(array_keys($all));
    $out = [];
    foreach ($rows as $r) {
        $id = (int)$r['id'];
        $o = $others[$id];
        if (!isset($byId[$o])) continue;  // the other event is gone or gated
        $s = 0.0;
        foreach (array_keys($pairUsers[$o] ?? []) as $u) $s += $w[$u] ?? 0.0;
        $out[] = [
            'id' => $id, 'event' => $byId[$o], 'note' => $r['body'],
            'author' => jdv_public_name($r['alias'], $r['display_name']),
            'mine' => (int)$r['user_id'] === $uid,
            'my_vote' => $r['my_vote'] === null ? null : (int)$r['my_vote'] === 1,
            'support' => round($s, 2), 'needed' => JDV_RULES['link']['min_weight'],
            'shown' => isset($passed[$o]), 'decision' => $decisions[$id]['decision'] ?? null,
            'created_at' => $r['created_at'],
        ];
    }
    return $out;
}

// ---- threads ----------------------------------------------------------------

/** Visible, dated, allowed events by id, as thread items in time order. */
function jdv_thread_items(array $ids, ?array $user, bool $datedOnly = true): array {
    if ($ids === []) return [];
    $sections = jdv_allowed_sections($user);
    $stmt = db()->prepare(
        "SELECT id, category, section, title, date_display_year, date_precision, date_calendar, jdn, hijri_year
           FROM jdv_events
          WHERE id IN (" . jdv_placeholders(count($ids)) . ")
            AND status IN (" . jdv_placeholders(count(EVENT_STATUSES_VISIBLE)) . ")
            AND section IN (" . jdv_placeholders(count($sections)) . ")"
            . ($datedOnly ? " AND jdn IS NOT NULL AND recurring = 0" : "") . "
          ORDER BY jdn IS NULL, jdn, id");
    jdv_bind($stmt, str_repeat('i', count($ids)) . str_repeat('s', count(EVENT_STATUSES_VISIBLE) + count($sections)),
        array_merge($ids, EVENT_STATUSES_VISIBLE, $sections));
    $out = [];
    foreach (fetch_all($stmt) as $r) {
        $out[] = ['id' => (int)$r['id'], 'category' => $r['category'], 'section' => $r['section'],
                  'title' => $r['title'], 'year' => jdv_int_or_null($r['date_display_year']),
                  'hijri_year' => jdv_int_or_null($r['hijri_year']),
                  'precision' => $r['date_precision'], 'jdn' => jdv_int_or_null($r['jdn'])];
    }
    return $out;
}

/** Event ids in a topic's or a person's thread (capped). */
function jdv_thread_member_ids(string $kind, int $id): array {
    $sql = [
        'topic' => "SELECT event_id FROM jdv_event_topics WHERE topic_id = ? LIMIT ?",
        'source' => "SELECT event_id FROM jdv_event_source_threads WHERE thread_id = ? LIMIT ?",
    ][$kind] ?? "SELECT DISTINCT event_id FROM jdv_event_people WHERE person_id = ? LIMIT ?";
    $stmt = db()->prepare($sql);
    $lim = jdv_thread_cap($kind) + 1;
    $stmt->bind_param('ii', $id, $lim);
    return array_map(function ($r) { return (int)$r['event_id']; }, fetch_all($stmt));
}

/** Every event reachable from $eventId through passed story links (≤ THREAD_MAX). */
function jdv_linked_component(int $eventId): array {
    $seen = [$eventId => true];
    $frontier = [$eventId];
    while ($frontier !== [] && count($seen) < THREAD_MAX) {
        $ph = jdv_placeholders(count($frontier));
        $stmt = db()->prepare("SELECT a_id, b_id FROM jdv_event_links WHERE a_id IN ($ph) OR b_id IN ($ph)");
        jdv_bind($stmt, str_repeat('i', 2 * count($frontier)), array_merge($frontier, $frontier));
        $next = [];
        foreach (fetch_all($stmt) as $r) {
            foreach ([(int)$r['a_id'], (int)$r['b_id']] as $x) {
                if (!isset($seen[$x])) { $seen[$x] = true; $next[] = $x; }
            }
        }
        $frontier = $next;
    }
    return array_keys($seen);
}

/** Most events a thread of this kind may have and still be one (a book's can be long). */
function jdv_thread_cap(string $kind): int {
    return $kind === 'source' ? SOURCE_THREAD_MAX : THREAD_TOO_BROAD;
}

/** One thread as the app shows it: title, total, and this event's place in it. */
function jdv_thread(string $kind, int $id, string $title, ?string $subtitle, array $memberIds, int $eventId,
                    ?array $user, int $perSide): ?array {
    if (count($memberIds) < 2 || count($memberIds) > jdv_thread_cap($kind)) return null;
    $items = jdv_thread_items($memberIds, $user);
    $pos = null;
    foreach ($items as $i => $it) if ($it['id'] === $eventId) { $pos = $i; break; }
    if ($pos === null || count($items) < 2) return null;
    $from = max(0, $pos - $perSide);
    return [
        'kind' => $kind, 'id' => $id, 'title' => $title, 'subtitle' => $subtitle,
        'total' => count($items), 'position' => $pos,
        'offset' => $from, 'events' => array_slice($items, $from, $pos - $from + $perSide + 1),
    ];
}

/**
 * op chronology {event_id, per_side ≤ 10}: the threads this event is part
 * of, readers' story first, then topics (the narrower first), then people,
 * each with this event's position and its neighbours in time.
 */
function jdv_chronology(?array $user, int $eventId, int $perSide, bool $withSources = false): array {
    $ev = event_by_id($eventId, $user);
    if ($ev === null) fail(404, 'not_found');
    $threads = [];
    if ($ev['date']['jdn'] !== null && !$ev['date']['recurring']) {
        $linked = jdv_linked_component($eventId);
        $t = jdv_thread('readers', $eventId, 'Linked by readers', null, $linked, $eventId, $user, $perSide);
        if ($t !== null) $threads[] = $t;

        $stmt = db()->prepare(
            "SELECT t.id, t.title, t.description, COUNT(*) AS n
               FROM jdv_event_topics et JOIN jdv_topics t ON t.id = et.topic_id
               JOIN jdv_event_topics o ON o.topic_id = t.id
              WHERE et.event_id = ? GROUP BY t.id, t.title, t.description ORDER BY n, t.id");
        $stmt->bind_param('i', $eventId);
        foreach (fetch_all($stmt) as $r) {
            $t = jdv_thread('topic', (int)$r['id'], $r['title'], $r['description'],
                            jdv_thread_member_ids('topic', (int)$r['id']), $eventId, $user, $perSide);
            if ($t !== null) $threads[] = $t;
        }
        // The books it comes from: for the Fatimid section, its main chronology.
        // Only for apps that know the kind (older ones would open it as a topic).
        $stmt = !$withSources ? null : db()->prepare(
            "SELECT st.id, st.title, st.original, st.author
               FROM jdv_event_source_threads est JOIN jdv_source_threads st ON st.id = est.thread_id
              WHERE est.event_id = ? ORDER BY st.id");
        if ($stmt !== null) $stmt->bind_param('i', $eventId);
        foreach ($stmt === null ? [] : fetch_all($stmt) as $r) {
            $t = jdv_thread('source', (int)$r['id'], $r['title'], jdv_source_subtitle($r),
                            jdv_thread_member_ids('source', (int)$r['id']), $eventId, $user, $perSide);
            if ($t !== null) $threads[] = $t;
        }
        foreach ($ev['people'] as $p) {
            $t = jdv_thread('person', (int)$p['id'], $p['name'], $p['description'],
                            jdv_thread_member_ids('person', (int)$p['id']), $eventId, $user, $perSide);
            if ($t !== null) $threads[] = $t;
        }
    }
    return ['event_id' => $eventId, 'threads' => $threads];
}

/** "عيون الأخبار · al-Qadi al-Numan": what a source thread's title leaves out. */
function jdv_source_subtitle(array $r): ?string {
    $s = implode(' · ', array_filter([$r['original'] ?? null, $r['author'] ?? null]));
    return $s === '' ? null : $s;
}

/**
 * op thread {kind: topic|person|readers|source, id, around?}: the thread in
 * time order, for stepping Earlier / Later. One longer than THREAD_MAX
 * comes as the THREAD_MAX events around event `around` (`offset` says
 * where they start). For readers, id is an event in the story.
 */
function jdv_thread_full(?array $user, string $kind, int $id, int $around = 0): array {
    if ($kind === 'readers') {
        if (event_by_id($id, $user) === null) fail(404, 'not_found');
        $members = jdv_linked_component($id);
        $title = 'Linked by readers';
        $subtitle = null;
    } elseif ($kind === 'topic') {
        $stmt = db()->prepare("SELECT title, description FROM jdv_topics WHERE id = ?");
        $stmt->bind_param('i', $id);
        $t = fetch_one($stmt);
        if ($t === null) fail(404, 'not_found');
        $members = jdv_thread_member_ids('topic', $id);
        [$title, $subtitle] = [$t['title'], $t['description']];
    } elseif ($kind === 'source') {
        $stmt = db()->prepare("SELECT title, original, author FROM jdv_source_threads WHERE id = ?");
        $stmt->bind_param('i', $id);
        $t = fetch_one($stmt);
        if ($t === null) fail(404, 'not_found');
        $members = jdv_thread_member_ids('source', $id);
        [$title, $subtitle] = [$t['title'], jdv_source_subtitle($t)];
    } else {
        $stmt = db()->prepare("SELECT name, description FROM jdv_people WHERE id = ?");
        $stmt->bind_param('i', $id);
        $p = fetch_one($stmt);
        if ($p === null) fail(404, 'not_found');
        $members = jdv_thread_member_ids('person', $id);
        [$title, $subtitle] = [$p['name'], $p['description']];
    }
    $items = count($members) > jdv_thread_cap($kind) ? [] : jdv_thread_items($members, $user);
    $from = 0;
    if (count($items) > THREAD_MAX && $around > 0) {
        foreach ($items as $i => $it) {
            if ($it['id'] === $around) { $from = $i - intdiv(THREAD_MAX, 2); break; }
        }
        $from = max(0, min($from, count($items) - THREAD_MAX));
    }
    return ['kind' => $kind, 'id' => $id, 'title' => $title, 'subtitle' => $subtitle,
            'total' => count($items), 'offset' => $from, 'events' => array_slice($items, $from, THREAD_MAX),
            'truncated' => count($items) > THREAD_MAX];
}

/**
 * op nearby {event_id, step: -1|0|1, limit}: other events close in time,
 * to link into a story quickly. A day-precise event gives the day before,
 * the same day or the day after (by JDN, so either calendar); anything
 * less precise gives the year before / same / after, counted in the
 * calendar it was recorded in. Most relevant first.
 */
function jdv_nearby(?array $user, int $eventId, int $step, int $limit): array {
    $ev = event_by_id($eventId, $user);
    if ($ev === null) fail(404, 'not_found');
    $d = $ev['date'];
    if ($d['jdn'] === null || $d['recurring']) return ['unit' => null, 'events' => []];
    $sections = jdv_allowed_sections($user);
    $where = "e.id <> ? AND e.recurring = 0 AND e.jdn IS NOT NULL
              AND e.status IN (" . jdv_placeholders(count(EVENT_STATUSES_VISIBLE)) . ")
              AND e.section IN (" . jdv_placeholders(count($sections)) . ")";
    if ($d['precision'] === 'day') {
        $unit = 'day';
        $cond = 'e.jdn = ?';
        $val = (int)$d['jdn'] + $step;
    } elseif ($d['calendar_origin'] === 'hijri' && $d['hijri'] !== null) {
        $unit = 'year';
        $cond = 'e.hijri_year = ?';
        $val = (int)$d['hijri']['y'] + $step;
    } else {
        $unit = 'year';
        $cond = 'e.date_year = ?';
        $val = (int)$d['year'] + $step;
    }
    $stmt = db()->prepare("SELECT e.id FROM jdv_events e WHERE $where AND $cond
                            ORDER BY e.relevance_score DESC, e.id LIMIT ?");
    jdv_bind($stmt, 'i' . str_repeat('s', count(EVENT_STATUSES_VISIBLE) + count($sections)) . 'ii',
        array_merge([$eventId], EVENT_STATUSES_VISIBLE, $sections, [$val, $limit]));
    $ids = array_map(function ($r) { return (int)$r['id']; }, fetch_all($stmt));
    return ['unit' => $unit, 'events' => jdv_thread_items($ids, $user)];
}

/** Admin list: readers' story links, newest first, with both events and whether they show. */
function jdv_admin_links(int $offset): array {
    $stmt = db()->prepare(
        "SELECT g.id, g.event_id, g.extra, g.body, DATE_FORMAT(g.created_at, '%Y-%m-%d %H:%i') AS created_at,
                p.alias, u.display_name, d.decision
           FROM jdv_engagements g JOIN users u ON u.id = g.user_id
           LEFT JOIN jdv_profiles p ON p.user_id = g.user_id
           LEFT JOIN jdv_decisions d ON d.engagement_id = g.id
          WHERE g.kind = 'link' AND g.status = 'visible' ORDER BY g.id DESC LIMIT ? OFFSET ?");
    $lim = ADMIN_PAGE;
    $stmt->bind_param('ii', $lim, $offset);
    $rows = fetch_all($stmt);
    $ids = [];
    foreach ($rows as &$r) {
        $r['target_id'] = (int)((json_decode((string)$r['extra'], true) ?: [])['target_id'] ?? 0);
        $ids[] = (int)$r['event_id'];
        $ids[] = $r['target_id'];
    }
    unset($r);
    $titles = [];
    if ($ids !== []) {
        $ids = array_values(array_unique($ids));
        $t = db()->prepare("SELECT id, title, date_display_year FROM jdv_events WHERE id IN (" . jdv_placeholders(count($ids)) . ")");
        jdv_bind($t, str_repeat('i', count($ids)), $ids);
        foreach (fetch_all($t) as $e) $titles[(int)$e['id']] = $e;
    }
    foreach ($rows as &$r) {
        [$a, $b] = jdv_link_pair((int)$r['event_id'], $r['target_id']);
        $l = db()->prepare("SELECT support, by_admin FROM jdv_event_links WHERE a_id = ? AND b_id = ?");
        $l->bind_param('ii', $a, $b);
        $r['link'] = fetch_one($l);
        $r['from'] = $titles[(int)$r['event_id']] ?? null;
        $r['to'] = $titles[$r['target_id']] ?? null;
        $r['author'] = jdv_public_name($r['alias'], $r['display_name']);
    }
    unset($r);
    return $rows;
}
