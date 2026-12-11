
import '../core/time_codec.dart';
import '../data/database.dart';

/// Keys of the synced `app_settings` table, with their defaults.
abstract final class AppSettingKeys {
  static const meetPrefix = 'people.meet_prefix';
  static const overdueDays = 'people.overdue_days';
  static const birthdayName = 'people.birthday_name';
  static const giftName = 'people.gift_name';
  static const giftDays = 'people.gift_days';

  /// Budget Overview: ids of the categories hidden with the eye icon (they
  /// sit in a "Hidden" group under the boards), comma-separated. Synced, so
  /// every device hides the same ones.
  static const budgetOverviewHidden = 'budget.overview_hidden';

  static const Map<String, String> defaults = {
    meetPrefix: 'Meet ',
    overdueDays: '2',
    birthdayName: 'Birthday of +{Name}',
    giftName: 'Buy a gift to birthday for {Name}',
    giftDays: '14',
  };
}

/// `{Name}` replaced by [name].
String fillNameTemplate(String template, String name) =>
    template.replaceAll('{Name}', name);

/// Like [fillNameTemplate], but the result always carries `+name` (a template
/// with `{Name}` and no `+` before it gets one; `+{Name}` is not doubled), so
/// the action is an interaction of that person.
String fillMentionTemplate(String template, String name) => template
    .replaceAll('+{Name}', '{Name}')
    .replaceAll('{Name}', '+$name');

/// The pre-`+` spelling of a birthday/gift name (what older actions carry).
String fillLegacyTemplate(String template, String name) =>
    template.replaceAll('+{Name}', '{Name}').replaceAll('{Name}', name);

/// Get / set / watch of the synced settings (defaults when a key is unset).
class AppSettingsService {
  AppSettingsService(this.db);

  final AppDatabase db;

  Future<String> get(String key) async {
    final row = await (db.select(
      db.appSettingsTable,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value ?? AppSettingKeys.defaults[key] ?? '';
  }

  /// A whole-number setting; the default when unset or not a number.
  Future<int> getInt(String key) async {
    final fallback = int.tryParse(AppSettingKeys.defaults[key] ?? '') ?? 0;
    return int.tryParse((await get(key)).trim()) ?? fallback;
  }

  Future<void> set(String key, String value) => db
      .into(db.appSettingsTable)
      .insertOnConflictUpdate(
        AppSettingsTableCompanion.insert(
          key: key,
          value: value,
          updatedAt: dateTimeToDb(DateTime.now())!,
        ),
      );

  Stream<String> watch(String key) =>
      (db.select(db.appSettingsTable)..where((t) => t.key.equals(key)))
          .watchSingleOrNull()
          .map((r) => r?.value ?? AppSettingKeys.defaults[key] ?? '');

  /// Every People key with its current value.
  Stream<Map<String, String>> watchAll() => db
      .select(db.appSettingsTable)
      .watch()
      .map(
        (rows) => {
          ...AppSettingKeys.defaults,
          for (final r in rows) r.key: r.value,
        },
      );

  /// The setting [key] as a template filled with [name]. The birthday name
  /// always contains `+name`; the gift never does.
  Future<String> fill(String key, String name) async {
    final t = await get(key);
    if (key == AppSettingKeys.birthdayName) return fillMentionTemplate(t, name);
    // The gift is NOT an interaction: no +name, even if the template has one.
    if (key == AppSettingKeys.giftName) return fillLegacyTemplate(t, name);
    return fillNameTemplate(t, name);
  }
}
