<?php
// Jadavil admin: the seed queue (candidates not yet published).
declare(strict_types=1);
require_once __DIR__ . '/_jadavil_admin.php';
require_once __DIR__ . '/_jadavil_admin_layout.php';

$actor = jdv_admin_actor();
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    jdv_csrf_check();
    $action = (string)($_POST['action'] ?? '');
    if ($action === 'place') {
        $ok = jdv_admin_set_place($actor, (int)($_POST['id'] ?? 0), (string)($_POST['place_name'] ?? ''),
                                  (string)($_POST['place_country'] ?? ''), (string)($_POST['place_area'] ?? ''));
        jdv_flash($ok ? 'ok' : 'err', $ok ? 'Place saved.' : 'Place not saved: a name is needed.');
    } else {
        $ids = jdv_post_ids();
        [$done, $skipped] = jdv_admin_candidate_action($actor, $action, $ids, (string)($_POST['note'] ?? ''));
        $verb = ['publish' => 'Published', 'publish_verified' => 'Published as verified', 'reject' => 'Rejected'][$action] ?? 'Did';
        jdv_flash($done > 0 ? 'ok' : 'err', "$verb $done." . ($skipped ? " Skipped $skipped (no usable date, or already handled)." : ''));
    }
    jdv_redirect('jadavil_candidates.php');
}

$f = [
    'category' => (string)($_GET['category'] ?? ''),
    'origin' => (string)($_GET['origin'] ?? ''),
    'month' => (int)($_GET['month'] ?? 0),
    'day' => (int)($_GET['day'] ?? 0),
    'place' => (string)($_GET['place'] ?? ''),
    'max_confidence' => (string)($_GET['max_confidence'] ?? ''),
    'q' => trim((string)($_GET['q'] ?? '')),
];
$offset = max(0, (int)($_GET['o'] ?? 0));
$res = jdv_admin_candidates($f, $offset);
jdv_admin_head('Seed queue', 'candidates');
?>
<h2>Seed queue <span class="pill"><?= number_format($res['total']) ?></span></h2>
<p class="muted">Readers' submissions waiting: <a href="?origin=reader"><?= number_format(jdv_admin_counts()['candidates_reader']) ?></a>.
  Publishing one pays its author <?= (int)POINT_RULES['submit']['bonus'] ?> points.</p>
<p class="muted">Rows the automatic publish left out: low confidence or no place. Publish sends them to readers as
  <em>pending</em> (the community verifies them); <em>verified</em> skips that.</p>
<form method="get" class="toolbar">
  <select name="category"><option value="">All kinds</option>
    <?php foreach (['event' => 'Events', 'birth' => 'Births', 'death' => 'Deaths', 'observance' => 'Observances'] as $k => $l): ?>
      <option value="<?= $k ?>" <?= $f['category'] === $k ? 'selected' : '' ?>><?= $l ?></option>
    <?php endforeach; ?></select>
  <label>Month <input type="number" name="month" min="1" max="12" value="<?= $f['month'] ?: '' ?>" style="width:60px"></label>
  <label>Day <input type="number" name="day" min="1" max="31" value="<?= $f['day'] ?: '' ?>" style="width:60px"></label>
  <select name="origin">
    <option value="">All sources</option>
    <option value="reader" <?= $f['origin'] === 'reader' ? 'selected' : '' ?>>Readers' submissions</option>
    <option value="seed" <?= $f['origin'] === 'seed' ? 'selected' : '' ?>>Wikipedia seed</option>
    <option value="document" <?= $f['origin'] === 'document' ? 'selected' : '' ?>>Parsed documents</option>
    <option value="horizons" <?= $f['origin'] === 'horizons' ? 'selected' : '' ?>>Horizons jadwal</option>
  </select>
  <select name="place">
    <option value="">Any place</option>
    <option value="missing" <?= $f['place'] === 'missing' ? 'selected' : '' ?>>No place</option>
    <option value="has" <?= $f['place'] === 'has' ? 'selected' : '' ?>>Has a place</option>
  </select>
  <label>Confidence ≤ <input type="text" name="max_confidence" value="<?= h($f['max_confidence']) ?>" style="width:50px"></label>
  <input type="text" name="q" placeholder="Title contains" value="<?= h($f['q']) ?>">
  <button class="btn">Filter</button>
