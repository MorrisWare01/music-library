import 'package:material_ui/material_ui.dart';

import '../domain/sleep_timer.dart';

/// Shared timer controls for settings and the mobile player sheet.
class SleepTimerControls extends StatelessWidget {
  const SleepTimerControls({
    super.key,
    required this.sleep,
    required this.onCancel,
    required this.onArm,
    required this.onCustom,
  });

  final SleepTimerState sleep;
  final VoidCallback onCancel;
  final ValueChanged<int> onArm;
  final VoidCallback onCustom;

  @override
  Widget build(BuildContext context) {
    final ends = sleep.endsAt;
    final minutes = sleep.minutes;
    final custom = minutes != null && !sleepPresetMinutes.contains(minutes);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          title: const Text('定时关闭'),
          subtitle: Text(
            ends == null
                ? '到时暂停播放'
                : '剩余 ${formatSleepRemaining(ends.difference(DateTime.now()))}',
          ),
          value: ends != null,
          onChanged: (enabled) {
            if (enabled) {
              onArm(sleepPresetMinutes.first);
            } else {
              onCancel();
            }
          },
        ),
        if (ends != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    for (final preset in sleepPresetMinutes) ...[
                      Expanded(
                        child: _DurationChoice(
                          label: '$preset 分钟',
                          selected: minutes == preset,
                          onTap: () => onArm(preset),
                        ),
                      ),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: _DurationChoice(
                        label: '自定义',
                        selected: custom,
                        onTap: onCustom,
                      ),
                    ),
                  ],
                ),
                if (custom)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('自定义 · ${formatSleepLength(minutes)}'),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _DurationChoice extends StatelessWidget {
  const _DurationChoice({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ChoiceChip(
    showCheckmark: false,
    padding: EdgeInsets.zero,
    labelPadding: const EdgeInsets.symmetric(horizontal: 6),
    label: SizedBox(
      width: double.infinity,
      child: FittedBox(fit: BoxFit.scaleDown, child: Text(label)),
    ),
    selected: selected,
    onSelected: (_) => onTap(),
  );
}
