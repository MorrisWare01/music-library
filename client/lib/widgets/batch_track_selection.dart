import 'package:material_ui/material_ui.dart';

/// Opens a separate selection page without changing the source list or playback.
class BatchTrackSelection extends StatelessWidget {
  const BatchTrackSelection({
    super.key,
    required this.trackIds,
    this.trackNames = const {},
    this.onDownload,
    this.onAddToPlaylist,
    this.header,
    this.beforeHeader,
    required this.child,
  });

  final List<String> trackIds;
  final Map<String, String> trackNames;
  final Future<void> Function(List<String>)? onDownload;
  final Future<void> Function(List<String>)? onAddToPlaylist;
  final Widget? header;
  final Widget? beforeHeader;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (beforeHeader != null) beforeHeader!,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(child: header ?? const SizedBox.shrink()),
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: trackIds.isEmpty
                    ? null
                    : () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => _BatchSelectionPage(
                            trackIds: trackIds.toSet().toList(),
                            trackNames: trackNames,
                            onDownload: onDownload,
                            onAddToPlaylist: onAddToPlaylist,
                          ),
                        ),
                      ),
                icon: const Icon(Icons.checklist),
                label: const Text('批量'),
              ),
            ],
          ),
        ),
        Expanded(child: child),
      ],
    );
  }
}

class _BatchSelectionPage extends StatefulWidget {
  const _BatchSelectionPage({
    required this.trackIds,
    required this.trackNames,
    this.onDownload,
    this.onAddToPlaylist,
  });

  final List<String> trackIds;
  final Map<String, String> trackNames;
  final Future<void> Function(List<String>)? onDownload;
  final Future<void> Function(List<String>)? onAddToPlaylist;

  @override
  State<_BatchSelectionPage> createState() => _BatchSelectionPageState();
}

class _BatchSelectionPageState extends State<_BatchSelectionPage> {
  final Set<String> _selected = {};
  bool _busy = false;

  Future<void> _run(Future<void> Function(List<String>) action) async {
    if (_busy || _selected.isEmpty) return;
    final ids = [
      for (final id in widget.trackIds)
        if (_selected.contains(id)) id,
    ];
    setState(() => _busy = true);
    try {
      await action(ids);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('批量操作失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggle(String id) => setState(() {
    if (!_selected.remove(id)) _selected.add(id);
  });

  @override
  Widget build(BuildContext context) {
    final allSelected = _selected.length == widget.trackIds.length;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '退出批量操作',
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.arrow_back),
        ),
        title: const Text('批量操作'),
        actions: [
          TextButton(
            onPressed: _busy
                ? null
                : () => setState(() {
                    if (allSelected) {
                      _selected.clear();
                    } else {
                      _selected.addAll(widget.trackIds);
                    }
                  }),
            child: Text(allSelected ? '取消全选' : '全选'),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed:
                      _busy || _selected.isEmpty || widget.onDownload == null
                      ? null
                      : () => _run(widget.onDownload!),
                  icon: const Icon(Icons.download),
                  label: const Text('下载'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed:
                      _busy ||
                          _selected.isEmpty ||
                          widget.onAddToPlaylist == null
                      ? null
                      : () => _run(widget.onAddToPlaylist!),
                  icon: const Icon(Icons.playlist_add),
                  label: const Text('添加歌单'),
                ),
              ),
              if (_busy) ...[
                const SizedBox(width: 12),
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ],
            ],
          ),
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text('已选 ${_selected.length} / ${widget.trackIds.length} 首'),
          ),
          Expanded(
            child: ListView.separated(
              itemCount: widget.trackIds.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final id = widget.trackIds[index];
                final selected = _selected.contains(id);
                // Circular multi-select, not a mutually exclusive Radio group.
                return Semantics(
                  checked: selected,
                  child: ListTile(
                    leading: IconButton(
                      tooltip: selected ? '取消选中' : '选中',
                      onPressed: _busy ? null : () => _toggle(id),
                      icon: Icon(
                        selected
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
                        color: selected
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                    ),
                    title: Text(
                      widget.trackNames[id] ?? id.split('/').last,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    selected: selected,
                    onTap: _busy ? null : () => _toggle(id),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
