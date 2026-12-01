import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/app_settings_service.dart';
import 'package:livenow/ui/dialog_stack.dart';
import 'package:livenow/ui/screens/settings_screen.dart';

import 'people_test_support.dart';

void main() {
  setUpAll(initPeopleTestZone);

  late AppDatabase db;
  setUp(() => db = newPeopleDb());
  tearDown(() => db.close());

  Future<void> unmount(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 6));
    resetStackedDialogsForTest();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  // The Settings list builds lazily: scroll until the widget exists.
  Future<void> reveal(WidgetTester tester, Finder f) async {
    await tester.scrollUntilVisible(
      f,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(f);
    await tester.pump();
  }

  Future<void> submit(WidgetTester tester, String key, String text) async {
    final f = find.byKey(ValueKey(key));
    await reveal(tester, f);
    await tester.enterText(f, text);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
  }

  testWidgets('the People group saves valid values and refuses bad ones', (
    tester,
  ) async {
    desktopView(tester);
    await mount(tester, db, const SettingsScreen());
    final settings = AppSettingsService(db);
    Future<String> get(String k) async =>
        (await tester.runAsync(() => settings.get(k)))!;

    await submit(tester, 'settings-people-meet-prefix', 'See ');
    expect(await get(AppSettingKeys.meetPrefix), 'See ');
    await submit(tester, 'settings-people-overdue-days', '3');
    expect(await get(AppSettingKeys.overdueDays), '3');
    await submit(tester, 'settings-people-gift-days', '10');
    expect(await get(AppSettingKeys.giftDays), '10');
    await submit(tester, 'settings-people-birthday-name', 'B-day {Name}');
    expect(await get(AppSettingKeys.birthdayName), 'B-day {Name}');
    await submit(tester, 'settings-people-gift-name', 'Gift for {Name}');
    expect(await get(AppSettingKeys.giftName), 'Gift for {Name}');

    // Refused: no {Name}, and an empty number.
    await submit(tester, 'settings-people-birthday-name', 'Birthday');
    expect(await get(AppSettingKeys.birthdayName), 'B-day {Name}');
    expect(find.text('Must contain {Name}'), findsOneWidget);
    await submit(tester, 'settings-people-overdue-days', '');
    expect(await get(AppSettingKeys.overdueDays), '3');
    await unmount(tester);
  });

  testWidgets('the two tiles open the list editors', (tester) async {
    desktopView(tester);
    await mount(tester, db, const SettingsScreen());
    final t = find.byKey(const ValueKey('settings-people-closeness'));
    await reveal(tester, t);
    await tester.tap(t);
    await settle(tester);
    expect(find.byKey(const ValueKey('closeness-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('closeness-close')));
    await settle(tester);
    final f = find.byKey(const ValueKey('settings-people-frequencies'));
    await reveal(tester, f);
    await tester.tap(f);
    await settle(tester);
    expect(find.byKey(const ValueKey('frequencies-dialog')), findsOneWidget);
    await unmount(tester);
  });
}
