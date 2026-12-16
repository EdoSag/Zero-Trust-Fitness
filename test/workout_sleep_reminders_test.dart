import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:zerotrust_fitness/core/services/reminder_service.dart';
import 'package:zt_reminders/zt_reminders.dart';

void main() {
  late ZtMemoryNotifications phone;
  late ReminderService service;

  const off = ReminderSettings(
    movementEnabled: false,
    hydrationEnabled: false,
    workoutEnabled: false,
    workoutDays: [],
    workoutTime: TimeOfDay(hour: 7, minute: 0),
    sleepEnabled: false,
    sleepTime: TimeOfDay(hour: 22, minute: 0),
    measurementEnabled: false,
  );
  final on = off.copyWith(
    workoutEnabled: true,
    workoutDays: [DateTime.monday, DateTime.friday],
    workoutTime: const TimeOfDay(hour: 18, minute: 30),
    sleepEnabled: true,
    sleepTime: const TimeOfDay(hour: 22, minute: 15),
  );

  /// One the app schedules itself (hourly, weekly, the weekly summary).
  void scheduledByTheApp(int id) => phone.scheduled[id] = ZtScheduledReminder(
    id: id,
    title: 'Own $id',
    channel: const ZtReminderChannel(id: 'zt_health_own', name: 'Own'),
    when: tz.TZDateTime.utc(2030),
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    phone = ZtMemoryNotifications();
    service = ReminderService.withReminders(
      ZtReminders(platform: phone, deviceZone: () async => 'UTC'),
    );
  });

  test(
    'workout days and bedtime keep their ids, channels and repeats',
    () async {
      await service.syncWorkoutAndSleep(on);

      expect(phone.scheduled.keys, unorderedEquals([1003, 1007, 1010]));
      final monday = phone.scheduled[1003]!;
      expect(monday.match, DateTimeComponents.dayOfWeekAndTime);
      expect(monday.when!.weekday, DateTime.monday);
      expect([monday.when!.hour, monday.when!.minute], [18, 30]);
      expect(phone.scheduled[1007]!.when!.weekday, DateTime.friday);
      final sleep = phone.scheduled[1010]!;
      expect(sleep.match, DateTimeComponents.time);
      expect([sleep.when!.hour, sleep.when!.minute], [22, 15]);

      expect(monday.channel.id, 'zt_health_workout');
      expect(sleep.channel.id, 'zt_health_sleep');
      for (final r in phone.scheduled.values) {
        expect(r.channel.importance, Importance.low);
        expect(r.channel.priority, Priority.low);
        expect(r.exact, isFalse);
      }
    },
  );

  test(
    "leaves the app's own reminders alone, cancels what isn't wanted",
    () async {
      for (final id in [1001, 1002, 1011, 1012]) {
        scheduledByTheApp(id);
      }
      await service.syncWorkoutAndSleep(on);
      // Friday dropped, bedtime off.
      await service.syncWorkoutAndSleep(
        on.copyWith(workoutDays: [DateTime.monday], sleepEnabled: false),
      );

      expect(
        phone.scheduled.keys,
        unorderedEquals([1001, 1002, 1011, 1012, 1003]),
      );
      expect(phone.scheduled[1001]!.title, 'Own 1001');

      await service.syncWorkoutAndSleep(off);
      expect(phone.scheduled.keys, unorderedEquals([1001, 1002, 1011, 1012]));
    },
  );

  test('a sync with nothing changed sets nothing again', () async {
    await service.syncWorkoutAndSleep(on);
    phone.log.clear();
    await service.syncWorkoutAndSleep(on);
    expect(phone.log, isEmpty);
  });

  test('cancelAll drops every reminder and the hydration count', () async {
    SharedPreferences.setMockInitialValues({
      kReminderHydrationCountFrom: 1700000000000,
    });
    scheduledByTheApp(1002);
    await service.syncWorkoutAndSleep(on);
    await service.cancelAll();

    expect(phone.scheduled, isEmpty);
    expect(
      (await SharedPreferences.getInstance()).getInt(
        kReminderHydrationCountFrom,
      ),
      isNull,
    );
  });

  test('asks for notifications only, not exact alarms', () async {
    expect(await service.requestPermission(), isTrue);
    expect(phone.permissionAsks, 1);
    expect(phone.exactAlarmAsks, 0);
  });
}
