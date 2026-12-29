import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/pages/onboarding.dart';
import 'package:jadavil/pages/shell.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/home_place_service.dart';
import 'package:jadavil/services/reading_service.dart';
import 'package:jadavil/services/support_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await CalendarService.instance.load();
  await ReadingService.instance.load();
  await HomePlaceService.instance.load();
  // Restores the session from prefs; the `me` refresh runs unawaited.
  await AuthService.instance.load();
  unawaited(SyncService.instance.hydrate());
  // Payments the server has not confirmed yet (closed app, no network).
  unawaited(SupportService.instance.start());
  final prefs = await SharedPreferences.getInstance();
  final showOnboarding = !(prefs.getBool(kOnboardingCompletedKey) ?? false);
  runApp(JadavilApp(showOnboarding: showOnboarding));
}

class JadavilApp extends StatefulWidget {
  const JadavilApp({super.key, required this.showOnboarding});

  final bool showOnboarding;

  @override
  State<JadavilApp> createState() => _JadavilAppState();
}

class _JadavilAppState extends State<JadavilApp> with WidgetsBindingObserver {
  late bool _showOnboarding = widget.showOnboarding;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Lisanish rule: drain the outbound queue when the app goes to the
  // background (the next commit moment may never come).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      unawaited(EngagementService.instance.drain());
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Jadavil',
      theme: buildAppTheme(),
      debugShowCheckedModeBanner: false,
      home: _showOnboarding
          ? Onboarding(onFinish: () => setState(() => _showOnboarding = false))
          : const Shell(),
    );
  }
}
