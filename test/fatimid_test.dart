import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/pages/fatimid.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/services/timeline_service.dart';
import 'package:jadavil/theme.dart';

const _its = '30412345';
const _tr = 'TR-1442/77';

void main() {
  late List<Map<String, dynamic>> requests;
  late Map<String, Object?> access;
  late String profileAccess;
  late List<Map<String, dynamic>> fixture;

  http.Response ok(Map<String, Object?> b) => http.Response(jsonEncode({'ok': true, ...b}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    TimelineService.instance.resetForTest();
    requests = [];
    access = {'status': 'none', 'alumnus': false, 'can_request': true};
    profileAccess = 'none';
    final j = jsonDecode(File('test/fixtures/today_12-26.json').readAsStringSync()) as Map;
    fixture = [for (final e in (j['events'] as List).take(3)) (e as Map).cast<String, dynamic>()];
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      final b = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add(b);
      Map<String, Object?> user() =>
          {'id': 2, 'display_name': 'Plain', 'points': 0, 'fatimid_access': profileAccess};
      switch (b['op']) {
        case 'authGoogle':
          return ok({'token': 'e' * 64, 'user': user()});
        case 'me':
          return ok({'user': user()});
        case 'fatimidAccess':
          return ok({'access': access});
        case 'requestFatimidAccess':
          if (b['its_id'] == '00000000') {
            return http.Response(jsonEncode({'ok': false, 'error': 'access_closed'}), 503);
          }
          access = {'status': 'pending', 'alumnus': b['alumnus'], 'submitted_at': '2026-12-29T10:00:00Z',
                    'can_request': true};
          profileAccess = 'pending';
          return ok({'access': access, 'user': user()});
        case 'withdrawFatimidAccess':
          access = {'status': 'none', 'alumnus': false, 'can_request': true};
          profileAccess = 'none';
          return ok({'access': access, 'user': user()});
        case 'today':
          return ok({'total': 0, 'events': <Object>[], 'cursor': ''});
        case 'range':
          return ok({'items': <Object>[], 'more': false});
        case 'placeFacets':
          return ok({'regions': <Object>[]});
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
    AuthService.instance.googleIdTokenOverride = () async => 'g';
    await AuthService.instance.signInWithGoogle();
    await EngagementService.instance.drain();
  });

  tearDown(() {
    SyncService.instance.apiKeyOverride = null;
    AuthService.instance.resetForTest();
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: const FatimidPage()));
    await tester.pumpAndSettle();
  }

  Future<void> sendForm(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(const ValueKey('fa_send')));
    await tester.tap(find.byKey(const ValueKey('fa_send')));
    await tester.pumpAndSettle();
  }

  testWidgets('request: validated, sent once, then waiting; nothing kept on the device', (tester) async {
    await pumpPage(tester);
    expect(find.byKey(const ValueKey('fa_its')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('fa_its')), '1234567');
    await sendForm(tester);
    expect(find.text('Enter your 8-digit ITS ID'), findsOneWidget);
    expect(requests.where((r) => r['op'] == 'requestFatimidAccess'), isEmpty);

    await tester.enterText(find.byKey(const ValueKey('fa_its')), _its);
    await tester.tap(find.byKey(const ValueKey('fa_alumnus')));
    await tester.pumpAndSettle();
    await sendForm(tester);
    expect(find.textContaining('Enter your TR number'), findsOneWidget, reason: 'alumni need a TR number');
    await tester.enterText(find.byKey(const ValueKey('fa_tr')), _tr);
    await sendForm(tester);

    final sent = requests.singleWhere((r) => r['op'] == 'requestFatimidAccess');
    expect((sent['its_id'], sent['alumnus'], sent['tr_no']), (_its, true, _tr));
    expect(find.byKey(const ValueKey('fa_pending')), findsOneWidget);
    expect(find.text('Waiting for verification'), findsOneWidget);
    expect(AuthService.instance.user!.fatimidAccess, 'pending');
    // The numbers are not saved anywhere on the device.
    final prefs = await SharedPreferences.getInstance();
    final stored = jsonEncode({for (final k in prefs.getKeys()) k: prefs.get(k)});
    expect(stored.contains(_its), isFalse);
    expect(stored.contains('1442/77'), isFalse);
    expect(find.text(_its), findsNothing, reason: 'the field is cleared after sending');

    // Withdraw: back to the form.
    await tester.tap(find.text('Withdraw'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Withdraw'));
    await tester.pumpAndSettle();
    expect(requests.where((r) => r['op'] == 'withdrawFatimidAccess').length, 1);
    expect(find.byKey(const ValueKey('fa_its')), findsOneWidget);
    expect(AuthService.instance.user!.fatimidAccess, 'none');
  });

  testWidgets('rejected: the reason shows, with the form to try again', (tester) async {
    access = {'status': 'rejected', 'note': 'ITS ID belongs to another reader', 'can_request': true};
    await pumpPage(tester);
    expect(find.text('Your request was not approved'), findsOneWidget);
    expect(find.textContaining('ITS ID belongs to another reader'), findsOneWidget);
    expect(find.byKey(const ValueKey('fa_its')), findsOneWidget);
  });

  testWidgets('closed: the server is not taking requests', (tester) async {
    access = {'status': 'none', 'can_request': false};
    await pumpPage(tester);
    expect(find.text('Requests open soon'), findsOneWidget);
    expect(find.byKey(const ValueKey('fa_its')), findsNothing);
  });

  testWidgets('approved: the section opens with its own day and timeline', (tester) async {
    profileAccess = 'approved';
    await AuthService.instance.refreshUser();
    await pumpPage(tester);
    expect(find.text('This day'), findsOneWidget);
    expect(find.text('Timeline'), findsOneWidget);
    expect(find.byKey(const ValueKey('fa_its')), findsNothing);
  });

  test('access ending purges cached gated events; access granted re-fetches days', () async {
    final gated = {...fixture[0], 'section': 'fatimid'};
    final open = fixture[1];
    profileAccess = 'approved';
    await AuthService.instance.refreshUser();
    await DBHelper.instance.replaceDay(DayBasis.western, 12, 26, [gated, open]);
    expect((await DBHelper.instance.eventsOnDay(DayBasis.western, 12, 26)).length, 2);
    expect(await DBHelper.instance.dayFetchedAt(DayBasis.western, 12, 26), isNotNull);

    profileAccess = 'revoked';
    await AuthService.instance.refreshUser();
    final left = await DBHelper.instance.eventsOnDay(DayBasis.western, 12, 26);
    expect(left.map((e) => e.section), ['general']);
    expect(await DBHelper.instance.dayFetchedAt(DayBasis.western, 12, 26), isNull,
        reason: 'the day is fetched again with the new access');

    // Signing out of an approved account purges too.
    profileAccess = 'approved';
    await AuthService.instance.refreshUser();
    await DBHelper.instance.upsertEvents([gated]);
    await AuthService.instance.signOut();
    expect((await DBHelper.instance.eventsOnDay(DayBasis.western, 12, 26)).any((e) => e.section == 'fatimid'),
        isFalse);
  });

  test('timeline filter: one section narrows the request and the cache key', () {
    const all = TimelineFilter(categories: {'event'});
    final only = all.inSection('fatimid');
    expect(all.toRequest().containsKey('sections'), isFalse);
    expect(only.toRequest()['sections'], ['fatimid']);
    expect(only.key == all.key, isFalse);
    expect(only.lane('Africa').section, 'fatimid');
  });
}
