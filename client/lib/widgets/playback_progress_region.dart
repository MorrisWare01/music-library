import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../session/playback_state.dart';

/// Confines high-frequency progress updates to the actual player surface.
/// Queue/title/mode changes can still rebuild the surrounding application.
class PlaybackProgressRegion extends ConsumerWidget {
  const PlaybackProgressRegion({super.key, required this.builder});

  final Widget Function(
    BuildContext context,
    Duration position,
    Duration? duration,
  )
  builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (position, duration) = ref.watch(
      playbackStateProvider.select((state) => (state.position, state.duration)),
    );
    return builder(context, position, duration);
  }
}
