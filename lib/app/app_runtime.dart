import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show mapEquals, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:baka/api/api_config.dart';
import 'package:baka/api/auth_api.dart';
import 'package:baka/api/bangumi_account_api.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/app/platform_setup.dart';
import 'package:baka/app/update_presenter.dart';
import 'package:baka/app/usage_tracker.dart';
import 'package:baka/app/watch_party_links.dart';
import 'package:baka/app_state.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/core/network_service.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/session/playback_content.dart';
import 'package:baka/playback/session/playback_session.dart';
import 'package:baka/features/danmaku/danmaku_repository.dart';
import 'package:baka/services/history/history_repository.dart';
import 'package:baka/playback/engine/playback_settings.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/features/enhancement/animejanai_playback.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/session/media_session.dart';
import 'package:baka/features/watch_party/watch_party_service.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/services/account/user_profile.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/services/download/download_manager.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:baka/services/source/rule_repository_service.dart';
import 'package:baka/services/source/source_catalog.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/theme.dart';
import 'package:baka/utils/toast_utils.dart';

/// Composition root and owner of application-lifetime resources.
class AppRuntime {
  AppRuntime._();

  /// Creates an isolated runtime for tests without starting platform services
  /// or opening Hive boxes.
  @visibleForTesting
  AppRuntime.test({
    required this.account,
    required this.api,
    required this.bangumi,
    required this.history,
    required this.collections,
    required this.sourceCatalog,
    required this.sources,
    required this.rules,
    required this.downloads,
    required this.danmaku,
    required this.appState,
    this._links,
    this.mediaSession,
    List<FutureOr<void> Function()> cleanup = const [],
  }) {
    _cleanup.addAll(cleanup);
    apiTransport = api;
  }

  final _cleanup = <FutureOr<void> Function()>[];
  bool _ready = false;
  Map<String, int> _notifiedSourceUpdates = const {};
  Future<void>? _closing;
  final _playbacks = <PlaybackSession>{};

  late final AccountSession account;
  late final ApiTransport api;
  late final BangumiSession bangumi;
  late final profile = UserProfile(account, bangumi);
  late final HistoryRepository history;
  late final CollectionRepository collections;
  late final SourceCatalog sourceCatalog;
  late final SourceAdapterService sources;
  late final RuleRepositoryService rules;
  late final DownloadService downloads;
  late final DanmakuRepository danmaku;
  late final AppState appState;
  late final PlaybackAudioHandler? mediaSession;

  WatchPartyLinks? _links;
  WatchPartyLinks get links => _links!;

  static Future<AppRuntime> start() async {
    final runtime = AppRuntime._();
    try {
      await runtime._initialize();
      return runtime;
    } catch (_) {
      await runtime._releaseResources();
      rethrow;
    }
  }

  Future<void> _openStorage() async {
    Directory? directory;
    if (Instances.isDesktopPlatform) {
      directory = await Instances.desktopHiveDirectory(const [
        ...AppStorage.boxNames,
        'storage_configs',
      ]);
      Hive.init(directory.path);
    } else {
      await Hive.initFlutter();
    }
    _cleanup.add(Hive.close);
    await AppStorage.init(
      hiveDirectory: directory,
      boxes: AppStorage.startupBoxes,
    );
  }

