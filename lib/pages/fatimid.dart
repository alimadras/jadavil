import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:jadavil/pages/sign_in.dart';
import 'package:jadavil/pages/timeline.dart';
import 'package:jadavil/pages/today.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/fatimid_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/linen_background.dart';

/// The gated Fatimid history section. Approved readers get its own Today
/// and Timeline (the server only sends these events to them). Everyone
/// else sees the request form or the state of their request.
class FatimidPage extends StatelessWidget {
  const FatimidPage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AuthService.instance,
      builder: (context, _) {
        final auth = AuthService.instance;
        if (auth.signedIn && auth.fatimidApproved) return const _SectionHome();
        return Scaffold(
          appBar: AppBar(title: const Text('Fatimid history')),
          body: LinenBackground(
            child: auth.signedIn && !auth.isGuest ? const FatimidAccessView() : _SignInFirst(guest: auth.isGuest),
          ),
        );
      },
    );
  }
}

class _SectionHome extends StatelessWidget {
  const _SectionHome();

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Fatimid history'),
          bottom: const TabBar(tabs: [Tab(text: 'This day'), Tab(text: 'Timeline')]),
        ),
        body: const LinenBackground(
          child: TabBarView(
            physics: NeverScrollableScrollPhysics(), // the timeline pans sideways
            children: [Today(section: 'fatimid'), Timeline(section: 'fatimid')],
          ),
        ),
      ),
    );
  }
}

class _SignInFirst extends StatelessWidget {
  const _SignInFirst({this.guest = false});

  final bool guest;

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const _Intro(),
          const SizedBox(height: 16),
          FilledButton.icon(
            icon: const Icon(Icons.login),
            key: const ValueKey('fatimid_sign_in'),
            label: Text(guest ? 'Link Google to ask for access' : 'Sign in to ask for access'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SignInPage())),
          ),
        ],
      );
}

class _Intro extends StatelessWidget {
  const _Intro();

  @override
  Widget build(BuildContext context) => const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.lock_outline, color: AppColors.accent),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                'This section is open to members of the community. Send your ITS ID '
                '(and your Jamea TR number if you are a Jamea alumnus); an editor '
                'checks it by hand, usually within a few days.',
                style: TextStyle(color: AppColors.onSurface, height: 1.35),
              ),
            ),
          ]),
        ),
      );
}

/// The request form and the request's state. The ITS ID and TR number
/// live only in this page's text fields: they are sent once, never saved
/// on the device, and the fields are cleared after sending.
class FatimidAccessView extends StatefulWidget {
  const FatimidAccessView({super.key});

  @override
  State<FatimidAccessView> createState() => _FatimidAccessViewState();
}

