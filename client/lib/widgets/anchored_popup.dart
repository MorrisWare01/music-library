import 'package:material_ui/material_ui.dart';

import 'popover_panel.dart';

/// Gap between the anchor control's top edge and the popup's bottom edge.
const anchoredPopupGapAboveIcon = 10.0;

/// Shows [child] in a dismissible overlay; the child's bottom sits [gap] above
/// [anchorContext]'s top edge (logical pixels).
Future<void> showAnchoredPopupWindow({
  required BuildContext context,
  required BuildContext anchorContext,
  required Widget Function(BuildContext dialogContext) builder,
  double gap = anchoredPopupGapAboveIcon,
  String barrierLabel = '关闭',
}) {
  final theme = Theme.of(context);
  final listBackground = theme.scaffoldBackgroundColor;
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: barrierLabel,
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 120),
    pageBuilder: (dialogContext, animation, secondaryAnimation) {
      return Theme(
        data: theme,
        child: PopoverSurface(
          backgroundColor: listBackground,
          child: _AnchoredPopupOverlay(
            anchorContext: anchorContext,
            gap: gap,
            animation: animation,
            child: builder(dialogContext),
          ),
        ),
      );
    },
  );
}

class _AnchoredPopupOverlay extends StatefulWidget {
  const _AnchoredPopupOverlay({
    required this.anchorContext,
    required this.gap,
    required this.animation,
    required this.child,
  });

  final BuildContext anchorContext;
  final double gap;
  final Animation<double> animation;
  final Widget child;

  @override
  State<_AnchoredPopupOverlay> createState() => _AnchoredPopupOverlayState();
}

class _AnchoredPopupOverlayState extends State<_AnchoredPopupOverlay> {
  final GlobalKey _contentKey = GlobalKey();
  bool _laidOut = false;

  (Offset, Size)? _anchorGeometry() {
    final box = widget.anchorContext.findRenderObject();
    if (box is! RenderBox || !box.hasSize) {
      return null;
    }
    return (box.localToGlobal(Offset.zero), box.size);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      setState(() => _laidOut = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final anchor = _anchorGeometry();
    if (anchor == null) {
      return const SizedBox.shrink();
    }
    final (anchorOffset, anchorSize) = anchor;

    final contentBox = _contentKey.currentContext?.findRenderObject();
    final contentSize =
        contentBox is RenderBox && contentBox.hasSize ? contentBox.size : null;

    final screen = MediaQuery.sizeOf(context);
    final width = contentSize?.width ?? 0;
    final height = contentSize?.height ?? 0;

    final centerX = anchorOffset.dx + anchorSize.width / 2;
    final bottom = anchorOffset.dy - widget.gap;
    final top = height > 0 ? bottom - height : bottom;
    var left = centerX - width / 2;
    if (width > 0) {
      left = left.clamp(8.0, screen.width - width - 8);
    }

    final visible = _laidOut && height > 0;

    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          left: left,
          top: top,
          child: FadeTransition(
            opacity: CurvedAnimation(
              parent: widget.animation,
              curve: Curves.easeOut,
            ),
            child: IgnorePointer(
              ignoring: !visible,
              child: Opacity(
                opacity: visible ? 1 : 0,
                child: KeyedSubtree(
                  key: _contentKey,
                  child: widget.child,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}