  Future<void> _initialize() async {
    WidgetsFlutterBinding.ensureInitialized();
    // Only desktop storage migration needs preferences before opening Hive.
    await Future.wait([
      Instances.init(),
      Log.init(),
      if (!Instances.isDesktopPlatform) ...[
        configurePlatform(),
        _openStorage(),
      ],
      _restoreFont(),
    ]);
    Log.i(
      'App',
      'Baka ${Instances.appVersion} on ${Platform.operatingSystem} '
          '${Platform.operatingSystemVersion}',
    );
    NetworkService.init(Instances.sp);
    _cleanup.add(NetworkService.close);
    PlaybackSettingsService.applyLowMemoryMode(
      PlaybackSettingsService.getLowMemoryMode(),
    );
    final networkNotices = NetworkNotices(
      onNetworkError: () {
        if (_ready) showSnackBar('网络连接失败，请检查网络和线路＞︿＜', isError: true);
      },
      onImageFailures: () {
        if (_ready) {
          showSnackBar(
            '大量图片加载失败，你可能处于网络限制区域，请尝试切换网络或检查代理设置',
            isError: true,
            duration: const Duration(seconds: 5),
          );
        }
      },
    );
    final previousImageCache = CachedNetworkImageProvider.defaultCacheManager;
    final client = NetworkService.createClient();
    _cleanup.add(client.close);
    final imageCache = MonitoredImageCache(
      Config(
        DefaultCacheManager.key,
        fileService: HttpFileService(httpClient: client),
      ),
      networkNotices,
    );
    CachedNetworkImageProvider.defaultCacheManager = imageCache;
    _cleanup.add(imageCache.dispose);
    _cleanup.add(() async {
      networkNotices.dispose();
      if (_closing != null && PlaybackSettingsService.getClearCacheOnExit()) {
        await AppStorage.clearAllCache();
      }
      if (identical(
        CachedNetworkImageProvider.defaultCacheManager,
        imageCache,
      )) {
        CachedNetworkImageProvider.defaultCacheManager = previousImageCache;
      }
    });
    final auth = AuthApi(client, () => ApiConfig.host);
    account = AccountSession(Instances.sp, refreshTokens: auth.refresh);
    _cleanup.add(account.close);
    api = ApiTransport(
      session: account,
      client: client,
      version: Instances.appVersion,
      credentialOrigin: () => Uri.parse(ApiConfig.host),
      onError: (error) {
        if (_ready) networkNotices.reportNetworkError(error);
      },
    );
    apiTransport = api;
    bangumi = BangumiSession(
      account,
      BangumiApi(),
      oauth: BangumiOAuthBroker(api: api),
    );
    _cleanup.addAll([bangumi.api.close, bangumi.cancelLogin]);
    final party = WatchPartyService(session: account);
    _cleanup.add(party.dispose);
    _links = WatchPartyLinks(party);

    if (Instances.isDesktopPlatform) await _openStorage();
    history = HistoryRepository(account, bangumi);
    collections = CollectionRepository(account, bangumi);
    sourceCatalog = SourceCatalog(Instances.sp);
    _cleanup.add(sourceCatalog.dispose);
    sources = SourceAdapterService(sourceCatalog);
    _cleanup.add(sources.dispose);
    rules = RuleRepositoryService(sourceCatalog);
    _cleanup.add(rules.dispose);
    mediaSession = PlaybackAudioHandler.forPlatform();
    if (mediaSession case final handler?) _cleanup.add(handler.detach);
    danmaku = DanmakuRepository(api: api);
    downloads = DownloadService(danmaku: danmaku);
    _cleanup.addAll([danmaku.clearCache, downloads.dispose]);
    if (Instances.isDesktopPlatform) await configurePlatform();
    if (Platform.isWindows) {
      _cleanup.add(AnimeJaNaiService.instance.close);
      await AnimeJaNaiService.instance.initialize();
    }
    appState = AppState(Instances.sp);
    _cleanup.add(appState.dispose);
    final lifecycle = AppLifecycleListener(onStateChange: _onLifecycleChanged);
    _cleanup.add(lifecycle.dispose);
    downloads.onCompleted = (task) => showSnackBar(
      '已缓存 ${task.title}',
      action: SnackBarAction(
        label: '前往缓存中心',
        onPressed: () {
          final context = Instances.navigatorKey.currentContext;
          if (context != null) NavigationService.toDownloads(context);
        },
      ),
    );
  }

  static Future<void> _restoreFont() async {
    try {
      await AppFonts.restoreImportedFont();
    } catch (error, stack) {
      Log.w('Fonts', '无法加载自定义字体', error, stack);
    }
  }

