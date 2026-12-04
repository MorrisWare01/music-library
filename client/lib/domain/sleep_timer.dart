const sleepPresetMinutes = <int>[15, 30, 60, 90];

/// Longest sleep timer, written as 23:59.
const maxSleepMinutes = 23 * 60 + 59;

final class SleepTimerState {
  final int? minutes;
  final DateTime? endsAt;
  final bool fired;

  const SleepTimerState({this.minutes, this.endsAt, this.fired = false});

  static const off = SleepTimerState();
}

sealed class SleepCommand {
  const SleepCommand();
}

final class ArmSleep extends SleepCommand {
  final int minutes;
  final DateTime now;
  const ArmSleep(this.minutes, this.now);
}

final class CancelSleep extends SleepCommand {
  const CancelSleep();
}

final class TickSleep extends SleepCommand {
  final DateTime now;
  const TickSleep(this.now);
}

SleepTimerState reduceSleep(SleepTimerState state, SleepCommand command) {
  switch (command) {
    case ArmSleep(:final minutes, :final now):
      if (minutes < 1 || minutes > maxSleepMinutes) {
        return state;
      }
      return SleepTimerState(
        minutes: minutes,
        endsAt: now.add(Duration(minutes: minutes)),
      );
    case CancelSleep():
      return SleepTimerState.off;
    case TickSleep(:final now):
      final ends = state.endsAt;
      if (ends == null || now.isBefore(ends)) {
        return state;
      }
      return const SleepTimerState(fired: true);
  }
}

/// Hours and minutes fields. Empty field counts as 0. Null when the result is
/// outside 0:01–23:59.
int? parseCustomSleep(String hoursText, String minutesText) {
  final hoursRaw = hoursText.trim();
  final minutesRaw = minutesText.trim();
  if (hoursRaw.isEmpty && minutesRaw.isEmpty) {
    return null;
  }
  final hours = hoursRaw.isEmpty ? 0 : int.tryParse(hoursRaw);
  final minutes = minutesRaw.isEmpty ? 0 : int.tryParse(minutesRaw);
  if (hours == null || minutes == null) {
    return null;
  }
  if (hours < 0 || hours > 23 || minutes < 0 || minutes > 59) {
    return null;
  }
  final total = hours * 60 + minutes;
  if (total < 1 || total > maxSleepMinutes) {
    return null;
  }
  return total;
}

String formatSleepLength(int minutes) {
  final hours = minutes ~/ 60;
  final mins = minutes % 60;
  if (hours <= 0) {
    return '$mins 分钟';
  }
  if (mins == 0) {
    return '$hours 小时';
  }
  return '$hours 小时 $mins 分钟';
}

String formatSleepRemaining(Duration remaining) {
  final total = remaining.isNegative ? 0 : remaining.inSeconds;
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = total % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:$mm:$ss';
  }
  return '$mm:$ss';
}
