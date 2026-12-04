import 'package:material_ui/material_ui.dart';

import '../domain/queue.dart';
import 'playback_mode_icon.dart';
import 'popover_panel.dart';

const _playbackModes = [
  PlaybackMode.shuffle,
  PlaybackMode.sequence,
  PlaybackMode.repeatOne,
  PlaybackMode.repeatAll,
];

class PlaybackModePopover extends StatelessWidget {
  const PlaybackModePopover({
    super.key,
    required this.current,
    required this.onSelected,
  });

  final PlaybackMode current;
  final ValueChanged<PlaybackMode> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.all(10),
      child: PopoverPanel(
        child: IntrinsicWidth(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < _playbackModes.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 1,
                  thickness: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.45),
                ),
              _ModeRow(
                mode: _playbackModes[i],
                selected: current == _playbackModes[i],
                onTap: () => onSelected(_playbackModes[i]),
              ),
            ],
          ],
        ),
      ),
      ),
    );
  }
}

class _ModeRow extends StatelessWidget {
  const _ModeRow({
    required this.mode,
    required this.selected,
    required this.onTap,
  });

  final PlaybackMode mode;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textStyle = Theme.of(context).textTheme.bodyMedium;

    return InkWell(
      onTap: onTap,
      child: ColoredBox(
        color: selected
            ? scheme.surfaceContainerHighest
            : Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              PlaybackModeIcon(
                mode: mode,
                size: 22,
                color: scheme.onSurface,
              ),
              const SizedBox(width: 12),
              Text(playbackModeLabel(mode), style: textStyle),
            ],
          ),
        ),
      ),
    );
  }
}