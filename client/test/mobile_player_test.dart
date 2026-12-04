import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/widgets/mobile_player.dart';

MobilePlaybackData data({
  String? title = '一首很长很长的歌曲名称，用于验证小屏显示',
  Duration? duration = const Duration(minutes: 3),
}) => MobilePlaybackData(
  title: title,
  playing: false,
  position: const Duration(seconds: 30),
  duration: duration,
  mode: PlaybackMode.sequence,
  liked: false,
  canLike: title != null,
);

void main() {
  testWidgets('mini player fits narrow screens and dispatches actions', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var opened = 0;
    var toggled = 0;
    var queued = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          bottomNavigationBar: MobileMiniPlayer(
            data: data(),
            onOpen: () => opened++,
            onPlayPause: () => toggled++,
            onQueue: () => queued++,
          ),
        ),
      ),
    );
    await tester.tap(find.text(data().title!));
    await tester.tap(find.byTooltip('播放'));
    await tester.tap(find.byTooltip('播放队列'));
    expect([opened, toggled, queued], [1, 1, 1]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty mini player disables playback', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MobileMiniPlayer(
            data: data(title: null),
            onOpen: () {},
            onPlayPause: () {},
            onQueue: null,
          ),
        ),
      ),
    );
    expect(find.text('还没有播放歌曲'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.play_arrow))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.queue_music),
          )
          .onPressed,
      isNull,
    );
  });

  for (final size in [const Size(320, 640), const Size(568, 320)]) {
    testWidgets('full player fits $size and dispatches playback actions', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var previous = 0;
      var next = 0;
      var mode = 0;
      var closed = 0;
      Duration? sought;
      await tester.pumpWidget(
        MaterialApp(
          home: MobileNowPlaying(
            data: data(),
            onClose: () => closed++,
            onPlayPause: () {},
            onPrevious: () => previous++,
            onNext: () => next++,
            onQueue: () {},
            onMode: () => mode++,
            onLike: () {},
            onSeek: (value) => sought = value,
            onSleep: () {},
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byTooltip('上一首'));
      await tester.tap(find.byTooltip('上一首'));
      await tester.tap(find.byTooltip('下一首'));
      await tester.ensureVisible(
        find.byTooltip(playbackModeLabel(PlaybackMode.sequence)),
      );
      await tester.tap(
        find.byTooltip(playbackModeLabel(PlaybackMode.sequence)),
      );
      expect([previous, next, mode], [1, 1, 1]);
      tester.widget<Slider>(find.byType(Slider)).onChanged!(60000);
      expect(sought, const Duration(minutes: 1));
      await tester.tap(find.byTooltip('收起播放页'));
      expect(closed, 1);
      expect(tester.takeException(), isNull);
    });
  }

  test('progress clamps to duration and handles unknown duration', () {
    expect(data(duration: const Duration(seconds: 10)).positionMs, 10000);
    expect(data(duration: null).positionMs, 0);
  });
}
