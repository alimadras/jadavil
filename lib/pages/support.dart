import 'package:flutter/material.dart';

import 'package:jadavil/pages/sign_in.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/support_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/linen_background.dart';

/// Support Jadavil with money; each tier earns points (server
/// `SUPPORT_TIERS`). Purchases go through [SupportService.provider]
/// (Google Play, or the mock in test mode); the server checks each one
/// before awarding points.
class SupportPage extends StatefulWidget {
  const SupportPage({super.key});

  @override
  State<SupportPage> createState() => _SupportPageState();
}

class _SupportPageState extends State<SupportPage> {
  SupportInfo? _info;
  Object? _error;
  String? _buying;
  int _waiting = 0;

  @override
  void initState() {
    super.initState();
    SupportService.instance.lateDelivered.addListener(_onLate);
    _load(initial: true);
  }

  @override
  void dispose() {
    SupportService.instance.lateDelivered.removeListener(_onLate);
    super.dispose();
  }

  void _onLate() {
    if (mounted) _load();
  }

  Future<void> _load({bool initial = false}) async {
    if (!initial) setState(() => _error = null);
    try {
      final i = await SupportService.instance.info();
      final w = (await SupportService.instance.pending()).length;
      if (mounted) {
        setState(() {
          _info = i;
          _waiting = w;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _sendWaiting() async {
    await SupportService.instance.deliverPending();
    await _load();
  }

  static String _errorText(String e) {
    switch (e) {
      case 'support_off':
        return 'Support is not open yet.';
      case 'play_pending':
        return 'Google Play is still waiting for the payment. Your points arrive when it completes.';
      case 'play_canceled':
        return 'Google Play says this payment was cancelled. No points were added.';
      case 'play_test':
        return 'Test purchases do not earn points.';
      case 'play_other_account':
      case 'order_used':
        return 'That payment belongs to another Jadavil account.';
      case 'play_invalid':
        return 'Google Play could not confirm that payment.';
      case 'play_unreachable':
      case 'play_auth':
      case 'play_config':
        return 'Jadavil could not check the payment with Google Play just now. It will be retried.';
    }
    return 'Not completed ($e)';
  }

  void _snack(String m) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m)));

  Future<void> _buy(SupportTier t) async {
    // A guest lives on one phone: a payment needs an account that can come back.
    if (!AuthService.instance.signedIn || AuthService.instance.isGuest) {
      if (AuthService.instance.isGuest) _snack('Link Google first, so your support stays with you');
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SignInPage()));
      if (!AuthService.instance.signedIn || AuthService.instance.isGuest || !mounted) return;
    }
    final mock = _info?.mode == 'mock';
    final play = _info?.mode == 'play';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${t.label} · ${t.price}'),
        content: Text(mock
            ? 'Test mode: no money is charged. You get ${t.points} points.'
            : play
                ? 'Support Jadavil with ${t.price} through Google Play. You get ${t.points} points once Google confirms the payment.'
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
    } on PurchasePending {
      if (mounted) _snack('Payment pending: your points arrive when Google Play confirms it.');
    } on ApiException catch (e) {
      if (mounted) _snack(_errorText(e.error));
    } on StateError catch (e) {
      if (mounted) _snack('Google Play could not start the payment (${e.message}).');
    } catch (_) {
      if (mounted) _snack('Could not reach Jadavil. Your purchase will be retried when you try again.');
    } finally {
      if (mounted) setState(() => _buying = null);
      final w = (await SupportService.instance.pending()).length;
      if (mounted) setState(() => _waiting = w);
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
            if (_waiting > 0)
              Card(
                key: const ValueKey('support_waiting'),
                child: ListTile(
                  leading: const Icon(Icons.schedule, color: AppColors.accent),
                  title: Text('$_waiting payment${_waiting == 1 ? '' : 's'} waiting to be confirmed'),
                  subtitle: const Text('Sent again automatically; you are never charged twice.'),
                  trailing: TextButton(onPressed: _sendWaiting, child: const Text('Send now')),
                ),
              ),
            if (info.mode != 'off' && !info.storeReady)
              const Card(
                key: ValueKey('support_no_store'),
                child: ListTile(
                  leading: Icon(Icons.shop_outlined, color: AppColors.accent),
                  title: Text('Support through Google Play'),
                  subtitle: Text('Open Jadavil from the Play Store on an Android phone to support it.'),
                ),
              )
            else if (!info.open)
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
