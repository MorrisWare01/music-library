import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api/library_client.dart';
import 'api/playback_cache.dart';
import 'diagnostics/playback_diagnostics.dart';
import 'domain/prefetch_policy.dart';
import 'device/user_download_store.dart';
import 'download/download_controller.dart';
import 'domain/identity.dart';
import 'domain/library_entry.dart';
import 'domain/library_path.dart';
import 'domain/likes.dart';
import 'domain/local_playlist.dart';
import 'domain/playlists.dart';
import 'domain/playlist_search.dart';
import 'domain/playback_tuning.dart';
import 'domain/queue.dart';
import 'domain/search.dart';
import 'domain/download.dart';
import 'domain/section.dart';
import 'domain/session_playback.dart';
import 'domain/sleep_timer.dart';
import 'domain/track.dart';
import 'engine/media_kit_debug.dart';
import 'engine/media_kit_engine.dart';
import 'engine/playback_engine.dart';
import 'desktop/dev_restart.dart';
import 'desktop/tray_scope.dart';
import 'catalog/catalog_controller.dart';
import 'library/library_browser_controller.dart';
import 'library/library_order_controller.dart';
import 'search/library_search_controller.dart';
import 'settings/app_settings.dart';
import 'settings/server_settings.dart';
import 'widgets/server_address_dialog.dart';
import 'widgets/settings_page.dart';
import 'widgets/sleep_timer_controls.dart';
import 'widgets/account_entry.dart';
import 'widgets/account_dialog.dart';
import 'widgets/confirm_action_dialog.dart';
import 'session/now_playing.dart';
import 'session/playback_session.dart';
import 'session/playback_coordinator.dart';
import 'session/playback_state.dart';
import 'session/system_playback_session.dart';
import 'widgets/anchored_popup.dart';
import 'widgets/batch_track_selection.dart';
import 'widgets/name_dialog.dart';
import 'widgets/playback_control_bar.dart';
import 'widgets/playback_progress_region.dart';
import 'widgets/mobile_player.dart';
import 'widgets/library_page.dart';
import 'widgets/playback_mode_icon.dart';
import 'widgets/playback_mode_popover.dart';
import 'widgets/track_like_button.dart';
import 'widgets/volume_popover.dart';

const _modeKey = 'playback_mode';
const _audioGroup = XTypeGroup(
  label: '音频',
  extensions: ['flac', 'mp3', 'wav', 'ogg', 'opus', 'aac', 'm4a', 'wma'],
  uniformTypeIdentifiers: ['public.audio'],
);
// Keep this group MIME-only with a single entry. file_selector_android uses
// */* plus EXTRA_MIME_TYPES for multiple entries (including converted
// extensions), which some document providers do not filter correctly.
const _androidAudioGroup = XTypeGroup(label: '音频', mimeTypes: ['audio/*']);

enum TrackListScope { browse, libraryPlaylist, likes, localPlaylist, queue }

sealed class _PlayingListSource {
  const _PlayingListSource();
}

final class _PlayingLibraryDir extends _PlayingListSource {
  const _PlayingLibraryDir(this.path);
  final LibraryPath path;
}

final class _PlayingLikes extends _PlayingListSource {
  const _PlayingLikes();
}

final class _PlayingPlaylist extends _PlayingListSource {
  const _PlayingPlaylist(this.playlistId);
  final String playlistId;
}

final class _PlayingLocalPlaylist extends _PlayingListSource {
  const _PlayingLocalPlaylist(this.playlistId);
  final String playlistId;
}

final class _PlayingFixedPaths extends _PlayingListSource {
  const _PlayingFixedPaths();
}

class MusicApp extends StatelessWidget {
  const MusicApp({super.key, this.engine, this.session, this.playbackTuning});

  final PlaybackEngine? engine;
  final PlaybackSession? session;
  final PlaybackTuning? playbackTuning;

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      child: MaterialApp(
        title: '音乐库',
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1B6B4A)),
          useMaterial3: true,
        ),
        builder: (context, child) =>
            DesktopTrayScope(child: child ?? const SizedBox.shrink()),
        home: MusicHome(
          engine: engine,
          session: session,
          playbackTuning: playbackTuning,
        ),
      ),
    );
  }
}

class MusicHome extends ConsumerStatefulWidget {
  const MusicHome({super.key, this.engine, this.session, this.playbackTuning});

  final PlaybackEngine? engine;
  final PlaybackSession? session;
  final PlaybackTuning? playbackTuning;

  @override
  ConsumerState<MusicHome> createState() => _MusicHomeState();
}

class _MusicHomeState extends ConsumerState<MusicHome> {
  late final PlaybackTuning _playbackTuning =
      widget.playbackTuning ?? PlaybackTuning.defaults;
  late final PlaybackEngine _engine =
      widget.engine ??
      MediaKitEngine(tuning: _playbackTuning, onDiagnostic: _recordDiagnostic);
  late final PlaybackSession _session =
      widget.session ?? SystemPlaybackSession();
  late final PlaybackCoordinator _playbackCoordinator = PlaybackCoordinator(
    engine: _engine,
    session: _session,
  );
  PlaybackCacheCoordinator? _playbackCache;
  PlaybackDiagnostics? _diagnostics;
  final PrefetchPolicy _prefetchPolicy = PrefetchPolicy();

  void _recordDiagnostic(String event, Map<String, Object?> values) {
    _diagnostics?.record(event, values);
  }

  Uri? _base;
  Uri? _savedServer;
  String _mediaNamespace = '';
  String get _sessionPlaybackKey => scopedPreferenceKey(
    _mediaNamespace.isEmpty
        ? sessionPlaybackPrefKey
        : '${sessionPlaybackPrefKey}_$_mediaNamespace',
    _access?.account,
  );
  String? _docsDir;
  UserDownloadStore? _userDownloads;
  LibraryBrowserController get _libraryBrowser =>
      ref.read(libraryBrowserProvider.notifier);
  LibraryPath get _path => ref.read(libraryBrowserProvider).path;
  LibraryPage? get _page => ref.read(libraryBrowserProvider).page;
  PlaybackStateController get _playbackState =>
      ref.read(playbackStateProvider.notifier);
  QueueState get _queue => ref.read(playbackStateProvider).queue;
  set _queue(QueueState value) => _playbackState.setQueue(value);
  AppSection _section = AppSection.playlists;
  AccountCatalogController get _catalog =>
      ref.read(accountCatalogProvider.notifier);
  LikesState get _likes => ref.read(accountCatalogProvider).likes;
  set _likes(LikesState value) => _catalog.update(likes: value);
  PlaylistsState get _playlists => ref.read(accountCatalogProvider).playlists;
  set _playlists(PlaylistsState value) => _catalog.update(playlists: value);
  LocalCatalog get _local => ref.read(accountCatalogProvider).local;
  String? _openPlaylistId;
  String? _openLocalId;
  bool _viewingQueue = false;
  bool _mobilePlayerOpen = false;
  bool _mobileQueueOpen = false;
  _PlayingListSource? _playingListSource;
  String? _playingLibraryPlaylistId;
  String? _playingLocalPlaylistId;
  ScrollController _queueScroll = ScrollController();
  final ScrollController _playlistDetailScroll = ScrollController();
  final GlobalKey _queueRowMeasureKey = GlobalKey();
  final GlobalKey _playlistRowMeasureKey = GlobalKey();
  double? _queueRowStride;
  bool _queueRevealReady = true;
  String? _playlistRevealKey;
  bool _persistSessionPlaybackScheduled = false;
  bool _restoringSessionPlayback = false;
  Timer? _playbackSaveTimer;
  AppLifecycleListener? _playbackLifecycle;
  String? get _playbackPositionPath =>
      ref.read(playbackStateProvider).positionPath;
  final TextEditingController _librarySearch = TextEditingController();
  final TextEditingController _playlistSearch = TextEditingController();
  final Map<(bool, String), TextEditingController> _playlistDetailSearches = {};

  TextEditingController get _playlistDetailSearch {
    final key = _openLocalId != null
        ? (true, _openLocalId!)
        : (false, _openPlaylistId!);
    return _playlistDetailSearches.putIfAbsent(key, TextEditingController.new);
  }

  final Map<String, String> _localFiles = {};
  DownloadController get _downloadService =>
      ref.read(downloadProvider.notifier);
  Map<String, DownloadStatus> get _downloads =>
      ref.read(downloadProvider).statuses;
  List<String> get _downloadOrder => ref.read(downloadProvider).order;
  Map<String, String> get _downloadTitles => ref.read(downloadProvider).titles;
  double get _playbackVolume => ref.read(appSettingsProvider).volume;
  Duration get _playbackPosition => ref.read(playbackStateProvider).position;
  bool get _switching => ref.read(accountCatalogProvider).switching;
  bool _reconnecting = false;
  Future<void>? _pageRefresh;
  bool _refreshingPage = false;
  int _bootGen = 0;
  Timer? _startupDeadline;
  Completer<void>? _startupCancelled;
  String _startupStage = '读取本地设置';
  CatalogAccess? get _access => ref.read(accountCatalogProvider).access;
  SleepTimerState _sleep = SleepTimerState.off;
  Timer? _sleepTick;