</form>
<form method="post">
  <?= jdv_csrf_field() ?>
  <div class="toolbar">
    <button class="btn primary" name="action" value="publish">Publish selected</button>
    <button class="btn danger" name="action" value="reject" onclick="return confirm('Reject the selected rows?')">Reject selected</button>
    <input type="text" name="note" placeholder="Reason (shown to readers who submitted)" maxlength="500" style="min-width:260px">
    <label class="muted"><input type="checkbox" onclick="for (const b of document.querySelectorAll('input[name=&quot;ids[]&quot;]')) b.checked = this.checked"> all on this page</label>
  </div>
  <table>
    <tr><th></th><th>Date</th><th>Kind</th><th>Title</th><th>Place</th><th>Conf.</th><th>Source</th></tr>
    <?php foreach ($res['rows'] as $r):
        $src = json_decode((string)$r['sources_json'], true)[0] ?? null; ?>
      <tr>
        <td><input type="checkbox" name="ids[]" value="<?= (int)$r['id'] ?>"></td>
        <td><?= h(jdv_admin_date($r)) ?><?php if ($r['date_precision'] !== 'day'): ?> <span class="muted">(<?= h($r['date_precision']) ?>)</span><?php endif; ?><?php if ($r['date_calendar'] === 'hijri'): ?> <span class="pill">AH</span><?php endif; ?><?php if ($r['date_error']): ?><br><span class="pill removed">date: <?= h($r['date_error']) ?></span><?php endif; ?></td>
        <td><?= h($r['category']) ?><?php if ($r['origin'] === 'reader'): ?><br><span class="pill verified">reader <?= h(substr((string)$r['submitted_by'], 5)) ?></span><?php endif; ?></td>
        <td><a href="jadavil_candidate.php?id=<?= (int)$r['id'] ?>"><strong><?= h($r['title']) ?></strong></a><?php if ($r['status'] === 'verified'): ?> <span class="pill verified">checked</span><?php endif; ?><?php if ($r['summary'] !== $r['title']): ?><br><span class="muted"><?= h(mb_strimwidth($r['summary'], 0, 240, '…')) ?></span><?php endif; ?></td>
        <td><?php if ((int)$r['needs_location'] === 1): ?>
              <span class="pill disputed">no place</span>
              <a href="#" onclick="document.getElementById('place-<?= (int)$r['id'] ?>').hidden = false; return false">add</a>
            <?php else: ?><?= h(trim($r['place_name'] . ($r['place_country'] && $r['place_country'] !== $r['place_name'] ? ', ' . $r['place_country'] : ''))) ?><?php endif; ?></td>
        <td><?= h(number_format((float)$r['confidence'], 2)) ?></td>
        <td class="muted"><?php if ($src && !empty($src['url'])): ?><a href="<?= h($src['url']) ?>" target="_blank" rel="noopener"><?= h($src['title'] ?? 'source') ?></a><?php endif; ?></td>
      </tr>
    <?php endforeach; ?>
  </table>
</form>
<?php foreach ($res['rows'] as $r): if ((int)$r['needs_location'] !== 1) continue; ?>
  <form method="post" id="place-<?= (int)$r['id'] ?>" class="toolbar card" hidden>
    <?= jdv_csrf_field() ?><input type="hidden" name="action" value="place"><input type="hidden" name="id" value="<?= (int)$r['id'] ?>">
    <strong>Place for “<?= h(mb_strimwidth($r['title'], 0, 60, '…')) ?>”</strong>
    <input type="text" name="place_name" placeholder="Place (city, site…)" required>
    <input type="text" name="place_area" placeholder="Area (optional)">
    <input type="text" name="place_country" placeholder="Country">
    <button class="btn primary">Save place</button>
  </form>
<?php endforeach; ?>
<?= jdv_pager($offset, count($res['rows']), $res['total']) ?>
<?php jdv_admin_foot();
