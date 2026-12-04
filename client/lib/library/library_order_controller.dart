import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/library_client.dart';
import '../catalog/catalog_controller.dart';
import '../domain/library_order.dart';
import 'library_browser_controller.dart';

class LibraryOrderState {
  const LibraryOrderState({
    this.order = const LibraryOrder(),
    this.ready = false,
    this.saving = false,
    this.error,
  });
  final LibraryOrder order;
  final bool ready;
  final bool saving;
  final String? error;
}

final libraryOrderProvider =
    NotifierProvider<LibraryOrderController, LibraryOrderState>(
      LibraryOrderController.new,
    );

/// Request-scoped identity plus a generation guard prevent a late response from
/// applying one account's (or directory's) preferences to another.
class LibraryOrderController extends Notifier<LibraryOrderState> {
  int _generation = 0;

  @override
  LibraryOrderState build() {
    final location = ref.watch(
      libraryBrowserProvider.select((s) => (s.base, s.path.value)),
    );
    final identity = ref.watch(
      accountCatalogProvider.select((s) => (s.access, s.switching)),
    );
    final generation = ++_generation;
    final base = location.$1;
    final access = identity.$1;
    final path = ref.read(libraryBrowserProvider).path;
    final client = ref.watch(libraryClientProvider);
    if (base != null && access != null && !identity.$2) {
      unawaited(
        Future<void>(() async {
          try {
            final order = await client.fetchLibraryOrder(base, access, path);
            if (ref.mounted && generation == _generation) {
              state = LibraryOrderState(order: order, ready: true);
            }
          } catch (_) {
            if (ref.mounted && generation == _generation) {
              state = const LibraryOrderState(error: '排序加载失败，请刷新重试');
            }
          }
        }),
      );
    }
    return const LibraryOrderState();
  }

  Future<bool> save(LibraryOrder order) async {
    if (!state.ready || state.saving) return false;
    final browser = ref.read(libraryBrowserProvider);
    final account = ref.read(accountCatalogProvider);
    final base = browser.base;
    final access = account.access;
    if (base == null || access == null || account.switching) return false;
    final generation = _generation;
    final previous = state.order;
    state = LibraryOrderState(order: previous, ready: true, saving: true);
    try {
      await ref
          .read(libraryClientProvider)
          .saveLibraryOrder(base, access, browser.path, order);
      if (!ref.mounted || generation != _generation) return false;
      state = LibraryOrderState(order: order, ready: true);
      return true;
    } catch (_) {
      if (ref.mounted && generation == _generation) {
        state = LibraryOrderState(
          order: previous,
          ready: true,
          error: '排序保存失败，请重试',
        );
      }
      return false;
    }
  }
}
