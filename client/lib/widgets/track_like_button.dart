import 'package:material_ui/material_ui.dart';

/// Liked-state accent for track rows and the playback bar.
Color likedTrackColor(ColorScheme scheme) => scheme.primary;

/// Heart control shared by track lists and the playback bar.
class TrackLikeIconButton extends StatelessWidget {
  const TrackLikeIconButton({
    super.key,
    required this.liked,
    required this.onPressed,
    this.iconSize = 24,
    this.padding,
    this.alignment,
    this.constraints,
  });

  final bool liked;
  final VoidCallback? onPressed;
  final double iconSize;
  final EdgeInsetsGeometry? padding;
  final AlignmentGeometry? alignment;
  final BoxConstraints? constraints;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: liked ? '取消喜欢' : '喜欢',
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
      padding: padding,
      alignment: alignment,
      constraints: constraints,
      color: liked ? likedTrackColor(scheme) : null,
      icon: Icon(
        liked ? Icons.favorite : Icons.favorite_border,
        size: iconSize,
      ),
    );
  }
}