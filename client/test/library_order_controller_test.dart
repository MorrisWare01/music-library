import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/api/library_client.dart';
import 'package:music_client/catalog/catalog_controller.dart';
import 'package:music_client/domain/identity.dart';
import 'package:music_client/domain/library_order.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/library/library_browser_controller.dart';
import 'package:music_client/library/library_order_controller.dart';

class FakeAccount extends AccountCatalogController {
  @override
  AccountCatalogState build() =>
      const AccountCatalogState(access: CatalogAccess(deviceId: 'device-0001'));
  void switchTo(CatalogAccess access) =>
      state = AccountCatalogState(access: access);
}

class OrderClient extends LibraryClient {
  final reads =
      <
        ({
          CatalogAccess access,
          LibraryPath path,
          Completer<LibraryOrder> result,
        })
      >[];
  final writes =
      <
        ({
          CatalogAccess access,
          LibraryPath path,
          LibraryOrder order,
          Completer<void> result,
        })
      >[];
  @override
  Future<LibraryOrder> fetchLibraryOrder(
    Uri base,
    CatalogAccess access,
    LibraryPath path,
  ) {
    final result = Completer<LibraryOrder>();
    reads.add((access: access, path: path, result: result));
    return result.future;
  }

  @override
  Future<void> saveLibraryOrder(
    Uri base,
    CatalogAccess access,
    LibraryPath path,
    LibraryOrder order,
  ) {
    final result = Completer<void>();
    writes.add((access: access, path: path, order: order, result: result));
    return result.future;
  }
}

Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 10));

void main() {
  late ProviderContainer container;
  late OrderClient client;
  setUp(() {
    client = OrderClient();
    container = ProviderContainer(
      overrides: [
        libraryClientProvider.overrideWithValue(client),
        accountCatalogProvider.overrideWith(FakeAccount.new),
      ],
    );
    container
        .read(libraryBrowserProvider.notifier)
        .configure(Uri.parse('https://example.com'));
    container.listen(libraryOrderProvider, (_, _) {});
  });
  tearDown(() {
    container.dispose();
    client.close();
  });

  test(
    'late directory response cannot replace the current preference',
    () async {
      await tick();
      expect(client.reads.length, 1);
      container
          .read(libraryBrowserProvider.notifier)
          .selectPath(const LibraryPath('album'));
      container.read(libraryOrderProvider);
      await tick();
      client.reads[1].result.complete(
        const LibraryOrder(mode: LibrarySort.naturalAsc),
      );
      await tick();
      client.reads[0].result.complete(
        const LibraryOrder(mode: LibrarySort.nameDesc),
      );
      await tick();
      expect(
        container.read(libraryOrderProvider).order.mode,
        LibrarySort.naturalAsc,
      );
      expect(client.reads[1].path.value, 'album');
    },
  );

  test(
    'account switch discards guest responses and saves with captured identity',
    () async {
      await tick();
      const account = CatalogAccess(
        deviceId: 'device-0002',
        account: AccountSession(token: 'token', id: 'id', username: 'user'),
      );
      (container.read(accountCatalogProvider.notifier) as FakeAccount).switchTo(
        account,
      );
      container.read(libraryOrderProvider);
      await tick();
      client.reads[1].result.complete(
        const LibraryOrder(mode: LibrarySort.manual),
      );
      client.reads[0].result.complete(
        const LibraryOrder(mode: LibrarySort.nameDesc),
      );
      await tick();
      expect(
        container.read(libraryOrderProvider).order.mode,
        LibrarySort.manual,
      );
      final save = container
          .read(libraryOrderProvider.notifier)
          .save(const LibraryOrder(mode: LibrarySort.naturalDesc));
      expect(client.writes.single.access.account?.id, 'id');
      (container.read(accountCatalogProvider.notifier) as FakeAccount).switchTo(
        const CatalogAccess(deviceId: 'device-0001'),
      );
      container.read(libraryOrderProvider);
      await tick();
      client.writes.single.result.complete();
      expect(await save, isFalse);
      expect(container.read(libraryOrderProvider).ready, isFalse);
    },
  );

  test('failed save keeps previous order, blocks concurrent saves and permits retry', () async {
    await tick();
    client.reads.single.result.complete(
      const LibraryOrder(mode: LibrarySort.naturalAsc),
    );
    await tick();
    final controller = container.read(libraryOrderProvider.notifier);
    final save = controller.save(
      const LibraryOrder(mode: LibrarySort.nameDesc),
    );
    expect(await controller.save(const LibraryOrder()), isFalse);
    expect(container.read(libraryOrderProvider).saving, isTrue);
    client.writes.single.result.completeError(StateError('offline'));
    expect(await save, isFalse);
    expect(
      container.read(libraryOrderProvider).order.mode,
      LibrarySort.naturalAsc,
    );
    expect(container.read(libraryOrderProvider).error, isNotNull);
    final retry = controller.save(
      const LibraryOrder(mode: LibrarySort.nameDesc),
    );
    client.writes.last.result.complete();
    expect(await retry, isTrue);
    expect(
      container.read(libraryOrderProvider).order.mode,
      LibrarySort.nameDesc,
    );
  });
}
