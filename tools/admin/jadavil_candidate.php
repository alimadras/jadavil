<?php
// Jadavil admin: check one waiting row against its source and correct it.
declare(strict_types=1);
require_once __DIR__ . '/_jadavil_admin.php';
require_once __DIR__ . '/_jadavil_admin_layout.php';

$actor = jdv_admin_actor();
$id = (int)($_GET['id'] ?? 0);
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    jdv_csrf_check();
    $action = (string)($_POST['action'] ?? 'save');
    if ($action === 'reject') {
        [$n] = jdv_admin_candidate_action($actor, 'reject', [$id], (string)($_POST['note'] ?? ''));
        jdv_flash($n ? 'ok' : 'err', $n ? 'Rejected.' : 'Not changed.');
        header('Location: jadavil_candidates.php', true, 303);
        exit;
    }
    $err = jdv_admin_update_candidate($actor, $id, $_POST);
    if ($err !== null) {
        jdv_flash('err', $err);
        jdv_redirect('jadavil_candidate.php');
    }
    if ($action === 'publish') {
        [$n] = jdv_admin_candidate_action($actor, 'publish', [$id]);
        jdv_flash($n ? 'ok' : 'err', $n ? 'Saved and published.' : 'Saved, but it could not be published.');
        header('Location: jadavil_candidates.php', true, 303);
        exit;
    }
    jdv_flash('ok', 'Saved as checked.');
    jdv_redirect('jadavil_candidate.php');
}

$c = jdv_admin_candidate($id);
jdv_admin_head('Check a row', 'candidates');
if ($c === null) {
    echo '<div class="flash err">No such row.</div>';
    jdv_admin_foot();
    exit;
}
$waiting = in_array($c['status'], ['new', 'verified'], true);
$sources = json_decode((string)$c['sources_json'], true) ?: [];
$people = json_decode((string)$c['people_json'], true) ?: [];
$dups = jdv_admin_possible_duplicates($c);
// The date as written in its own calendar.
if ($c['jdn'] !== null && $c['date_calendar'] === 'hijri') {
    $cy = (int)$c['hijri_year']; $cm = (int)$c['hijri_month']; $cd = (int)$c['hijri_day'];
} else {
    $cy = (int)$c['date_year']; $cm = (int)$c['date_month']; $cd = (int)$c['date_day'];
}
$cyWritten = $cy <= 0 ? $cy - 1 : $cy;
$monthsW = ['January','February','March','April','May','June','July','August','September','October','November','December'];
$monthsH = ['Moharram','Safar','Rabi al-Awwal','Rabi al-Aakhar','Jumada al-Ula','Jumada al-Ukhra','Rajab','Shabaan','Ramadaan','Shawwal','Zilqadah','Zilhaj'];
?>
<h2>Check a row <span class="pill"><?= h($c['origin']) ?></span> <span class="pill <?= $c['status'] === 'verified' ? 'verified' : '' ?>"><?= h($c['status']) ?></span></h2>
<p class="muted"><?= h($c['external_id']) ?> · confidence <?= h(number_format((float)$c['confidence'], 2)) ?>
  <?php if ($c['date_error']): ?> · <span class="pill disputed">date: <?= h($c['date_error']) ?></span><?php endif; ?></p>

<div class="cards" style="grid-template-columns: 1fr 1fr">
  <div class="card">
    <strong>Source</strong>
    <?php foreach ($sources as $s): ?>
      <p><?= h($s['title'] ?? '') ?><?php if (!empty($s['page'])): ?> <span class="muted">· <?= h($s['page']) ?></span><?php endif; ?>
        <?php if (!empty($s['url'])): ?><br><a href="<?= h($s['url']) ?>" target="_blank" rel="noopener"><?= h($s['url']) ?></a><?php endif; ?></p>
      <?php if (!empty($s['quote'])): ?><blockquote style="margin:0 0 10px; padding:8px 12px; background:#f7f2e4; border-left:3px solid var(--gold)"><?= nl2br(h($s['quote'])) ?></blockquote><?php endif; ?>
    <?php endforeach; ?>
  </div>
  <div class="card">
    <strong>Possible duplicates</strong>
    <?php if (!$dups['events'] && !$dups['candidates']): ?><p class="muted">None on this day.</p><?php endif; ?>
    <?php foreach ($dups['events'] as $e): ?>
      <p>Event #<?= (int)$e['id'] ?>: <a href="jadavil_events.php?q=<?= (int)$e['id'] ?>"><?= h($e['title']) ?></a> <span class="pill <?= h($e['status']) ?>"><?= h($e['status']) ?></span></p>
    <?php endforeach; ?>
    <?php foreach ($dups['candidates'] as $d): ?>
      <p>Row <a href="?id=<?= (int)$d['id'] ?>"><?= h($d['title']) ?></a> <span class="muted">(<?= h($d['origin']) ?>, <?= h($d['status']) ?>)</span></p>
    <?php endforeach; ?>
  </div>
