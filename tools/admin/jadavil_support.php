<?php
// Jadavil admin: support purchases, and Play refunds (points taken back).
declare(strict_types=1);
require_once __DIR__ . '/_jadavil_admin.php';
require_once __DIR__ . '/_jadavil_admin_layout.php';

$actor = jdv_admin_actor();
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    jdv_csrf_check();
    if (!jdv_play_ready()) {
        jdv_flash('err', 'The Play service account is not set in db_config.php.');
    } else {
        try {
            $r = jdv_play_refunds($actor, 30);
            jdv_flash('ok', "Checked {$r['checked']} voided purchase(s): {$r['refunded']} new refund(s), "
                . "{$r['points_taken']} point(s) taken back" . ($r['unknown'] ? ", {$r['unknown']} not ours" : '') . '.');
        } catch (PlayError $e) {
            jdv_flash('err', 'Google Play did not answer (' . $e->getMessage() . '). Try again later.');
        }
    }
    jdv_redirect('jadavil_support.php');
}
$offset = max(0, (int)($_GET['o'] ?? 0));
$sum = jdv_admin_support_summary();
$rows = jdv_admin_support_list($offset);
$money = function ($c) { return '$' . number_format(((int)$c) / 100, 2); };
$reasons = [0 => 'other', 1 => 'remorse', 2 => 'not received', 3 => 'defective', 4 => 'accidental', 5 => 'fraud',
            6 => 'friendly fraud', 7 => 'chargeback'];
jdv_admin_head('Support', 'support');
?>
<h2>Support</h2>
<p class="muted">Mode: <strong><?= h(jdv_support_mode()) ?></strong>
  <?php if (!jdv_play_ready()): ?> · Play service account not set<?php endif; ?>
  <?php if (jdv_play_allow_test()): ?> · <span class="pill disputed">test purchases earn points</span><?php endif; ?></p>
<div class="cards">
  <div class="card"><div class="muted">All time</div><div class="kpi"><?= $money($sum['all']['cents']) ?></div><div class="muted"><?= (int)$sum['all']['n'] ?> purchases · <?= (int)$sum['all']['points'] ?> points</div></div>
  <div class="card"><div class="muted">This month</div><div class="kpi"><?= $money($sum['month']['cents']) ?></div><div class="muted"><?= (int)$sum['month']['n'] ?> purchases</div></div>
  <div class="card"><div class="muted">Google Play</div><div class="kpi"><?= $money($sum['play']['cents']) ?></div><div class="muted"><?= (int)$sum['play']['n'] ?> purchases (list price, before Google's fee)</div></div>
  <div class="card"><div class="muted">Refunded</div><div class="kpi"><?= $money($sum['refunds']['cents']) ?></div><div class="muted"><?= (int)$sum['refunds']['n'] ?> purchases, points taken back</div></div>
</div>
<form method="post" class="toolbar">
  <?= jdv_csrf_field() ?>
  <button class="btn" <?= jdv_play_ready() ? '' : 'disabled' ?>>Check Play refunds (last 30 days)</button>
  <span class="muted">Also runs daily from the <em>Play refunds</em> workflow.</span>
</form>
<table>
  <tr><th>When</th><th>Reader</th><th>Tier</th><th>Paid</th><th>Points</th><th>Provider</th><th>Order</th><th></th></tr>
  <?php foreach ($rows as $r): ?>
    <tr>
      <td class="muted"><?= h($r['at']) ?></td>
      <td><a href="jadavil_readers.php?id=<?= (int)$r['user_id'] ?>"><?= h(jdv_public_name($r['alias'], $r['display_name'])) ?></a></td>
      <td><?= h(SUPPORT_TIERS[$r['tier']]['label'] ?? $r['tier']) ?></td>
      <td><?= $money($r['amount_cents']) ?></td>
      <td><?= (int)$r['points'] ?></td>
      <td><?= h($r['provider']) ?><?php if ($r['purchase_type'] !== null && (int)$r['purchase_type'] === 0): ?> <span class="pill">test</span><?php endif; ?></td>
      <td><code><?= h(mb_strimwidth((string)$r['order_id'], 0, 32, '…')) ?></code></td>
      <td><?php if ((int)$r['refunded']): ?><span class="pill disputed">refunded<?= isset($reasons[(int)$r['voided_reason']]) ? ' · ' . h($reasons[(int)$r['voided_reason']]) : '' ?></span><?php endif; ?></td>
    </tr>
  <?php endforeach; ?>
  <?php if (!$rows): ?><tr><td colspan="8" class="muted">No purchases yet.</td></tr><?php endif; ?>
</table>
<?= jdv_pager($offset, count($rows)) ?>
<?php jdv_admin_foot();