  PlaybackSession createPlayback({
    required PlaybackRequest request,
    int? posIndex,
    VideoSourceSearchController? searchController,
  }) {
    if (_closing != null) throw StateError('AppRuntime is closing');
    final content = PlaybackContent(
      request: request,
      posIndex: posIndex,
      sources: sources,
      history: history,
      collections: collections,
      danmaku: danmaku,
    );
    late final PlaybackController controller;
    final animeJaNai = Platform.isWindows
        ? AnimeJaNaiPlayback(canPause: () => controller.canControlPlayback)
        : null;
    controller = PlaybackController(nativeHook: animeJaNai);
    final session = PlaybackSession(
      content: content,
      controller: controller,
      animeJaNai: animeJaNai,
      api: api,
      party: links.party,
      mediaSession: mediaSession,
      searchController: searchController,
      onNotice: showSnackBar,
    );
    _playbacks.add(session);
    if (WidgetsBinding.instance.lifecycleState case final state?) {
      session.handleLifecycleState(state);
    }
    return session;
  }

  void _onLifecycleChanged(AppLifecycleState state) {
    if (_closing != null) return;
    for (final session in _playbacks.toList()) {
      session.handleLifecycleState(state);
    }
    if (state == AppLifecycleState.resumed) unawaited(_checkSourceUpdates());
    if (state == AppLifecycleState.detached) unawaited(close());
  }

  Future<void> closePlayback(PlaybackSession session) async {
    try {
      await session.dispose();
    } finally {
      _playbacks.remove(session);
    }
  }

  void markReady({required PartyJoined onPartyJoined}) {
    if (_ready || _closing != null) return;
    _ready = true;
    links.markReady(onPartyJoined);
    unawaited(VersionService.checkAndShowUpdate(api));
    unawaited(trackDailyUsage(api.client));
    unawaited(_checkSourceUpdates());
  }

  Future<void> _checkSourceUpdates() async {
    if (!_ready) return;
    await rules.checkForUpdates();
    if (!_ready) return;
    final updates = {
      for (final rule in rules.hubCatalog.updates) rule.id: rule.version,
    };
    if (mapEquals(updates, _notifiedSourceUpdates)) return;
    _notifiedSourceUpdates = updates;
    if (updates.isEmpty) return;
    showSnackBar(
      '${updates.length} 个源有更新，可修复搜索或播放问题',
      action: SnackBarAction(
        label: '查看更新',
        onPressed: () {
          final context = Instances.navigatorKey.currentContext;
          if (context != null) NavigationService.toSourceManagement(context);
        },
      ),
    );
  }

  Future<void> close() => _closing ??= _close();
  Future<void> _releaseResources() async {
    final releases = <FutureOr<void> Function()>[
      if (_links case final links?) links.close,
      for (final session in _playbacks) session.dispose,
      ..._cleanup.reversed,
    ];
    _playbacks.clear();
    _cleanup.clear();
    for (final release in releases) {
      try {
        await release();
      } catch (error, stack) {
        Log.w('Lifecycle', 'Resource shutdown failed', error, stack);
      }
    }
  }

  Future<void> _close() async {
    _ready = false;
    await _releaseResources();
    Log.i('App', 'Closed');
    await Log.flush();
  }
}

/// Observe the final image stream, including hits on disk-resized variants.
class MonitoredImageCache extends CacheManager with ImageCacheManager {
  MonitoredImageCache(super.config, this.notices);
  final NetworkNotices notices;

  @override
  Stream<FileResponse> getImageFile(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
    int? maxHeight,
    int? maxWidth,
  }) {
    final responses = super.getImageFile(
      url,
      key: key,
      headers: headers,
      withProgress: withProgress,
      maxHeight: maxHeight,
      maxWidth: maxWidth,
    );
    notices.reportImageStarted(url);
    var hasImage = false;
    return responses.transform(
      StreamTransformer.fromHandlers(
        handleData: (response, sink) {
          if (!hasImage && response is FileInfo) {
            hasImage = true;
            notices.reportImageResult(url, succeeded: true);
          }
          sink.add(response);
        },
        handleError: (error, stack, sink) {
          if (!hasImage &&
              (error is HttpException ||
                  NetworkNotices.isNetworkError(error))) {
            notices.reportImageResult(url, succeeded: false);
          }
          sink.addError(error, stack);
        },
      ),
    );
  }
}
