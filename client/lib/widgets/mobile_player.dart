import 'package:material_ui/material_ui.dart';

import '../domain/queue.dart';
import 'playback_mode_icon.dart';

/// Shared presentation data; playback remains owned by MusicHome.
class MobilePlaybackData {
  const MobilePlaybackData({
    required this.title,
    required this.playing,
    required this.position,
    required this.duration,
    required this.mode,
    required this.liked,
    required this.canLike,
  });

  final String? title;
  final bool playing;
  final Duration position;
  final Duration? duration;
  final PlaybackMode mode;
  final bool liked;
  final bool canLike;

  double get durationMs =>
      (duration?.inMilliseconds ?? 0).clamp(0, double.infinity).toDouble();
  double get positionMs =>
      position.inMilliseconds.clamp(0, durationMs).toDouble();
}

class MobileMiniPlayer extends StatelessWidget {
  const MobileMiniPlayer({
    super.key,
    required this.data,
    required this.onOpen,
    required this.onPlayPause,
    required this.onQueue,
  });

  final MobilePlaybackData data;
  final VoidCallback onOpen;
  final VoidCallback onPlayPause;
  final VoidCallback? onQueue;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: data.title == null ? null : onOpen,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.music_note),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            data.title ?? '还没有播放歌曲',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: data.playing ? '暂停' : '播放',
                onPressed: data.title == null ? null : onPlayPause,
                icon: Icon(data.playing ? Icons.pause : Icons.play_arrow),
              ),
              IconButton(
                tooltip: '播放队列',
                onPressed: onQueue,
                icon: const Icon(Icons.queue_music),
              ),
            ],
          ),
          LinearProgressIndicator(
            minHeight: 2,
            value: data.durationMs > 0 ? data.positionMs / data.durationMs : 0,
          ),
        ],
      ),
    );
  }
}

class MobileNowPlaying extends StatelessWidget {
  const MobileNowPlaying({
    super.key,
    required this.data,
    required this.onClose,
    required this.onPlayPause,
    required this.onPrevious,
    required this.onNext,
    required this.onQueue,
    required this.onMode,
    required this.onLike,
    required this.onSeek,
    required this.onSleep,
  });

  final MobilePlaybackData data;
  final VoidCallback onClose;
  final VoidCallback onPlayPause;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback? onQueue;
  final VoidCallback onMode;
  final VoidCallback onLike;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onSleep;

  String _time(Duration? duration) {
    final seconds = (duration?.inSeconds ?? 0).clamp(0, 1 << 31);
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = data.title != null;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '收起播放页',
          onPressed: onClose,
          icon: const Icon(Icons.keyboard_arrow_down),
        ),
        title: const Text('正在播放'),
        actions: [
          IconButton(
            tooltip: '定时关闭',
            onPressed: onSleep,
            icon: const Icon(Icons.bedtime_outlined),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: GestureDetector(
          onVerticalDragEnd: (details) {
            if ((details.primaryVelocity ?? 0) > 500) onClose();
          },
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: (constraints.maxHeight - 36).clamp(
                    0,
                    double.infinity,
                  ),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    Container(
                      width: (constraints.maxHeight * .4).clamp(100, 320),
                      height: (constraints.maxHeight * .4).clamp(100, 320),
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: Icon(
                        Icons.album,
                        size: 80,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      data.title ?? '还没有播放歌曲',
                      style: Theme.of(context).textTheme.titleLarge,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 16),
                    Column(
                      children: [
                        Slider(
                          value: data.positionMs,
                          max: data.durationMs > 0 ? data.durationMs : 1,
                          onChanged: enabled && data.durationMs > 0
                              ? (value) => onSeek(
                                  Duration(milliseconds: value.round()),
                                )
                              : null,
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              _time(
                                Duration(milliseconds: data.positionMs.round()),
                              ),
                            ),
                            Text(_time(data.duration)),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        IconButton(
                          tooltip: '上一首',
                          onPressed: enabled ? onPrevious : null,
                          icon: const Icon(Icons.skip_previous, size: 36),
                        ),
                        IconButton.filled(
                          tooltip: data.playing ? '暂停' : '播放',
                          iconSize: 44,
                          padding: const EdgeInsets.all(16),
                          onPressed: enabled ? onPlayPause : null,
                          icon: Icon(
                            data.playing ? Icons.pause : Icons.play_arrow,
                          ),
                        ),
                        IconButton(
                          tooltip: '下一首',
                          onPressed: enabled ? onNext : null,
                          icon: const Icon(Icons.skip_next, size: 36),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        IconButton(
                          tooltip: playbackModeLabel(data.mode),
                          onPressed: onMode,
                          icon: PlaybackModeIcon(
                            mode: data.mode,
                            size: 24,
                            color: scheme.onSurface,
                          ),
                        ),
                        IconButton(
                          tooltip: data.liked ? '取消喜欢' : '喜欢',
                          onPressed: data.canLike ? onLike : null,
                          icon: Icon(
                            data.liked ? Icons.favorite : Icons.favorite_border,
                          ),
                          color: data.liked ? scheme.primary : null,
                        ),
                        IconButton(
                          tooltip: '播放队列',
                          onPressed: onQueue,
                          icon: const Icon(Icons.queue_music),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
