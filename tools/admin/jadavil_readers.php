<?php
// Jadavil admin: find a reader, see their points, reverse spam.
declare(strict_types=1);
require_once __DIR__ . '/_jadavil_admin.php';
require_once __DIR__ . '/_jadavil_admin_layout.php';

$actor = jdv_admin_actor();
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    jdv_csrf_check();
    if (($_POST['action'] ?? '') === 'grant') {
        $uid = (int)($_POST['user_id'] ?? 0);
        $pts = (int)($_POST['points'] ?? 0);
        $gid = jdv_admin_grant($actor, $uid, $pts, (string)($_POST['note'] ?? ''));
        jdv_flash($gid !== null ? 'ok' : 'err', $gid !== null ? "Gave $pts point(s)." : 'Not given: points 1–' . GRANT_MAX . ' and a note are needed.');
        jdv_redirect('jadavil_readers.php?id=' . $uid);
    }
    [$n, $pts] = jdv_admin_reverse($actor, jdv_post_ids());
    jdv_flash($n > 0 ? 'ok' : 'err', "Reversed $n engagement(s), took back $pts point(s).");
    jdv_redirect('jadavil_readers.php');
}
$id = (int)($_GET['id'] ?? 0);
$q = trim((string)($_GET['q'] ?? ''));
jdv_admin_head('Readers', 'readers');
?>
<h2>Readers</h2>
<form method="get" class="toolbar">
  <input type="text" name="q" placeholder="Id, email, name or alias" value="<?= h($q) ?>">
  <button class="btn">Find</button>
</form>
<?php if ($q !== '' && $id === 0): $found = jdv_admin_find_readers($q); ?>
  <table>
    <tr><th>Id</th><th>Name</th><th>Email</th><th>Points</th><th>Board</th></tr>
    <?php foreach ($found as $r): ?>
      <tr><td><a href="?id=<?= (int)$r['id'] ?>"><?= (int)$r['id'] ?></a></td>
        <td><?= h($r['display_name']) ?><?= $r['alias'] ? ' <span class="muted">(' . h($r['alias']) . ')</span>' : '' ?></td>
        <td><?= h($r['email']) ?></td><td><?= (int)$r['points'] ?></td><td><?= (int)$r['leaderboard_visible'] ? 'shown' : 'hidden' ?></td></tr>
    <?php endforeach; ?>
    <?php if (!$found): ?><tr><td colspan="5" class="muted">No reader matches.</td></tr><?php endif; ?>
  </table>
<?php endif; ?>
<?php if ($id > 0): $d = jdv_admin_reader($id); if ($d === null): ?>
  <div class="flash err">No Jadavil reader <?= $id ?>.</div>
<?php else: $r = $d['reader']; ?>
  <div class="cards">
    <div class="card"><div class="muted"><?= h($r['email']) ?></div><div class="kpi"><?= h($r['display_name']) ?></div>
      <div class="muted">shown as <?= h(jdv_public_name($r['alias'], $r['display_name'])) ?> · <?= (int)$r['leaderboard_visible'] ? 'on the board' : 'hidden from the board' ?></div></div>
    <div class="card"><div class="muted">Points</div><div class="kpi"><?= (int)$r['points'] ?></div><div class="muted">weight <?= h($d['weight']) ?></div></div>
    <div class="card"><div class="muted">By kind</div>
      <?php foreach ($d['by_kind'] as $k): ?><div><?= h($k['kind']) ?>: <?= (int)$k['points'] ?> <span class="muted">(<?= (int)$k['n'] ?>)</span></div><?php endforeach; ?></div>
  </div>
  <h3>Give points for contributed data</h3>
  <p class="muted">For a book, a sheet or a list the editors used. The reader sees the note in My contributions; the points count on the leaderboard.</p>
  <form method="post" class="toolbar">
    <?= jdv_csrf_field() ?><input type="hidden" name="action" value="grant"><input type="hidden" name="user_id" value="<?= (int)$r['id'] ?>">
    <input type="number" name="points" min="1" max="<?= GRANT_MAX ?>" placeholder="Points" required>
    <input type="text" name="note" maxlength="500" size="60" placeholder="What for (shown to the reader)" required>
    <button class="btn primary">Give points</button>
  </form>
  <?php if ($d['grants']): ?>
    <table>
      <tr><th>When</th><th>Points</th><th>What for</th><th>By</th></tr>
      <?php foreach ($d['grants'] as $gr): ?>
        <tr><td class="muted"><?= h($gr['created_at']) ?></td><td><?= (int)$gr['points'] ?></td><td><?= h($gr['note']) ?></td><td class="muted"><?= h($gr['actor']) ?></td></tr>
      <?php endforeach; ?>
    </table>
  <?php endif; ?>
  <h3>Engagements</h3>
  <form method="post">
    <?= jdv_csrf_field() ?>
    <div class="toolbar">
      <button class="btn danger" onclick="return confirm('Hide the selected engagements and take their points back?')">Reverse selected as spam</button>
      <label class="muted"><input type="checkbox" onclick="for (const b of document.querySelectorAll('input[name=&quot;ids[]&quot;]')) b.checked = this.checked"> all</label>
    </div>
    <table>
      <tr><th></th><th>When</th><th>Kind</th><th>What</th><th>Event</th><th>Points</th><th>State</th></tr>
      <?php foreach ($d['engagements'] as $g): ?>
        <tr><td><?php if ($g['status'] === 'visible'): ?><input type="checkbox" name="ids[]" value="<?= (int)$g['id'] ?>"><?php endif; ?></td>
          <td class="muted"><?= h($g['created_at']) ?></td><td><?= h($g['kind']) ?></td>
          <td><?= $g['kind'] === 'relevance' || $g['kind'] === 'verdict' ? h($g['score']) : h(mb_strimwidth((string)$g['body'], 0, 120, '…')) ?></td>
          <td><a href="jadavil_events.php?q=<?= (int)$g['event_id'] ?>"><?= h(mb_strimwidth((string)$g['event_title'], 0, 60, '…')) ?></a></td>
          <td><?= (int)$g['points'] ?></td><td><span class="pill <?= h($g['status']) ?>"><?= h($g['status']) ?></span></td></tr>
      <?php endforeach; ?>
    </table>
  </form>
<?php endif; endif; ?>
<?php jdv_admin_foot();
