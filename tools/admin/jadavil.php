<?php
// Jadavil admin: overview. Deploy to horizons/admin/jadavil.php.
declare(strict_types=1);
require_once __DIR__ . '/_jadavil_admin.php';
require_once __DIR__ . '/_jadavil_admin_layout.php';

$actor = jdv_admin_actor();
if ($_SERVER['REQUEST_METHOD'] === 'POST' && ($_POST['action'] ?? '') === 'fill_regions') {
    jdv_csrf_check();
    $r = jdv_admin_fill_regions($actor);
    jdv_flash('ok', "Regions filled: {$r['places']} place(s) ({$r['events']} event(s) will sync), {$r['candidates']} waiting row(s).");
    jdv_redirect('jadavil.php');
}
$c = jdv_admin_counts();
$missing = jdv_admin_missing_regions();
jdv_admin_head('Overview', 'home');
?>
<h2>Overview</h2>
<div class="cards">
  <div class="card"><div class="muted">Waiting in the seed queue</div><div class="kpi"><?= number_format($c['candidates']) ?></div>
    <div class="muted"><?= number_format($c['candidates_no_place']) ?> without a place · <a href="jadavil_candidates.php?origin=reader"><?= number_format($c['candidates_reader']) ?> from readers</a> · <a href="jadavil_candidates.php">review</a></div></div>
  <div class="card"><div class="muted">Reported comments</div><div class="kpi"><?= number_format($c['reports']) ?></div>
    <div class="muted"><a href="jadavil_reports.php">review</a></div></div>
  <div class="card"><div class="muted">Disputed events</div><div class="kpi"><?= number_format($c['disputed']) ?></div>
    <div class="muted"><?= number_format($c['overrides']) ?> overridden · <a href="jadavil_events.php">review</a></div></div>
  <div class="card"><div class="muted">Published events</div><div class="kpi"><?= number_format($c['events']) ?></div></div>
  <div class="card"><div class="muted">Readers</div><div class="kpi"><?= number_format($c['readers']) ?></div>
    <div class="muted"><?= number_format($c['engagements_today']) ?> engagements today</div></div>
</div>
<?php if ($missing['places'] || $missing['candidates']): ?>
<form method="post" class="toolbar">
  <?= jdv_csrf_field() ?>
  <input type="hidden" name="action" value="fill_regions">
  <button class="btn">Fill missing regions</button>
  <span class="muted">Places in <?= count($missing['places']) ?> countr<?= count($missing['places']) === 1 ? 'y' : 'ies' ?> and waiting rows in <?= count($missing['candidates']) ?> have a country but no region (the timeline's region filter misses them).</span>
</form>
<?php endif; ?>
<h3>Recent admin actions</h3>
<table>
  <tr><th>When</th><th>Who</th><th>Action</th><th>Target</th></tr>
  <?php foreach (jdv_admin_recent_log() as $l): ?>
    <tr><td class="muted"><?= h($l['at']) ?></td><td><?= h($l['actor']) ?></td><td><?= h($l['action']) ?></td><td><?= h($l['target']) ?></td></tr>
  <?php endforeach; ?>
</table>
<p class="muted">Signed in as <?= h($actor) ?>. Thresholds live in <code>JDV_RULES</code> (admin/_jadavil_rules.php).</p>
<?php jdv_admin_foot();
