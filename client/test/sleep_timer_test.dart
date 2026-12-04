import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/sleep_timer.dart';

void main() {
  test('custom sleep accepts 0:01 through 23:59 and rejects the rest', () {
    expect(sleepPresetMinutes, [15, 30, 60, 90]);
    expect(maxSleepMinutes, 23 * 60 + 59);

    expect(parseCustomSleep('', ''), isNull);
    expect(parseCustomSleep('0', '0'), isNull);
    expect(parseCustomSleep('0', ''), isNull);
    expect(parseCustomSleep('', '0'), isNull);
    expect(parseCustomSleep('24', '0'), isNull);
    expect(parseCustomSleep('23', '60'), isNull);
    expect(parseCustomSleep('-1', '1'), isNull);
    expect(parseCustomSleep('abc', '1'), isNull);

    expect(parseCustomSleep('0', '1'), 1);
    expect(parseCustomSleep('', '45'), 45);
    expect(parseCustomSleep('1', ''), 60);
    expect(parseCustomSleep('1', '30'), 90);
    expect(parseCustomSleep('01', '05'), 65);
    expect(parseCustomSleep('23', '59'), maxSleepMinutes);

    expect(formatSleepLength(15), '15 分钟');
    expect(formatSleepLength(60), '1 小时');
    expect(formatSleepLength(90), '1 小时 30 分钟');
    expect(formatSleepLength(maxSleepMinutes), '23 小时 59 分钟');
    expect(formatSleepRemaining(Duration.zero), '00:00');
    expect(formatSleepRemaining(const Duration(seconds: -5)), '00:00');
    expect(formatSleepRemaining(const Duration(seconds: 65)), '01:05');
    expect(formatSleepRemaining(const Duration(hours: 1, minutes: 2, seconds: 3)), '1:02:03');
  });

  test('timer arms until the deadline and then fires', () {
    final now = DateTime.utc(2026, 12, 2, 8);
    expect(identical(reduceSleep(SleepTimerState.off, ArmSleep(0, now)), SleepTimerState.off), isTrue);
    expect(
      identical(reduceSleep(SleepTimerState.off, ArmSleep(maxSleepMinutes + 1, now)), SleepTimerState.off),
      isTrue,
    );

    final armed = reduceSleep(SleepTimerState.off, ArmSleep(15, now));
    expect(armed.minutes, 15);
    expect(armed.endsAt, now.add(const Duration(minutes: 15)));
    expect(armed.fired, isFalse);

    final replaced = reduceSleep(armed, ArmSleep(maxSleepMinutes, now));
    expect(replaced.minutes, maxSleepMinutes);
    expect(replaced.endsAt, now.add(const Duration(minutes: maxSleepMinutes)));
    expect(
      identical(
        reduceSleep(replaced, TickSleep(replaced.endsAt!.subtract(const Duration(seconds: 1)))),
        replaced,
      ),
      isTrue,
    );

    final fired = reduceSleep(replaced, TickSleep(replaced.endsAt!));
    expect(fired.fired, isTrue);
    expect(fired.endsAt, isNull);
    expect(reduceSleep(replaced, TickSleep(replaced.endsAt!.add(const Duration(seconds: 1)))).fired, isTrue);
    expect(identical(reduceSleep(replaced, const CancelSleep()), SleepTimerState.off), isTrue);
    expect(identical(reduceSleep(SleepTimerState.off, const CancelSleep()), SleepTimerState.off), isTrue);
  });
}
