<?php
// Jadavil admin: readers' corrections (title, date, place, people) and story
// links. Accept applies a proposal whatever its support; reject keeps it out;
// clear hands the decision back to the readers. Edit fixes a proposal's
// spelling first (a title, or a person / place suggested new).
declare(strict_types=1);
require_once __DIR__ . '/_jadavil_admin.php';
require_once __DIR__ . '/_jadavil_admin_layout.php';

$actor = jdv_admin_actor();
$tab = ($_GET['tab'] ?? '') === 'links' ? 'links' : 'corrections';
$view = in_array($_GET['view'] ?? '', ['applied', 'all'], true) ? $_GET['view'] : 'open';
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    jdv_csrf_check();
    if (($_POST['action'] ?? '') === 'edit') {
        $err = jdv_admin_edit_proposal($actor, (int)($_POST['id'] ?? 0), $_POST);
        $why = ['same_value' => 'That is what the event says already (or the person is on it already).',
                'duplicate' => 'This reader already proposed that value: reject this one instead.',
                'picked' => 'This one was picked from Jadavil, not typed: reject it instead.',
                'not_editable' => 'Only titles and new people or places can be edited.'];
        jdv_flash($err === null ? 'ok' : 'err', $err === null ? 'Proposal edited.'
            : ($why[$err] ?? 'Not changed (' . $err . ').'));
        jdv_redirect('jadavil_corrections.php?tab=' . $tab . '&view=' . $view);
    }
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

/** Edit form for a proposal whose text an editor may fix, or ''. */
function jdv_proposal_edit_form(array $p): string {
    $v = $p['value'];
    $in = function (string $name, string $label, ?string $val, int $max) {
        return '<label>' . h($label) . ' <input type="text" name="' . $name . '" value="' . h((string)$val)
            . '" maxlength="' . $max . '"></label> ';
    };
    if ($p['field'] === 'title') {
        $fields = $in('title', 'Title', $v['title'] ?? '', 255);
    } elseif ($p['field'] === 'person' && !isset($v['person_id'])) {
        $fields = $in('name', 'Name', $v['name'] ?? '', 255) . $in('description', 'Who', $v['description'] ?? '', 500);
    } elseif ($p['field'] === 'place' && !isset($v['place_id'])) {
        $fields = $in('name', 'Place', $v['name'] ?? '', 255) . $in('country', 'Country', $v['country'] ?? '', 128)
            . $in('area', 'Area', $v['area'] ?? '', 255);
    } else {
        return '';
    }
    return '<details><summary>Edit</summary><form method="post" class="toolbar">' . jdv_csrf_field()
        . '<input type="hidden" name="action" value="edit"><input type="hidden" name="id" value="' . (int)$p['id'] . '">'
        . $fields . '<button class="btn">Save</button></form></details>';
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
  Accept applies one now; reject keeps it out for good (until cleared). <em>Edit</em> fixes the spelling of a title,
  or of a person or place suggested new, before you decide: it stays the reader's proposal, with its support.</p>
<table>
  <tr><th>Event</th><th>Field</th><th>Proposed</th><th>Source / note</th><th>By</th><th>Support</th><th>Decision</th></tr>
  <?php foreach ($rows as $e): foreach ($e['proposals'] as $i => $p): ?>
    <tr>
      <?php if ($i === 0): ?><td rowspan="<?= count($e['proposals']) ?>"><strong><?= h($e['title']) ?></strong><br>
        <span class="muted">#<?= (int)$e['id'] ?> · <?= h(jdv_admin_date($e)) ?> · <?= h($e['category']) ?></span></td><?php endif; ?>
      <td><?= h($p['field']) ?></td>
      <td><?= h(jdv_correction_text($p['field'], $p['value'])) ?><?php if ($p['applied']): ?> <span class="pill verified">applied</span><?php endif; ?>
        <?= jdv_proposal_edit_form($p) ?></td>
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
