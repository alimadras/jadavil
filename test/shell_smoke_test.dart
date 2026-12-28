import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/main.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    DBHelper.instance.useMemoryForTest();
  });

  testWidgets('onboarding then Today with both calendars', (tester) async {
    await tester.pumpWidget(const JadavilApp(showOnboarding: true));
    expect(find.text('Welcome to Jadavil'), findsOneWidget);

    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();

    expect(find.text('Jadavil · Today'), findsOneWidget);
    expect(find.textContaining(' AH'), findsWidgets);
    expect(find.text('No events on this day yet'), findsOneWidget);
  });

  testWidgets('drawer switches to Timeline', (tester) async {
    await tester.pumpWidget(const JadavilApp(showOnboarding: false));
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Timeline'));
    await tester.pumpAndSettle();
    expect(find.text('Jadavil · Timeline'), findsOneWidget);
  });

  testWidgets('Hijri adjustment updates the badge', (tester) async {
    await tester.pumpWidget(const JadavilApp(showOnboarding: false));
    final before = _hijriLine(tester);
    await CalendarService.instance.setAdjust(1);
    await tester.pump();
    expect(_hijriLine(tester), isNot(before));
  });
}

String _hijriLine(WidgetTester tester) => tester
    .widgetList<Text>(find.textContaining(' AH'))
    .map((t) => t.data)
    .join('|');
