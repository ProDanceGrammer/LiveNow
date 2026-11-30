import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../core/settings.dart';
import '../../domain/notification_rules.dart' show leadText;
import '../../domain/reminder_plan.dart';
import 'reminder_scheduler.dart';

/// The real notification centre: iOS, macOS and Android hold the scheduled
/// notifications themselves (they fire with the app closed and cost nothing
/// while waiting); Windows
/// has no such queue for an unpackaged app, so ONE timer waits for the next
/// moment and shows its toast (only while the app runs). Every failure is
/// swallowed: reminders must never be able to break the app.
class LocalNotificationsSink implements ReminderSink {
  LocalNotificationsSink({this.onOpenAction});

  /// Called with the action id when the user taps a notification.
  final void Function(String actionId)? onOpenAction;

  final _plugin = FlutterLocalNotificationsPlugin();
  bool? _ready;
  bool _asked = false;

  Timer? _timer;
  List<ReminderMoment> _pending = const [];

  static bool get _isIos => !kIsWeb && Platform.isIOS;
  static bool get _isMac => !kIsWeb && Platform.isMacOS;
  static bool get _isWindows => !kIsWeb && Platform.isWindows;
  static bool get _isAndroid => !kIsWeb && Platform.isAndroid;

  /// iOS and macOS both hand the system the nearest moments to schedule
  /// (it delivers them even when the app is closed); Windows keeps one timer.
  static bool get _isDarwin => _isIos || _isMac;

  /// Whether [platform] lets the system hold the scheduled notifications
  /// (iOS, macOS and Android) instead of an in-app timer (Windows).
  @visibleForTesting
  static bool systemHoldsReminders(TargetPlatform platform) =>
      platform == TargetPlatform.iOS ||
      platform == TargetPlatform.macOS ||
      platform == TargetPlatform.android;

  static bool get _systemQueue => _isDarwin || _isAndroid;

  /// Which platforms get reminders at all.
  static bool get supported => _systemQueue || _isWindows;

  /// Starts the plugin (once); false where reminders are unavailable.
  Future<bool> init() => _init();

  /// The action id of the notification that LAUNCHED the app (a tap while it
  /// was closed), or null. Ask once, after [init].
  Future<String?> launchActionId() async {
    if (!supported || !await _init()) return null;
    try {
      final d = await _plugin.getNotificationAppLaunchDetails();
      if (d?.didNotificationLaunchApp ?? false) {
        final id = d!.notificationResponse?.payload;
        return id == null || id.isEmpty ? null : id;
      }
    } catch (_) {}
    return null;
  }

  Future<bool> _init() async {
    if (_ready != null) return _ready!;
    try {
      await _plugin.initialize(
        onDidReceiveNotificationResponse: (response) {
          final id = response.payload;
          if (id != null && id.isNotEmpty) onOpenAction?.call(id);
        },
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
          macOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
          windows: WindowsInitializationSettings(
            appName: 'LiveNow',
            appUserModelId: 'io.livenow.LiveNow',
            guid: '6f1d6b0e-3c5a-4d6e-9a53-0b5d7f3a21c4',
          ),
        ),
      );
      _ready = true;
    } catch (_) {
      _ready = false;
    }
    return _ready!;
  }

  Future<void> _askPermission() async {
    if (_asked || !_systemQueue) return;
    _asked = true;
    try {
      if (_isAndroid) {
        // Android 13+ asks at runtime; older versions answer true at once.
        await _plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >()
            ?.requestNotificationsPermission();
      } else if (_isMac) {
        await _plugin
            .resolvePlatformSpecificImplementation<
              MacOSFlutterLocalNotificationsPlugin
            >()
            ?.requestPermissions(alert: true, sound: true);
      } else {
        await _plugin
            .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin
            >()
            ?.requestPermissions(alert: true, sound: true);
      }
    } catch (_) {}
  }

  static String _title(ReminderMoment m) => switch (m.kind) {
    ReminderKind.start => 'Starting now',
    ReminderKind.end => 'Time is up',
    ReminderKind.lead => leadText(m.lead!),
  };

  @override
  Future<void> replaceAll(List<ReminderMoment> moments) async {
    if (!supported) return;
    if (!await _init()) return;
    try {
      if (_systemQueue) {
        await _plugin.cancelAll();
        if (moments.isEmpty) return;
        await _askPermission();
        final zone = tz.getLocation(AppSettings.timeZoneName);
        for (final m in moments) {
          await _plugin.zonedSchedule(
            id: m.notificationId,
            scheduledDate: tz.TZDateTime.from(m.at, zone),
            notificationDetails: const NotificationDetails(
              android: AndroidNotificationDetails(
                'reminders',
                'Reminders',
                channelDescription: 'Start and end of your actions',
                importance: Importance.high,
                priority: Priority.high,
              ),
              iOS: DarwinNotificationDetails(),
              macOS: DarwinNotificationDetails(),
            ),
            title: _title(m),
            body: m.title,
            payload: m.actionId,
            androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          );
        }
      } else {
        _pending = moments;
        _arm();
      }
    } catch (_) {}
  }

  /// Windows: one timer for the soonest moment, re-armed after it fires.
  void _arm() {
    _timer?.cancel();
    _timer = null;
    if (_pending.isEmpty) return;
    final next = _pending.first;
    final wait = next.at.difference(DateTime.now().toUtc());
    _timer = Timer(wait.isNegative ? Duration.zero : wait, () async {
      _pending = _pending.skip(1).toList();
      try {
        await _plugin.show(
          id: next.notificationId,
          title: _title(next),
          body: next.title,
          payload: next.actionId,
          notificationDetails: const NotificationDetails(),
        );
      } catch (_) {}
      _arm();
    });
  }
}
