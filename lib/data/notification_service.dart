import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../domain/task.dart';
import '../domain/task_reminder.dart';

/// Stable notification id for a running task's reminder.
int reminderNotificationId(String taskId) => taskId.hashCode & 0x7FFFFFFF;

/// Schedules and cancels the elapsed-time alarms of running-task reminders on
/// the platform side, see `ElapsedReminder.kt`. flutter_local_notifications
/// anchors periodic repeats to the moment they are scheduled, which would
/// drift away from the task's start on every re-arm; the platform side chains
/// alarms anchored at the task's start instead.
const _elapsedChannel = MethodChannel('cc.angius.kronos/elapsed_reminder');

/// Schedules and cancels the notifications backing task reminders.
abstract interface class ReminderNotifier {
  /// Arms the reminder for a running task, replacing any previous schedule.
  Future<void> scheduleRunningTask(Task task, TaskReminder reminder);

  /// Removes the reminder of a running task, pending or already shown.
  Future<void> cancelRunningTask(Task task);

  /// Clears every pending reminder; used when re-syncing, typically on load.
  Future<void> cancelAllPending();

  /// Asks the user for permission to show notifications. A no-op before
  /// Android 13, where notifications are allowed by default.
  Future<void> requestPermissions();

  /// Immediately shows an example notification with the reminder's sound.
  Future<void> showPreview(TaskReminder reminder);
}

class NoopReminderNotifier implements ReminderNotifier {
  const NoopReminderNotifier();

  @override
  Future<void> scheduleRunningTask(Task task, TaskReminder reminder) async {}

  @override
  Future<void> cancelRunningTask(Task task) async {}

  @override
  Future<void> cancelAllPending() async {}

  @override
  Future<void> requestPermissions() async {}

  @override
  Future<void> showPreview(TaskReminder reminder) async {}
}

class LocalReminderNotifier implements ReminderNotifier {
  FlutterLocalNotificationsPlugin? _plugin;
  bool _initialized = false;

