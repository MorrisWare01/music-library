import 'package:material_ui/material_ui.dart';

import 'popover_panel.dart';

const _trackWidth = 4.0;
const _thumbRadius = 6.0;
const _trackHeight = 112.0;

IconData volumeIconForLevel(double volume) {
  if (volume <= 0) {
    return Icons.volume_off_outlined;
  }
  if (volume < 35) {
    return Icons.volume_mute_outlined;
  }
  if (volume < 70) {
    return Icons.volume_down_outlined;
  }
  return Icons.volume_up_outlined;
}

/// Vertical volume bubble shown above the playback bar volume control.
class VolumePopoverBubble extends StatefulWidget {
  const VolumePopoverBubble({
    super.key,
    required this.volume,
    required this.onVolumeChanged,
  });

  final double volume;
  final ValueChanged<double> onVolumeChanged;

  @override
  State<VolumePopoverBubble> createState() => _VolumePopoverBubbleState();
}

class _VolumePopoverBubbleState extends State<VolumePopoverBubble> {
  late double _volume;

  @override
  void initState() {
    super.initState();
    _volume = widget.volume;
  }

  @override
  void didUpdateWidget(covariant VolumePopoverBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isDragging && widget.volume != oldWidget.volume) {
      _volume = widget.volume;
    }
  }

  bool _isDragging = false;

  void _onLevelChanged(double value) {
    setState(() => _volume = value);
    widget.onVolumeChanged(value);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final panelColor = PopoverSurface.backgroundOf(context);
    final labelStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
          color: scheme.onSurface,
        );

    return Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PopoverPanel(
          child: SizedBox(
            width: 52,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 16),
                _VerticalVolumeSlider(
                  value: _volume,
                  onChanged: _onLevelChanged,
                  onDragActiveChanged: (active) {
                    setState(() => _isDragging = active);
                  },
                ),
                const SizedBox(height: 10),
                Text('${_volume.round()}%', style: labelStyle),
                const SizedBox(height: 10),
                Divider(
                  height: 1,
                  thickness: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.45),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Icon(
                    volumeIconForLevel(_volume),
                    size: 22,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        CustomPaint(
          size: const Size(14, 7),
          painter: _PopoverTailPainter(color: panelColor),
        ),
      ],
      ),
    );
  }
}

class _VerticalVolumeSlider extends StatefulWidget {
  const _VerticalVolumeSlider({
    required this.value,
    required this.onChanged,
    this.onDragActiveChanged,
  });

  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<bool>? onDragActiveChanged;

  @override
  State<_VerticalVolumeSlider> createState() => _VerticalVolumeSliderState();
}

class _VerticalVolumeSliderState extends State<_VerticalVolumeSlider> {
  double? _dragValue;
  bool _dragging = false;

  double get _level {
    if (_dragValue != null) {
      return _dragValue!;
    }
    return widget.value.clamp(0.0, 100.0);
  }

  void _setDragging(bool active) {
    if (_dragging == active) {
      return;
    }
    setState(() => _dragging = active);
    widget.onDragActiveChanged?.call(active);
  }

  void _updateFromDy(double dy) {
    final innerTop = _thumbRadius;
    final innerBottom = _trackHeight - _thumbRadius;
    final innerHeight = innerBottom - innerTop;
    if (innerHeight <= 0) {
      return;
    }
    final local = (dy - innerTop).clamp(0.0, innerHeight);
    final next = (1.0 - local / innerHeight) * 100.0;
    setState(() => _dragValue = next);
    widget.onChanged(next);
  }

  void _commit() {
    setState(() {
      _dragging = false;
      _dragValue = null;
    });
    widget.onDragActiveChanged?.call(false);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final inactive = scheme.outlineVariant.withValues(alpha: 0.65);
    final active = scheme.primary;

    final level = _level;
    final innerTop = _thumbRadius;
    final innerBottom = _trackHeight - _thumbRadius;
    final innerHeight = innerBottom - innerTop;
    final fraction = (level / 100).clamp(0.0, 1.0);
    final thumbCenterY = innerBottom - fraction * innerHeight;
    final fillTop = thumbCenterY;
    final fillHeight = innerBottom - fillTop;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (details) {
        _setDragging(true);
        _updateFromDy(details.localPosition.dy);
        _commit();
      },
      onVerticalDragStart: (_) => _setDragging(true),
      onVerticalDragUpdate: (details) => _updateFromDy(details.localPosition.dy),
      onVerticalDragEnd: (_) => _commit(),
      onVerticalDragCancel: _commit,
      child: SizedBox(
        width: 32,
        height: _trackHeight,
        child: Center(
          child: Stack(
            alignment: Alignment.bottomCenter,
            clipBehavior: Clip.none,
            children: [
              Container(
                width: _trackWidth,
                height: _trackHeight,
                decoration: BoxDecoration(
                  color: inactive,
                  borderRadius: BorderRadius.circular(_trackWidth),
                ),
              ),
              Positioned(
                left: (32 - _trackWidth) / 2,
                top: fillTop,
                child: Container(
                  width: _trackWidth,
                  height: fillHeight,
                  decoration: BoxDecoration(
                    color: active,
                    borderRadius: BorderRadius.circular(_trackWidth),
                  ),
                ),
              ),
              Positioned(
                top: thumbCenterY - _thumbRadius,
                child: Container(
                  width: _thumbRadius * 2,
                  height: _thumbRadius * 2,
                  decoration: BoxDecoration(
                    color: active,
                    shape: BoxShape.circle,
                    boxShadow: _dragging
                        ? [
                            BoxShadow(
                              color: scheme.primary.withValues(alpha: 0.28),
                              blurRadius: 6,
                              spreadRadius: 1,
                            ),
                          ]
                        : null,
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

class _PopoverTailPainter extends CustomPainter {
  _PopoverTailPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(size.width / 2, size.height)
      ..lineTo(0, 0)
      ..lineTo(size.width, 0)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _PopoverTailPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}