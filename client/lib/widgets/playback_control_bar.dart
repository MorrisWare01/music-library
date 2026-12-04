import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../domain/queue.dart';
import 'playback_mode_icon.dart';
import 'track_like_button.dart';
import 'volume_popover.dart';

String formatPlaybackClock(Duration duration) {
  final clamped = duration.isNegative ? Duration.zero : duration;
  final hours = clamped.inHours;
  final minutes = clamped.inMinutes.remainder(60);
  final seconds = clamped.inSeconds.remainder(60);
  if (hours > 0) {
    return '${hours.toString().padLeft(2, '0')}:'
        '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }
  return '${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toString().padLeft(2, '0')}';
}

class PlaybackControlBar extends StatelessWidget {
  const PlaybackControlBar({
    super.key,
    required this.mode,
    required this.playing,
    required this.hasTrack,
    required this.trackTitle,
    required this.position,
    required this.duration,
    required this.volume,
    required this.onModeTap,
    required this.onPrevious,
    required this.onPlayPause,
    required this.onNext,
    required this.onVolumeTap,
    required this.onSeek,
    this.liked = false,
    this.likeVisible = false,
    this.onToggleLike,
    this.onQueueTap,
  });

  final PlaybackMode mode;
  final bool playing;
  final bool hasTrack;
  final String? trackTitle;
  final Duration position;
  final Duration? duration;
  final double volume;
  final bool liked;
  final bool likeVisible;
  final VoidCallback? onToggleLike;
  final void Function(BuildContext modeButtonContext) onModeTap;
  final VoidCallback? onPrevious;
  final VoidCallback? onPlayPause;
  final VoidCallback? onNext;
  final void Function(BuildContext volumeButtonContext) onVolumeTap;
  final ValueChanged<Duration> onSeek;
  final VoidCallback? onQueueTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final iconColor = scheme.onSurface;
    final muted = scheme.onSurfaceVariant;

    // Same stack as list rows: transparent over [Scaffold] background.
    return Material(
      type: MaterialType.transparency,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Divider(height: 1),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
              child: LayoutBuilder(
            builder: (context, constraints) {
              final centerWidth =
                  (constraints.maxWidth * 0.44).clamp(300.0, 520.0);

              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _NowPlayingStrip(
                        hasTrack: hasTrack,
                        trackTitle: trackTitle,
                        liked: liked,
                        likeVisible: likeVisible,
                        onToggleLike: onToggleLike,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: centerWidth,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Builder(
                              builder: (modeContext) => _BarIconButton(
                                tooltip: playbackModeLabel(mode),
                                onPressed: () => onModeTap(modeContext),
                                icon: PlaybackModeIcon(
                                  mode: mode,
                                  size: 22,
                                  color: muted,
                                ),
                              ),
                            ),
                            _BarIconButton(
                              tooltip: '上一首',
                              onPressed: onPrevious,
                              icon: Icon(
                                Icons.skip_previous,
                                color: iconColor,
                                size: 28,
                              ),
                            ),
                            const SizedBox(width: 8),
                            _PlayCircle(
                              playing: playing,
                              enabled: hasTrack,
                              onPressed: onPlayPause,
                            ),
                            const SizedBox(width: 8),
                            _BarIconButton(
                              tooltip: '下一首',
                              onPressed: onNext,
                              icon: Icon(
                                Icons.skip_next,
                                color: iconColor,
                                size: 28,
                              ),
                            ),
                            Builder(
                              builder: (volumeContext) => _BarIconButton(
                                tooltip: '音量',
                                onPressed: () => onVolumeTap(volumeContext),
                                icon: Icon(
                                  volumeIconForLevel(volume),
                                  color: muted,
                                  size: 24,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 24,
                          child: _PlaybackSeekRow(
                            position: position,
                            duration: duration,
                            enabled: hasTrack &&
                                duration != null &&
                                duration!.inMilliseconds > 0,
                            onSeek: onSeek,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: _QueueOpenButton(
                        enabled: onQueueTap != null,
                        onPressed: onQueueTap,
                      ),
                    ),
                  ),
                ],
              );
              },
            ),
          ),
        ),
        ],
      ),
    );
  }
}

class _NowPlayingStrip extends StatelessWidget {
  const _NowPlayingStrip({
    required this.hasTrack,
    required this.trackTitle,
    required this.liked,
    required this.likeVisible,
    this.onToggleLike,
  });

  final bool hasTrack;
  final String? trackTitle;
  final bool liked;
  final bool likeVisible;
  final VoidCallback? onToggleLike;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final titleStyle = Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: scheme.onSurface,
        );
    final placeholderStyle = Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: scheme.onSurfaceVariant,
        );

    return Padding(
      padding: const EdgeInsets.only(right: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            hasTrack && trackTitle != null && trackTitle!.isNotEmpty
                ? trackTitle!
                : '未在播放',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: hasTrack ? titleStyle : placeholderStyle,
          ),
          if (hasTrack && likeVisible) ...[
            const SizedBox(height: 2),
            TrackLikeIconButton(
              liked: liked,
              onPressed: onToggleLike,
              iconSize: 22,
              padding: EdgeInsets.zero,
              alignment: Alignment.centerLeft,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            ),
          ],
        ],
      ),
    );
  }
}

class _QueueOpenButton extends StatelessWidget {
  const _QueueOpenButton({
    required this.enabled,
    this.onPressed,
  });

  final bool enabled;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = enabled
        ? scheme.onSurfaceVariant
        : scheme.onSurfaceVariant.withValues(alpha: 0.4);

