import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/reminders/local_notifications_sink.dart';
import '../../data/backup/auto_backup.dart' show AutoBackupOutcome;
import '../accounts/account_settings.dart';
import '../all_day_week.dart' show kShowDoneAllDayKey, showDoneAllDayProvider;
import '../../core/error_log.dart';
import '../backup_providers.dart';
import '../data_imports.dart';
import '../device_prefs.dart' show setDevicePrefBool;
import '../touchpad.dart';
import '../reminders.dart';
import '../saved_location.dart';
import '../widgets/app_toast.dart';
import '../notch_side.dart';
import '../text_tool_access.dart';
import '../work_hours.dart';
import '../layout.dart';
import '../../domain/work_hours.dart';
import '../theme_mode.dart';
import '../theme/glass_theme.dart';
import '../widgets/glass.dart' show GlassPage;
import '../widgets/param_icons.dart';
import '../widgets/people_lists_dialogs.dart' show PeopleSettingsPanel;
import '../widgets/section_block.dart';
import '../widgets/time_zone_settings.dart';
import '../sync_providers.dart' show hubConnectedProvider;
import '../widgets/ai_hub_settings.dart';
import '../widgets/sync_settings_dialog.dart' show SyncSettingsBody;

/// The Settings page (phone and desktop): sync, light/dark mode and every
/// import / export in one place.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => const GlassPage(child: SettingsScreen()),
    ),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final dark = ref.watch(themeModeProvider) == ThemeMode.dark;
    final hours = ref.watch(workHoursProvider);

    Widget title(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 0),
      child: Text(text, style: theme.textTheme.titleMedium),
    );

    Widget tile(
      String key,
      IconData? icon,
      String label,
      Future<void> Function(BuildContext, WidgetRef) run, {
      String? subtitle,
      Widget? leading,
    }) => ListTile(
      key: ValueKey(key),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      leading: leading ?? Icon(icon),
      title: Text(label),
      subtitle: subtitle == null ? null : Text(subtitle),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => run(context, ref),
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            children: [
              const AccountSettingsSection(),
              title('Sync'),
              const _Panel(
                child: Padding(
                  padding: EdgeInsets.all(12),
                  child: SyncSettingsBody(),
                ),
              ),
              // The assistant's settings live on the hub: shown when connected.
              if (ref.watch(hubConnectedProvider)) ...[
                title('Assistant'),
                const _Panel(child: AiHubSettings()),
              ],
              title('Appearance'),
              SectionBlock(
                padding: const EdgeInsets.all(12),
                child: SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<ThemeMode>(
                    key: const ValueKey('settings-theme'),
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(
                        value: ThemeMode.light,
                        icon: Icon(Icons.light_mode_outlined),
                        label: Text('Light'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.dark,
                        icon: Icon(Icons.dark_mode_outlined),
                        label: Text('Dark'),
                      ),
                    ],
                    selected: {dark ? ThemeMode.dark : ThemeMode.light},
                    onSelectionChanged: (s) =>
                        ref.read(themeModeProvider.notifier).setMode(s.first),
                  ),
                ),
              ),
              title('Time zones'),
              const _Panel(child: TimeZoneSettings()),
              title('Actions'),
              _Panel(
                child: SwitchListTile(
                  key: const ValueKey('settings-show-done-all-day'),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                  title: const Text('Show done all-day actions in the week strip'),
                  subtitle: const Text(
                    'The strip above Current Actions. Off: an all-day action '
                    'disappears from it when you tick it done',
                  ),
                  value: ref.watch(showDoneAllDayProvider),
                  onChanged: (v) =>
                      setDevicePrefBool(ref, kShowDoneAllDayKey, v),
                ),
              ),
              title('People'),
              const _Panel(child: PeopleSettingsPanel()),
              if (defaultTargetPlatform == TargetPlatform.windows ||
                  defaultTargetPlatform == TargetPlatform.macOS ||
                  defaultTargetPlatform == TargetPlatform.linux) ...[
                title('Touchpad'),
                _Panel(
                  child: Column(
                    children: [
                      SwitchListTile(
                        key: const ValueKey('settings-touchpad-invert-x'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                        ),
                        title: const Text('Reverse the sideways swipe'),
                        subtitle: const Text(
                          'Calendar: two fingers left = next day, right = '
                          'previous day. On: the other way round. Also moves '
                          'the Mindmap sideways',
                        ),
                        value: ref.watch(touchpadInvertXProvider),
                        onChanged: (v) =>
                            setDevicePrefBool(ref, kTouchpadInvertX, v),
                      ),
                      SwitchListTile(
                        key: const ValueKey('settings-touchpad-invert-y'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                        ),
                        title: const Text('Reverse the up / down swipe'),
                        subtitle: const Text(
                          'Scrolling the Calendar and moving the Mindmap '
                          'up and down by touchpad. A mouse wheel is not '
                          'changed',
                        ),
                        value: ref.watch(touchpadInvertYProvider),
                        onChanged: (v) =>
                            setDevicePrefBool(ref, kTouchpadInvertY, v),
                      ),
                    ],
                  ),
                ),
              ],
              if (defaultTargetPlatform == TargetPlatform.windows) ...[
                title('Other programs'),
                _Panel(
                  child: SwitchListTile(
                    key: const ValueKey('settings-text-tool-access'),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                    title: const Text('Let other programs see the text fields'),
                    subtitle: const Text(
                      'For dictation and text-editing tools that find the '
                      'focused text through Windows accessibility. Try it if '
                      'such a tool does nothing in LiveNow. Uses a little '
                      'more CPU on busy screens',
                    ),
                    value: ref.watch(textToolAccessProvider),
                    onChanged: (v) =>
                        setDevicePrefBool(ref, kTextToolAccessKey, v),
                  ),
                ),
              ],
              if (LocalNotificationsSink.supported) ...[
                title('Notifications'),
                _Panel(
                  child: SwitchListTile(
                    key: const ValueKey('settings-reminders'),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                    title: const Text(
                      'Remind me when an action starts or ends',
                    ),
                    subtitle: Text(
                      // Windows (the only other platform here) keeps them itself.
                      defaultTargetPlatform != TargetPlatform.windows
                          ? 'Delivered by the system, also while LiveNow is closed'
                          : 'Only while LiveNow is open',
                    ),
                    value: ref.watch(remindersEnabledProvider),
                    onChanged: (v) =>
                        ref.read(remindersEnabledProvider.notifier).set(v),
                  ),
                ),
              ],
              if (usePhoneLayout(context)) ...[
                title('Screen'),
                _Panel(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Notch side (phone held sideways)'),
                        const SizedBox(height: 2),
                        Text(
                          'Full-screen views keep a free band on this side and '
                          'use the other side for more width',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          children: [
                            ChoiceChip(
                              key: const ValueKey('settings-notch-left'),
                              label: const Text('Left'),
                              selected: ref.watch(notchOnLeftProvider),
                              onSelected: (_) => ref
                                  .read(notchOnLeftProvider.notifier)
                                  .set(true),
                            ),
                            ChoiceChip(
                              key: const ValueKey('settings-notch-right'),
                              label: const Text('Right'),
                              selected: !ref.watch(notchOnLeftProvider),
                              onSelected: (_) => ref
                                  .read(notchOnLeftProvider.notifier)
                                  .set(false),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              title('Working hours'),
              _Panel(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    children: [
                      _TimeTile(
                        tileKey: 'settings-work-start',
                        icon: Icons.wb_sunny_outlined,
                        label: 'Work starts',
                        minutes: hours.workStart,
                        onPick: (m) => _setHours(
                          context,
                          ref,
                          hours.copyWith(workStart: m),
                        ),
                      ),
                      _TimeTile(
                        tileKey: 'settings-work-end',
                        icon: Icons.nightlight_outlined,
                        label: 'Work ends',
                        subtitle: '"After work" postpones go here',
                        minutes: hours.workEnd,
                        onPick: (m) =>
                            _setHours(context, ref, hours.copyWith(workEnd: m)),
                      ),
                      _TimeTile(
                        tileKey: 'settings-morning',
                        icon: Icons.wb_twilight_rounded,
                        label: 'Morning',
                        subtitle:
                            'The time "morning" postpones go to (it may differ '
                            'from the start of work)',
                        minutes: hours.morning,
                        onPick: (m) =>
                            _setHours(context, ref, hours.copyWith(morning: m)),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Working days',
                              style: Theme.of(context).textTheme.bodyLarge,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Next working morning and "What is done?" skip '
                              'the other days',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                for (var d = 1; d <= 7; d++)
                                  FilterChip(
                                    key: ValueKey('settings-workday-$d'),
                                    label: Text(
                                      const [
                                        'Mon',
                                        'Tue',
                                        'Wed',
                                        'Thu',
                                        'Fri',
                                        'Sat',
                                        'Sun',
                                      ][d - 1],
                                    ),
                                    selected: hours.workingWeekdays.contains(d),
                                    onSelected: (on) => _setHours(
                                      context,
                                      ref,
                                      hours.copyWith(
                                        workingWeekdays: {
                                          ...hours.workingWeekdays,
                                        }..addAll(on ? {d} : {})
                                          ..removeWhere((x) => !on && x == d),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              title('Backup'),
              _Panel(
                child: Column(
                  children: [
                    tile(
                      'settings-export-backup',
                      Icons.archive_outlined,
                      'Export everything (.livenow)',
                      exportBackupCompact,
                      subtitle: 'One compact file with all your data',
                    ),
                    tile(
                      'settings-export-backup-csv',
                      Icons.table_chart_outlined,
                      'Export as CSV files',
                      exportBackupCsv,
                      subtitle: 'One file per table',
                    ),
                    tile(
                      'settings-export-backup-db',
                      Icons.storage_outlined,
                      'Export a database copy',
                      exportBackupSqlite,
                      subtitle: 'A SQLite file',
                    ),
                    tile(
                      'settings-import-backup',
                      Icons.restore_page_outlined,
                      'Import a backup',
                      importBackup,
                      subtitle: 'Merge into, or replace, the current data',
                    ),
                    if (autoBackupVisible) const _AutoBackupBlock(),
                  ],
                ),
              ),
              title('Import'),
              _Panel(
                child: Column(
                  children: [
                    tile(
                      'settings-import-actions',
                      Icons.checklist_rounded,
                      'Actions (CSV)',
                      importActionsCsv,
                      subtitle: 'Notion actions export',
                    ),
                    tile(
                      'settings-import-templates',
                      Icons.dashboard_customize,
                      'Templates (CSV)',
                      importTemplatesCsv,
                      subtitle: 'Same Notion export, as templates',
                    ),
                    tile(
                      'settings-import-growth',
                      Icons.insights,
                      'Growth directions (CSV)',
                      importGrowthCsv,
                      subtitle: 'Replaces all growth directions',
                    ),
                    tile(
                      'settings-import-growth-icons',
                      Icons.emoji_emotions_outlined,
                      'Growth direction icons',
                      importGrowthIcons,
                      subtitle: 'Saved Notion page or name + emoji list',
                    ),
                    tile(
                      'settings-import-budget',
                      Icons.account_balance_wallet_outlined,
                      'Budget (CSV or backup)',
                      importBudgetData,
                      subtitle: 'Replaces the budget data',
                    ),
                    tile(
                      'settings-import-budget-icons',
                      null,
                      'Budget category icons (CSV)',
                      importBudgetIcons,
                      leading: const ParamIcon(Param.categories, size: 24),
                    ),
                  ],
                ),
              ),
              title('Export'),
              _Panel(
                child: Column(
                  children: [
                    tile(
                      'settings-export-budget-json',
                      Icons.save_alt,
                      'Budget backup (JSON)',
                      exportBudgetJson,
                    ),
                    tile(
                      'settings-export-budget-csv',
                      Icons.table_chart_outlined,
                      'Budget CSV files',
                      exportBudgetCsv,
                    ),
                  ],
                ),
              ),
              title('About'),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                child: Text(
                  'Flag emoji on Windows are drawn with Twemoji '
                  '(© Twitter, Inc. and other contributors, CC-BY 4.0).',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              FutureBuilder<String?>(
                future: ErrorLog.path(),
                builder: (context, snap) => snap.data == null
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                        child: SelectableText(
                          key: const ValueKey('settings-error-log'),
                          'Error log (send it when something does nothing): '
                          '${snap.data}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A rounded glass-tinted panel that is itself a Material, so the ListTiles
/// inside paint their ink on it (a decorated Container around them would hide
/// it).
class _Panel extends StatelessWidget {
  const _Panel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final g = context.glass;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: g.fill.withValues(alpha: g.fill.a * 0.5),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(GlassTheme.radiusControl),
          side: BorderSide(color: g.border),
        ),
        child: child,
      ),
    );
  }
}

/// Applies new working hours, or says why they are refused.
void _setHours(BuildContext context, WidgetRef ref, WorkHours hours) {
  final problem = ref.read(workHoursProvider.notifier).set(hours);
  if (problem != null) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(problem)));
  }
}

/// A settings row showing a time of day; a tap opens the time picker.
class _TimeTile extends StatelessWidget {
  const _TimeTile({
    required this.tileKey,
    required this.icon,
    required this.label,
    required this.minutes,
    required this.onPick,
    this.subtitle,
  });

  final String tileKey;
  final IconData icon;
  final String label;
  final String? subtitle;
  final int minutes;
  final ValueChanged<int> onPick;

  @override
  Widget build(BuildContext context) => ListTile(
    key: ValueKey(tileKey),
    contentPadding: const EdgeInsets.symmetric(horizontal: 16),
    leading: Icon(icon),
    title: Text(label),
    subtitle: subtitle == null ? null : Text(subtitle!),
    trailing: Text(
      WorkHours.format(minutes),
      style: Theme.of(context).textTheme.titleMedium,
    ),
    onTap: () async {
      final picked = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: child!,
        ),
      );
      if (picked != null) onPick(picked.hour * 60 + picked.minute);
    },
  );
}

/// "Back up every 5 hours" into a folder of your choice (desktop): the switch,
/// the folder, "Back up now" and the result of the last run.
class _AutoBackupBlock extends ConsumerWidget {
  const _AutoBackupBlock();

  static String _ago(DateTime t) {
    final l = t.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(l.day)}-${two(l.month)}-${l.year} ${two(l.hour)}:${two(l.minute)}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(autoBackupSettingsProvider);
    final notifier = ref.read(autoBackupSettingsProvider.notifier);

    Future<bool> chooseFolder() async {
      final dir = await ref.read(backupFilesProvider).pickFolder();
      if (dir == null) return false;
      await notifier.setFolder(dir);
      return true;
    }

    final status = s.lastError != null
        ? 'Last backup failed: ${s.lastError}'
        : s.lastRunAt == null
        ? 'No backup yet'
        : 'Last check ${_ago(s.lastRunAt!)}'
              '${s.lastFile == null ? '' : '; newest file ${s.lastFile!.split(RegExp(r'[\\/]')).last}'}';

    return Column(
      children: [
        const Divider(height: 1),
        SwitchListTile(
          key: const ValueKey('settings-auto-backup'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          secondary: const Icon(Icons.schedule),
          title: const Text('Back up every 5 hours'),
          subtitle: const Text(
            'Keeps the newest 5 files in your folder; skips a run when '
            'nothing changed. Restore with "Import a backup".',
          ),
          value: s.enabled,
          onChanged: (on) async {
            if (on && s.folder == null && !await chooseFolder()) return;
            await notifier.setEnabled(on);
          },
        ),
        ListTile(
          key: const ValueKey('settings-auto-backup-folder'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          leading: const Icon(Icons.folder_outlined),
          title: const Text('Backup folder'),
          subtitle: Text(s.folder ?? 'Choose a folder'),
          trailing: const Icon(Icons.chevron_right),
          onTap: chooseFolder,
        ),
        ListTile(
          key: const ValueKey('settings-auto-backup-now'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          leading: const Icon(Icons.backup_outlined),
          title: const Text('Back up now'),
          subtitle: Text(status),
          onTap: s.folder == null
              ? null
              : () async {
                  final overlay = rootOverlayOf(context);
                  final r = await notifier.backupNow();
                  final path = r.path;
                  if (r.outcome == AutoBackupOutcome.written && path != null) {
                    showSavedToast(overlay, 'Backup saved: ', path);
                  } else {
                    showInfoToast(
                      overlay,
                      'Backup failed: ${r.error ?? r.outcome.name}',
                    );
                  }
                },
        ),
      ],
    );
  }
}
