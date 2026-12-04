import 'package:material_ui/material_ui.dart';

import '../domain/library_entry.dart';

class LibraryOrderDialog extends StatefulWidget {
  const LibraryOrderDialog({super.key, required this.entries});
  final List<LibraryEntry> entries;

  @override
  State<LibraryOrderDialog> createState() => _LibraryOrderDialogState();
}

class _LibraryOrderDialogState extends State<LibraryOrderDialog> {
  late final entries = [
    ...widget.entries.where((entry) => entry.kind == EntryKind.dir),
    ...widget.entries.where((entry) => entry.kind == EntryKind.file),
  ];

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('手动排序'),
    content: SizedBox(
      width: 480,
      height: MediaQuery.sizeOf(context).height * 0.55,
      child: entries.isEmpty
          ? const Center(child: Text('这个目录是空的'))
          : ReorderableListView.builder(
              buildDefaultDragHandles: false,
              // A drag proxy is only a visual preview. Publishing its copied
              // row/tooltip as a second accessibility subtree makes Windows
              // HitTestSync traverse nodes that disappear on drop (observed
              // native crash in FlutterPlatformNodeDelegateWindows). Keep the
              // regular list rows accessible, but exclude the transient proxy.
              proxyDecorator: (child, index, animation) =>
                  ExcludeSemantics(child: Material(elevation: 6, child: child)),
              itemCount: entries.length,
              onReorderItem: (oldIndex, newIndex) => setState(() {
                final directoryCount = entries
                    .where((entry) => entry.kind == EntryKind.dir)
                    .length;
                final entry = entries[oldIndex];
                final target = entry.kind == EntryKind.dir
                    ? newIndex.clamp(0, directoryCount - 1)
                    : newIndex.clamp(directoryCount, entries.length - 1);
                entries.insert(target, entries.removeAt(oldIndex));
              }),
              itemBuilder: (context, index) {
                final entry = entries[index];
                return ListTile(
                  key: ValueKey(entry.path.value),
                  leading: Icon(
                    entry.kind == EntryKind.dir
                        ? Icons.folder_outlined
                        : Icons.music_note,
                  ),
                  title: Text(entry.name),
                  trailing: ReorderableDragStartListener(
                    index: index,
                    child: const Tooltip(
                      message: '拖动调整顺序',
                      excludeFromSemantics: true,
                      child: Padding(
                        padding: EdgeInsets.all(12),
                        child: Icon(Icons.drag_handle),
                      ),
                    ),
                  ),
                );
              },
            ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, [
          for (final entry in entries) entry.path.value,
        ]),
        child: const Text('保存'),
      ),
    ],
  );
}
