import 'package:flutter/material.dart';

import 'package:jadavil/calendar/date_format.dart';
import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/pages/latest.dart';
import 'package:jadavil/pages/search.dart';
import 'package:jadavil/pages/about.dart';
import 'package:jadavil/pages/account.dart';
import 'package:jadavil/pages/fatimid.dart';
import 'package:jadavil/pages/sign_in.dart';
import 'package:jadavil/pages/submit_event.dart';
import 'package:jadavil/pages/support.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/pages/calendar_settings.dart';
import 'package:jadavil/pages/leaderboard.dart';
import 'package:jadavil/pages/my_contributions.dart';
import 'package:jadavil/pages/timeline.dart';
import 'package:jadavil/pages/today.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/help_sheet.dart';
import 'package:jadavil/widgets/linen_background.dart';

/// Scaffold + AppBar (Hijri date pill + `?` help) + Drawer. Top-level
/// sections live in an [IndexedStack] so each keeps its state; secondary
/// pages are pushed. Later phases add drawer entries for Search, Fatimid
/// History, My contributions, Leaderboard, Support, Submit event. The
/// header shows the signed-in reader and their points; the last group has
/// Sign in, or Account once signed in.
class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _index = 0;

  static const _titles = ['Today', 'Timeline'];

  void _go(int i) {
    Navigator.pop(context);
    setState(() => _index = i);
  }

  void _openPage(Widget page) {
    Navigator.pop(context);
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Jadavil · ${_titles[_index]}'),
        actions: [
          _DatePill(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const CalendarSettingsPage()),
            ),
          ),
          IconButton(
            key: const ValueKey('open_search'),
            icon: const Icon(Icons.search),
            tooltip: 'Search',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SearchPage()),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.help_outline),
            tooltip: 'Help',
            onPressed: () => showHelpSheet(context),
          ),
        ],
      ),
      drawer: Drawer(
        child: SafeArea(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              ListenableBuilder(
                listenable: AuthService.instance,
                builder: (context, _) => _DrawerHeader(user: AuthService.instance.user),
              ),
              _NavTile(
                icon: Icons.today_outlined,
                label: 'Today',
                selected: _index == 0,
                onTap: () => _go(0),
              ),
              _NavTile(
                key: const ValueKey('nav_latest'),
                icon: Icons.fiber_new_outlined,
                label: 'Latest entries',
                selected: false,
                onTap: () => _openPage(const LatestPage()),
              ),
              _NavTile(
                icon: Icons.timeline,
                label: 'Timeline',
                selected: _index == 1,
                onTap: () => _go(1),
              ),
              _NavTile(
                icon: Icons.search,
                label: 'Search',
                selected: false,
                onTap: () => _openPage(const SearchPage()),
              ),
              ListenableBuilder(
                listenable: AuthService.instance,
                builder: (context, _) => _NavTile(
                  key: const ValueKey('nav_fatimid'),
                  icon: AuthService.instance.fatimidApproved ? Icons.menu_book_outlined : Icons.lock_outline,
                  label: 'Fatimid history',
                  selected: false,
                  onTap: () => _openPage(const FatimidPage()),
                ),
              ),
              _NavTile(
                icon: Icons.emoji_events_outlined,
                label: 'Leaderboard',
                selected: false,
                onTap: () => _openPage(const LeaderboardPage()),
              ),
              const Divider(height: 24),
              ListenableBuilder(
                listenable: AuthService.instance,
                builder: (context, _) => AuthService.instance.signedIn
                    ? Column(mainAxisSize: MainAxisSize.min, children: [
                        _NavTile(
                          icon: Icons.add_circle_outline,
                          label: 'Submit an event',
                          selected: false,
                          onTap: () => _openPage(const SubmitEventPage()),
                        ),
                        _NavTile(
                          icon: Icons.history_edu_outlined,
                          label: 'My contributions',
                          selected: false,
                          onTap: () => _openPage(const MyContributionsPage()),
                        ),
                        _NavTile(
                          icon: Icons.account_circle_outlined,
                          label: 'Account',
                          selected: false,
                          onTap: () => _openPage(const AccountPage()),
                        ),
                      ])
                    : _NavTile(
                        icon: Icons.login,
                        label: 'Sign in',
                        selected: false,
                        onTap: () => _openPage(const SignInPage()),
                      ),
              ),
              _NavTile(
                icon: Icons.volunteer_activism_outlined,
                label: 'Support Jadavil',
                selected: false,
                onTap: () => _openPage(const SupportPage()),
              ),
              _NavTile(
                icon: Icons.calendar_month_outlined,
                label: 'Calendar & language',
                selected: false,
                onTap: () => _openPage(const CalendarSettingsPage()),
              ),
              _NavTile(
                icon: Icons.info_outline,
                label: 'About',
                selected: false,
                onTap: () => _openPage(const AboutPage()),
              ),
              _NavTile(
                icon: Icons.help_outline,
                label: 'Help',
                selected: false,
                onTap: () {
                  Navigator.pop(context);
                  showHelpSheet(context);
                },
              ),
            ],
          ),
        ),
      ),
      body: LinenBackground(
        child: IndexedStack(
          index: _index,
          children: const [Today(), Timeline()],
        ),
      ),
    );
  }
}

/// Today's Hijri day + month, e.g. "8 Rajab". Opens calendar settings.
class _DatePill extends StatelessWidget {
  const _DatePill({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<HijriCalendar>(
      valueListenable: CalendarService.instance.calendar,
      builder: (context, cal, _) {
        final h = cal.fromJdn(jdnOfDateTime(DateTime.now()));
        final month = kHijriMonths[h.month - 1].split(' ').first;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          child: Material(
            color: Colors.white.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(999),
            child: InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: onTap,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.nightlight_round,
                        color: Colors.white, size: 14),
                    const SizedBox(width: 6),
                    Text(
                      '${h.day} $month',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DrawerHeader extends StatelessWidget {
  const _DrawerHeader({this.user});

  final AuthUser? user;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 160,
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.primary, AppColors.primaryDark],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          const Text(
            'جداول',
            style: TextStyle(
              color: Colors.white,
              fontFamily: kScriptFont,
              fontSize: 34,
              height: 1.0,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Jadavil',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.9),
              fontSize: 18,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.4,
            ),
          ),
          if (user == null)
            Text(
              'Tables of my story',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.7),
                fontSize: 12,
              ),
            )
          else
            Row(
              children: [
                Flexible(
                  child: Text(
                    user!.publicName,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.85),
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(Icons.stars_rounded, color: AppColors.accent, size: 14),
                const SizedBox(width: 3),
                Text(
                  '${user!.points} pts',
                  style: const TextStyle(
                    color: AppColors.accent,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _NavTile extends StatelessWidget {
  const _NavTile({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(
        label,
        style: TextStyle(
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
      selected: selected,
      selectedTileColor: AppColors.primary.withValues(alpha: 0.08),
      onTap: onTap,
    );
  }
}
