import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../domain/queue.dart';

/// Playback mode icons (24×24 SVG assets).
class PlaybackModeIcon extends StatelessWidget {
  const PlaybackModeIcon({
    super.key,
    required this.mode,
    this.size = 24,
    this.color,
  });

  final PlaybackMode mode;
  final double size;
  final Color? color;

  static const _assets = {
    PlaybackMode.shuffle: 'assets/playback/shuffle.svg',
    PlaybackMode.sequence: 'assets/playback/sequence.svg',
    PlaybackMode.repeatOne: 'assets/playback/repeat_one.svg',
    PlaybackMode.repeatAll: 'assets/playback/repeat_all.svg',
  };

  @override
  Widget build(BuildContext context) {
    final resolved = color ?? IconTheme.of(context).color;
    return SvgPicture.asset(
      _assets[mode]!,
      width: size,
      height: size,
      colorFilter: resolved == null
          ? null
          : ColorFilter.mode(resolved, BlendMode.srcIn),
    );
  }
}