    return IconButton(
      tooltip: '播放列表',
      onPressed: enabled ? onPressed : null,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.all(8),
      color: color,
      icon: const Icon(Icons.queue_music, size: 26),
    );
  }
}

class _BarIconButton extends StatelessWidget {
  const _BarIconButton({
    required this.tooltip,
    required this.onPressed,
    required this.icon,
  });

  final String tooltip;
  final VoidCallback? onPressed;
  final Widget icon;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.all(8),
      constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
      onPressed: onPressed,
      icon: icon,
    );
  }
}

/// Circular play control accent (see reference mock).
const _playCircleAccent = Color(0xFF1ED760);

class _PlayCircle extends StatelessWidget {
  const _PlayCircle({
    required this.playing,
    required this.enabled,
    required this.onPressed,
  });

  final bool playing;
  final bool enabled;
  final VoidCallback? onPressed;

  static const _size = 48.0;

  @override
  Widget build(BuildContext context) {
    final fillcolor = enabled
        ? _playCircleAccent
        : _playCircleAccent.withValues(alpha: 0.45);

    return Material(
      color: fillcolor,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: enabled ? onPressed : null,
        child: SizedBox(
          width: _size,
          height: _size,
          child: Icon(
            playing ? Icons.pause : Icons.play_arrow,
            size: 28,
            color: Colors.black,
          ),
        ),
      ),
    );
  }
}

class _PlaybackSeekRow extends StatelessWidget {
  const _PlaybackSeekRow({
    required this.position,
    required this.duration,
    required this.enabled,
    required this.onSeek,
  });

  final Duration position;
  final Duration? duration;
  final bool enabled;
  final ValueChanged<Duration> onSeek;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final timeStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
          color: scheme.onSurface,
        );
    final total = duration ?? Duration.zero;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 44,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              formatPlaybackClock(position),
              style: timeStyle,
            ),
          ),
        ),
        Expanded(
          child: _ThinSeekBar(
            position: position,
            duration: total,
            enabled: enabled,
            onSeek: onSeek,
          ),
        ),
        SizedBox(
          width: 44,
          child: Align(
            alignment: Alignment.centerRight,
            child: Text(
              duration == null ? '--:--' : formatPlaybackClock(total),
              style: timeStyle,
            ),
          ),
        ),
      ],
    );
  }
}

class _ThinSeekBar extends StatefulWidget {
  const _ThinSeekBar({
    required this.position,
    required this.duration,
    required this.enabled,
    required this.onSeek,
  });

  final Duration position;
  final Duration duration;
  final bool enabled;
  final ValueChanged<Duration> onSeek;

  @override
  State<_ThinSeekBar> createState() => _ThinSeekBarState();
}

class _ThinSeekBarState extends State<_ThinSeekBar> {
  double? _dragValue;
  bool _dragging = false;

  double get _progress {
    if (_dragValue != null) {
      return _dragValue!;
    }
    final totalMs = widget.duration.inMilliseconds;
    if (totalMs <= 0) {
      return 0;
    }
    return (widget.position.inMilliseconds / totalMs).clamp(0.0, 1.0);
  }

  void _updateFromDx(double dx, double width) {
    if (!widget.enabled || width <= 0) {
      return;
    }
    final next = (dx / width).clamp(0.0, 1.0);
    setState(() => _dragValue = next);
  }

  void _commit() {
    final value = _dragValue;
    setState(() {
      _dragging = false;
      _dragValue = null;
    });
    if (value == null || widget.duration.inMilliseconds <= 0) {
      return;
    }
    final ms = (value * widget.duration.inMilliseconds).round();
    widget.onSeek(Duration(milliseconds: ms));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final track = scheme.outlineVariant.withValues(alpha: 0.65);
    final filled = scheme.onSurface;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final progress = _progress;
        const barHeight = 24.0;
        const trackHeight = 2.0;
        const thumbSize = 6.0;
        final thumbDiameter = _dragging ? 8.0 : thumbSize;
        final trackTop = (barHeight - trackHeight) / 2;
        final double thumbCenterX = width <= 0
            ? 0.0
            : (progress * width)
                .clamp(
                  thumbDiameter / 2,
                  math.max(thumbDiameter / 2, width - thumbDiameter / 2),
                )
                .toDouble();
        final thumbLeft = thumbCenterX - thumbDiameter / 2;
        final fillWidth = thumbCenterX;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: widget.enabled
              ? (details) {
                  setState(() => _dragging = true);
                  _updateFromDx(details.localPosition.dx, width);
                  _commit();
                }
              : null,
          onHorizontalDragStart: widget.enabled
              ? (_) => setState(() => _dragging = true)
              : null,
          onHorizontalDragUpdate: widget.enabled
              ? (details) => _updateFromDx(details.localPosition.dx, width)
              : null,
          onHorizontalDragEnd: widget.enabled ? (_) => _commit() : null,
          onHorizontalDragCancel: widget.enabled ? _commit : null,
          child: SizedBox(
            height: barHeight,
            width: width,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: 0,
                  top: trackTop,
                  width: width,
                  height: trackHeight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: track,
                      borderRadius: BorderRadius.circular(1),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  top: trackTop,
                  width: fillWidth,
                  height: trackHeight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: widget.enabled
                          ? filled
                          : filled.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(1),
                    ),
                  ),
                ),
                Positioned(
                  left: thumbLeft,
                  top: (barHeight - thumbDiameter) / 2,
                  child: Container(
                    width: thumbDiameter,
                    height: thumbDiameter,
                    decoration: BoxDecoration(
                      color: widget.enabled
                          ? filled
                          : filled.withValues(alpha: 0.35),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}