import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/app_settings_service.dart';

void main() {
  late AppDatabase db;
  late AppSettingsService s;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    s = AppSettingsService(db);
  });
  tearDown(() => db.close());

  test('defaults when unset', () async {
    expect(await s.get(AppSettingKeys.meetPrefix), 'Meet ');
    expect(await s.getInt(AppSettingKeys.overdueDays), 2);
    expect(await s.getInt(AppSettingKeys.giftDays), 14);
    expect(
      await s.fill(AppSettingKeys.birthdayName, 'Mom'),
      'Birthday of +Mom',
    );
    expect(
      await s.fill(AppSettingKeys.giftName, 'Mom'),
      'Buy a gift to birthday for Mom',
    );
  });

  test('birthday always carries +Name, never ++; the gift never has one', () async {
    await s.set(AppSettingKeys.birthdayName, 'Party for {Name}');
    expect(
      await s.fill(AppSettingKeys.birthdayName, 'Mom'),
      'Party for +Mom',
    );
    await s.set(AppSettingKeys.giftName, 'Gift +{Name}!');
    expect(await s.fill(AppSettingKeys.giftName, 'Mom'), 'Gift Mom!');
    await s.set(AppSettingKeys.giftName, 'Gift for {Name}');
    expect(await s.fill(AppSettingKeys.giftName, 'Mom'), 'Gift for Mom');
    // Other keys are filled as written.
    await s.set(AppSettingKeys.meetPrefix, 'x {Name}');
    expect(await s.fill(AppSettingKeys.meetPrefix, 'Mom'), 'x Mom');
  });

  test('set overwrites and watch emits', () async {
    await s.set(AppSettingKeys.giftDays, '7');
    await s.set(AppSettingKeys.giftDays, '10');
    expect(await s.getInt(AppSettingKeys.giftDays), 10);
    expect(await s.watch(AppSettingKeys.giftDays).first, '10');
    final all = await s.watchAll().first;
    expect(all[AppSettingKeys.giftDays], '10');
    expect(all[AppSettingKeys.meetPrefix], 'Meet ');
  });

  test('a non-number falls back to the default', () async {
    await s.set(AppSettingKeys.overdueDays, 'abc');
    expect(await s.getInt(AppSettingKeys.overdueDays), 2);
  });

  test('{Name} template filling', () {
    expect(fillNameTemplate('Hi {Name}, {Name}!', 'Al'), 'Hi Al, Al!');
  });
}