class _FatimidAccessViewState extends State<FatimidAccessView> {
  final _form = GlobalKey<FormState>();
  final _its = TextEditingController();
  final _tr = TextEditingController();
  final _note = TextEditingController();
  bool _alumnus = false;
  bool _busy = false;
  bool _editing = false;
  FatimidAccess? _access;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load(initial: true);
  }

  @override
  void dispose() {
    _its.dispose();
    _tr.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _load({bool initial = false}) async {
    if (!initial) setState(() => _error = null);
    try {
      final a = await FatimidService.instance.status();
      if (!mounted) return;
      setState(() => _access = a);
      // The drawer and the cache follow the server's answer.
      if (a.approved != AuthService.instance.fatimidApproved) await AuthService.instance.refreshUser();
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    }
  }

  String _message(Object e) {
    if (e is ApiException) {
      switch (e.error) {
        case 'field:its_id':
          return 'The ITS ID should be 8 digits.';
        case 'field:tr_no':
          return 'Check the TR number.';
        case 'access_closed':
          return 'Requests are not open yet. Please try again later.';
        case 'already_approved':
          return 'You already have access.';
      }
      return 'The server said: ${e.error}';
    }
    return "Couldn't reach Jadavil. Check your connection and try again.";
  }

  Future<void> _send() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final a = await FatimidService.instance.request(
        itsId: _its.text.trim(),
        alumnus: _alumnus,
        trNo: _alumnus ? _tr.text.trim() : null,
        note: _note.text,
      );
      _its.clear();
      _tr.clear();
      _note.clear();
      if (mounted) {
        setState(() {
          _access = a;
          _editing = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _withdraw() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Withdraw your request?'),
        content: const Text('Your ITS ID and TR number are deleted from the server.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep it')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Withdraw')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      final a = await FatimidService.instance.withdraw();
      if (mounted) setState(() => _access = a);
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = _access;
    final children = <Widget>[const _Intro(), const SizedBox(height: 12)];
    if (_error != null) {
      children.add(Card(
        color: AppColors.disputedBg,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Text(_error!, key: const ValueKey('fa_error'), style: const TextStyle(color: AppColors.disputedFg)),
        ),
      ));
    }
    if (a == null) {
      children.add(_error == null
          ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
          : Center(child: OutlinedButton(onPressed: _load, child: const Text('Try again'))));
    } else if (a.pending && !_editing) {
      children.add(_StateCard(
        key: const ValueKey('fa_pending'),
        icon: Icons.hourglass_top,
        title: 'Waiting for verification',
        body: 'An editor checks your details by hand. This page opens the section once you are approved.'
            '${a.submittedAt != null ? '\nSent ${_date(a.submittedAt!)}.' : ''}',
        actions: [
          TextButton(onPressed: _busy ? null : _load, child: const Text('Check again')),
          TextButton(onPressed: _busy ? null : () => setState(() => _editing = true), child: const Text('Correct details')),
          TextButton(onPressed: _busy ? null : _withdraw, child: const Text('Withdraw')),
        ],
      ));
    } else {
      if (a.status == 'rejected' || a.status == 'revoked') {
        children.add(_StateCard(
          key: ValueKey('fa_${a.status}'),
          icon: Icons.info_outline,
          title: a.status == 'rejected' ? 'Your request was not approved' : 'Your access has ended',
          body: '${a.note == null || a.note!.isEmpty ? 'No reason was given.' : a.note!}\n'
              'You can send a new request below.',
        ));
      }
      children.add(a.canRequest ? _formCard() : const _StateCard(
        icon: Icons.schedule,
        title: 'Requests open soon',
        body: 'The Fatimid section is not taking requests yet.',
      ));
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.all(16), children: children),
    );
  }

  Widget _formCard() => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Form(
            key: _form,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextFormField(
                key: const ValueKey('fa_its'),
                controller: _its,
                decoration: const InputDecoration(labelText: 'ITS ID', helperText: '8 digits'),
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(8)],
                // Keep the number out of keyboard dictionaries and autofill.
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                validator: (v) => FatimidRules.its.hasMatch((v ?? '').trim()) ? null : 'Enter your 8-digit ITS ID',
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                key: const ValueKey('fa_alumnus'),
                contentPadding: EdgeInsets.zero,
                title: const Text('I am a Jamea alumnus'),
                value: _alumnus,
                onChanged: (v) => setState(() => _alumnus = v),
              ),
              if (_alumnus)
                TextFormField(
                  key: const ValueKey('fa_tr'),
                  controller: _tr,
                  decoration: const InputDecoration(labelText: 'Jamea TR number'),
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  validator: (v) =>
                      FatimidRules.tr.hasMatch((v ?? '').trim()) ? null : 'Enter your TR number (letters, digits, / or -)',
                ),
              const SizedBox(height: 8),
              TextFormField(
                controller: _note,
                decoration: const InputDecoration(labelText: 'Note for the editor (optional)'),
                maxLength: FatimidRules.noteMax,
                maxLines: 3,
                minLines: 1,
              ),
              const SizedBox(height: 4),
              const Text(
                'Your ITS ID and TR number are sent once, stored encrypted, and seen only by the '
                'editor who checks them. They are not kept on this phone, and they are deleted if '
                'the request is declined or withdrawn.',
                style: TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted),
              ),
              const SizedBox(height: 12),
              Row(children: [
                if (_editing)
                  TextButton(onPressed: _busy ? null : () => setState(() => _editing = false), child: const Text('Cancel')),
                const Spacer(),
                FilledButton(
                  key: const ValueKey('fa_send'),
                  onPressed: _busy ? null : _send,
                  child: Text(_busy ? 'Sending…' : 'Send request'),
                ),
              ]),
            ]),
          ),
        ),
      );

  static String _date(DateTime d) {
    final l = d.toLocal();
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${l.day} ${m[l.month - 1]} ${l.year}';
  }
}

class _StateCard extends StatelessWidget {
  const _StateCard({super.key, required this.icon, required this.title, required this.body, this.actions = const []});
  final IconData icon;
  final String title;
  final String body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(icon, color: AppColors.accent),
              const SizedBox(width: 10),
              Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16))),
            ]),
            const SizedBox(height: 8),
            Text(body, style: const TextStyle(color: AppColors.onSurface, height: 1.35)),
            if (actions.isNotEmpty) Wrap(spacing: 4, children: actions),
          ]),
        ),
      );
}
