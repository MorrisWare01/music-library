import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/catalog/catalog_controller.dart';
import 'package:music_client/domain/identity.dart';
import 'package:music_client/domain/sleep_timer.dart';
import 'package:music_client/domain/stream_quality.dart';
import 'package:music_client/settings/app_settings.dart';
import 'package:music_client/update/update_tile.dart';
import 'package:music_client/widgets/account_entry.dart';
import 'package:music_client/widgets/settings_page.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const guest = CatalogAccess(deviceId: 'device');
  const signedIn = CatalogAccess(
    deviceId: 'device',
    account: AccountSession(token: 'token', id: 'ada', username: 'Ada'),
  );
  late ProviderContainer container;
  late int logins;
  late int logouts;
  late int settings;
  late int downloads;
  late int cancels;
  late int custom;
  late List<int> presets;
  late List<bool> closeValues;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: '音乐库',
      packageName: 'test',
      version: '0.1.0',
      buildNumber: '1',
      buildSignature: '',
    );
    container = ProviderContainer();
    container
        .read(accountCatalogProvider.notifier)
        .initialize(const AccountCatalogState(access: guest));
    logins = logouts = settings = downloads = cancels = custom = 0;
    presets = [];
    closeValues = [];
  });
  tearDown(() => container.dispose());

  Future<void> mount(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: Scaffold(body: child)),
      ),
    );
    await tester.pumpAndSettle();
  }

  SettingsPage page({
    bool tray = false,
    SleepTimerState sleep = SleepTimerState.off,
  }) => SettingsPage(
    sleep: sleep,
    traySupported: tray,
    onLogout: () => logouts++,
    onCloseToTrayChanged: (value) {
      closeValues.add(value);
      unawaited(
        container.read(appSettingsProvider.notifier).setCloseToTray(value),
      );
    },
    onCancelSleep: () => cancels++,
    onArmSleep: presets.add,
    onCustomSleep: () => custom++,
  );

  testWidgets('stream quality selection updates and persists settings', (
    tester,
  ) async {
    await mount(tester, page());
    expect(find.text('在线播放音质'), findsOneWidget);
    // Change away from the default first: selecting it is intentionally a no-op.
    await tester.tap(find.text(StreamQuality.aac128.label));
    await tester.pumpAndSettle();
    expect(
      container.read(appSettingsProvider).streamQuality,
      StreamQuality.aac128,
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(streamQualityPrefKey), 'aac128');
    await tester.tap(find.text(StreamQuality.aac256.label));
    await tester.pumpAndSettle();
    expect(
      container.read(appSettingsProvider).streamQuality,
      StreamQuality.aac256,
    );
    expect(prefs.getString(streamQualityPrefKey), 'aac256');
  });

  testWidgets(
    'guest settings retain timer and update entries but hide desktop controls',
    (tester) async {
      await mount(tester, page());
      expect(find.text('游客'), findsOneWidget);
      expect(find.text('退出登录'), findsNothing);
      expect(find.text('关闭主窗口'), findsNothing);
      expect(find.byType(UpdateTile), findsOneWidget);
      expect(find.text('到时暂停播放'), findsOneWidget);
      expect(find.text('30 分钟'), findsNothing);
      expect(find.text('自定义'), findsNothing);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
      await tester.tap(find.byType(SwitchListTile));
      expect(presets, [15]);
      await mount(
        tester,
        page(
          sleep: SleepTimerState(
            minutes: 15,
            endsAt: DateTime.now().add(const Duration(minutes: 15)),
          ),
        ),
      );
      await tester.tap(find.text('30 分钟'));
      await tester.tap(find.text('自定义'));
      expect(presets, [15, 30]);
      expect(custom, 1);
      expect(
        tester.getTopLeft(find.text('15 分钟')).dy,
        tester.getTopLeft(find.text('30 分钟')).dy,
      );
      await tester.tap(find.byType(SwitchListTile));
      expect(cancels, 1);
      await mount(tester, page());
      expect(find.byType(ChoiceChip), findsNothing);
    },
  );

  testWidgets(
    'desktop close behavior follows provider state and forwards selection',
    (tester) async {
      await mount(tester, page(tray: true));
      expect(
        tester
            .widget<RadioGroup<bool>>(find.byType(RadioGroup<bool>))
            .groupValue,
        isTrue,
      );
      await tester.tap(find.text('退出程序'));
      await tester.pumpAndSettle();
      expect(closeValues, [false]);
      expect(
        tester
            .widget<RadioGroup<bool>>(find.byType(RadioGroup<bool>))
            .groupValue,
        isFalse,
      );
    },
  );

  testWidgets('signed-in settings show logout and custom timer selection', (
    tester,
  ) async {
    container
        .read(accountCatalogProvider.notifier)
        .initialize(const AccountCatalogState(access: signedIn));
    await mount(
      tester,
      page(
        sleep: SleepTimerState(
          minutes: 42,
          endsAt: DateTime.now().add(const Duration(minutes: 42)),
        ),
      ),
    );
    expect(find.text('Ada'), findsOneWidget);
    expect(find.text('自定义 · 42 分钟'), findsOneWidget);
    final chip = tester.widget<ChoiceChip>(
      find.widgetWithText(ChoiceChip, '自定义'),
    );
    expect(chip.selected, isTrue);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(logouts, 0);
    expect(find.text('确定退出「Ada」的登录吗？退出后将回到游客模式。'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '退出登录'));
    await tester.pumpAndSettle();
    expect(logouts, 1);
  });

  testWidgets('cancelling or dismissing logout keeps the account signed in', (
    tester,
  ) async {
    container
        .read(accountCatalogProvider.notifier)
        .initialize(const AccountCatalogState(access: signedIn));
    await mount(tester, page());

    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(logouts, 0);
    expect(find.byType(AlertDialog), findsNothing);

    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(logouts, 0);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Ada'), findsOneWidget);
  });

  testWidgets('logout confirmation cannot log out a changed account', (
    tester,
  ) async {
    container
        .read(accountCatalogProvider.notifier)
        .initialize(const AccountCatalogState(access: signedIn));
    await mount(tester, page());
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    container
        .read(accountCatalogProvider.notifier)
        .initialize(const AccountCatalogState(access: guest));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '退出登录'));
    await tester.pumpAndSettle();
    expect(logouts, 0);
  });

  testWidgets('timer choices fit in one row on a narrow screen', (
    tester,
  ) async {
    await mount(
      tester,
      page(
        sleep: SleepTimerState(
          minutes: 30,
          endsAt: DateTime.now().add(const Duration(minutes: 30)),
        ),
      ),
    );
    tester.view.physicalSize = const Size(320, 800);
    await tester.pumpAndSettle();

    final choices = find.byType(ChoiceChip);
    expect(choices, findsNWidgets(5));
    final first = tester.getRect(choices.first);
    for (var i = 0; i < 5; i++) {
      final rect = tester.getRect(choices.at(i));
      expect(rect.top, first.top);
      expect(rect.left, greaterThanOrEqualTo(16));
      expect(rect.right, lessThanOrEqualTo(304));
    }
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('自定义'));
    expect(custom, 1);
  });

  testWidgets('switching account disables logout', (tester) async {
    container
        .read(accountCatalogProvider.notifier)
        .initialize(
          const AccountCatalogState(access: signedIn, switching: true),
        );
    await mount(tester, page());
    expect(find.text('正在切换账号'), findsOneWidget);
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '退出登录')).onTap,
      isNull,
    );
    expect(logouts, 0);
  });

  testWidgets('mobile entry routes guests to login and accounts to settings', (
    tester,
  ) async {
    await mount(
      tester,
      AccountEntry(
        onLogin: () => logins++,
        onSettings: () => settings++,
        onDownloads: () => downloads++,
      ),
    );
    await tester.tap(find.text('游客'));
    await tester.tap(find.text('下载'));
    await tester.tap(find.text('设置'));
    expect(logins, 1);
    expect(downloads, 1);
    expect(settings, 1);
    container
        .read(accountCatalogProvider.notifier)
        .initialize(const AccountCatalogState(access: signedIn));
    await tester.pump();
    await tester.tap(find.text('Ada'));
    expect(logins, 1);
    expect(settings, 2);
  });

  testWidgets(
    'rail footer opens mine for uninitialized, guest and signed-in users',
    (tester) async {
      container
          .read(accountCatalogProvider.notifier)
          .initialize(const AccountCatalogState());
      await mount(tester, AccountRailFooter(onOpen: () => logins++));
      await tester.tap(find.byTooltip('我的'));
      expect(logins, 1);
      container
          .read(accountCatalogProvider.notifier)
          .initialize(const AccountCatalogState(access: guest));
      await tester.pump();
      await tester.tap(find.byTooltip('我的'));
      expect(logins, 2);
      container
          .read(accountCatalogProvider.notifier)
          .initialize(const AccountCatalogState(access: signedIn));
      await tester.pump();
      await tester.tap(find.byTooltip('我的'));
      expect(logins, 3);
      expect(find.text('Ada'), findsOneWidget);
    },
  );
}
