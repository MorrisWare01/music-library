import 'package:material_ui/material_ui.dart';

const popoverBorderRadius = BorderRadius.all(Radius.circular(12));

/// Fallback when no [PopoverSurface] is in the tree.
Color popoverPanelColor(BuildContext context) =>
    Theme.of(context).scaffoldBackgroundColor;

/// Pins the popover fill to the main window background (captured when the
/// overlay opens), so it matches the list/[Scaffold] behind transparent rows.
class PopoverSurface extends InheritedWidget {
  const PopoverSurface({
    super.key,
    required this.backgroundColor,
    required super.child,
  });

  final Color backgroundColor;

  static Color backgroundOf(BuildContext context) {
    final inherited =
        context.dependOnInheritedWidgetOfExactType<PopoverSurface>();
    return inherited?.backgroundColor ?? popoverPanelColor(context);
  }

  @override
  bool updateShouldNotify(PopoverSurface oldWidget) =>
      backgroundColor != oldWidget.backgroundColor;
}

/// Floating panel shell for anchored popovers (mode, volume, etc.).
class PopoverPanel extends StatelessWidget {
  const PopoverPanel({
    super.key,
    required this.child,
    this.borderRadius = popoverBorderRadius,
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final panelColor = PopoverSurface.backgroundOf(context);
    final border = BorderSide(
      color: scheme.outlineVariant.withValues(alpha: 0.35),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: panelColor,
        borderRadius: borderRadius,
        border: Border.fromBorderSide(border),
        boxShadow: [
          BoxShadow(
            color: scheme.shadow.withValues(alpha: 0.3),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: borderRadius,
        clipBehavior: clipBehavior,
        child: child,
      ),
    );
  }
}