<?php
// Seeded translations (admin op submitTranslations): a whole section
// translated at once by the seed tools, shown to readers at once and marked
// as such. A translation readers promoted (_jadavil_rules.php) wins over the
// seeded one in the same language. Deploy to horizons/admin/.
//
// Each row remembers the original it was made from (source_sha), so a
// translation is not shown once the event's title or text has changed.

declare(strict_types=1);

const TRANSLATION_BATCH_MAX = 500;

function jdv_translation_sha(string $title, string $summary): string {
    return sha1($title . "\n" . $summary);
}

/**
 * Upsert [{external_id, title, summary?, source_sha}] in $lang. Bad rows are
 * rejected one by one; re-sending is a no-op. An event whose translation
 * changed gets a new updated_at, so synced clients fetch it again.
 */
function submit_translations(array $rows, string $lang, string $by): array {
    $out = ['accepted' => 0, 'inserted' => 0, 'updated' => 0, 'unchanged' => 0, 'rejected_count' => 0, 'rejected' => []];
    $find = db()->prepare(
        "SELECT e.id, e.title, e.summary, t.title AS t_title, t.summary AS t_summary, t.source_sha
           FROM jdv_events e LEFT JOIN jdv_event_translations t ON t.event_id = e.id AND t.lang = ?
          WHERE e.external_id = ? AND e.status <> 'removed'");
    $put = db()->prepare(
        "INSERT INTO jdv_event_translations (event_id, lang, title, summary, source_sha, submitted_by)
         VALUES (?, ?, ?, ?, ?, ?)
         ON DUPLICATE KEY UPDATE title = VALUES(title), summary = VALUES(summary),
           source_sha = VALUES(source_sha), submitted_by = VALUES(submitted_by)");
    $bump = db()->prepare("UPDATE jdv_events SET updated_at = CURRENT_TIMESTAMP(3) WHERE id = ?");
    foreach ($rows as $r) {
        $ext = is_array($r) && is_string($r['external_id'] ?? null) ? $r['external_id'] : null;
        try {
            if ($ext === null) throw new EngageError('field:external_id');
            $title = jdv_clean_text($r['title'] ?? null, 'title', true, TEXT_MAX['title']);
            $summary = jdv_clean_text($r['summary'] ?? null, 'summary', false, TEXT_MAX['summary']);
            $find->bind_param('ss', $lang, $ext);
            $e = fetch_one_keep($find);
            if ($e === null) throw new EngageError('not_found');
            $sha = jdv_translation_sha($e['title'], $e['summary']);
            if (($r['source_sha'] ?? null) !== $sha) throw new EngageError('source_changed');
        } catch (EngageError $x) {
            $out['rejected_count']++;
            $out['rejected'][] = ['external_id' => $ext, 'error' => $x->getMessage()];
            continue;
        }
        $out['accepted']++;
        if ($e['source_sha'] === $sha && $e['t_title'] === $title && $e['t_summary'] === $summary) {
            $out['unchanged']++;
            continue;
        }
        $id = (int)$e['id'];
        db()->begin_transaction();
        try {
            $put->bind_param('isssss', $id, $lang, $title, $summary, $sha, $by);
            $put->execute();
            $bump->bind_param('i', $id);
            $bump->execute();
            db()->commit();
        } catch (Throwable $t) {
            db()->rollback();
            throw $t;
        }
        $out[$e['source_sha'] === null ? 'inserted' : 'updated']++;
    }
    $find->close();
    $put->close();
    $bump->close();
    return $out;
}

/** One row of a statement that is executed again later (fetch_one closes it). */
function fetch_one_keep(mysqli_stmt $stmt): ?array {
    $stmt->execute();
    $res = $stmt->get_result();
    $row = $res->fetch_assoc();
    $res->free();
    return $row ?: null;
}

/** event id => {lang: {title, summary, seeded: true}} for jdv_events $rows. */
function jdv_seeded_translations(array $rows): array {
    if ($rows === []) return [];
    $sha = [];
    foreach ($rows as $r) $sha[(int)$r['id']] = jdv_translation_sha($r['title'], $r['summary']);
    $stmt = db()->prepare("SELECT event_id, lang, title, summary, source_sha FROM jdv_event_translations
                            WHERE event_id IN (" . jdv_placeholders(count($sha)) . ")");
    jdv_bind($stmt, str_repeat('i', count($sha)), array_keys($sha));
    $out = [];
    foreach (fetch_all($stmt) as $t) {
        $id = (int)$t['event_id'];
        if ($t['source_sha'] !== $sha[$id]) continue;  // the original changed since
        $out[$id][$t['lang']] = ['title' => $t['title'], 'summary' => $t['summary'], 'seeded' => true];
    }
    return $out;
}
