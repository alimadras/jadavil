import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/data/point_rules.dart';
import 'package:jadavil/pages/leaderboard.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';

void main() {
  late List<Map<String, dynamic>> requests;
  Map<String, Object?>? me;
  late List<Map<String, Object?>> rows;

  http.Response ok(Map<String, Object?> b) => http.Response(jsonEncode({'ok': true, ...b}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    requests = [];
    me = null;
    rows = [
      {'rank': 1, 'name': 'Old T.', 'points': 12000, 'total': 12000},
      {'rank': 2, 'name': 'Fatema S.', 'points': 50, 'total': 650},
      {'rank': 2, 'name': 'Husain B.', 'points': 50, 'total': 50},
    ];
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      final body = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add(body);
      switch (body['op']) {
        case 'leaderboard':
          final r = body['kind'] == 'translators' ? [rows[1]] : rows;
          return ok({'rows': r, 'me': me, 'as_of': '2026-12-29T10:42:00Z', 'period': body['period']});
        case 'authGoogle':
          return ok({
            'token': 'c' * 64,
            'user': {'id': 2, 'display_name': 'Plain', 'points': 5, 'leaderboard_visible': true},
          });
        case 'me':
          return ok({'user': {'id': 2, 'display_name': 'Plain', 'points': 5}});
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
  });

  tearDown(() {
    SyncService.instance.apiKeyOverride = null;
    AuthService.instance.resetForTest();
  });

  Widget app() => MaterialApp(theme: buildAppTheme(), home: const LeaderboardPage());

  test('badge tiers', () {
    expect(badgeFor(0).name, 'Taalib');
    expect(badgeFor(99).name, 'Taalib');
    expect(badgeFor(100).name, 'Kaatib');
    expect(badgeFor(12000).name, 'Muarrikh');
    expect(nextBadge(450)!.tier.name, 'Raawi');
    expect(nextBadge(450)!.needed, 50);
    expect(nextBadge(10000), isNull);
  });

  testWidgets('rows, ties, tiers, tabs; signed-out prompt', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(requests.single, {'op': 'leaderboard', 'period': 'all', 'kind': 'all', 'limit': 100});
    expect(find.text('Old T.'), findsOneWidget);
    expect(find.text('Muarrikh'), findsOneWidget);
    expect(find.text('Raawi'), findsOneWidget, reason: "tier from all-time total, not period points");
    expect(find.text('2'), findsNWidgets(2), reason: 'shared rank for a tie');
    expect(find.text('Updated 10:42 UTC · refreshed every few minutes'), findsOneWidget);
    expect(find.text('Sign in to earn points and join the board.'), findsOneWidget);

    await tester.tap(find.text('This week'));
    await tester.pumpAndSettle();
    expect(requests.last['period'], 'week');
    await tester.tap(find.byKey(const ValueKey('kind_translators')));
    await tester.pumpAndSettle();
    expect((requests.last['period'], requests.last['kind']), ('week', 'translators'));
    expect(find.text('Old T.'), findsNothing);
  });

  testWidgets('own row: marked in the list, pinned when outside, hidden note', (tester) async {
    AuthService.instance.googleIdTokenOverride = () async => 'g';
    await AuthService.instance.signInWithGoogle();

    me = {'rank': 140, 'points': 5, 'visible': true, 'in_top': false};
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('You are #140'), findsOneWidget);

    rows.add({'rank': 4, 'name': 'Plain', 'points': 5, 'total': 5, 'me': true});
    me = {'rank': 4, 'points': 5, 'visible': true, 'in_top': true};
    await tester.tap(find.text('This month'));
    await tester.pumpAndSettle();
    expect(find.text('Plain (you)'), findsOneWidget);
    expect(find.byKey(const ValueKey('me_bar')), findsNothing);

    rows.removeLast();
    me = {'rank': null, 'points': 5, 'visible': false, 'in_top': false};
    await tester.tap(find.text('All time'));
    await tester.pumpAndSettle();
    expect(find.text('You are hidden from the board · 5 pts'), findsOneWidget);
  });

  testWidgets('empty and error states', (tester) async {
    rows = [];
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('No points earned yet.'), findsOneWidget);

    SyncService.instance.client = MockClient((_) async => throw http.ClientException('offline'));
    await tester.tap(find.text('This week'));
    await tester.pumpAndSettle();
    expect(find.text('No points earned this week yet.'), findsNothing);
    expect(find.text("Couldn't load the leaderboard."), findsOneWidget);
    expect(find.byKey(const ValueKey('me_bar')), findsNothing);
  });
}
