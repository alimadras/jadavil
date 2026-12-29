import 'package:flutter/material.dart';

import 'package:jadavil/data/point_rules.dart';
import 'package:jadavil/pages/sign_in.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/linen_background.dart';

/// The signed-in reader: points, rank, public alias, leaderboard visibility,
/// sign out. Points come from the server (`me`) only.
class AccountPage extends StatefulWidget {
  const AccountPage({super.key});

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  final _alias = TextEditingController();
  bool _busy = false;
  String? _aliasError;

  @override
  void initState() {
    super.initState();
    _alias.text = AuthService.instance.user?.alias ?? '';
    AuthService.instance.refreshUser();
  }

  @override
  void dispose() {
    _alias.dispose();
    super.dispose();
  }

  Future<void> _save(Future<void> Function() action, String done) async {
    setState(() => _busy = true);
    try {
      await action();
      if (!mounted) return;
      // Replace, don't queue: quick toggles shouldn't stack messages.
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Could not save: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveAlias() async {
    final err = AccountPageRules.validateAlias(_alias.text);
    setState(() => _aliasError = err);
    if (err != null) return;
    final a = _alias.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    await _save(
      () => AuthService.instance.updateProfile(alias: a.isEmpty ? null : a, clearAlias: a.isEmpty),
      a.isEmpty ? 'Alias cleared' : 'Alias saved',
    );
  }

  Future<void> _signOut() async {
    await AuthService.instance.signOut();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Account')),
      body: LinenBackground(
        child: ListenableBuilder(
          listenable: AuthService.instance,
          builder: (context, _) {
            final u = AuthService.instance.user;
            if (u == null) {
              return const Center(child: Text('Signed out'));
            }
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 26,
                          backgroundColor: AppColors.primary,
                          foregroundColor: AppColors.accent,
                          child: Text(u.publicName.characters.first.toUpperCase(),
                              style: const TextStyle(fontSize: 22)),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(u.publicName,
                                  style: const TextStyle(
                                      fontSize: 18, fontWeight: FontWeight.w600)),
                              if (u.email != null)
                                Text(u.email!,
                                    style: const TextStyle(color: AppColors.onSurfaceMuted)),
                              Text(
                                u.guest
                                    ? 'Guest on this phone'
                                    : [if (u.hasGoogle) 'Google', if (u.hasApple) 'Apple'].join(' · '),
                                style: const TextStyle(
                                    color: AppColors.onSurfaceMuted, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (u.guest) ...[
                  const SizedBox(height: 8),
                  Card(
                    key: const ValueKey('guest_card'),
                    color: AppColors.pendingBg,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            'Your points live on this phone only. Link Google to keep '
                            'them, join the leaderboard, ask for Fatimid history access '
                            'and support Jadavil.',
                            style: TextStyle(color: AppColors.pendingFg),
                          ),
                          const SizedBox(height: 8),
                          ElevatedButton.icon(
                            key: const ValueKey('link_account'),
                            onPressed: _busy
                                ? null
                                : () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(builder: (_) => const SignInPage())),
                            icon: const Icon(Icons.link),
                            label: const Text('Link Google'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Builder(builder: (context) {
                  final tier = badgeFor(u.points);
                  final next = nextBadge(u.points);
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Text(
                      next == null
                          ? '${tier.name} (${tier.meaning}) · the highest rank'
                          : '${tier.name} (${tier.meaning}) · ${next.needed} points to ${next.tier.name}',
                      key: const ValueKey('tier'),
                      style: const TextStyle(color: AppColors.onSurfaceMuted),
                    ),
                  );
                }),
                Row(
                  children: [
                    Expanded(child: _Stat(label: 'Points', value: '${u.points}')),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _Stat(
                        label: 'Rank',
                        value: u.rank == null ? 'Hidden' : '#${u.rank}',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text('Leaderboard',
                            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                        const SizedBox(height: 4),
                        Text(
                          'Others see you as "${u.shownAs ?? u.publicName}". The board shows '
                          'only that name and your points.',
                          style: TextStyle(color: AppColors.onSurfaceMuted, fontSize: 13),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          key: const ValueKey('alias'),
                          controller: _alias,
                          maxLength: 40,
                          enabled: !_busy,
                          decoration: InputDecoration(
                            labelText: 'Public alias',
                            hintText: 'e.g. Kaatib of Surat',
                            errorText: _aliasError,
                          ),
                          onSubmitted: (_) => _saveAlias(),
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: _busy ? null : _saveAlias,
                            child: const Text('Save alias'),
                          ),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Show me on the leaderboard'),
                          subtitle: u.guest ? const Text('Link Google first') : null,
                          value: u.leaderboardVisible && !u.guest,
                          onChanged: _busy || u.guest
                              ? null
                              : (v) => _save(
                                    () => AuthService.instance
                                        .updateProfile(leaderboardVisible: v),
                                    v ? 'You are on the leaderboard' : 'Hidden from the leaderboard',
                                  ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _signOut,
                  icon: const Icon(Icons.logout),
                  label: const Text('Sign out'),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Alias rules, mirrored from the server's `jdv_update_profile`.
class AccountPageRules {
  AccountPageRules._();

  /// Null when [raw] is acceptable ('' clears the alias).
  static String? validateAlias(String raw) {
    final a = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (a.isEmpty) return null;
    if (a.runes.length < 2 || a.runes.length > 40) return 'Use 2 to 40 characters';
    if (RegExp(r'[<>]').hasMatch(a)) return 'No < or > please';
    return null;
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
      decoration: BoxDecoration(
        color: AppColors.pointsBg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Text(value,
              style: const TextStyle(
                  fontSize: 22, fontWeight: FontWeight.w700, color: AppColors.pointsFg)),
          Text(label, style: const TextStyle(color: AppColors.pointsFg)),
        ],
      ),
    );
  }
}
