import 'package:material_ui/material_ui.dart';

/// Keeps selection and actions inside the source page, below its search field.
class BatchTrackSelection extends StatefulWidget {
  const BatchTrackSelection({
    super.key,
    required this.trackIds,
    this.trackNames = const {},
    this.selectionUnit = '首',
    this.onDownload,
    this.onAddToPlaylist,
    this.onDelete,
    this.deleteLabel = '移除',
    this.header,
    this.actions = const [],
    this.beforeHeader,
    required this.child,
  });

  final List<String> trackIds;
  final Map<String, String> trackNames;
  final String selectionUnit;
  final Future<void> Function(List<String>)? onDownload;
  final Future<void> Function(List<String>)? onAddToPlaylist;

  /// Returns false when confirmation was cancelled.
  final Future<bool> Function(List<String>)? onDelete;
  final String deleteLabel;
  final Widget? header;
  final List<Widget> actions;
  final Widget? beforeHeader;
  final Widget child;

  @override
  State<BatchTrackSelection> createState() => _BatchTrackSelectionState();
}

class _BatchTrackSelectionState extends State<BatchTrackSelection> {
  final Set<String> _selected = {};
  bool _selecting = false;
  bool _busy = false;

  @override
  void didUpdateWidget(covariant BatchTrackSelection oldWidget) {
    super.didUpdateWidget(oldWidget);
    _selected.retainAll(widget.trackIds);
  }

  void _toggle(String id) {
    if (_busy) return;
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  void _exit() => setState(() {
    _selecting = false;
    _selected.clear();
  });

  Future<void> _run(Future<void> Function(List<String>) action) async {
    if (_busy || _selected.isEmpty) return;
    final ids = widget.trackIds.toSet().where(_selected.contains).toList();
    setState(() => _busy = true);
    try {
      await action(ids);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('部分操作未完成，请重试')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _action(
    String label,
    IconData icon,
    Future<void> Function(List<String>)? action, {
    bool destructive = false,
  }) {
    return TextButton.icon(
      onPressed: _busy || _selected.isEmpty || action == null
          ? null
          : () => _run(action),
      style: destructive
          ? TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            )
          : null,
      icon: Icon(icon, size: 20),
      label: Text(label),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ids = widget.trackIds.toSet();
    final all = ids.isNotEmpty && _selected.length == ids.length;
    return _BatchSelectionScope(
      active: _selecting,
      busy: _busy,
      ids: ids,
      selected: Set.of(_selected),
      onToggle: _toggle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.beforeHeader != null) widget.beforeHeader!,
          SizedBox(
            height: 64,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: widget.header ?? const SizedBox.shrink(),
                    ),
                  ),
                  if (_selecting || widget.actions.isNotEmpty)
                    Flexible(
                      fit: FlexFit.tight,
                      child: Align(
                        widthFactor: 1,
                        alignment: Alignment.centerRight,
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ...widget.actions,
                              if (_selecting) ...[
                                if (widget.onDownload != null)
                                  _action(
                                    '下载',
                                    Icons.download,
                                    widget.onDownload,
                                  ),
                                if (widget.onAddToPlaylist != null)
                                  _action(
                                    '添加歌单',
                                    Icons.playlist_add,
                                    widget.onAddToPlaylist,
                                  ),
                                if (widget.onDelete != null)
                                  _action(
                                    widget.deleteLabel,
                                    Icons.delete_outline,
                                    (ids) async {
                                      final deleted = await widget.onDelete!(
                                        ids,
                                      );
                                      if (mounted && deleted) _exit();
                                    },
                                    destructive: true,
                                  ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (_busy)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8),
                      child: Icon(Icons.hourglass_top, size: 18),
                    ),
                  TextButton.icon(
                    onPressed: _busy || (!_selecting && ids.isEmpty)
                        ? null
                        : () {
                            if (_selecting) {
                              _exit();
                            } else {
                              setState(() => _selecting = true);
                            }
                          },
                    icon: Icon(
                      _selecting ? Icons.close : Icons.checklist,
                      size: 20,
                    ),
                    label: Text(_selecting ? '退出批量' : '批量'),
                  ),
                ],
              ),
            ),
          ),
          if (_selecting)
            ColoredBox(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              child: Row(
                children: [
                  IconButton(
                    key: const ValueKey('batch-select-all'),
                    tooltip: all ? '取消全选' : '全选',
                    isSelected: all,
                    constraints: const BoxConstraints(
                      minWidth: 56,
                      minHeight: 48,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    onPressed: _busy || ids.isEmpty
                        ? null
                        : () => setState(() {
                            if (all) {
                              _selected.clear();
                            } else {
                              _selected.addAll(ids);
                            }
                          }),
                    icon: Icon(
                      all
                          ? Icons.check_circle
                          : _selected.isEmpty
                          ? Icons.radio_button_unchecked
                          : Icons.remove_circle_outline,
                    ),
                  ),
                  Text('全选 | 已选中 ${_selected.length} ${widget.selectionUnit}'),
                ],
              ),
            ),
          Expanded(child: widget.child),
        ],
      ),
    );
  }
}

class _BatchSelectionScope extends InheritedWidget {
  const _BatchSelectionScope({
    required this.active,
    required this.busy,
    required this.ids,
    required this.selected,
    required this.onToggle,
    required super.child,
  });
  final bool active;
  final bool busy;
  final Set<String> ids;
  final Set<String> selected;
  final ValueChanged<String> onToggle;

  @override
  bool updateShouldNotify(_BatchSelectionScope oldWidget) => true;
}

/// Reuses the original row while suppressing its playback and inline actions.
class BatchSelectableTrack extends StatelessWidget {
  const BatchSelectableTrack({
    super.key,
    required this.id,
    required this.child,
  });
  final String id;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_BatchSelectionScope>();
    if (scope == null || !scope.active || !scope.ids.contains(id)) return child;
    final selected = scope.selected.contains(id);
    return Semantics(
      checked: selected,
      enabled: !scope.busy,
      child: Material(
        color: selected
            ? Theme.of(context).colorScheme.primaryContainer
            : Colors.transparent,
        child: InkWell(
          key: ValueKey('batch-track-$id'),
          onTap: scope.busy ? null : () => scope.onToggle(id),
          child: Row(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Icon(
                  selected ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: selected
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
              ),
              Expanded(
                child: IgnorePointer(child: ExcludeFocus(child: child)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static bool active(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_BatchSelectionScope>()
          ?.active ??
      false;
}