  Future<FlutterLocalNotificationsPlugin> _ensureInitialized() async {
    if (!_initialized) {
      final timezone = await FlutterTimezone.getLocalTimezone();
      tzdata.initializeTimeZones();
      tz.setLocalLocation(tz.getLocation(timezone.identifier));
      final plugin = _plugin ??= FlutterLocalNotificationsPlugin();
      // AndroidNotificationDetails small icons must be drawable resources;
      // the launcher icon only exists as a mipmap, which the plugin rejects.
      await plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_kronos_notification'),
        ),
      );
      _initialized = true;
    }
    return _plugin!;
  }

  /// Exact alarms are pre-granted on Android 12, but on newer versions users
  /// must allow them; fall back to inexact alarms when unavailable.
  Future<AndroidScheduleMode> _scheduleMode(
    FlutterLocalNotificationsPlugin plugin,
  ) async {
    try {
      final canScheduleExact = await plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.canScheduleExactNotifications();
      if (canScheduleExact ?? true) {
        return AndroidScheduleMode.exactAllowWhileIdle;
      }
    } catch (error) {
      debugPrint('Exact-alarm check failed, scheduling inexact: $error');
    }
    return AndroidScheduleMode.inexactAllowWhileIdle;
  }

  AndroidNotificationDetails _details(TaskReminder reminder) {
    final sound = reminderSoundFor(reminder.sound);
    final resource = sound.resource;
    return AndroidNotificationDetails(
      _channelId(reminder),
      'Task timers',
      channelDescription:
          'Reminders fired while a timed task is running, with the chosen sound.',
      ticker: 'Task timer',
      importance: Importance.max,
      priority: Priority.high,
      sound: resource == null
          ? null
          : RawResourceAndroidNotificationSound(resource),
    );
  }

  String _channelId(TaskReminder reminder) {
    final sound = reminderSoundFor(reminder.sound);
    return sound.resource == null
        ? 'kronos_reminder'
        : 'kronos_reminder_${sound.key}';
  }

  @override
  Future<void> scheduleRunningTask(Task task, TaskReminder reminder) async {
    final body =
        '“${task.name}” has been running for '
        '${_intervalLabel(reminder.interval)}.';
    final id = reminderNotificationId(task.id);
    try {
      if (reminder.repeats) {
        // Stop any pending plugin alarm for this task first (e.g. left over
        // from before the reminders were chained on the platform side).
        await _cancelPlugin(id);
        await _scheduleElapsed(task, body, reminder);
        return;
      }
      final plugin = await _ensureInitialized();
      final details = NotificationDetails(android: _details(reminder));
      final scheduleMode = await _scheduleMode(plugin);
      await plugin.cancel(id: id);
      final scheduledAt = tz.TZDateTime.from(
        task.startedAt,
        tz.local,
      ).add(reminder.interval);
      // A one-time reminder whose window already elapsed has nothing left
      // to remind about.
      if (!scheduledAt.isAfter(tz.TZDateTime.now(tz.local))) return;
      await plugin.zonedSchedule(
        id: id,
        title: task.name,
        body: body,
        scheduledDate: scheduledAt,
        notificationDetails: details,
        androidScheduleMode: scheduleMode,
      );
    } catch (error) {
      // Scheduling needs the Android platform; when it is missing (unit
      // tests, non-Android host) remembering the reminder is still enough.
      debugPrint('Task reminder scheduling failed: $error');
    }
  }

  /// Chains a repeating reminder's alarms on the platform side, anchored at
  /// the task's start so every occurrence lands at start + n * interval.
  Future<void> _scheduleElapsed(
    Task task,
    String body,
    TaskReminder reminder,
  ) async {
    final sound = reminderSoundFor(reminder.sound);
    await _elapsedChannel.invokeMethod<void>('schedule', {
      'id': reminderNotificationId(task.id),
      'title': task.name,
      'body': body,
      'channelId': _channelId(reminder),
      'sound': sound.resource ?? '',
      'startedAt': task.startedAt.millisecondsSinceEpoch,
      'interval': reminder.interval.inMilliseconds,
    });
  }

  Future<void> _cancelPlugin(int id) async {
    try {
      final plugin = await _ensureInitialized();
      await plugin.cancel(id: id);
    } catch (error) {
      debugPrint('Task reminder cancellation failed: $error');
    }
  }

  @override
  Future<void> cancelRunningTask(Task task) async {
    final id = reminderNotificationId(task.id);
    await _cancelPlugin(id);
    // Repeating reminders chain natively; stop that chain too.
    try {
      await _elapsedChannel.invokeMethod<void>('cancel', {'id': id});
    } catch (error) {
      debugPrint('Elapsed reminder cancellation failed: $error');
    }
  }

  @override
  Future<void> cancelAllPending() async {
    try {
      final plugin = await _ensureInitialized();
      await plugin.cancelAllPendingNotifications();
    } catch (error) {
      debugPrint('Task reminder reset failed: $error');
    }
    try {
      await _elapsedChannel.invokeMethod<void>('cancelAll');
    } catch (error) {
      debugPrint('Elapsed reminder reset failed: $error');
    }
  }

  @override
  Future<void> requestPermissions() async {
    try {
      final plugin = await _ensureInitialized();
      await plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
    } catch (error) {
      debugPrint('Task reminder permission request failed: $error');
    }
  }

  @override
  Future<void> showPreview(TaskReminder reminder) async {
    const body = 'Example of the sound this reminder will play.';
    try {
      await requestPermissions();
      final plugin = await _ensureInitialized();
      await plugin.show(
        id: 1,
        title: 'Task timer',
        body: body,
        notificationDetails: NotificationDetails(android: _details(reminder)),
      );
    } catch (error) {
      debugPrint('Task reminder preview failed: $error');
    }
  }

  static String _intervalLabel(Duration interval) {
    final totalMinutes = interval.inMinutes;
    if (totalMinutes < 60) return '$totalMinutes min';
    final hours = totalMinutes ~/ 60;
    final minutes = totalMinutes % 60;
    return minutes == 0
        ? '$hours h'
        : '$hours h ${minutes.toString().padLeft(2, '0')} min';
  }
}