</div>

<?php if (!$waiting): ?>
  <div class="flash err">This row is <?= h($c['status']) ?>: it can no longer be edited here.</div>
<?php else: ?>
<form method="post" class="card" style="margin-top:12px">
  <?= jdv_csrf_field() ?>
  <p><label>Title<br><input type="text" name="title" value="<?= h($c['title']) ?>" maxlength="255" style="width:100%"></label></p>
  <p><label>What happened<br><textarea name="summary" rows="4" style="width:100%; font:inherit"><?= h($c['summary']) ?></textarea></label></p>
  <div class="toolbar">
    <label>Kind <select name="category"><?php foreach (ADMIN_CATEGORIES as $k): ?><option <?= $c['category'] === $k ? 'selected' : '' ?>><?= h($k) ?></option><?php endforeach; ?></select></label>
    <label>Section <select name="section"><option value="general">general</option><option value="fatimid" <?= $c['section'] === 'fatimid' ? 'selected' : '' ?>>fatimid</option></select></label>
  </div>
  <div class="toolbar">
    <label>Calendar <select name="calendar" id="cal">
      <option value="western">Western</option><option value="hijri" <?= $c['date_calendar'] === 'hijri' ? 'selected' : '' ?>>Hijri</option></select></label>
    <label>Day <input type="number" name="day" min="1" max="31" value="<?= $cd ?>" style="width:60px"></label>
    <label>Month <select name="month">
      <?php for ($i = 1; $i <= 12; $i++): ?><option value="<?= $i ?>" <?= $i === $cm ? 'selected' : '' ?>><?= $i ?> · <?= h($monthsW[$i - 1]) ?> / <?= h($monthsH[$i - 1]) ?></option><?php endfor; ?>
    </select></label>
    <label>Year <input type="number" name="year" value="<?= $cyWritten ?>" style="width:90px"></label>
    <label>Precision <select name="precision"><?php foreach (DATE_PRECISIONS as $p): ?><option <?= $c['date_precision'] === $p ? 'selected' : '' ?>><?= h($p) ?></option><?php endforeach; ?></select></label>
  </div>
  <p class="muted">Year as written: negative for BCE (Western) or before the Hijra. Year- or month-precision events appear on the timeline, not on a day's cards.</p>
  <div class="toolbar">
    <label>Place <input type="text" name="place_name" value="<?= h($c['place_name']) ?>"></label>
    <label>Area <input type="text" name="place_area" value="<?= h($c['place_area']) ?>"></label>
    <label>Country <input type="text" name="place_country" value="<?= h($c['place_country']) ?>"></label>
  </div>
  <p><label>People (one per line)<br><textarea name="people" rows="3" style="width:100%; font:inherit"><?= h(implode("\n", array_map(function ($p) { return is_array($p) ? (string)($p['name'] ?? '') : ''; }, $people))) ?></textarea></label></p>
  <div class="toolbar">
    <button class="btn" name="action" value="save">Save as checked</button>
    <button class="btn primary" name="action" value="publish">Save and publish</button>
    <span style="flex:1"></span>
    <input type="text" name="note" placeholder="Reason (shown to a reader who submitted it)" maxlength="500">
    <button class="btn danger" name="action" value="reject" onclick="return confirm('Reject this row?')">Reject</button>
  </div>
</form>
<?php endif; ?>
<p><a href="jadavil_candidates.php">‹ Back to the seed queue</a></p>
<?php jdv_admin_foot();
