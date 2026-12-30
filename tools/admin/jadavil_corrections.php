<?php
// Jadavil admin: readers' corrections (title, date, place) and story links.
// Accept applies a proposal whatever its support; reject keeps it out;
// clear hands the decision back to the readers.
declare(strict_types=1);
require_once __DIR__ . '/_jadavil_admin.php';
require_once __DIR__ . '/_jadavil_admin_layout.php';

$actor = jdv_admin_actor();
$tab = ($_GET['tab'] ?? '') === 'links' ? 'links' : 'corrections';
$view = in_array($_GET['view'] ?? '', ['applied', 'all'], true) ? $_GET['view'] : 'open';
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    jdv_csrf_check();
    $d = (string)($_POST['decision'] ?? '');
    $ok = jdv_decide($actor, (int)($_POST['id'] ?? 0), $d === 'clear' ? null : $d, (string)($_POST['note'] ?? ''));
    jdv_flash($ok ? 'ok' : 'err', $ok ? ($d === 'clear' ? 'Decision cleared: readers decide again.' : ucfirst($d) . 'ed.') : 'Not changed.');
    jdv_redirect('jadavil_corrections.php?tab=' . $tab . '&view=' . $view);
}
$offset = max(0, (int)($_GET['o'] ?? 0));

function jdv_decision_form(int $id, ?string $current): string {
    $o = '<form method="post" class="toolbar">' . jdv_csrf_field() . '<input type="hidden" name="id" value="' . $id . '">'
       . '<select name="decision"><option value="accept">Accept (apply)</option><option value="reject">Reject</option>'
       . ($current !== null ? '<option value="clear">Clear decision</option>' : '') . '</select>'
       . '<input type="text" name="note" placeholder="Note" maxlength="500"><button class="btn">Set</button></form>';
    return $o;
}

jdv_admin_head('Corrections', 'corrections');
?>
<h2>Corrections</h2>
<div class="toolbar">
  <a class="btn <?= $tab === 'corrections' ? 'primary' : '' ?>" href="?tab=corrections">Corrections</a>
  <a class="btn <?= $tab === 'links' ? 'primary' : '' ?>" href="?tab=links">Story links</a>
</div>
<?php if ($tab === 'corrections'): $rows = jdv_admin_corrections($view, $offset); ?>
<div class="toolbar">
  <?php foreach (['open' => 'Not applied yet', 'applied' => 'Applied', 'all' => 'All'] as $k => $l): ?>
    <a class="btn <?= $view === $k ? 'primary' : '' ?>" href="?tab=corrections&view=<?= $k ?>"><?= $l ?></a>
  <?php endforeach; ?>
</div>
<p class="muted">A correction is applied to the event once everyone behind the same value weighs
  <?= h(JDV_RULES['correction']['min_weight']) ?>; the event keeps its original, which comes back when it stops passing.
  Accept applies one now; reject keeps it out for good (until cleared).</p>
<table>
  <tr><th>Event</th><th>Field</th><th>Proposed</th><th>Source / note</th><th>By</th><th>Support</th><th>Decision</th></tr>
  <?php foreach ($rows as $e): foreach ($e['proposals'] as $i => $p): ?>
    <tr>
      <?php if ($i === 0): ?><td rowspan="<?= count($e['proposals']) ?>"><strong><?= h($e['title']) ?></strong><br>
        <span class="muted">#<?= (int)$e['id'] ?> · <?= h(jdv_admin_date($e)) ?> · <?= h($e['category']) ?></span></td><?php endif; ?>
      <td><?= h($p['field']) ?></td>
      <td><?= h(jdv_correction_text($p['field'], $p['value'])) ?><?php if ($p['applied']): ?> <span class="pill verified">applied</span><?php endif; ?></td>
      <td><?= h($p['source']['title'] ?? '') ?><?php if (!empty($p['source']['url'])): ?> <a href="<?= h($p['source']['url']) ?>" rel="noopener">link</a><?php endif; ?>
        <?php if ($p['note']): ?><br><span class="muted"><?= h($p['note']) ?></span><?php endif; ?></td>
      <td><?= h($p['author']) ?><br><span class="muted"><?= h($p['created_at']) ?></span></td>
      <td><?= h($p['support']) ?> / <?= h($p['needed']) ?></td>
      <td><?php if ($p['decision']): ?><span class="pill"><?= h($p['decision']) ?>ed</span><?php endif; ?>
        <?= jdv_decision_form((int)$p['id'], $p['decision']) ?></td>
    </tr>
  <?php endforeach; endforeach; ?>
  <?php if (!$rows): ?><tr><td colspan="7" class="muted">Nothing here.</td></tr><?php endif; ?>
</table>
<?= jdv_pager($offset, count($rows)) ?>
<?php else: $rows = jdv_admin_links($offset); ?>
<p class="muted">Readers link events that are part of the same story; a link shows in both events' chronology once it weighs
  <?= h(JDV_RULES['link']['min_weight']) ?>, or when accepted here.</p>
<table>
  <tr><th>From</th><th>To</th><th>By</th><th>Shown</th><th>Decision</th></tr>
  <?php foreach ($rows as $r): ?>
    <tr>
      <td><?= h($r['from']['title'] ?? '?') ?> <span class="muted">#<?= (int)$r['event_id'] ?></span></td>
      <td><?= h($r['to']['title'] ?? '?') ?> <span class="muted">#<?= (int)$r['target_id'] ?></span></td>
      <td><?= h($r['author']) ?><br><span class="muted"><?= h($r['created_at']) ?></span><?php if ($r['body']): ?><br><?= h($r['body']) ?><?php endif; ?></td>
      <td><?= $r['link'] ? 'yes (' . h($r['link']['support']) . ')' : 'no' ?></td>
      <td><?php if ($r['decision']): ?><span class="pill"><?= h($r['decision']) ?>ed</span><?php endif; ?>
        <?= jdv_decision_form((int)$r['id'], $r['decision']) ?></td>
    </tr>
  <?php endforeach; ?>
  <?php if (!$rows): ?><tr><td colspan="5" class="muted">No story links yet.</td></tr><?php endif; ?>
</table>
<?= jdv_pager($offset, count($rows)) ?>
<?php endif; ?>
<?php jdv_admin_foot();
