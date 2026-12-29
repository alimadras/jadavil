import 'package:flutter/material.dart';

import 'package:jadavil/pages/sign_in.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/support_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/linen_background.dart';

/// Support Jadavil with money; each tier earns points (server
/// `SUPPORT_TIERS`). Purchases go through [SupportService.provider]:
/// a mock until Play Billing.
class SupportPage extends StatefulWidget {
  const SupportPage({super.key});

  @override
  State<SupportPage> createState() => _SupportPageState();
}

class _SupportPageState extends State<SupportPage> {
  SupportInfo? _info;
  Object? _error;
  String? _buying;

  @override
  void initState() {
    super.initState();
    _load(initial: true);
  }

  Future<void> _load({bool initial = false}) async {
    if (!initial) setState(() => _error = null);
    try {
      final i = await SupportService.instance.info();
      if (mounted) setState(() => _info = i);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _snack(String m) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m)));

  Future<void> _buy(SupportTier t) async {
    if (!AuthService.instance.signedIn) {
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SignInPage()));
      if (!AuthService.instance.signedIn || !mounted) return;
    }
    final mock = _info?.mode == 'mock';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${t.label} · ${t.price}'),
        content: Text(mock
            ? 'Test mode: no money is charged. You get ${t.points} points.'
            : 'Support Jadavil with ${t.price}. You get ${t.points} points.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
              key: const ValueKey('support_confirm'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Support')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _buying = t.id);
    try {
      final r = await SupportService.instance.purchase(t.id);
      if (!mounted || r == null) return;
      _snack(r.already ? 'That purchase was already counted.' : 'Thank you! +${r.points} points');
      await _load();
    } on ApiException catch (e) {
      if (mounted) _snack(e.error == 'support_off' ? 'Support is not open yet.' : 'Not completed (${e.error})');
    } catch (_) {
      if (mounted) _snack('Could not reach Jadavil. Your purchase will be retried when you try again.');
    } finally {
      if (mounted) setState(() => _buying = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    return Scaffold(
      appBar: AppBar(title: const Text('Support Jadavil')),
      body: LinenBackground(
        child: ListView(padding: const EdgeInsets.all(16), children: [
          const Text(
            'Jadavil is kept by its readers. Supporting it pays for the server and the work of '
            'checking sources, and earns you points on the leaderboard (Supporters).',
            style: TextStyle(height: 1.5),
          ),
          const SizedBox(height: 16),
          if (_error != null)
            Card(
              child: ListTile(
                title: const Text('Could not reach Jadavil.'),
                trailing: TextButton(onPressed: _load, child: const Text('Try again')),
              ),
            )
          else if (info == null)
            const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
          else ...[
            if (info.mode == 'mock')
              Container(
                padding: const EdgeInsets.all(10),
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: AppColors.warningBg,
                  border: Border.all(color: AppColors.warningBorder),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text('Test mode: purchases are simulated and no money is charged.',
                    style: TextStyle(color: AppColors.warningFg)),
              ),
            if (!info.open)
              const Card(
                child: ListTile(
                  leading: Icon(Icons.hourglass_empty, color: AppColors.accent),
                  title: Text('Support opens soon'),
                  subtitle: Text('Payments are not switched on yet. Thank you for wanting to help.'),
                ),
              ),
            for (final t in info.tiers)
              Card(
                child: ListTile(
                  key: ValueKey('tier_${t.id}'),
                  leading: const Icon(Icons.volunteer_activism_outlined, color: AppColors.accent),
                  title: Text('${t.label} · ${t.price}', style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text('+${t.points} points'),
                  trailing: _buying == t.id
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : FilledButton(
                          key: ValueKey('buy_${t.id}'),
                          onPressed: info.open && _buying == null ? () => _buy(t) : null,
                          child: const Text('Support'),
                        ),
                ),
              ),
            if ((info.myCount ?? 0) > 0)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  'You have supported Jadavil ${info.myCount} time${info.myCount == 1 ? '' : 's'} '
                  '(${info.myPoints} points). Thank you.',
                  key: const ValueKey('support_mine'),
                  style: const TextStyle(color: AppColors.onSurfaceMuted),
                ),
              ),
          ],
        ]),
      ),
    );
  }
}