  @override
  void initState() {
    super.initState();
    _playbackSaveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_queue.phase == PlaybackPhase.playing) {
        _schedulePersistSessionPlayback();
      }
    });
    _playbackLifecycle = AppLifecycleListener(
      onInactive: _schedulePersistSessionPlayback,
      onPause: _schedulePersistSessionPlayback,
      onDetach: _schedulePersistSessionPlayback,
    );
    unawaited(_openSession());
    unawaited(_boot());
    if (desktopTraySupported) {
      _bindDesktopTray();
    }
  }

  void _bindDesktopTray() {
    DesktopTray.bind(
      DesktopTrayBindings(
        onToggle: _toggle,
        onPrevious: () => _engine.skipBy(-1),
        onNext: () => _engine.skipBy(1),
        onCycleMode: () => unawaited(_cycleMode()),
        onToggleLike: () {
          final track = _queue.current;
          if (track != null && isLibraryTrack(track.relativePath)) {
            unawaited(_toggleLike(track.relativePath));
          }
        },
        onOpenSettings: _openSettings,
        onAccount: () {
          if (_access?.account == null) {
            unawaited(_promptAccount());
          } else {
            _openSettings();
          }
        },
        onVolumeChanged: (value) => unawaited(_setPlaybackVolume(value)),
        isPlaying: () =>
            _queue.phase == PlaybackPhase.playing ||
            _queue.phase == PlaybackPhase.loading,
        trackTitle: () => _queue.current?.name ?? '',
        hasTrack: () => _queue.current != null,
        playbackMode: () => _queue.mode,
        liked: () {
          final track = _queue.current;
          return track != null && _likes.contains(track.relativePath);
        },
        likeVisible: () {
          final track = _queue.current;
          return track != null && isLibraryTrack(track.relativePath);
        },
        volume: () => _playbackVolume,
        accountActionLabel: () {
          if (_switching) {
            return '正在切换账号';
          }
          final account = _access?.account;
          return account == null ? '登录' : account.username;
        },
        canAuth: () => _access != null && !_switching,
      ),
    );
  }

  Future<void> _openSession() async {
    final permission = await _playbackCoordinator.start(
      onSnapshot: _onEngine,
      onCommand: _onSessionCommand,
      onError: (error, stack) =>
          debugPrint('Playback bridge failed: $error\n$stack'),
    );
    if (permission != SessionPermission.denied || !mounted) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _snack('未获得通知权限，控制中心仍可控制播放');
    });
  }

  void _onSessionCommand(SessionCommand command) {
    switch (command) {
      case SessionPlay():
        unawaited(_resume());
      case SessionPause():
        unawaited(_pause());
      case SessionToggle():
        unawaited(_toggle());
      case SessionNext():
        unawaited(_engine.skipBy(1));
      case SessionPrevious():
        unawaited(_engine.skipBy(-1));
      case SessionSeek(:final position):
        unawaited(_engine.seek(position));
    }
  }

  @override
  void dispose() {
    ++_bootGen;
    _cancelStartup();
    unawaited(_diagnostics?.close());
    _playbackSaveTimer?.cancel();
    _playbackLifecycle?.dispose();
    _sleepTick?.cancel();
    _librarySearch.dispose();
    _playlistSearch.dispose();
    for (final controller in _playlistDetailSearches.values) {
      controller.dispose();
    }
    _queueScroll.dispose();
    _playlistDetailScroll.dispose();
    if (desktopTraySupported) {
      DesktopTray.unbind(refreshTray: !isDebugHotMainRestart);
    }
    if (!isDebugHotMainRestart) {
      _playbackCache?.dispose();
    }
    if (isDebugHotMainRestart) {
      markSuppressNativeExitForHotRestart();
      unawaited(_closePlaybackCoordinator(preserveNativeResources: true));
      synchronizeMpvQuitForHotRestart();
    } else {
      unawaited(_closePlaybackCoordinator());
    }
    super.dispose();
  }

  Future<void> _closePlaybackCoordinator({
    bool preserveNativeResources = false,
  }) async {
    try {
      await _playbackCoordinator.close(
        preserveNativeResources: preserveNativeResources,
      );
    } catch (error, stack) {
      debugPrint('Playback release failed: $error\n$stack');
    }
  }

  List<Playlist> get _shownPlaylists => playlistsWithLiked(_playlists, _likes);

  static const _downloadedPlaylistId = '__downloaded_local__';

  Playlist get _downloadedPlaylist {
    final paths = <LibraryPath>[
      for (final key in _localFiles.keys)
        if (_hasUserDownload(key))
          if (LibraryPath.tryParse(key) case final LibraryPath path)
            if (isLibraryTrack(path)) path,
    ]..sort((a, b) => a.value.compareTo(b.value));
    return Playlist(id: _downloadedPlaylistId, name: '已下载', tracks: paths);
  }

  Playlist? _playlistById(String id) {
    if (id == _downloadedPlaylistId) {
      return _downloadedPlaylist;
    }
    if (id == likedPlaylistId) {
      return likedPlaylistFrom(_likes);
    }
    return _playlists.find(id);
  }

  void _onEngine(PlaybackSnapshot snapshot) {
    if (!mounted) {
      return;
    }
    _diagnostics?.sample(snapshot);
    _playbackCache?.setBuffering(
      _prefetchPolicy.shouldYield(snapshot),
      headroom: snapshot.bufferedUntil == null
          ? null
          : snapshot.bufferedUntil! - snapshot.position,
    );
    final track = snapshot.track;
    if (track != null &&
        track.source is LocalSource &&
        snapshot.phase == PlaybackPhase.playing &&
        !_hasUserDownload(track.relativePath.value)) {
      _playbackCache?.touch(track.relativePath.value);
    }
    final effects = _playbackState.applySnapshot(snapshot);
    if (effects.persist) _schedulePersistSessionPlayback();
    if (effects.revealQueue && _viewingQueue) _scheduleRevealQueue();
    if (effects.refreshCache || snapshot.track == null)
      _schedulePlaybackCache();
    if (effects.syncTray) DesktopTray.syncPlayback();
  }

  bool _bootAlive(int gen) => mounted && gen == _bootGen;

  void _cancelStartup() {
    _startupDeadline?.cancel();
    _startupDeadline = null;
    final cancelled = _startupCancelled;
    _startupCancelled = null;
    if (cancelled != null && !cancelled.isCompleted) cancelled.complete();
  }

  Future<void> _boot({bool restorePlayback = true}) async {
    final gen = ++_bootGen;
    _cancelStartup();
    final cancelled = Completer<void>();
    final expired = Completer<void>();
    final deadline = Timer(const Duration(seconds: 60), () {
      expired.completeError(TimeoutException('Startup exceeded 60 seconds'));
    });
    _startupDeadline = deadline;
    _startupCancelled = cancelled;
    try {
      // The deadline is owned by this startup, not by an uncancellable
      // Future.timeout. Late initialization keeps its error listener and
      // cannot publish UI state after its generation has been invalidated.
      await Future.any<void>([
        _initialize(gen, restorePlayback: restorePlayback),
        expired.future,
        cancelled.future,
      ]);
    } catch (error, stack) {
      debugPrint('Startup failed: $error\n$stack');
      if (!_bootAlive(gen)) {
        return;
      }
      // Invalidate the timed-out startup so late work cannot publish UI state.
      ++_bootGen;
      _libraryBrowser.fail(
        error is TimeoutException
            ? '初始化超时（$_startupStage），请检查网络或权限后重启应用'
            : error is FileSystemException
            ? '无法访问本地音乐目录，请检查目录权限并重启应用'
            : '初始化失败（$_startupStage），请重启应用并查看日志',
      );
    } finally {
      deadline.cancel();
      if (identical(_startupDeadline, deadline)) {
        _startupDeadline = null;
        _startupCancelled = null;
      }
    }
    if (_bootAlive(gen) && _base == null) {
      await _configureServer(initial: true);
    }
  }

  Future<void> _configureServer({bool initial = false}) async {
    if (_reconnecting || _switching) return;
    final server = await showDialog<Uri>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ServerAddressDialog(
        initialAddress: (_savedServer ?? _base)?.toString(),
        reconnectRequired: !initial,
      ),
    );
    if (!mounted || server == null) return;
    setState(() => _savedServer = server);
    if (initial) {
      await _boot();
    } else if (server != _base ||
        ref.read(libraryBrowserProvider).error != null ||
        ref.read(accountCatalogProvider).error != null) {
      await _reconnectServer();
    }
  }

  Future<void> _reconnectServer() async {
    _pageRefresh = null;
    _refreshingPage = false;
    setState(() => _reconnecting = true);
    ++_bootGen;
    _cancelStartup();
    _base = null;
    _playbackCache?.dispose();
    _playbackCache = null;
    _libraryBrowser.configure(null);
    ref.read(librarySearchProvider.notifier).clear();
    _librarySearch.clear();
    _playlistSearch.clear();
    for (final controller in _playlistDetailSearches.values) {
      controller.clear();
    }
    try {
      await Future.wait<void>([
        _engine.setQueue(const [], 0),
        _downloadService.disconnect(),
        _catalog.disconnect(),
      ]);
      if (!mounted) return;
      ref.invalidate(libraryClientProvider);
      _localFiles.clear();
      _applyPlayingListSource(null, persist: false);
      setState(() {
        _queue = QueueState(
          items: const [],
          index: 0,
          phase: PlaybackPhase.idle,
          mode: _queue.mode,
        );
        _openPlaylistId = null;
        _openLocalId = null;
        _viewingQueue = false;
        _mobilePlayerOpen = false;
        _mobileQueueOpen = false;
      });
      await _boot(restorePlayback: false);
      if (mounted) {
        _snack(
          ref.read(libraryBrowserProvider).error == null &&
                  ref.read(accountCatalogProvider).error == null
              ? '已重新连接服务器'
              : '服务器连接失败，请检查地址或网络后重试',
        );
      }
    } catch (_) {
      if (mounted) {
        _libraryBrowser.fail('重新连接失败，请检查服务器地址后重试');
        _snack('重新连接失败，请重试');
      }
    } finally {
      if (mounted) setState(() => _reconnecting = false);
    }
  }

  void _startupStep(String stage) {
    _startupStage = stage;
    debugPrint('Startup: $stage');
  }

  Future<void> _initialize(int gen, {bool restorePlayback = true}) async {
    _startupStep('读取本地设置');
    final prefs = await SharedPreferences.getInstance();
    if (!_bootAlive(gen)) return;
    await ref.read(appSettingsProvider.notifier).load();
    if (!_bootAlive(gen)) return;
    final volume = _playbackVolume;
    final mode = playbackModeFromName(prefs.getString(_modeKey));
    _startupStep('扫描本地音乐');
    final docs = await getApplicationDocumentsDirectory();
    final base = ServerSettings.read(prefs);
    final namespace = await ServerSettings.mediaNamespace(prefs, base);
    final mediaDocs = namespace.isEmpty
        ? docs.path
        : p.join(docs.path, 'servers', namespace);
    final userDownloads = await UserDownloadStore.open(
      mediaDocs,
      namespace: namespace,
    );
    final downloadedAudio = await userDownloads.scanPlayablePaths();
    final error = base == null ? '尚未配置服务器，请在设置中填写服务器地址' : null;
    if (!_bootAlive(gen)) return;
    _startupStep('读取账号和歌单');
    await ServerSettings.prepareAccess(prefs, base);
    if (!_bootAlive(gen)) return;
    final catalogStartup = await _catalog.loadInitial(base);
    if (!_bootAlive(gen)) {
      return;
    }

    _startupStep('扫描播放缓存');
    await _diagnostics?.close();
    if (!_bootAlive(gen)) return;
    final diagnostics = PlaybackDiagnostics(
      directory: p.join(docs.path, 'diagnostics'),
    );
    await diagnostics.initialize();
    if (!_bootAlive(gen)) {
      await diagnostics.close();
      return;
    }
    _diagnostics = diagnostics;
    final cachedAudio = await PlaybackCacheCoordinator.scanIndex(mediaDocs);
    if (!_bootAlive(gen)) return;
    _playbackCache = PlaybackCacheCoordinator(
      documentsDir: mediaDocs,
      onReady: _onPlaybackCacheReady,
      onEvicted: _onPlaybackCacheEvicted,
      onDiagnostic: _recordDiagnostic,
      maxSizeBytes: _playbackTuning.diskCacheSizeBytes,
    );

    // Catalog startup is complete; apply the remaining playback/file state.
    setState(() {
      _docsDir = docs.path;
      _userDownloads = userDownloads;
      for (final entry in downloadedAudio.entries) {
        _localFiles.putIfAbsent(entry.key, () => entry.value);
      }
      for (final entry in cachedAudio.entries) {
        _localFiles.putIfAbsent(entry.key, () => entry.value);
      }
      _base = base;
      _mediaNamespace = namespace;
      _savedServer = base;
      _queue = QueueState(
        items: const [],
        index: 0,
        phase: PlaybackPhase.idle,
        mode: mode,
      );
    });

    _downloadService.configure(
      base,
      UserDownloadStorage(userDownloads),
      downloadedAudio,
    );
    _libraryBrowser.configure(base, error: error);
    await _engine.setVolume(volume);
    if (base != null && error == null) {
      if (!_bootAlive(gen)) {
        return;
      }
      await _engine.setPlaybackMode(mode);
      _startupStep('加载媒体库');
      await _load();
      if (!_bootAlive(gen)) return;
      if (restorePlayback) {
        _startupStep('恢复播放进度');
        await _restoreSessionPlayback(prefs);
      }
      if (!_bootAlive(gen)) return;
      _schedulePlaybackCache();
    } else {
      await _engine.setPlaybackMode(mode);
    }
    if (desktopTraySupported) {
      _bindDesktopTray();
    }
    if (_bootAlive(gen) && catalogStartup.applied) {
      if (catalogStartup.sessionExpired) _snack('登录已过期，已回到游客');
      if (catalogStartup.failed) _snack('无法读取歌单');
    }
  }

  bool _blockEdits() {
    if (!_switching) {
      return false;
    }
    _snack('正在切换账号');
    return true;
  }

  Future<void> _persist() async {
    if (!await _catalog.persist(_base)) _snack('无法保存');
  }

  Future<void> _promptAccount() async {
    final base = _base;
    if (base == null || _switching || _access == null) {
      return;
    }
    final session = await showDialog<AccountSession>(
      context: context,
      builder: (context) => AccountDialog(base: base),
    );
    if (!mounted || session == null) {
      return;
    }
    await _enterAccount(session);
  }

  Future<void> _enterAccount(AccountSession session) => _switchAccount(session);

  Future<void> _logout() => _switchAccount(null);

  Future<void> _switchAccount(AccountSession? session) async {
    final base = _base;
    if (base == null || _access == null || _switching) return;
    if (session == null && _access!.isGuest) return;
    ++_bootGen;
    _cancelStartup();
    _playlistSearch.clear();
    for (final controller in _playlistDetailSearches.values) {
      controller.clear();
    }
    setState(() {
      _openPlaylistId = null;
      _openLocalId = null;
    });
    final result = await _catalog.switchAccount(base, session);
    if (!mounted || result == AccountSwitchResult.ignored) return;
    if (result == AccountSwitchResult.success) {
      _snack(session == null ? '已回到游客' : '已切换到${session.username}');
    } else {
      _snack(session == null ? '无法回到游客' : '无法切换账号');
    }
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _load({LibraryPath? path}) async {
    final applied = await _libraryBrowser.load(path: path);
    if (mounted && applied) _maybeRefreshPlayingListAfterDataChange();
  }

  /// One Future covers local reads and real API requests, without resetting playback.
  Future<void> _refreshPage() {
    final pending = _pageRefresh;
    if (pending != null) return pending;
    final base = _base;
    if (base == null || _reconnecting || _switching) return Future<void>.value();
    final generation = _bootGen;
    bool current() => _bootAlive(generation) && _base == base;
    setState(() => _refreshingPage = true);
    late final Future<void> operation;
    operation = (() async {
      await Future.wait<void>([
        _load(),
        _catalog.refresh(base).then<void>((_) {}),
        (() async {
          final store = _userDownloads;
          if (store == null) return;
          try {
            final files = await store.scanPlayablePaths(preserveKnown: true);
            if (!current()) return;
            _downloadService.discover(files);
            setState(() => _localFiles.addAll(files));
          } catch (_) {
            if (current()) _snack('无法刷新本地下载，请检查目录权限后重试');
          }
        })(),
      ]);
    })().whenComplete(() {
      if (mounted && identical(_pageRefresh, operation)) {
        _pageRefresh = null;
        setState(() => _refreshingPage = false);
      }
    });
    _pageRefresh = operation;
    return operation;
  }

  Future<void> _open(LibraryEntry entry) => _load(path: entry.path);

  Future<void> _up() async {
    final applied = await _libraryBrowser.up();
    if (mounted && applied) _maybeRefreshPlayingListAfterDataChange();
  }

  Track _trackForPath(LibraryPath path, Uri base) {
    var local = _localFiles[path.value];
    if (local != null &&
        !_hasUserDownload(path.value) &&
        _playbackCache?.retain(path.value) == false) {
      local = null;
    }
    return Track(
      name: path.segments.last,
      relativePath: path,
      source: local == null
          ? RemoteSource(
              audioUri(
                base,
                path,
                quality: ref.read(appSettingsProvider).streamQuality,
              ),
            )
          : LocalSource(local),
    );
  }

  bool _hasUserDownload(String key) {
    final store = _userDownloads;
    if (store == null) {
      return false;
    }
    final local = _localFiles[key];
    if (local == null) {
      return false;
    }
    return store.isUserDownload(key, local);
  }

  void _schedulePlaybackCache() {
    final base = _base;
    final cache = _playbackCache;
    if (base == null || cache == null) {
      return;
    }
    if (_queue.items.isEmpty) {
      cache.sync(base, const []);
      return;
    }
    final targets = <LibraryPath>[];
    final current = _queue.current;
    // AAC is already cached server-side. Do not silently fetch the original
    // in the background while the user is trying to save bandwidth.
    if (_playbackTuning.cacheCurrentWhilePlaying &&
        current != null &&
        canPrefetchOriginal(current) &&
        !_hasUserDownload(current.relativePath.value)) {
      targets.add(current.relativePath);
    }
    // The engine chooses shuffle independently; do not download a random song
    // that may never be played. Sequential/repeat targets remain predictable.
    if (_playbackTuning.prefetchNextTrack &&
        _queue.mode != PlaybackMode.shuffle) {
      final nextIndex = indexAfterTrackEnded(
        _queue.mode,
        _queue.index,
        _queue.items.length,
        0, // Shuffle is excluded above.
      );
      if (nextIndex != null && nextIndex != _queue.index) {
        final next = _queue.items[nextIndex];
        if (canPrefetchOriginal(next) &&
            !_hasUserDownload(next.relativePath.value)) {
          targets.add(next.relativePath);
        }
      }
    }
    cache.sync(base, targets);
  }

  void _onPlaybackCacheEvicted(String key, String path) {
    if (!mounted || _localFiles[key] != path || _hasUserDownload(key)) return;
    setState(() => _localFiles.remove(key));
  }

  void _onPlaybackCacheReady(String key, String path) {
    if (!mounted) {
      return;
    }
    final existing = _localFiles[key];
    if (existing != null && existing != path && _hasUserDownload(key)) {
      return;
    }
    final parsed = LibraryPath.tryParse(key);
    if (parsed == null || _playbackCache?.retain(key) == false) {
      return;
    }
    var queue = _queue;
    // Do not reopen the active track when its cache finishes. Reopening races
    // with skip and resets playback to 00:00; use the cache on the next play.
    final isCurrent = queue.current?.relativePath.value == key;
    final needsRetarget =
        !isCurrent &&
        queue.items.any(
          (track) =>
              track.relativePath.value == key && track.source is RemoteSource,
        );
    if (needsRetarget) {
      queue = reduceQueue(queue, Retarget(parsed, LocalSource(path)));
    }
    setState(() {
      _localFiles[key] = path;
      if (needsRetarget) {
        _queue = queue;
      }
    });
    final engine = _engine;
    if (engine is PlaybackSourceCache) {
      unawaited((engine as PlaybackSourceCache).cacheTrack(key, path));
    }
  }

  void _maybeRefreshPlayingListAfterDataChange() {
    if (_queue.items.isEmpty) {
      return;
    }
    unawaited(_refreshPlayingList());
  }

  Future<void> _refreshPlayingList() async {
    if (_queue.items.isEmpty) {
      return;
    }
    final base = _base;
    final tracks = await _resolvePlayingTracks();
    if (tracks == null || _reconnecting || base != _base) {
      return;
    }
    await _applyTracksToQueue(tracks);
  }

  Future<List<Track>?> _resolvePlayingTracks() async {
    final base = _base;
    final source = _playingListSource;
    if (base == null) {
      return null;
    }
    if (source == null) {
      return [
        for (final item in _queue.items) _trackForPath(item.relativePath, base),
      ];
    }
    switch (source) {
      case _PlayingLibraryDir(:final path):
        List<LibraryPath> paths;
        if (_path.value == path.value && _page != null) {
          paths = [
            for (final entry in _page!.entries)
              if (entry.kind == EntryKind.file) entry.path,
          ];
        } else {
          try {
            final page = await ref
                .read(libraryBrowserRepositoryProvider)
                .fetch(base, path);
            paths = [
              for (final entry in page.entries)
                if (entry.kind == EntryKind.file) entry.path,
            ];
          } catch (_) {
            return null;
          }
        }
        return [for (final path in paths) _trackForPath(path, base)];
      case _PlayingLikes():
        return [for (final path in _likes.paths) _trackForPath(path, base)];
      case _PlayingPlaylist(:final playlistId):
        final paths = playlistId == likedPlaylistId
            ? _likes.paths
            : (_playlistById(playlistId)?.tracks ?? const <LibraryPath>[]);
        return [for (final path in paths) _trackForPath(path, base)];
      case _PlayingLocalPlaylist(:final playlistId):
        return _tracksForLocalPlaylist(playlistId);
      case _PlayingFixedPaths():
        return [
          for (final item in _queue.items)
            _trackForPath(item.relativePath, base),
        ];
    }
  }

  Future<List<Track>?> _tracksForLocalPlaylist(String playlistId) async {
    final docs = _docsDir;
    if (docs == null) {
      return null;
    }
    final playlist = _local.findPlaylist(playlistId);
    if (playlist == null) {
      return null;
    }
    final tracks = <Track>[];
    for (final id in playlist.trackIds) {
      final song = _local.track(id);
      final relative = importedTrackPath(id);
      if (song == null || relative == null) {
        continue;
      }
      final file = importFilePath(docs, song.fileName);
      if (file == null || !await File(file).exists()) {
        continue;
      }
      tracks.add(
        Track(
          name: song.name,
          relativePath: relative,
          source: LocalSource(file),
        ),
      );
    }
    return tracks;
  }

  bool _queueTracksChanged(QueueState before, QueueState after) {
    if (before.items.length != after.items.length ||
        before.index != after.index) {
      return true;
    }
    for (var i = 0; i < before.items.length; i++) {
      final left = before.items[i];
      final right = after.items[i];
      if (left.relativePath.value != right.relativePath.value) {
        return true;
      }
      if (left.source != right.source) {
        return true;
      }
    }
    return false;
  }

  Future<void> _applyTracksToQueue(List<Track> tracks) async {
    final next = resyncQueueItems(_queue, tracks);
    if (!_queueTracksChanged(_queue, next)) {
      return;
    }
    if (!mounted) {
      return;
    }
    final resume =
        _queue.phase == PlaybackPhase.playing ||
        _queue.phase == PlaybackPhase.loading;
    setState(() => _queue = next);
    _schedulePersistSessionPlayback();
    try {
      await _engine.setQueue(next.items, next.index);
      if (resume && next.current != null) {
        await _engine.play();
      }
    } catch (_) {
      _snack('无法播放');
    }
    if (_viewingQueue) {
      _scheduleRevealQueue();
    }
    _schedulePersistSessionPlayback();
    _schedulePlaybackCache();
  }

  Future<void> _playPaths(
    List<LibraryPath> paths,
    int index, {
    _PlayingListSource? listSource,
  }) async {
    final base = _base;
    if (base == null || paths.isEmpty) {
      _snack('无法播放');
      return;
    }
    _applyPlayingListSource(listSource ?? const _PlayingFixedPaths());
    var queue = reduceQueue(
      _queue,
      ReplaceQueue([
        for (final path in paths) _trackForPath(path, base),
      ], index),
    );
    queue = reduceQueue(queue, const Play());
    setState(() => _queue = queue);
    _schedulePersistSessionPlayback();
    try {
      await _engine.setQueue(queue.items, queue.index);
      await _engine.play();
    } catch (_) {
      _snack('无法播放');
    }
    _schedulePersistSessionPlayback();
    _schedulePlaybackCache();
  }

  Future<void> _play(LibraryEntry entry) async {
    final page = _page;
    if (page == null) {
      return;
    }
    final files = [
      for (final item
          in ref.read(libraryOrderProvider).order.apply(page.entries))
        if (item.kind == EntryKind.file) item,
    ];
    final index = files.indexWhere(
      (item) => item.path.value == entry.path.value,
    );
    if (index < 0) {
      return;
    }
    await _playPaths(
      [for (final file in files) file.path],
      index,
      listSource: _PlayingLibraryDir(_path),
    );
  }

  Future<void> _toggleLike(LibraryPath path) async {
    if (_blockEdits()) {
      return;
    }
    final next = reduceLikes(_likes, ToggleLike(path));
    if (identical(next, _likes)) {
      return;
    }
    setState(() => _likes = next);
    await _persist();
    _maybeRefreshPlayingListAfterDataChange();
  }

  Future<String?> _createPlaylist(String rawName) async {
    if (_blockEdits()) {
      return null;
    }
    final name = normalizePlaylistName(rawName);
    if (name == null || name == likedPlaylistName) {
      _snack(name == null ? '名称无效' : '已有同名歌单');
      return null;
    }
    if (_playlistNameTaken(name)) {
      _snack('已有同名歌单');
      return null;
    }
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final next = reducePlaylists(_playlists, CreatePlaylist(id, name));
    if (identical(next, _playlists)) {
      _snack('名称无效');
      return null;
    }
    setState(() => _playlists = next);
    await _persist();
    return id;
  }

  Future<void> _addTrack(String playlistId, LibraryPath path) async {
    if (_blockEdits()) {
      return;
    }
    if (playlistId == likedPlaylistId) {
      if (_likes.contains(path)) {
        _snack('已经在歌单里');
        return;
      }
      await _toggleLike(path);
      _snack('已加入$likedPlaylistName');
      return;
    }
    final playlist = _playlists.find(playlistId);
    if (playlist == null) {
      return;
    }
    if (playlist.tracks.any((track) => track.value == path.value)) {
      _snack('已经在歌单里');
      return;
    }
    final next = reducePlaylists(_playlists, AddTrack(playlistId, path));
    if (identical(next, _playlists)) {
      return;
    }
    setState(() => _playlists = next);
    await _persist();
    _snack('已加入${playlist.name}');
    _maybeRefreshPlayingListAfterDataChange();
  }

  Future<void> _removeTrack(String playlistId, LibraryPath path) async {
    if (_blockEdits()) {
      return;
    }
    if (playlistId == likedPlaylistId) {
      if (_likes.contains(path)) {
        await _toggleLike(path);
      }
      return;
    }
    final next = reducePlaylists(_playlists, RemoveTrack(playlistId, path));
    if (identical(next, _playlists)) {
      return;
    }
    setState(() => _playlists = next);
    await _persist();
    _maybeRefreshPlayingListAfterDataChange();
  }

  Future<void> _deletePlaylist(Playlist playlist) async {
    if (playlist.id == likedPlaylistId || _blockEdits()) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除歌单'),
        content: Text('删除「${playlist.name}」？曲子仍留在媒体库里。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final next = reducePlaylists(_playlists, DeletePlaylist(playlist.id));
    setState(() {
      _playlists = next;
      if (_openPlaylistId == playlist.id) {
        _openPlaylistId = null;
      }
    });
    await _persist();
    _maybeRefreshPlayingListAfterDataChange();
  }

  Future<String?> _askName(String title) => showDialog<String>(
    context: context,
    builder: (context) => NameDialog(title: title),
  );

  Future<void> _promptCreate() async {
    final name = await _askName('新建歌单');
    if (!mounted || name == null) {
      return;
    }
    final id = await _createPlaylist(name);
    if (id == null || !mounted) {
      return;
    }
    setState(() {
      _openPlaylistId = id;
      _openLocalId = null;
    });
  }

  Future<void> _promptCreateLocal() async {
    final name = await _askName('新建本地歌单');
    if (!mounted || name == null) {
      return;
    }
    final id = await _createLocalPlaylist(name);
    if (id == null || !mounted) {
      return;
    }
    setState(() {
      _openLocalId = id;
      _openPlaylistId = null;
    });
  }

  Future<void> _promptAdd(LibraryPath path) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('加入歌单'),
        children: [
          for (final playlist in _shownPlaylists)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, playlist.id),
              child: Text(playlist.name),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, ''),
            child: const Text('新建歌单'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) {
      return;
    }
    if (choice.isEmpty) {
      final name = await _askName('新建歌单');
      if (!mounted || name == null) {
        return;
      }
      final id = await _createPlaylist(name);
      if (id == null) {
        return;
      }
      await _addTrack(id, path);
      return;
    }
    await _addTrack(choice, path);
  }

  Future<bool> _batchRemovePlaylist(String playlistId, List<String> ids) async {
    if (_blockEdits()) return false;
    final access = _access;
    final liked = playlistId == likedPlaylistId;
    final confirmed = await confirmAction(
      context,
      title: liked ? '取消喜欢' : '从歌单移除',
      message: '确定${liked ? '取消喜欢' : '移除'} ${ids.length} 首歌曲？不会删除媒体库或下载文件。',
      confirmLabel: liked ? '取消喜欢' : '移除',
    );
    if (!mounted || !confirmed || _access != access || _blockEdits())
      return false;
    if (liked) {
      var next = _likes;
      for (final id in ids) {
        final path = LibraryPath.tryParse(id);
        if (path != null && next.contains(path))
          next = reduceLikes(next, ToggleLike(path));
      }
      setState(() => _likes = next);
    } else {
      var next = _playlists;
      for (final id in ids) {
        final path = LibraryPath.tryParse(id);
        if (path != null)
          next = reducePlaylists(next, RemoveTrack(playlistId, path));
      }
      setState(() => _playlists = next);
    }
    await _persist();
    if (!mounted) return true;
    _maybeRefreshPlayingListAfterDataChange();
    _snack('已${liked ? '取消喜欢' : '移除'} ${ids.length} 首');
    return true;
  }

  Future<bool> _batchRemoveLocal(String playlistId, List<String> ids) async {
    if (_blockEdits()) return false;
    final access = _access;
    final trackIds = [
      for (final value in ids)
        if (LibraryPath.tryParse(value) case final LibraryPath path)
          if (importedTrackId(path) case final String id) id,
    ];
    final orphanCount = trackIds
        .where(
          (id) => !_local.playlists.any(
            (playlist) =>
                playlist.id != playlistId && playlist.trackIds.contains(id),
          ),
        )
        .length;
    final confirmed = await confirmAction(
      context,
      title: '移除本地歌曲',
      message:
          '从当前歌单移除 ${trackIds.length} 首歌曲？'
          '${orphanCount > 0 ? '其中 $orphanCount 首没有其他歌单引用，将清理应用内导入副本，不影响原始文件。' : '不会删除其他歌单中的歌曲或原始文件。'}',
      confirmLabel: '移除',
    );
    if (!mounted || !confirmed || _access != access || _blockEdits())
      return false;
    var next = _local;
    for (final id in trackIds) {
      next = reduceLocal(next, RemoveImportedTrack(playlistId, id));
    }
    await _commitLocal(next);
    if (mounted) _snack('已移除 ${trackIds.length} 首');
    return true;
  }

  Future<bool> _batchRemoveDownloads(List<String> ids) async {
    final confirmed = await confirmAction(
      context,
      title: '删除下载',
      message: '删除 ${ids.length} 首歌曲的下载文件或进度？服务器上的歌曲不受影响。',
      confirmLabel: '删除',
    );
    if (!mounted || !confirmed) return false;
    var failed = 0;
    for (final id in ids) {
      if (!mounted) break;
      try {
        await _removeDownload(id, confirm: false);
      } catch (_) {
        failed++;
      }
    }
    if (failed > 0) {
      if (mounted) _snack('成功 ${ids.length - failed} 首，失败 $failed 首');
      return false;
    }
    if (mounted) _snack('已删除 ${ids.length} 首下载');
    return true;
  }

  Future<void> _batchAddToPlaylist(List<String> ids) async {
    if (_blockEdits()) return;
    final paths = [
      for (final id in ids)
        if (LibraryPath.tryParse(id) case final LibraryPath path) path,
    ];
    final library = paths.where(isLibraryTrack).toList();
    final imported = [
      for (final path in paths)
        if (importedTrackId(path) case final String id)
          if (_local.track(id) != null) id,
    ];
    if (library.isNotEmpty) {
      await _addBatchToPlaylist(library, const []);
    }
    if (mounted && imported.isNotEmpty) {
      await _addBatchToPlaylist(const [], imported);
    }
  }

  // A mixed queue is added in two groups because local and library playlists
  // have different storage models. Each group chooses its destination once.
  Future<void> _addBatchToPlaylist(
    List<LibraryPath> paths,
    List<String> importedIds,
  ) async {
    if (!mounted || _blockEdits()) return;
    final local = importedIds.isNotEmpty;
    final title = local ? '添加到本地歌单' : '添加到歌单';
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('$title · ${local ? importedIds.length : paths.length} 首'),
        children: [
          if (local)
            for (final playlist in _local.playlists)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, playlist.id),
                child: Text(playlist.name),
              )
          else
            for (final playlist in _shownPlaylists)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, playlist.id),
                child: Text(playlist.name),
              ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, ''),
            child: Text(local ? '新建本地歌单' : '新建歌单'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null || _blockEdits()) return;
    String? playlistId = choice;
    if (choice.isEmpty) {
      final name = await _askName(local ? '新建本地歌单' : '新建歌单');
      if (!mounted || name == null) return;
      playlistId = local
          ? await _createLocalPlaylist(name)
          : await _createPlaylist(name);
    }
    if (!mounted || playlistId == null || _blockEdits()) return;
    var added = 0;
    if (local) {
      var next = _local;
      for (final id in importedIds) {
        final updated = reduceLocal(next, AddImportedTrack(playlistId, id));
        if (!identical(next, updated)) added++;
        next = updated;
      }
      if (next.findPlaylist(playlistId) != null) {
        // Adding references cannot orphan imported files. Commit once and keep
        // the save result so a failed write is not reported as a success.
        if (!await _catalog.commitLocal(next)) {
          if (mounted) _snack('本地歌单保存失败，请重试');
          return;
        }
        if (!mounted) return;
        _maybeRefreshPlayingListAfterDataChange();
      }
    } else {
      var playlists = _playlists;
      var likes = _likes;
      for (final path in paths) {
        if (playlistId == likedPlaylistId) {
          if (!likes.contains(path)) {
            likes = reduceLikes(likes, ToggleLike(path));
            added++;
          }
        } else {
          final next = reducePlaylists(playlists, AddTrack(playlistId, path));
          if (!identical(next, playlists)) added++;
          playlists = next;
        }
      }
      if (added > 0) {
        setState(() {
          _playlists = playlists;
          _likes = likes;
        });
      }
      // Persist even a duplicate-only retry: a previous save may have failed.
      if (!await _catalog.persist(_base)) {
        if (mounted) _snack('歌单保存失败，请重试');
        return;
      }
      if (!mounted) return;
      if (added > 0) _maybeRefreshPlayingListAfterDataChange();
    }
    if (mounted) {
      _snack(added == 0 ? '所选歌曲已经在歌单里' : '已添加 $added 首，跳过重复歌曲');
    }
  }

  bool _playlistNameTaken(String name) {
    return name == likedPlaylistName ||
        _playlists.items.any((item) => item.name == name) ||
        _local.playlists.any((item) => item.name == name);
  }

  Iterable<String> get _reservedPlaylistNames => [
    likedPlaylistName,
    for (final item in _playlists.items) item.name,
    for (final item in _local.playlists) item.name,
  ];

  Future<void> _commitLocal(LocalCatalog next) async {
    if (!mounted || _switching) return;
    final removed = droppedTracks(_local, next);
    final saved = await _catalog.commitLocal(next);
    if (!mounted) return;
    if (!saved) {
      _snack('本地歌单保存失败，修改暂未落盘，请重试');
      return;
    }
    if (_openLocalId != null && next.findPlaylist(_openLocalId!) == null) {
      setState(() => _openLocalId = null);
    }
    // A later queued edit may have re-added a track while this save was pending.
    final stillUsed = {for (final track in _local.tracks) track.id};
    await _deleteImportedFiles([
      for (final track in removed)
        if (!stillUsed.contains(track.id)) track,
    ]);
    _maybeRefreshPlayingListAfterDataChange();
  }

  Future<void> _deleteImportedFiles(List<ImportedTrack> tracks) async {
    final docs = _docsDir;
    if (docs == null) {
      return;
    }
    for (final track in tracks) {
      final path = importFilePath(docs, track.fileName);
      if (path == null) {
        continue;
      }
      final file = File(path);
      if (await file.exists()) {
        try {
          await file.delete();
        } catch (_) {}
      }
    }
  }

  Future<String?> _createLocalPlaylist(String rawName) async {
    if (_blockEdits()) {
      return null;
    }
    final name = normalizePlaylistName(rawName);
    if (name == null || _playlistNameTaken(name)) {
      _snack(name == null ? '名称无效' : '已有同名歌单');
      return null;
    }
    final id = 'l${DateTime.now().microsecondsSinceEpoch}';
    final next = reduceLocal(
      _local,
      CreateLocalPlaylist(id, name, reservedNames: _reservedPlaylistNames),
    );
    if (identical(next, _local)) {
      _snack('名称无效');
      return null;
    }
    await _commitLocal(next);
    return id;
  }

  Future<void> _promptImport({String? playlistId}) async {
    if (_blockEdits()) {
      return;
    }
    List<XFile> files;
    try {
      files = await openFiles(
        acceptedTypeGroups: Platform.isAndroid
            ? const [_androidAudioGroup]
            : const [_audioGroup],
      );
    } catch (error) {
      _snack('无法打开文件选择器：$error');
      return;
    }
    if (!mounted || files.isEmpty) {
      return;
    }
    final target = playlistId ?? await _chooseLocalPlaylist();
    if (!mounted || target == null) {
      return;
    }
    await _importFiles(target, files);
  }

  Future<String?> _chooseLocalPlaylist() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('导入到本地歌单'),
        children: [
          for (final playlist in _local.playlists)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, playlist.id),
              child: Text(playlist.name),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, ''),
            child: const Text('新建本地歌单'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) {
      return null;
    }
    if (choice.isNotEmpty) {
      return choice;
    }
    final name = await _askName('新建本地歌单');
    if (!mounted || name == null) {
      return null;
    }
    return _createLocalPlaylist(name);
  }

  Future<void> _importFiles(String playlistId, List<XFile> files) async {
    final docs = _docsDir;
    if (docs == null || _local.findPlaylist(playlistId) == null) {
      _snack('无法导入');
      return;
    }
    await Directory(p.join(docs, 'imports')).create(recursive: true);
    final accepted = <ImportedTrack>[];
    final copied = <String>[];
    final base = DateTime.now().microsecondsSinceEpoch;
    for (var n = 0; n < files.length; n++) {
      final file = files[n];
      final display = p.basename(file.name).trim();
      final ext = p.extension(display).toLowerCase();
      final id = 'i${base}_$n';
      final stored = '$id$ext';
      final track = ImportedTrack(id: id, name: display, fileName: stored);
      if (!isImportable(track)) {
        continue;
      }
      final dest = importFilePath(docs, stored);
      if (dest == null || !await _copyImport(file, dest)) {
        continue;
      }
      copied.add(dest);
      accepted.add(track);
    }
    if (accepted.isEmpty) {
      _snack('没有可导入的音频');
      return;
    }
    final next = reduceLocal(_local, ImportTracks(playlistId, accepted));
    if (identical(next, _local)) {
      await _deleteCopied(copied);
      _snack('无法导入');
      return;
    }
    await _commitLocal(next);
    if (!mounted) {
      return;
    }
    setState(() {
      _section = AppSection.playlists;
      _openLocalId = playlistId;
      _openPlaylistId = null;
    });
    _snack('已导入到${next.findPlaylist(playlistId)?.name ?? '本地歌单'}');
  }

  Future<bool> _copyImport(XFile file, String dest) async {
    final out = File(dest);
    IOSink? sink;
    try {
      sink = out.openWrite();
      await sink.addStream(file.openRead());
      await sink.flush();
      await sink.close();
      return true;
    } catch (_) {
      try {
        await sink?.close();
      } catch (_) {}
      if (await out.exists()) {
        await out.delete();
      }
      return false;
    }
  }

  Future<void> _deleteCopied(List<String> paths) async {
    for (final path in paths) {
      final file = File(path);
      if (await file.exists()) {
        try {
          await file.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _promptAddLocal(String trackId) async {
    if (_blockEdits() || _local.track(trackId) == null) {
      return;
    }
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('加入本地歌单'),
        children: [
          for (final playlist in _local.playlists)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, playlist.id),
              child: Text(playlist.name),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, ''),
            child: const Text('新建本地歌单'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) {
      return;
    }
    String? playlistId = choice;
    if (choice.isEmpty) {
      final name = await _askName('新建本地歌单');
      if (!mounted || name == null) {
        return;
      }
      playlistId = await _createLocalPlaylist(name);
    }
    if (!mounted || playlistId == null || playlistId.isEmpty) {
      return;
    }
    final next = reduceLocal(_local, AddImportedTrack(playlistId, trackId));
    if (identical(next, _local)) {
      _snack('已经在歌单里');
      return;
    }
    await _commitLocal(next);
    final playlist = next.findPlaylist(playlistId);
    if (playlist != null) {
      _snack('已加入${playlist.name}');
    }
  }

  Future<void> _removeImported(String playlistId, String trackId) async {
    if (_blockEdits()) {
      return;
    }
    final track = _local.track(trackId);
    if (track == null ||
        !(_local.findPlaylist(playlistId)?.trackIds.contains(trackId) ??
            false)) {
      return;
    }
    final removesFile = !_local.playlists.any(
      (playlist) =>
          playlist.id != playlistId && playlist.trackIds.contains(trackId),
    );
    if (removesFile) {
      final access = _access;
      final confirmed = await confirmAction(
        context,
        title: '移除本地歌曲',
        message: '「${track.name}」仅在这个本地歌单中。移除后会删除应用内的导入副本，不影响原始文件。',
        confirmLabel: '移除',
      );
      if (!mounted || !confirmed || _access != access || _blockEdits()) return;
    }
    final next = reduceLocal(_local, RemoveImportedTrack(playlistId, trackId));
    if (identical(next, _local)) {
      return;
    }
    await _commitLocal(next);
  }

  Future<void> _deleteLocalPlaylist(LocalPlaylist playlist) async {
    if (_blockEdits()) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除本地歌单'),
        content: Text('删除「${playlist.name}」？只在这个歌单里的本地曲子会从这台设备移除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final next = reduceLocal(_local, DeleteLocalPlaylist(playlist.id));
    await _commitLocal(next);
  }

  Future<void> _playImported(String playlistId, String startId) async {
    _applyPlayingListSource(_PlayingLocalPlaylist(playlistId));
    final tracks = await _tracksForLocalPlaylist(playlistId);
    if (tracks == null || tracks.isEmpty) {
      _snack('无法播放');
      return;
    }
    final startPath = importedTrackPath(startId);
    var index = 0;
    if (startPath != null) {
      final found = tracks.indexWhere(
        (track) => track.relativePath.value == startPath.value,
      );
      if (found >= 0) {
        index = found;
      }
    }
    var queue = reduceQueue(_queue, ReplaceQueue(tracks, index));
    queue = reduceQueue(queue, const Play());
    setState(() => _queue = queue);
    _schedulePersistSessionPlayback();
    try {
      await _engine.setQueue(queue.items, queue.index);
      await _engine.play();
    } catch (_) {
      _snack('无法播放');
    }
    _schedulePersistSessionPlayback();
  }

  void _toggleQueueView() {
    final opening = !_viewingQueue;
    setState(() {
      _viewingQueue = opening;
      if (opening) {
        _prepareQueueReveal();
      }
    });
    if (opening) {
      _scheduleRevealQueue();
      unawaited(
        _refreshPlayingList().whenComplete(() {
          if (mounted && _viewingQueue) {
            _scheduleRevealQueue();
          }
        }),
      );
    }
  }

  /// Seat the queue scroller on the current row before the list paints.
  ///
  /// Without a measured stride the list stays invisible until the first
  /// post-frame reveal so the top row does not flash.
  void _prepareQueueReveal() {
    if (_queue.items.isEmpty) {
      _queueRevealReady = true;
      return;
    }
    final stride = _queueRowStride;
    final index = _queue.index.clamp(0, _queue.items.length - 1);
    final initialOffset = stride == null ? 0.0 : index * stride;
    if (_queueScroll.hasClients) {
      _queueScroll.jumpTo(
        initialOffset.clamp(0.0, _queueScroll.position.maxScrollExtent),
      );
    } else {
      _queueScroll.dispose();
      _queueScroll = ScrollController(initialScrollOffset: initialOffset);
    }
    _queueRevealReady = stride != null;
  }

  void _markQueueRevealReady() {
    if (!mounted || _queueRevealReady) {
      return;
    }
    setState(() => _queueRevealReady = true);
  }

  void _scheduleRevealQueue([int attempt = 0]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || (!_viewingQueue && !_mobileQueueOpen)) {
        return;
      }
      if (_queue.items.isEmpty) {
        _markQueueRevealReady();
        return;
      }
      if (!_queueScroll.hasClients ||
          !_queueScroll.position.hasContentDimensions) {
        if (attempt < 8) {
          _scheduleRevealQueue(attempt + 1);
        } else {
          _markQueueRevealReady();
        }
        return;
      }
      final position = _queueScroll.position;
      if (position.maxScrollExtent <= 0) {
        _markQueueRevealReady();
        return;
      }
      final rowBox =
          _queueRowMeasureKey.currentContext?.findRenderObject() as RenderBox?;
      if (rowBox == null || !rowBox.hasSize) {
        if (attempt < 8) {
          _scheduleRevealQueue(attempt + 1);
        } else {
          _markQueueRevealReady();
        }
        return;
      }
      final index = _queue.index.clamp(0, _queue.items.length - 1);
      // Divider(height: 1) between rows; measure the first built row so
      // Android padded and Windows shrinkWrap strides both stay accurate.
      final rowStride = rowBox.size.height + 1.0;
      _queueRowStride = rowStride;
      final offset = (index * rowStride).clamp(0.0, position.maxScrollExtent);
      if ((position.pixels - offset).abs() >= 1) {
        _queueScroll.jumpTo(offset);
      }
      _markQueueRevealReady();
    });
  }

  void _syncPlaylistReveal() {
    final key = _openLocalId != null
        ? 'l:$_openLocalId'
        : _openPlaylistId != null
        ? 'p:$_openPlaylistId'
        : null;
    if (key == _playlistRevealKey) {
      return;
    }
    _playlistRevealKey = key;
    if (key != null) {
      _scheduleRevealPlaylist();
    }
  }

  void _scheduleRevealPlaylist([int attempt = 0]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _playlistRevealKey == null) {
        return;
      }
      final index = _openPlaylistCurrentIndex();
      if (index == null) {
        return;
      }
      if (!_playlistDetailScroll.hasClients ||
          !_playlistDetailScroll.position.hasContentDimensions) {
        if (attempt < 8) {
          _scheduleRevealPlaylist(attempt + 1);
        }
        return;
      }
      final position = _playlistDetailScroll.position;
      if (position.maxScrollExtent <= 0) {
        return;
      }
      final rowBox =
          _playlistRowMeasureKey.currentContext?.findRenderObject()
              as RenderBox?;
      if (rowBox == null || !rowBox.hasSize) {
        if (attempt < 8) {
          _scheduleRevealPlaylist(attempt + 1);
        }
        return;
      }
      // Divider(height: 1) between rows; measure the first built row so
      // Android padded and Windows shrinkWrap strides both stay accurate.
      final rowStride = rowBox.size.height + 1.0;
      final offset = (index * rowStride).clamp(0.0, position.maxScrollExtent);
      if ((position.pixels - offset).abs() < 1) {
        return;
      }
      _playlistDetailScroll.jumpTo(offset);
    });
  }

  int? _openPlaylistCurrentIndex() {
    final currentPath = _queue.current?.relativePath.value;
    if (currentPath == null) {
      return null;
    }
    final localId = _openLocalId;
    if (localId != null) {
      final playlist = _local.findPlaylist(localId);
      if (playlist == null) {
        return null;
      }
      final query = _playlistDetailSearch.text.trim().toLowerCase();
      final ids = [
        for (final id in playlist.trackIds)
          if (query.isEmpty ||
              (_local.track(id)?.name.toLowerCase().contains(query) ?? false))
            id,
      ];
      for (var i = 0; i < ids.length; i++) {
        final relative = importedTrackPath(ids[i]);
        if (relative != null && relative.value == currentPath) {
          return i;
        }
      }
      return null;
    }
    final libraryId = _openPlaylistId;
    if (libraryId == null) {
      return null;
    }
    final playlist = _playlistById(libraryId);
    if (playlist == null) {
      return null;
    }
    final tracks = filterTracks(playlist.tracks, _playlistDetailSearch.text);
    final index = tracks.indexWhere((path) => path.value == currentPath);
    return index < 0 ? null : index;
  }

  String? _playingListSourceLabel() {
    return switch (_playingListSource) {
      _PlayingPlaylist(:final playlistId) =>
        playlistId == likedPlaylistId
            ? '我喜欢'
            : (_playlistById(playlistId)?.name ?? '歌单'),
      _PlayingLocalPlaylist(:final playlistId) =>
        _local.findPlaylist(playlistId)?.name ?? '本地歌单',
      _PlayingLikes() => '我喜欢',
      _PlayingLibraryDir(:final path) =>
        path.value.isEmpty ? '媒体库' : path.value,
      _PlayingFixedPaths() => null,
      null => null,
    };
  }

  Future<void> _playQueueIndex(int index) async {
    if (_queue.items.isEmpty) {
      return;
    }
    final before = _queue.index;
    final next = playQueueIndex(_queue, index);
    setState(() => _queue = next);
    _schedulePersistSessionPlayback();
    try {
      if (next.index != before) {
        await _engine.setQueue(next.items, next.index);
      }
      await _engine.play();
    } catch (_) {
      _snack('无法播放');
    }
    _schedulePersistSessionPlayback();
  }

  Future<void> _cycleMode() async {
    final next = reduceQueue(_queue, const CyclePlaybackMode());
    await _applyPlaybackMode(next.mode);
  }

  Future<void> _applyPlaybackMode(PlaybackMode mode) async {
    final next = reduceQueue(_queue, SetPlaybackMode(mode));
    setState(() => _queue = next);
    await _engine.setPlaybackMode(mode);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_modeKey, mode.name);
  }

  Future<void> _showVolumePopup(BuildContext buttonContext) async {
    if (!mounted) {
      return;
    }
    await showAnchoredPopupWindow(
      context: context,
      anchorContext: buttonContext,
      barrierLabel: '音量',
      builder: (_) => VolumePopoverBubble(
        volume: _playbackVolume,
        onVolumeChanged: (value) => unawaited(_setPlaybackVolume(value)),
      ),
    );
  }

  Future<void> _showPlaybackModeMenu(BuildContext buttonContext) async {
    if (!mounted) {
      return;
    }
    await showAnchoredPopupWindow(
      context: context,
      anchorContext: buttonContext,
      barrierLabel: '播放模式',
      builder: (dialogContext) => PlaybackModePopover(
        current: _queue.mode,
        onSelected: (mode) {
          Navigator.pop(dialogContext);
          if (mode != _queue.mode) {
            unawaited(_applyPlaybackMode(mode));
          }
        },
      ),
    );
  }

  void _openSettings() {
    setState(() {
      _section = AppSection.settings;
      _openPlaylistId = null;
      _viewingQueue = false;
    });
  }

  Future<void> _setCloseToTray(bool value) async {
    DesktopTray.setCloseToTray(value);
    try {
      await ref.read(appSettingsProvider.notifier).setCloseToTray(value);
    } catch (_) {
      if (mounted) _snack('设置保存失败，重启后可能恢复原值');
    }
  }

  Future<void> _setPlaybackVolume(double value) async {
    if (!value.isFinite) return;
    final next = value.clamp(0.0, 100.0);
    try {
      // Update state synchronously; persistence must not delay the audio change.
      final persist = ref.read(appSettingsProvider.notifier).setVolume(next);
      await Future.wait<void>([persist, _engine.setVolume(next)]);
    } catch (_) {
      if (mounted) _snack('音量设置或保存失败');
    }
  }

  void _armSleep(int minutes) {
    final next = reduceSleep(_sleep, ArmSleep(minutes, DateTime.now()));
    if (identical(next, _sleep)) {
      return;
    }
    setState(() => _sleep = next);
    _startSleepTick();
  }

  void _cancelSleep() {
    _sleepTick?.cancel();
    _sleepTick = null;
    setState(() => _sleep = SleepTimerState.off);
  }

  void _startSleepTick() {
    _sleepTick?.cancel();
    _sleepTick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        return;
      }
      final next = reduceSleep(_sleep, TickSleep(DateTime.now()));
      if (next.fired) {
        _sleepTick?.cancel();
        _sleepTick = null;
        setState(() => _sleep = SleepTimerState.off);
        unawaited(_pauseForSleep());
        return;
      }
      setState(() => _sleep = next);
    });
  }

  Future<void> _pauseForSleep() async {
    try {
      await _pause();
    } catch (_) {
      _snack('无法暂停');
      return;
    }
    _snack('已定时关闭');
  }

  Future<void> _promptCustomSleep() async {
    final current = _sleep.minutes;
    final initial = current != null && !sleepPresetMinutes.contains(current)
        ? current
        : null;
    final minutes = await showDialog<int>(
      context: context,
      builder: (context) => _CustomSleepDialog(initialMinutes: initial),
    );
    if (!mounted || minutes == null) {
      return;
    }
    _armSleep(minutes);
  }

  Future<void> _resume() async {
    if (_queue.current == null) {
      return;
    }
    if (_queue.phase == PlaybackPhase.playing ||
        _queue.phase == PlaybackPhase.loading) {
      return;
    }
    _playbackState.dispatch(const Play());
    DesktopTray.syncPlayback();
    await _engine.play();
  }

  Future<void> _pause() async {
    if (_queue.current == null) {
      return;
    }
    if (_queue.phase != PlaybackPhase.playing &&
        _queue.phase != PlaybackPhase.loading) {
      return;
    }
    _playbackState.dispatch(const Pause());
    DesktopTray.syncPlayback();
    await _engine.pause();
  }

  Future<void> _toggle() async {
    if (_queue.phase == PlaybackPhase.playing ||
        _queue.phase == PlaybackPhase.loading) {
      await _pause();
      return;
    }
    await _resume();
  }

  Future<void> _batchDownload(List<String> ids) async {
    var completed = 0;
    var skipped = 0;
    var failed = 0;
    for (final id in ids) {
      if (!mounted) return;
      final path = LibraryPath.tryParse(id);
      if (path == null ||
          !isLibraryTrack(path) ||
          _hasUserDownload(id) ||
          _downloads[id] is DownloadDone ||
          _downloads[id] is DownloadRunning) {
        skipped++;
        continue;
      }
      // Reuse the downloader's pause/resume, persistence and failure handling.
      // Process sequentially rather than opening an unbounded number of jobs.
      await _runDownload(path, name: path.segments.last);
      if (!mounted) return;
      if (_downloads[id] is DownloadDone) {
        completed++;
      } else {
        failed++;
      }
    }
    if (mounted) {
      _snack(
        '下载完成 $completed 首，跳过 $skipped 首'
        '${failed > 0 ? '，未完成 $failed 首，可在下载页重试' : ''}',
      );
    }
  }

  Future<void> _download(LibraryEntry entry) async {
    final status = _downloads[entry.path.value];
    if (status is DownloadPaused) {
      unawaited(_resumeDownload(entry.path));
      return;
    }
    if (status is DownloadRunning) {
      return;
    }
    await _runDownload(entry.path, name: entry.name);
  }

  Future<void> _runDownload(LibraryPath path, {required String name}) =>
      _downloadService.start(path, name: name);

  void _pauseDownload(String key) => _downloadService.pause(key);

  Future<void> _onDownloadReady(String key, String localPath) async {
    if (!mounted || _reconnecting || _localFiles[key] == localPath) return;
    final path = LibraryPath.tryParse(key);
    if (path == null) return;
    final queue = reduceQueue(_queue, Retarget(path, LocalSource(localPath)));
    final inQueue = queue.items.any((track) => track.relativePath.value == key);
    final resume =
        queue.phase == PlaybackPhase.playing ||
        queue.phase == PlaybackPhase.loading;
    setState(() {
      _localFiles[key] = localPath;
      _queue = queue;
    });
    _maybeRefreshPlayingListAfterDataChange();
    if (inQueue) {
      try {
        await _engine.setQueue(queue.items, queue.index);
        if (mounted && !_reconnecting && resume) await _engine.play();
      } catch (_) {
        _snack('下载已完成，无法切换播放源');
      }
    }
  }

  Future<void> _resumeDownload(LibraryPath path) async {
    final status = _downloads[path.value];
    if (status is! DownloadPaused) {
      return;
    }
    final name = _downloadTitles[path.value] ?? path.segments.last;
    await _runDownload(path, name: name);
  }

  Future<void> _removeDownload(String key, {bool confirm = true}) async {
    if (!_downloads.containsKey(key)) return;
    final title = _downloadTitles[key] ?? key.split('/').last;
    final confirmed =
        !confirm ||
        await confirmAction(
          context,
          title: '删除下载',
          message: '确定删除「$title」的下载吗？已下载的文件或进度将被删除，服务器上的歌曲不受影响。',
          confirmLabel: '删除',
        );
    if (!mounted || !confirmed || !_downloads.containsKey(key)) return;
    final base = _base;
    try {
      await _downloadService.remove(key);
    } catch (_) {
      if (!confirm) rethrow;
      _snack('无法删除下载');
      return;
    }
    if (!mounted) {
      return;
    }
    var queue = _queue;
    if (base != null) {
      final path = LibraryPath.tryParse(key);
      if (path != null && _localFiles.containsKey(key)) {
        queue = reduceQueue(
          queue,
          Retarget(
            path,
            RemoteSource(
              audioUri(
                base,
                path,
                quality: ref.read(appSettingsProvider).streamQuality,
              ),
            ),
          ),
        );
      }
    }
    final inQueue = queue.items.any((track) => track.relativePath.value == key);
    setState(() {
      _localFiles.remove(key);
      _queue = queue;
    });
    if (inQueue) {
      await _engine.setQueue(queue.items, queue.index);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(playbackStateProvider.select((state) => state.queue));
    ref.watch(downloadProvider);
    ref.listen(downloadProvider, (previous, next) {
      for (final entry in next.files.entries) {
        if (previous?.files[entry.key] != entry.value) {
          unawaited(_onDownloadReady(entry.key, entry.value));
        }
      }
    });
    ref.watch(appSettingsProvider.select((state) => state.volume));
    ref.watch(
      accountCatalogProvider.select(
        (state) => (state.likes, state.playlists, state.local),
      ),
    );
    final playing =
        _queue.phase == PlaybackPhase.playing ||
        _queue.phase == PlaybackPhase.loading;
    final current = _queue.current;
    _syncPlaylistReveal();
    return Stack(
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth < 600) return _mobileLayout();
            return _desktopLayout(playing, current);
          },
        ),
        if (_reconnecting) ...[
          const ModalBarrier(dismissible: false, color: Colors.black54),
          const Center(
            child: Card(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 16),
                    Text('正在重新连接服务器…'),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _desktopLayout(bool playing, Track? current) {
    const sections = [
      AppSection.playlists,
      AppSection.library,
      AppSection.downloads,
      AppSection.settings,
    ];
    final selectedIndex = sections.indexOf(_section);
    return Scaffold(
      body: Row(
        children: [
          Column(
            children: [
              Expanded(
                child: NavigationRail(
                  selectedIndex: _viewingQueue || selectedIndex < 0
                      ? null
                      : selectedIndex,
                  onDestinationSelected: (index) {
                    setState(() {
                      _section = sections[index];
                      _openPlaylistId = null;
                      _openLocalId = null;
                      _viewingQueue = false;
                    });
                  },
                  labelType: NavigationRailLabelType.all,
                  destinations: const [
                    NavigationRailDestination(
                      icon: Icon(Icons.queue_music),
                      label: Text('歌单'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.library_music),
                      label: Text('媒体库'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.download_outlined),
                      label: Text('下载'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.settings_outlined),
                      label: Text('设置'),
                    ),
                  ],
                ),
              ),
              _railAccountFooter(),
            ],
          ),
          const VerticalDivider(width: 1, thickness: 1),
          Expanded(
            child: Column(
              children: [
                Expanded(child: _sectionBody()),
                PlaybackProgressRegion(
                  builder: (context, position, duration) => PlaybackControlBar(
                    mode: _queue.mode,
                    playing: playing,
                    hasTrack: current != null,
                    trackTitle: current?.name,
                    position: position,
                    duration: duration,
                    volume: _playbackVolume,
                    liked:
                        current != null &&
                        _likes.contains(current.relativePath),
                    likeVisible:
                        current != null && isLibraryTrack(current.relativePath),
                    onToggleLike: current == null
                        ? null
                        : () => unawaited(_toggleLike(current.relativePath)),
                    onModeTap: (btnContext) =>
                        unawaited(_showPlaybackModeMenu(btnContext)),
                    onPrevious: current == null
                        ? null
                        : () => unawaited(_engine.skipBy(-1)),
                    onPlayPause: current == null
                        ? null
                        : () => unawaited(_toggle()),
                    onNext: current == null
                        ? null
                        : () => unawaited(_engine.skipBy(1)),
                    onVolumeTap: (btnContext) =>
                        unawaited(_showVolumePopup(btnContext)),
                    onSeek: (target) => unawaited(_engine.seek(target)),
                    onQueueTap: _queue.items.isEmpty ? null : _toggleQueueView,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  MobilePlaybackData _mobilePlayback(
    Duration position,
    Duration? duration,
  ) => MobilePlaybackData(
    title: _queue.current?.name,
    playing:
        _queue.phase == PlaybackPhase.playing ||
        _queue.phase == PlaybackPhase.loading,
    position: position,
    duration: duration,
    mode: _queue.mode,
    liked:
        _queue.current != null && _likes.contains(_queue.current!.relativePath),
    canLike:
        _queue.current != null && isLibraryTrack(_queue.current!.relativePath),
  );

  bool get _mobileHasBack =>
      _mobileQueueOpen ||
      _mobilePlayerOpen ||
      _section == AppSection.settings ||
      _section == AppSection.downloads ||
      (_section == AppSection.playlists &&
          (_openPlaylistId != null || _openLocalId != null)) ||
      (_section == AppSection.library &&
          (_path.parent != null || _librarySearch.text.trim().isNotEmpty));

  void _mobileBack() {
    if (_mobileQueueOpen) {
      setState(() => _mobileQueueOpen = false);
    } else if (_mobilePlayerOpen) {
      setState(() => _mobilePlayerOpen = false);
    } else if (_section == AppSection.settings ||
        _section == AppSection.downloads) {
      setState(() => _section = AppSection.mine);
    } else if (_section == AppSection.playlists) {
      setState(() {
        _openPlaylistId = null;
        _openLocalId = null;
      });
    } else if (_section == AppSection.library) {
      if (_librarySearch.text.isNotEmpty) {
        _librarySearch.clear();
        _onLibrarySearchChanged('');
      } else {
        unawaited(_up());
      }
    }
  }

  void _selectMobileSection(int index) {
    const sections = [
      AppSection.playlists,
      AppSection.library,
      AppSection.mine,
    ];
    setState(() {
      _section = sections[index];
      _viewingQueue = false;
      _openPlaylistId = null;
      _openLocalId = null;
    });
  }

  Future<void> _openMobileQueue() async {
    setState(() {
      _viewingQueue = false;
      _mobileQueueOpen = true;
      _prepareQueueReveal();
    });
    _scheduleRevealQueue();
    await _refreshPlayingList();
    if (mounted && _mobileQueueOpen) _scheduleRevealQueue();
  }

  Future<void> _mobileModeSheet() async {
    final mode = await showModalBottomSheet<PlaybackMode>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final mode in PlaybackMode.values)
              ListTile(
                title: Text(playbackModeLabel(mode)),
                trailing: mode == _queue.mode ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(context, mode),
              ),
          ],
        ),
      ),
    );
    if (mounted && mode != null) await _applyPlaybackMode(mode);
  }

  Future<void> _mobileSleepSheet() async {
    final custom = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            child: SleepTimerControls(
              sleep: _sleep,
              onCancel: () {
                _cancelSleep();
                setSheetState(() {});
              },
              onArm: (minutes) {
                _armSleep(minutes);
                setSheetState(() {});
              },
              onCustom: () => Navigator.pop(context, true),
            ),
          ),
        ),
      ),
    );
    if (mounted && custom == true) await _promptCustomSleep();
  }

  Widget _mobileLayout() => Consumer(
    builder: (context, ref, _) {
      ref.watch(libraryBrowserProvider.select((state) => state.error));
      ref.watch(accountCatalogProvider.select((state) => state.error));
      if (_section == AppSection.library) {
        ref.watch(
          libraryBrowserProvider.select((state) => state.path.parent != null),
        );
        ref.watch(
          librarySearchProvider.select((state) => state.query.isNotEmpty),
        );
      }
      return _mobileLayoutContent();
    },
  );

  Widget _mobileLayoutContent() {
    final localPlaylist =
        _section == AppSection.playlists && _openLocalId != null
        ? _local.findPlaylist(_openLocalId!)
        : null;
    final playlist =
        _section == AppSection.playlists &&
            localPlaylist == null &&
            _openPlaylistId != null
        ? _playlistById(_openPlaylistId!)
        : null;
    final index = switch (_section) {
      AppSection.playlists => 0,
      AppSection.library => 1,
      _ => 2,
    };
    final title = switch (_section) {
      AppSection.playlists => localPlaylist?.name ?? playlist?.name ?? '歌单',
      AppSection.library => '媒体库',
      AppSection.mine => '我的',
      AppSection.downloads => '下载',
      AppSection.settings => '设置',
    };
    final queueAction = _queue.items.isEmpty
        ? null
        : () => unawaited(_openMobileQueue());
    return PopScope(
      canPop: !_mobileHasBack,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _mobileBack();
      },
      child: Stack(
        children: [
          Scaffold(
            appBar: AppBar(
              title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              actions: localPlaylist != null
                  ? _localPlaylistActions(
                      localPlaylist,
                      _playlistDetailSearch.text,
                    )
                  : playlist != null
                  ? _playlistActions(playlist, _playlistDetailSearch.text)
                  : null,
              leading: _mobileHasBack && !_mobilePlayerOpen && !_mobileQueueOpen
                  ? IconButton(
                      tooltip: '返回',
                      onPressed: _mobileBack,
                      icon: const Icon(Icons.arrow_back),
                    )
                  : null,
            ),
            body: SafeArea(
              top: false,
              bottom: false,
              child: _sectionBody(includeQueue: false, mobile: true),
            ),
            bottomNavigationBar: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _mobileServerStatus(),
                PlaybackProgressRegion(
                  builder: (context, position, duration) => MobileMiniPlayer(
                    data: _mobilePlayback(position, duration),
                    onOpen: () => setState(() => _mobilePlayerOpen = true),
                    onPlayPause: () => unawaited(_toggle()),
                    onQueue: queueAction,
                  ),
                ),
                NavigationBar(
                  selectedIndex: index,
                  onDestinationSelected: _selectMobileSection,
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.queue_music),
                      label: '歌单',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.library_music),
                      label: '媒体库',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.person_outline),
                      label: '我的',
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_mobilePlayerOpen)
            PlaybackProgressRegion(
              builder: (context, position, duration) => MobileNowPlaying(
                data: _mobilePlayback(position, duration),
                onClose: () => setState(() => _mobilePlayerOpen = false),
                onPlayPause: () => unawaited(_toggle()),
                onPrevious: () => unawaited(_engine.skipBy(-1)),
                onNext: () => unawaited(_engine.skipBy(1)),
                onQueue: queueAction,
                onMode: () => unawaited(_mobileModeSheet()),
                onLike: () {
                  final track = _queue.current;
                  if (track != null) unawaited(_toggleLike(track.relativePath));
                },
                onSeek: (target) => unawaited(_engine.seek(target)),
                onSleep: () => unawaited(_mobileSleepSheet()),
              ),
            ),
          if (_mobileQueueOpen) ...[
            ModalBarrier(
              dismissible: true,
              onDismiss: () => setState(() => _mobileQueueOpen = false),
              color: Colors.black54,
              semanticsLabel: '关闭播放队列',
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: FractionallySizedBox(
                heightFactor: .75,
                widthFactor: 1,
                child: BottomSheet(
                  showDragHandle: true,
                  onClosing: () => setState(() => _mobileQueueOpen = false),
                  builder: (_) => SafeArea(
                    top: false,
                    child: _queueBody(
                      onClose: () => setState(() => _mobileQueueOpen = false),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _mobileServerStatus() {
    final error =
        ref.read(libraryBrowserProvider).error ??
        ref.read(accountCatalogProvider).error;
    if (error == null) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer,
      child: SafeArea(
        top: false,
        bottom: false, // NavigationBar below owns the bottom system inset.
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(
            children: [
              Icon(Icons.cloud_off_outlined, color: colors.onErrorContainer),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  error,
                  style: TextStyle(color: colors.onErrorContainer),
                ),
              ),
              const SizedBox(width: 8),
              if (_refreshingPage)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              TextButton(
                onPressed: _refreshingPage || _reconnecting || _switching
                    ? null
                    : () => unawaited(_refreshPage()),
                child: Text(_refreshingPage ? '正在重试…' : '重试'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _mobileRefresh(Widget child) => RefreshIndicator(
    onRefresh: _refreshPage,
    child: ScrollConfiguration(
      behavior: const _RefreshScrollBehavior(),
      child: child,
    ),
  );

  Widget _refreshEmpty(String text) => CustomScrollView(
    physics: const AlwaysScrollableScrollPhysics(),
    slivers: [
      SliverFillRemaining(hasScrollBody: false, child: Center(child: Text(text))),
    ],
  );

  Widget _sectionBody({bool includeQueue = true, bool mobile = false}) {
    if (includeQueue && _viewingQueue) {
      return _queueBody();
    }
    switch (_section) {
      case AppSection.playlists:
        final body = _playlistsBody(mobile: mobile);
        return mobile ? _mobileRefresh(body) : body;
      case AppSection.library:
        return _libraryBody();
      case AppSection.mine:
        final body = _mineBody();
        return mobile ? _mobileRefresh(body) : body;
      case AppSection.downloads:
        return _downloadsBody();
      case AppSection.settings:
        return _settingsBody();
    }
  }

  Future<void> _exportPlaybackDiagnostics() async {
    final diagnostics = _diagnostics;
    if (diagnostics == null) {
      _snack('诊断记录尚未准备好');
      return;
    }
    try {
      final text = await diagnostics.export();
      if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
        final location = await getSaveLocation(
          suggestedName: 'playback-diagnostics.json',
        );
        if (location == null) return;
        await XFile.fromData(
          utf8.encode(text),
          mimeType: 'application/json',
        ).saveTo(location.path);
        if (mounted) _snack('已导出播放诊断');
      } else {
        // Native mobile save dialogs are not implemented by every target.
        await Clipboard.setData(ClipboardData(text: text));
        if (mounted) _snack('播放诊断已复制到剪贴板');
      }
    } catch (_) {
      if (mounted) _snack('无法导出播放诊断');
    }
  }

  Widget _settingsBody() => SettingsPage(
    serverAddress: _savedServer?.toString(),
    onConfigureServer: () => unawaited(_configureServer()),
    onExportDiagnostics: () => unawaited(_exportPlaybackDiagnostics()),
    sleep: _sleep,
    traySupported: desktopTraySupported,
    onLogout: () => unawaited(_logout()),
    onCloseToTrayChanged: (value) => unawaited(_setCloseToTray(value)),
    onCancelSleep: _cancelSleep,
    onArmSleep: _armSleep,
    onCustomSleep: () => unawaited(_promptCustomSleep()),
  );

  Widget _searchField(
    TextEditingController controller,
    ValueChanged<String> onChanged, {
    String hintText = '搜索',
  }) {
    return TextField(
      key: ValueKey(controller),
      controller: controller,
      decoration: InputDecoration(
        hintText: hintText,
        isDense: true,
        prefixIcon: const Icon(Icons.search),
        border: const OutlineInputBorder(),
        suffixIcon: controller.text.trim().isEmpty
            ? null
            : IconButton(
                tooltip: '清除',
                onPressed: () {
                  controller.clear();
                  onChanged('');
                },
                icon: const Icon(Icons.close),
              ),
      ),
      onChanged: onChanged,
    );
  }

  void _onLibrarySearchChanged(String raw) {
    ref.read(librarySearchProvider.notifier).search(raw, base: _base);
  }

  Future<void> _openSearchedDir(LibraryPath path) async {
    ref.read(librarySearchProvider.notifier).clear();
    _librarySearch.clear();
    await _load(path: path);
  }

  Widget _libraryBody() => LibraryPageView(
    searchController: _librarySearch,
    onSearchChanged: _onLibrarySearchChanged,
    onOpenDirectory: (entry) => unawaited(_open(entry)),
    onOpenSearchDirectory: (path) => unawaited(_openSearchedDir(path)),
    onUp: () => unawaited(_up()),
    trackRowBuilder: _libraryTrackRow,
    onBatchDownload: _batchDownload,
    onBatchAddToPlaylist: _batchAddToPlaylist,
  );

  Widget _libraryTrackRow(
    BuildContext context,
    LibraryEntry entry,
    List<LibraryPath>? searchFiles,
  ) {
    final path = entry.path;
    return _trackRow(
      name: entry.name,
      path: path,
      subtitle: _trackRowSubtitle(
        path,
        extra: searchFiles != null
            ? path.parent?.value
            : entry.sizeBytes == null
            ? null
            : formatSize(entry.sizeBytes!),
      ),
      highlighted: _isQueueCurrentTrack(path),
      highlightColor: Theme.of(context).colorScheme.primaryContainer,
      leading: _nowPlayingLeading(path),
      onPlay: () {
        if (searchFiles == null) {
          unawaited(_play(entry));
        } else {
          final index = searchFiles.indexWhere(
            (item) => item.value == path.value,
          );
          unawaited(_playPaths(searchFiles, index < 0 ? 0 : index));
        }
      },
      onDownload: () => unawaited(_download(entry)),
      downloadStatus: _downloads[path.value],
    );
  }

  Widget _queueBody({VoidCallback? onClose}) {
    final items = _queue.items;
    final scheme = Theme.of(context).colorScheme;
    final sourceLabel = _playingListSourceLabel();
    return BatchTrackSelection(
      key: const ValueKey('queue-selection'),
      onDownload: _batchDownload,
      onAddToPlaylist: _batchAddToPlaylist,
      trackIds: [for (final track in items) track.relativePath.value],
      trackNames: {
        for (final track in items) track.relativePath.value: track.name,
      },
      header: Padding(
        padding: EdgeInsets.zero,
        child: Row(
          children: [
            _actionButton(
              tooltip: '返回',
              icon: Icons.arrow_back,
              onPressed: onClose ?? _toggleQueueView,
            ),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (sourceLabel != null)
                    Text(
                      sourceLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  Text(
                    items.isEmpty ? '正在播放' : '正在播放 · ${items.length} 首',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: sourceLabel != null
                        ? Theme.of(context).textTheme.bodySmall
                        : null,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 1),
          Expanded(
            child: items.isEmpty
                ? const Center(child: Text('未在播放'))
                : Opacity(
                    opacity: _queueRevealReady ? 1 : 0,
                    child: ListView.separated(
                      controller: _queueScroll,
                      padding: EdgeInsets.zero,
                      itemCount: items.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final track = items[index];
                        final current = index == _queue.index;
                        final imported = importedTrackId(track.relativePath);
                        final parent = track.relativePath.parent?.value;
                        final place = imported != null
                            ? '本地'
                            : ((parent == null || parent.isEmpty)
                                  ? null
                                  : parent);
                        final row = _trackRow(
                          scope: TrackListScope.queue,
                          name: track.name,
                          path: track.relativePath,
                          subtitle: place,
                          highlighted: current,
                          highlightColor: scheme.primaryContainer,
                          leading: _queueTrackLeading(index, current, scheme),
                          onPlay: () => unawaited(_playQueueIndex(index)),
                          onAdd: imported == null
                              ? null
                              : () => unawaited(_promptAddLocal(imported)),
                        );
                        if (index != 0) {
                          return row;
                        }
                        return KeyedSubtree(
                          key: _queueRowMeasureKey,
                          child: row,
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _queueTrackLeading(int index, bool current, ColorScheme scheme) {
    return current
        ? PlaybackModeIcon(
            mode: PlaybackMode.sequence,
            size: 18,
            color: scheme.primary,
          )
        : Text(
            '${index + 1}',
            textAlign: TextAlign.end,
            style: Theme.of(context).textTheme.bodySmall,
          );
  }

  Widget _playlistsBody({bool mobile = false}) {
    final localOpen = _openLocalId == null
        ? null
        : _local.findPlaylist(_openLocalId!);
    final open = localOpen == null && _openPlaylistId != null
        ? _playlistById(_openPlaylistId!)
        : null;
    final inDetail = localOpen != null || open != null;
    final controller = inDetail ? _playlistDetailSearch : _playlistSearch;
    final query = controller.text;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: _searchField(
            controller,
            (_) => setState(() {}),
            hintText: inDetail ? '搜索当前歌单' : '搜索歌单或歌单内歌曲',
          ),
        ),
        if (localOpen != null)
          Expanded(
            child: _localPlaylistDetail(localOpen, query, mobile: mobile),
          )
        else if (open != null)
          Expanded(child: _playlistDetail(open, query, mobile: mobile))
        else
          Expanded(child: _playlistList(query)),
      ],
    );
  }

  Widget _playlistList(String query) {
    if (foldQuery(query).isNotEmpty) return _playlistSearchResults(query);
    final children = <Widget>[
      _playlistSectionHeader(
        title: '歌单',
        actions: [
          _actionButton(
            tooltip: '新建歌单',
            icon: Icons.add,
            onPressed: () => unawaited(_promptCreate()),
          ),
        ],
      ),
      if (_shownPlaylists.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Text(
            _access == null
                ? '正在读取歌单…'
                : ref.read(accountCatalogProvider).error != null
                ? '歌单暂时无法读取，可下拉或点击下方重试'
                : '还没有歌单',
          ),
        )
      else
        for (final playlist in _shownPlaylists)
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _libraryPlaylistTile(playlist),
              const Divider(height: 1),
            ],
          ),
      _playlistSectionHeader(
        title: '本地歌单',
        actions: [
          _actionButton(
            tooltip: '导入本地歌曲',
            icon: Icons.file_upload_outlined,
            onPressed: () => unawaited(_promptImport()),
          ),
          _actionButton(
            tooltip: '新建本地歌单',
            icon: Icons.create_new_folder_outlined,
            onPressed: () => unawaited(_promptCreateLocal()),
          ),
        ],
      ),
      for (final playlist in [_downloadedPlaylist])
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [_libraryPlaylistTile(playlist), const Divider(height: 1)],
        ),
      for (final playlist in _local.playlists)
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [_localPlaylistTile(playlist), const Divider(height: 1)],
        ),
    ];
    return ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: children,
    );
  }

  Widget _playlistSearchResults(String query) {
    final results = searchPlaylistContents(
      [..._shownPlaylists, _downloadedPlaylist],
      _local,
      query,
    );
    if (results.isEmpty) {
      return _refreshEmpty('没有匹配的歌单或歌曲');
    }
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        _playlistSectionHeader(
          title:
              '歌单 · ${results.playlists.length + results.localPlaylists.length}',
          actions: const [],
        ),
        if (results.playlists.isEmpty && results.localPlaylists.isEmpty)
          const ListTile(title: Text('没有匹配的歌单')),
        for (final playlist in results.playlists)
          _libraryPlaylistTile(playlist),
        for (final playlist in results.localPlaylists)
          _localPlaylistTile(playlist),
        _playlistSectionHeader(
          title: '歌曲 · ${results.songs.length}',
          actions: const [],
        ),
        if (results.songs.isEmpty) const ListTile(title: Text('没有匹配的歌曲')),
        for (final hit in results.songs) _playlistSongSearchTile(hit),
      ],
    );
  }

  Widget _playlistSongSearchTile(PlaylistSongHit hit) {
    final LibraryPath path;
    final VoidCallback onPlay;
    final VoidCallback onOpen;
    final String source;
    switch (hit) {
      case LibraryPlaylistSongHit(
        :final playlist,
        :final index,
        path: final trackPath,
      ):
        path = trackPath;
        source = playlist.id == _downloadedPlaylistId ? '本地歌单' : '歌单';
        onPlay = () => unawaited(
          _playPaths(
            playlist.tracks,
            index,
            listSource: _PlayingPlaylist(playlist.id),
          ),
        );
        onOpen = () => setState(() {
          _openPlaylistId = playlist.id;
          _openLocalId = null;
        });
      case LocalPlaylistSongHit(:final playlist, :final track):
        final relative = importedTrackPath(track.id);
        if (relative == null) return const SizedBox.shrink();
        path = relative;
        source = '本地歌单';
        onPlay = () => unawaited(_playImported(playlist.id, track.id));
        onOpen = () => setState(() {
          _openLocalId = playlist.id;
          _openPlaylistId = null;
        });
    }
    return ListTile(
      selected: _isQueueCurrentTrack(path),
      selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
      leading: _nowPlayingLeading(path),
      title: Text(hit.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '$source · ${hit.playlistName}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: onPlay,
      trailing: IconButton(
        tooltip: '打开所属歌单',
        icon: const Icon(Icons.chevron_right),
        onPressed: () {
          onOpen();
          _schedulePersistSessionPlayback();
        },
      ),
    );
  }

  Widget _playlistSectionHeader({
    required String title,
    required List<Widget> actions,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(title, style: Theme.of(context).textTheme.titleSmall),
          ),
          ...actions,
        ],
      ),
    );
  }

  Widget _libraryPlaylistTile(Playlist playlist) {
    final liked = playlist.id == likedPlaylistId;
    final downloaded = playlist.id == _downloadedPlaylistId;
    final scheme = Theme.of(context).colorScheme;
    final active = _isActiveLibraryPlaylist(playlist.id);
    final play = _listSourcePlayAction(
      ownsPlayback: _ownsPlaybackFromPlaylist(playlist.id),
      canPlay: playlist.tracks.isNotEmpty,
      onStart: () => unawaited(
        _playPaths(
          playlist.tracks,
          0,
          listSource: _PlayingPlaylist(playlist.id),
        ),
      ),
    );
    return ListTile(
      selected: active,
      selectedTileColor: scheme.primaryContainer,
      leading: Icon(
        downloaded
            ? Icons.download_done
            : liked
            ? Icons.favorite
            : Icons.queue_music,
      ),
      title: Text(
        playlist.name,
        style: active
            ? TextStyle(color: scheme.primary, fontWeight: FontWeight.w600)
            : null,
      ),
      subtitle: Text(
        active
            ? '正在播放 · ${playlist.tracks.length} 首'
            : '${playlist.tracks.length} 首',
      ),
      trailing: _actionButton(
        tooltip: play.tooltip,
        icon: play.icon,
        onPressed: play.onPressed,
      ),
      onTap: () {
        setState(() {
          _openPlaylistId = playlist.id;
          _openLocalId = null;
        });
        _schedulePersistSessionPlayback();
      },
    );
  }

  Widget _localPlaylistTile(LocalPlaylist playlist) {
    final ids = playlist.trackIds;
    final scheme = Theme.of(context).colorScheme;
    final active = _isActiveLocalPlaylist(playlist.id);
    final play = _listSourcePlayAction(
      ownsPlayback: _ownsPlaybackFromLocalPlaylist(playlist.id),
      canPlay: ids.isNotEmpty,
      onStart: () => unawaited(_playImported(playlist.id, ids.first)),
    );
    return ListTile(
      selected: active,
      selectedTileColor: scheme.primaryContainer,
      leading: const Icon(Icons.folder_special_outlined),
      title: Text(
        playlist.name,
        style: active
            ? TextStyle(color: scheme.primary, fontWeight: FontWeight.w600)
            : null,
      ),
      subtitle: Text(
        active ? '正在播放 · 本地歌单 · ${ids.length} 首' : '本地歌单 · ${ids.length} 首',
      ),
      trailing: _actionButton(
        tooltip: play.tooltip,
        icon: play.icon,
        onPressed: play.onPressed,
      ),
      onTap: () {
        setState(() {
          _openLocalId = playlist.id;
          _openPlaylistId = null;
        });
        _schedulePersistSessionPlayback();
      },
    );
  }

  List<Widget> _playlistActions(Playlist playlist, String query) {
    final tracks = filterTracks(playlist.tracks, query);
    final play = _listSourcePlayAction(
      ownsPlayback: _ownsPlaybackFromPlaylist(playlist.id),
      canPlay: tracks.isNotEmpty,
      onStart: () => unawaited(
        _playPaths(
          playlist.tracks,
          _trackIndex(playlist.tracks, tracks.first),
          listSource: _PlayingPlaylist(playlist.id),
        ),
      ),
    );
    return [
      _actionButton(
        tooltip: play.tooltip,
        icon: play.icon,
        onPressed: play.onPressed,
      ),
      if (playlist.id != likedPlaylistId &&
          playlist.id != _downloadedPlaylistId)
        _actionButton(
          tooltip: '删除歌单',
          icon: Icons.delete_outline,
          onPressed: () => unawaited(_deletePlaylist(playlist)),
        ),
    ];
  }

  Widget _playlistDetail(
    Playlist playlist,
    String query, {
    bool mobile = false,
  }) {
    final tracks = filterTracks(playlist.tracks, query);
    final liked = playlist.id == likedPlaylistId;
    final scheme = Theme.of(context).colorScheme;
    return BatchTrackSelection(
      key: ValueKey('playlist-${playlist.id}-$query'),
      onDelete: (ids) => playlist.id == _downloadedPlaylistId
          ? _batchRemoveDownloads(ids)
          : _batchRemovePlaylist(playlist.id, ids),
      deleteLabel: playlist.id == _downloadedPlaylistId
          ? '删除下载'
          : liked
          ? '取消喜欢'
          : '从歌单移除',
      onDownload: _batchDownload,
      onAddToPlaylist: _batchAddToPlaylist,
      trackIds: [for (final path in tracks) path.value],
      header: mobile
          ? Text('歌曲 · ${tracks.length} 首')
          : Padding(
              padding: EdgeInsets.zero,
              child: Row(
                children: [
                  _actionButton(
                    tooltip: '返回',
                    icon: Icons.arrow_back,
                    onPressed: () => setState(() => _openPlaylistId = null),
                  ),
                  Expanded(
                    child: Text(
                      playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
      actions: mobile ? const [] : _playlistActions(playlist, query),
      child: Column(
        children: [
          Expanded(
            child: tracks.isEmpty
                ? _refreshEmpty(
                    foldQuery(query).isEmpty ? '这个歌单是空的' : '没有匹配的曲子',
                  )
                : ListView.separated(
                    controller: _playlistDetailScroll,
                    itemCount: tracks.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final path = tracks[index];
                      final current = _isQueueCurrentTrack(path);
                      final removable =
                          !liked && playlist.id != _downloadedPlaylistId;
                      final row = _trackRow(
                        scope: TrackListScope.libraryPlaylist,
                        name: path.segments.last,
                        path: path,
                        subtitle: _trackRowSubtitle(path),
                        highlighted: current,
                        highlightColor: scheme.primaryContainer,
                        leading: _nowPlayingLeading(path),
                        onPlay: () => unawaited(
                          _playPaths(
                            playlist.tracks,
                            _trackIndex(playlist.tracks, path),
                            listSource: _PlayingPlaylist(playlist.id),
                          ),
                        ),
                        onRemove: removable
                            ? () => unawaited(_removeTrack(playlist.id, path))
                            : null,
                      );
                      if (index != 0) {
                        return row;
                      }
                      return KeyedSubtree(
                        key: _playlistRowMeasureKey,
                        child: row,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  List<Widget> _localPlaylistActions(LocalPlaylist playlist, String query) {
    final folded = query.trim().toLowerCase();
    final ids = playlist.trackIds
        .where(
          (id) =>
              folded.isEmpty ||
              (_local.track(id)?.name.toLowerCase().contains(folded) ?? false),
        )
        .toList();
    final play = _listSourcePlayAction(
      ownsPlayback: _ownsPlaybackFromLocalPlaylist(playlist.id),
      canPlay: ids.isNotEmpty,
      onStart: () => unawaited(_playImported(playlist.id, ids.first)),
    );
    return [
      _actionButton(
        tooltip: '导入本地歌曲',
        icon: Icons.file_upload_outlined,
        onPressed: () => unawaited(_promptImport(playlistId: playlist.id)),
      ),
      _actionButton(
        tooltip: play.tooltip,
        icon: play.icon,
        onPressed: play.onPressed,
      ),
      _actionButton(
        tooltip: '删除歌单',
        icon: Icons.delete_outline,
        onPressed: () => unawaited(_deleteLocalPlaylist(playlist)),
      ),
    ];
  }

  Widget _localPlaylistDetail(
    LocalPlaylist playlist,
    String query, {
    bool mobile = false,
  }) {
    final folded = query.trim().toLowerCase();
    final ids = [
      for (final id in playlist.trackIds)
        if (folded.isEmpty ||
            (_local.track(id)?.name.toLowerCase().contains(folded) ?? false))
          id,
    ];
    final scheme = Theme.of(context).colorScheme;
    return BatchTrackSelection(
      key: ValueKey('local-${playlist.id}-$query'),
      onDelete: (ids) => _batchRemoveLocal(playlist.id, ids),
      deleteLabel: '移除',
      onAddToPlaylist: _batchAddToPlaylist,
      trackIds: [
        for (final id in ids)
          if (_local.track(id) != null && importedTrackPath(id) != null)
            importedTrackPath(id)!.value,
      ],
      trackNames: {
        for (final id in ids)
          if (_local.track(id) != null && importedTrackPath(id) != null)
            importedTrackPath(id)!.value: _local.track(id)!.name,
      },
      header: mobile
          ? Text('歌曲 · ${ids.length} 首')
          : Padding(
              padding: EdgeInsets.zero,
              child: Row(
                children: [
                  _actionButton(
                    tooltip: '返回',
                    icon: Icons.arrow_back,
                    onPressed: () => setState(() => _openLocalId = null),
                  ),
                  Expanded(
                    child: Text(
                      playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
      actions: mobile ? const [] : _localPlaylistActions(playlist, query),
      child: Column(
        children: [
          Expanded(
            child: ids.isEmpty
                ? _refreshEmpty(
                    folded.isEmpty ? '这个歌单是空的' : '没有匹配的曲子',
                  )
                : ListView.separated(
                    controller: _playlistDetailScroll,
                    itemCount: ids.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final id = ids[index];
                      final song = _local.track(id);
                      final relative = importedTrackPath(id);
                      if (song == null || relative == null) {
                        return const SizedBox.shrink();
                      }
                      final current = _isQueueCurrentTrack(relative);
                      final row = _trackRow(
                        scope: TrackListScope.localPlaylist,
                        name: song.name,
                        path: relative,
                        subtitle: _trackRowSubtitle(relative, extra: '本地'),
                        highlighted: current,
                        highlightColor: scheme.primaryContainer,
                        leading: _nowPlayingLeading(relative),
                        onPlay: () => unawaited(_playImported(playlist.id, id)),
                        onRemove: () =>
                            unawaited(_removeImported(playlist.id, id)),
                        onAdd: () => unawaited(_promptAddLocal(id)),
                      );
                      if (index != 0) {
                        return row;
                      }
                      return KeyedSubtree(
                        key: _playlistRowMeasureKey,
                        child: row,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  void _applyPlayingListSource(
    _PlayingListSource? source, {
    bool persist = true,
  }) {
    _playingListSource = source;
    switch (source) {
      case _PlayingPlaylist(:final playlistId):
        _playingLibraryPlaylistId = playlistId;
        _playingLocalPlaylistId = null;
      case _PlayingLikes():
        _playingLibraryPlaylistId = likedPlaylistId;
        _playingLocalPlaylistId = null;
      case _PlayingLocalPlaylist(:final playlistId):
        _playingLibraryPlaylistId = null;
        _playingLocalPlaylistId = playlistId;
      default:
        _playingLibraryPlaylistId = null;
        _playingLocalPlaylistId = null;
    }
    if (persist) {
      _schedulePersistSessionPlayback();
    }
  }

  _PlayingListSource? _listSourceFromStored(StoredSessionPlayback stored) {
    return switch (stored.kind) {
      'playlist' when stored.playlistId != null => _PlayingPlaylist(
        stored.playlistId!,
      ),
      'local' when stored.localPlaylistId != null => _PlayingLocalPlaylist(
        stored.localPlaylistId!,
      ),
      'likes' => const _PlayingLikes(),
      'library_dir' when stored.libraryDir != null => _PlayingLibraryDir(
        LibraryPath(stored.libraryDir!),
      ),
      _ => const _PlayingFixedPaths(),
    };
  }

  StoredSessionPlayback? _storedSessionPlaybackSnapshot() {
    final current = _queue.current;
    if (current == null || _queue.items.isEmpty) {
      return null;
    }
    final paths = [for (final item in _queue.items) item.relativePath.value];
    final position = _playbackPositionPath == current.relativePath.value
        ? _playbackPosition
        : Duration.zero;
    var phase = _queue.phase;
    if (phase == PlaybackPhase.loading) {
      phase = PlaybackPhase.playing;
    }
    return switch (_playingListSource) {
      _PlayingPlaylist(:final playlistId) => StoredSessionPlayback(
        kind: 'playlist',
        playlistId: playlistId,
        position: position,
        currentPath: current.relativePath.value,
        trackPaths: paths,
        openLibraryPlaylistId: _openPlaylistId,
        openLocalPlaylistId: _openLocalId,
        phase: phase,
      ),
      _PlayingLikes() => StoredSessionPlayback(
        kind: 'likes',
        position: position,
        currentPath: current.relativePath.value,
        trackPaths: paths,
        openLibraryPlaylistId: _openPlaylistId,
        openLocalPlaylistId: _openLocalId,
        phase: phase,
      ),
      _PlayingLocalPlaylist(:final playlistId) => StoredSessionPlayback(
        kind: 'local',
        localPlaylistId: playlistId,
        position: position,
        currentPath: current.relativePath.value,
        trackPaths: paths,
        openLibraryPlaylistId: _openPlaylistId,
        openLocalPlaylistId: _openLocalId,
        phase: phase,
      ),
      _PlayingLibraryDir(:final path) => StoredSessionPlayback(
        kind: 'library_dir',
        libraryDir: path.value,
        position: position,
        currentPath: current.relativePath.value,
        trackPaths: paths,
        openLibraryPlaylistId: _openPlaylistId,
        openLocalPlaylistId: _openLocalId,
        phase: phase,
      ),
      _ => StoredSessionPlayback(
        kind: 'fixed',
        position: position,
        currentPath: current.relativePath.value,
        trackPaths: paths,
        openLibraryPlaylistId: _openPlaylistId,
        openLocalPlaylistId: _openLocalId,
        phase: phase,
      ),
    };
  }

  void _schedulePersistSessionPlayback() {
    if (_reconnecting ||
        _restoringSessionPlayback ||
        _persistSessionPlaybackScheduled) {
      return;
    }
    _persistSessionPlaybackScheduled = true;
    scheduleMicrotask(() async {
      _persistSessionPlaybackScheduled = false;
      await _persistSessionPlayback();
    });
  }

  Future<void> _persistSessionPlayback() async {
    if (!mounted || _reconnecting || _restoringSessionPlayback) return;
    final key = _sessionPlaybackKey;
    final snapshot = _storedSessionPlaybackSnapshot();
    final prefs = await SharedPreferences.getInstance();
    if (snapshot == null) {
      await prefs.remove(key);
      return;
    }
    await prefs.setString(key, jsonEncode(snapshot.toJson()));
  }

  Future<void> _restoreSessionPlayback(SharedPreferences prefs) async {
    _restoringSessionPlayback = true;
    try {
      await _restoreSessionPlaybackInner(prefs);
    } finally {
      _restoringSessionPlayback = false;
    }
  }

  Future<void> _restoreSessionPlaybackInner(SharedPreferences prefs) async {
    final generation = _bootGen;
    final stored = StoredSessionPlayback.decode(
      prefs.getString(_sessionPlaybackKey),
    );
    if (stored == null || !mounted) {
      return;
    }
    final base = _base;
    if (base == null) {
      return;
    }
    if (stored.kind == 'library_dir' && stored.libraryDir != null) {
      _libraryBrowser.selectPath(LibraryPath(stored.libraryDir!));
    }
    _applyPlayingListSource(_listSourceFromStored(stored), persist: false);
    List<Track> tracks;
    if (stored.kind == 'fixed') {
      if (stored.trackPaths.isEmpty) {
        return;
      }
      tracks = [
        for (final raw in stored.trackPaths)
          _trackForPath(LibraryPath(raw), base),
      ];
    } else {
      final resolved = await _resolvePlayingTracks();
      if (resolved != null && resolved.isNotEmpty) {
        tracks = resolved;
      } else if (stored.trackPaths.isNotEmpty) {
        tracks = [
          for (final raw in stored.trackPaths)
            _trackForPath(LibraryPath(raw), base),
        ];
      } else {
        return;
      }
    }
    if (tracks.isEmpty || !_bootAlive(generation) || base != _base) {
      return;
    }
    var index = tracks.indexWhere(
      (track) => track.relativePath.value == stored.currentPath,
    );
    if (index < 0) {
      index = 0;
    }
    String? openLibrary = stored.openLibraryPlaylistId;
    if (openLibrary != null && _playlistById(openLibrary) == null) {
      openLibrary = null;
    }
    String? openLocal = stored.openLocalPlaylistId;
    if (openLocal != null && _local.findPlaylist(openLocal) == null) {
      openLocal = null;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _queue = QueueState(
        items: List.unmodifiable(tracks),
        index: index,
        phase: PlaybackPhase.paused,
        mode: _queue.mode,
      );
      _openPlaylistId = openLibrary;
      _openLocalId = openLocal;
      _section = AppSection.playlists;
    });
    try {
      await _engine.setQueue(tracks, index);
      if (!_bootAlive(generation) || base != _base) return;
      // Do not apply another track's position when the saved track was removed.
      if (tracks[index].relativePath.value == stored.currentPath &&
          stored.position > Duration.zero) {
        await _engine.seek(stored.position);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _queue = QueueState(
            items: _queue.items,
            index: _queue.index,
            phase: PlaybackPhase.paused,
            mode: _queue.mode,
          ),
        );
      }
    }
    if (_bootAlive(generation) && base == _base && stored.kind == 'library_dir' && stored.libraryDir != null) {
      await _load();
    }
  }

  bool _ownsPlaybackFromPlaylist(String id) {
    return _playingLibraryPlaylistId == id;
  }

  bool _ownsPlaybackFromLocalPlaylist(String id) {
    return _playingLocalPlaylistId == id;
  }

  bool _isActiveLibraryPlaylist(String id) {
    return _ownsPlaybackFromPlaylist(id) && _queue.current != null;
  }

  bool _isActiveLocalPlaylist(String id) {
    return _ownsPlaybackFromLocalPlaylist(id) && _queue.current != null;
  }

  ({String tooltip, IconData icon, VoidCallback? onPressed})
  _listSourcePlayAction({
    required bool ownsPlayback,
    required bool canPlay,
    required VoidCallback onStart,
  }) {
    if (!canPlay) {
      return (tooltip: '播放', icon: Icons.play_arrow, onPressed: null);
    }
    if (ownsPlayback && _queue.current != null) {
      final active =
          _queue.phase == PlaybackPhase.playing ||
          _queue.phase == PlaybackPhase.loading;
      return (
        tooltip: active ? '暂停' : '播放',
        icon: active ? Icons.pause : Icons.play_arrow,
        onPressed: () => unawaited(_toggle()),
      );
    }
    return (tooltip: '播放', icon: Icons.play_arrow, onPressed: onStart);
  }

  bool _isQueueCurrentTrack(LibraryPath path) {
    final items = _queue.items;
    if (items.isEmpty || _queue.index < 0 || _queue.index >= items.length) {
      return false;
    }
    return items[_queue.index].relativePath.value == path.value;
  }

  String? _trackRowSubtitle(LibraryPath path, {String? extra}) {
    final parts = [
      if (_isQueueCurrentTrack(path)) '正在播放',
      if (extra != null && extra.isNotEmpty) extra,
    ];
    if (parts.isEmpty) {
      return null;
    }
    return parts.join(' · ');
  }

  Widget? _nowPlayingLeading(LibraryPath path) {
    if (!_isQueueCurrentTrack(path)) {
      return null;
    }
    final scheme = Theme.of(context).colorScheme;
    return PlaybackModeIcon(
      mode: PlaybackMode.sequence,
      size: 18,
      color: scheme.primary,
    );
  }

  int _trackIndex(List<LibraryPath> tracks, LibraryPath path) {
    final index = tracks.indexWhere((item) => item.value == path.value);
    return index < 0 ? 0 : index;
  }

  Widget _railAccountFooter() => AccountRailFooter(
    selected: !_viewingQueue && _section == AppSection.mine,
    onOpen: () => unawaited(_openAccountFromRail()),
  );

  Future<void> _openAccountFromRail() async {
    if (_access?.account == null) {
      await _promptAccount();
      if (!mounted || _access?.account == null) return;
    }
    if (_switching) return;
    setState(() {
      _section = AppSection.mine;
      _openPlaylistId = null;
      _openLocalId = null;
      _viewingQueue = false;
    });
  }

  Widget _downloadsBody() {
    final scanWarning = _userDownloads?.scanWarning;
    if (_downloadOrder.isEmpty) {
      return Center(child: Text(scanWarning ?? '暂无下载任务'));
    }
    return BatchTrackSelection(
      key: const ValueKey('downloads-selection'),
      trackIds: List.of(_downloadOrder),
      onDelete: _batchRemoveDownloads,
      deleteLabel: '删除下载',
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('下载任务 · ${_downloadOrder.length}'),
          if (scanWarning != null) Text(scanWarning),
        ],
      ),
      child: ListView.separated(
        itemCount: _downloadOrder.length,
        separatorBuilder: (_, __) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final key = _downloadOrder[index];
          final status = _downloads[key];
          if (status == null) {
            return const SizedBox.shrink();
          }
          final title = _downloadTitles[key] ?? key.split('/').last;
          final path = LibraryPath.tryParse(key);
          final progress = downloadProgress(status);
          final label = status is DownloadFailed
              ? (_userDownloads?.downloadFailureMessage ??
                    downloadStatusLabel(status))
              : downloadStatusLabel(status);
          final location = status is DownloadDone
              ? _userDownloads?.saveLocation(key, _localFiles[key])
              : null;
          final (received, total) = switch (status) {
            DownloadRunning(:final received, :final total) => (received, total),
            DownloadPaused(:final received, :final total) => (received, total),
            DownloadDone() => (null, null),
            _ => (null, null),
          };
          final detail = received == null
              ? label
              : total == null
              ? '$label · ${formatByteCount(received)}'
              : '$label · ${formatByteCount(received)} / ${formatByteCount(total)}';
          final row = ListTile(
            title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (progress != null) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: progress),
                ],
                const SizedBox(height: 6),
                Text(detail),
                if (location != null) SelectableText('保存位置：$location'),
              ],
            ),
            isThreeLine: progress != null,
            trailing: BatchSelectableTrack.active(context)
                ? null
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (status is DownloadRunning)
                        IconButton(
                          tooltip: '暂停',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => _pauseDownload(key),
                          icon: const Icon(Icons.pause),
                        ),
                      if (status is DownloadPaused && path != null)
                        IconButton(
                          tooltip: '继续',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => unawaited(_resumeDownload(path)),
                          icon: const Icon(Icons.play_arrow),
                        ),
                      if (status is DownloadFailed && path != null)
                        IconButton(
                          tooltip: '重试',
                          visualDensity: VisualDensity.compact,
                          onPressed: () =>
                              unawaited(_runDownload(path, name: title)),
                          icon: const Icon(Icons.refresh),
                        ),
                      IconButton(
                        tooltip: '删除',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => unawaited(_removeDownload(key)),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ],
                  ),
          );
          return BatchSelectableTrack(id: key, child: row);
        },
      ),
    );
  }

  Widget _mineBody() {
    final compact = MediaQuery.sizeOf(context).width < 600;
    final scheme = Theme.of(context).colorScheme;
    final play = _listSourcePlayAction(
      ownsPlayback: _ownsPlaybackFromPlaylist(likedPlaylistId),
      canPlay: _likes.paths.isNotEmpty,
      onStart: () => unawaited(
        _playPaths(_likes.paths, 0, listSource: const _PlayingLikes()),
      ),
    );
    return BatchTrackSelection(
      key: const ValueKey('likes-selection'),
      onDelete: (ids) => _batchRemovePlaylist(likedPlaylistId, ids),
      deleteLabel: '取消喜欢',
      onDownload: _batchDownload,
      onAddToPlaylist: _batchAddToPlaylist,
      trackIds: [for (final path in _likes.paths) path.value],
      beforeHeader: compact
          ? AccountEntry(
              onLogin: () => unawaited(_promptAccount()),
              onSettings: _openSettings,
              onDownloads: () =>
                  setState(() => _section = AppSection.downloads),
            )
          : null,
      header: Padding(
        padding: EdgeInsets.zero,
        child: Row(
          children: [
            Expanded(
              child: Text(
                '我喜欢的 · ${_likes.paths.length} 首',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
      actions: [
        _actionButton(tooltip: play.tooltip, icon: play.icon, onPressed: play.onPressed),
      ],
      child: Column(
        children: [
          Expanded(
            child: _likes.paths.isEmpty
                ? _refreshEmpty('还没有喜欢的曲子')
                : ListView.separated(
                    itemCount: _likes.paths.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final path = _likes.paths[index];
                      final current = _isQueueCurrentTrack(path);
                      return _trackRow(
                        scope: TrackListScope.likes,
                        name: path.segments.last,
                        path: path,
                        subtitle: _trackRowSubtitle(path),
                        highlighted: current,
                        highlightColor: scheme.primaryContainer,
                        leading: _nowPlayingLeading(path),
                        onPlay: () => unawaited(
                          _playPaths(
                            _likes.paths,
                            index,
                            listSource: const _PlayingLikes(),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _actionButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
    Color? color,
  }) {
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      onPressed: onPressed,
      color: color,
      icon: Icon(icon),
    );
  }

  Widget _likeButton(LibraryPath path) {
    final liked = _likes.contains(path);
    return TrackLikeIconButton(
      liked: liked,
      onPressed: () => unawaited(_toggleLike(path)),
    );
  }

  Widget _trackMenuRow(IconData icon, String label, {bool chevron = false}) {
    return Row(
      children: [
        Icon(icon, size: 22),
        const SizedBox(width: 12),
        Expanded(child: Text(label)),
        if (chevron)
          Icon(
            Icons.chevron_right,
            size: 20,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
      ],
    );
  }

  RelativeRect _menuAnchor(BuildContext buttonContext) {
    final box = buttonContext.findRenderObject()! as RenderBox;
    final offset = box.localToGlobal(Offset.zero);
    final size = box.size;
    return RelativeRect.fromLTRB(
      offset.dx,
      offset.dy + size.height,
      offset.dx + size.width,
      offset.dy,
    );
  }

  RelativeRect _menuAtPosition(BuildContext context, Offset global) {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    return RelativeRect.fromRect(
      Rect.fromLTWH(global.dx, global.dy, 0, 0),
      Offset.zero & overlay.size,
    );
  }

  bool _trackScopeShowsLike(TrackListScope scope, bool library) {
    return library && scope != TrackListScope.localPlaylist;
  }

  bool _trackScopeShowsAddLibraryPlaylist(TrackListScope scope, bool library) {
    return library &&
        (scope == TrackListScope.browse ||
            scope == TrackListScope.likes ||
            scope == TrackListScope.queue);
  }

  bool _trackScopeShowsAddLocalPlaylist(
    TrackListScope scope,
    VoidCallback? onAdd,
  ) {
    return onAdd != null &&
        (scope == TrackListScope.localPlaylist ||
            scope == TrackListScope.queue);
  }

  bool _trackScopeShowsRemoveInline(
    TrackListScope scope,
    VoidCallback? onRemove,
  ) {
    return onRemove != null &&
        (scope == TrackListScope.libraryPlaylist ||
            scope == TrackListScope.localPlaylist);
  }

  Future<void> _showTrackActionMenu({
    required BuildContext buttonContext,
    required LibraryPath path,
    required VoidCallback onPlay,
    required TrackListScope scope,
    required bool library,
    required bool activelyPlaying,
    required bool queueCurrent,
    VoidCallback? onDownload,
    DownloadStatus? downloadStatus,
    VoidCallback? onRemove,
    VoidCallback? onAdd,
    RelativeRect? position,
  }) async {
    final liked = _likes.contains(path);
    final showLike = _trackScopeShowsLike(scope, library);
    final showAddLibrary = _trackScopeShowsAddLibraryPlaylist(scope, library);
    final showAddLocal = _trackScopeShowsAddLocalPlaylist(scope, onAdd);
    final compact = MediaQuery.sizeOf(buttonContext).width < 600;
    final removeInMenu =
        onRemove != null &&
        (compact || !_trackScopeShowsRemoveInline(scope, onRemove));
    final entries = <PopupMenuEntry<void>>[
      PopupMenuItem<void>(
        onTap: () => unawaited(
          queueCurrent && _queue.current != null
              ? _toggle()
              : Future<void>.microtask(onPlay),
        ),
        child: _trackMenuRow(
          activelyPlaying ? Icons.pause : Icons.play_arrow,
          activelyPlaying ? '暂停' : '播放',
        ),
      ),
      if (showLike)
        PopupMenuItem<void>(
          onTap: () => unawaited(_toggleLike(path)),
          child: _trackMenuRow(
            liked ? Icons.favorite : Icons.favorite_border,
            liked ? '取消喜欢' : '我喜欢',
          ),
        ),
      if (showAddLibrary)
        PopupMenuItem<void>(
          onTap: () => unawaited(_promptAdd(path)),
          child: _trackMenuRow(Icons.playlist_add, '加入歌单', chevron: true),
        ),
      if (onDownload != null)
        PopupMenuItem<void>(
          enabled:
              downloadStatus is! DownloadRunning &&
              downloadStatus is! DownloadDone,
          onTap: onDownload,
          child: _trackMenuRow(
            downloadStatus is DownloadDone
                ? Icons.download_done
                : Icons.download,
            downloadButtonLabel(downloadStatus),
          ),
        ),
      if (removeInMenu || showAddLocal) const PopupMenuDivider(),
      if (removeInMenu)
        PopupMenuItem<void>(
          onTap: onRemove,
          child: _trackMenuRow(Icons.delete, '从歌单移除'),
        ),
      if (showAddLocal)
        PopupMenuItem<void>(
          onTap: onAdd,
          child: _trackMenuRow(Icons.playlist_add, '加入本地歌单'),
        ),
    ];
    if (compact) {
      await showModalBottomSheet<void>(
        context: buttonContext,
        showDragHandle: true,
        builder: (_) => SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: entries,
            ),
          ),
        ),
      );
    } else {
      await showMenu<void>(
        context: buttonContext,
        position: position ?? _menuAnchor(buttonContext),
        items: entries,
      );
    }
  }

  Future<void> _openTrackActionMenuForRow({
    required BuildContext rowContext,
    required LibraryPath path,
    required VoidCallback onPlay,
    required TrackListScope scope,
    required bool library,
    required bool activelyPlaying,
    required bool queueCurrent,
    VoidCallback? onDownload,
    DownloadStatus? downloadStatus,
    VoidCallback? onRemove,
    VoidCallback? onAdd,
    Offset? globalPosition,
  }) {
    return _showTrackActionMenu(
      buttonContext: rowContext,
      path: path,
      onPlay: onPlay,
      scope: scope,
      library: library,
      activelyPlaying: activelyPlaying,
      queueCurrent: queueCurrent,
      onDownload: onDownload,
      downloadStatus: downloadStatus,
      onRemove: onRemove,
      onAdd: onAdd,
      position: globalPosition == null
          ? null
          : _menuAtPosition(rowContext, globalPosition),
    );
  }

  Widget _trackRowMoreButton({
    required BuildContext context,
    required LibraryPath path,
    required VoidCallback onPlay,
    required TrackListScope scope,
    required bool library,
    required bool activelyPlaying,
    required bool queueCurrent,
    VoidCallback? onDownload,
    DownloadStatus? downloadStatus,
    VoidCallback? onRemove,
    VoidCallback? onAdd,
  }) {
    return Builder(
      builder: (buttonContext) {
        return IconButton(
          tooltip: '更多',
          visualDensity: VisualDensity.compact,
          onPressed: () => unawaited(
            _showTrackActionMenu(
              buttonContext: buttonContext,
              path: path,
              onPlay: onPlay,
              scope: scope,
              library: library,
              activelyPlaying: activelyPlaying,
              queueCurrent: queueCurrent,
              onDownload: onDownload,
              downloadStatus: downloadStatus,
              onRemove: onRemove,
              onAdd: onAdd,
            ),
          ),
          icon: const Icon(Icons.more_horiz),
        );
      },
    );
  }

  Widget _trackRow({
    TrackListScope scope = TrackListScope.browse,
    required String name,
    required LibraryPath path,
    String? subtitle,
    required VoidCallback onPlay,
    VoidCallback? onDownload,
    DownloadStatus? downloadStatus,
    VoidCallback? onRemove,
    VoidCallback? onAdd,
    Widget? leading,
    bool highlighted = false,
    Color? highlightColor,
  }) {
    final library = isLibraryTrack(path);
    final compact = MediaQuery.sizeOf(context).width < 600;
    if (library &&
        (scope == TrackListScope.libraryPlaylist ||
            scope == TrackListScope.likes)) {
      onDownload ??= () => unawaited(
        _download(LibraryEntry(name: name, path: path, kind: EntryKind.file)),
      );
      downloadStatus ??= _downloads[path.value];
    }
    if (library && _hasUserDownload(path.value)) {
      downloadStatus = const DownloadDone();
    }
    final queueCurrent = _isQueueCurrentTrack(path);
    final activelyPlaying =
        queueCurrent &&
        (_queue.phase == PlaybackPhase.playing ||
            _queue.phase == PlaybackPhase.loading);
    final scheme = Theme.of(context).colorScheme;
    final titleStyle = highlighted
        ? Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: scheme.primary)
        : null;
    final hoverColor = scheme.onSurface.withValues(alpha: 0.08);

    return Builder(
      builder: (rowContext) {
        final selecting = BatchSelectableTrack.active(rowContext);
        final row = _TrackRowShell(
          onPlay: onPlay,
          highlighted: highlighted,
          highlightColor: highlightColor,
          hoverColor: hoverColor,
          onSecondaryTapUp: (details) => unawaited(
            _openTrackActionMenuForRow(
              rowContext: rowContext,
              path: path,
              onPlay: onPlay,
              scope: scope,
              library: library,
              activelyPlaying: activelyPlaying,
              queueCurrent: queueCurrent,
              onDownload: onDownload,
              downloadStatus: downloadStatus,
              onRemove: onRemove,
              onAdd: onAdd,
              globalPosition: details.globalPosition,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                SizedBox(
                  width: 28,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: leading ?? const SizedBox.shrink(),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle,
                      ),
                      if (subtitle != null && subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
                if (!selecting &&
                    !compact &&
                    _trackScopeShowsLike(scope, library))
                  _likeButton(path),
                if (!selecting && !compact && onDownload != null)
                  _downloadButton(downloadStatus, onDownload),
                if (!selecting &&
                    !compact &&
                    _trackScopeShowsAddLibraryPlaylist(scope, library))
                  _actionButton(
                    tooltip: '加入歌单',
                    icon: Icons.playlist_add,
                    onPressed: () => unawaited(_promptAdd(path)),
                  ),
                if (!selecting &&
                    !compact &&
                    _trackScopeShowsAddLocalPlaylist(scope, onAdd))
                  _actionButton(
                    tooltip: '加入本地歌单',
                    icon: Icons.playlist_add,
                    onPressed: onAdd,
                  ),
                if (!selecting &&
                    !compact &&
                    _trackScopeShowsRemoveInline(scope, onRemove))
                  _actionButton(
                    tooltip: '从歌单移除',
                    icon: Icons.remove_circle_outline,
                    onPressed: onRemove,
                  ),
                if (!selecting)
                  _trackRowMoreButton(
                    context: context,
                    path: path,
                    onPlay: onPlay,
                    scope: scope,
                    library: library,
                    activelyPlaying: activelyPlaying,
                    queueCurrent: queueCurrent,
                    onDownload: onDownload,
                    downloadStatus: downloadStatus,
                    onRemove: onRemove,
                    onAdd: onAdd,
                  ),
              ],
            ),
          ),
        );
        return BatchSelectableTrack(id: path.value, child: row);
      },
    );
  }
}

final class _TrackRowShell extends StatelessWidget {
  const _TrackRowShell({
    required this.onPlay,
    required this.onSecondaryTapUp,
    required this.child,
    required this.highlighted,
    this.highlightColor,
    required this.hoverColor,
  });

  final VoidCallback onPlay;
  final void Function(TapUpDetails details) onSecondaryTapUp;
  final Widget child;
  final bool highlighted;
  final Color? highlightColor;
  final Color hoverColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapUp: onSecondaryTapUp,
      child: Material(
        color: highlighted
            ? (highlightColor ?? scheme.primaryContainer)
            : Colors.transparent,
        child: InkWell(
          onTap: onPlay,
          mouseCursor: SystemMouseCursors.click,
          hoverColor: highlighted ? Colors.transparent : hoverColor,
          splashColor: scheme.primary.withValues(alpha: 0.12),
          child: SizedBox(width: double.infinity, child: child),
        ),
      ),
    );
  }
}

class _RefreshScrollBehavior extends MaterialScrollBehavior {
  const _RefreshScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const AlwaysScrollableScrollPhysics();
}

Widget _downloadButton(DownloadStatus? status, VoidCallback onDownload) {
  final disabled = status is DownloadRunning || status is DownloadDone;
  return IconButton(
    tooltip: downloadButtonLabel(status),
    visualDensity: VisualDensity.compact,
    onPressed: disabled ? null : onDownload,
    icon: Icon(switch (status) {
      null => Icons.download,
      DownloadRunning() => Icons.downloading,
      DownloadPaused() => Icons.pause_circle_outline,
      DownloadDone() => Icons.download_done,
      DownloadFailed() => Icons.error_outline,
    }),
  );
}

class _SleepDurationWheel extends StatelessWidget {
  const _SleepDurationWheel({
    required this.controller,
    required this.itemCount,
    required this.onSelected,
    required this.label,
    required this.format,
  });

  static const height = 168.0;
  static const itemExtent = 42.0;

  final FixedExtentScrollController controller;
  final int itemCount;
  final ValueChanged<int> onSelected;
  final String label;
  final String Function(int index) format;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final highlight = theme.colorScheme.surfaceContainerHighest.withValues(
      alpha: 0.55,
    );

    return Expanded(
      child: Column(
        children: [
          Text(label, style: theme.textTheme.labelLarge),
          const SizedBox(height: 4),
          SizedBox(
            height: height,
            child: Stack(
              alignment: Alignment.center,
              children: [
                IgnorePointer(
                  child: Align(
                    alignment: Alignment.center,
                    child: Container(
                      height: itemExtent,
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: highlight,
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
                ListWheelScrollView.useDelegate(
                  controller: controller,
                  itemExtent: itemExtent,
                  diameterRatio: 1.35,
                  perspective: 0.003,
                  physics: const FixedExtentScrollPhysics(),
                  onSelectedItemChanged: onSelected,
                  childDelegate: ListWheelChildBuilderDelegate(
                    childCount: itemCount,
                    builder: (context, index) {
                      return Center(
                        child: Text(
                          format(index),
                          style: theme.textTheme.titleLarge,
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CustomSleepDialog extends StatefulWidget {
  const _CustomSleepDialog({this.initialMinutes});

  final int? initialMinutes;

  @override
  State<_CustomSleepDialog> createState() => _CustomSleepDialogState();
}

class _CustomSleepDialogState extends State<_CustomSleepDialog> {
  static const _defaultMinutes = 15;

  late int _hour;
  late int _minute;
  late final FixedExtentScrollController _hourWheel;
  late final FixedExtentScrollController _minuteWheel;
  String? _error;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialMinutes ?? _defaultMinutes;
    _hour = initial ~/ 60;
    _minute = initial % 60;
    _hourWheel = FixedExtentScrollController(initialItem: _hour);
    _minuteWheel = FixedExtentScrollController(initialItem: _minute);
  }

  @override
  void dispose() {
    _hourWheel.dispose();
    _minuteWheel.dispose();
    super.dispose();
  }

  void _onHourSelected(int index) {
    setState(() {
      _hour = index;
      _error = null;
    });
  }

  void _onMinuteSelected(int index) {
    setState(() {
      _minute = index;
      _error = null;
    });
  }

  void _submit() {
    final parsed = parseCustomSleep('$_hour', '$_minute');
    if (parsed == null) {
      setState(() => _error = '请选择 0:01 到 23:59');
      return;
    }
    Navigator.pop(context, parsed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('自定义时长'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('最长 23:59'),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SleepDurationWheel(
                controller: _hourWheel,
                itemCount: 24,
                label: '小时',
                format: (h) => h.toString().padLeft(2, '0'),
                onSelected: _onHourSelected,
              ),
              const Padding(
                padding: EdgeInsets.only(
                  top: _SleepDurationWheel.height * 0.38,
                ),
                child: Text(':', style: TextStyle(fontSize: 28, height: 1)),
              ),
              _SleepDurationWheel(
                controller: _minuteWheel,
                itemCount: 60,
                label: '分钟',
                format: (m) => m.toString().padLeft(2, '0'),
                onSelected: _onMinuteSelected,
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('确定')),
      ],
    );
  }
}

String formatSize(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}
