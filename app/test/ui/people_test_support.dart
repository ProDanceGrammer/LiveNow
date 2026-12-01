import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/core/settings.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/data/people_seed.dart';
import 'package:livenow/domain/action_service.dart';
import 'package:livenow/domain/people_service.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/providers.dart';

/// Shared setup of the People UI tests: an in-memory database (foreign keys on,
/// starter lists seeded by the migration) and a few helpers.
void initPeopleTestZone() {
  initPostponeTimeZoneData();
  AppSettings.setTimeZoneName('Europe/Istanbul');
}

AppDatabase newPeopleDb() => AppDatabase.forTesting(
  NativeDatabase.memory(
    setup: (raw) => raw.execute('PRAGMA foreign_keys = ON;'),
  ),
);

PeopleService peopleServiceOf(AppDatabase db) =>
    PeopleService(db, ActionService(db));

String famId() => closenessSeedId(0);
String friendId() => closenessSeedId(2);
String weekId() => frequencySeedId(0);

/// Real delays between pumps: Drift streams and `runAsync` work need them.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
}

void desktopView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> mount(WidgetTester tester, AppDatabase db, Widget home) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(home: home),
    ),
  );
  await settle(tester);
}
