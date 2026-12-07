import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import 'package:baka/core/app_storage.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/playback/episode_numbering.dart';
import 'package:baka/services/matching/match_memory_service.dart';
import 'package:baka/services/matching/media_readiness.dart';
import 'package:baka/services/matching/probe_scheduler.dart';
import 'package:baka/services/matching/source_match_engine.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/utils/json_values.dart';

final _reAliasSep = RegExp(r'\s+[/／]\s+|[、,，;；\n]');
final _reWhitespace = RegExp(r'\s+');

String _norm(String value) => value.toLowerCase().replaceAll(_reWhitespace, '');

/// 探针状态，按展示优先级声明（换源列表按 index 分桶）：
/// - [direct]：目标集媒体已解析，可即点即播（含预取直链 + headers）
/// - [playable]：剧集目录就绪，媒体地址待点选时再取
/// - [failed]：目录或媒体解析失败
enum SourceProbeStatus { direct, playable, resolving, pending, failed }

/// One candidate resolved for one (episode, preferred line) selection.
class SourceProbeState {
  SourceProbeState(this.item, this.episodeIndex, this.preferredLine);

  SourceSearchResult item;
  final int episodeIndex;
  final int preferredLine;
  SourceProbeStatus status = SourceProbeStatus.pending;
  PlaybackRequest? data;
  String? routeKey;
  int score = 0;
  Future<SourceProbeState>? future;
  SourceOperation? _operation;

  int? get resolvedLineIndex => data?.lineIndex;

  /// 目录就绪即可选；[isInstantPlayable] 额外保证已预取可播媒体。
  bool get isReady => status.index <= SourceProbeStatus.playable.index;
  bool get isInstantPlayable => status == SourceProbeStatus.direct;
}

/// Candidates that resolved to the same media route.
class DirectSourceGroup {
  const DirectSourceGroup({required this.key, required this.origins});

  final String key;
  final List<SourceProbeState> origins;

  SourceProbeState get primary => origins.first;
  SourceProbeStatus get status => primary.status;
  bool get isReady => primary.isReady;
  bool get isInstantPlayable => primary.isInstantPlayable;
}

/// Searches every enabled source for one title, ranks the results, and probes
/// candidates until one is playable (automatic matching) or for the switcher.
class VideoSourceSearchController extends ChangeNotifier {
  VideoSourceSearchController({
    this.seedData,
    String? title,
    this.autoMatchMode = false,
    int targetEpisodeIndex = 0,
    this.onMatchFound,
    this.onMatchFailed,
  }) : title = trimmed(title) ?? trimmed(seedData?['title']) ?? '',
       _episode = targetEpisodeIndex < 0 ? 0 : targetEpisodeIndex {
    final titleKey = 'title:${_norm(this.title)}';
    _aliasKey = (_bgmId ?? 0) > 0 ? 'bgm:$_bgmId' : titleKey;
    manualAliases = MatchMemoryService.readAliases(
      _aliasKey,
      fallbackKey: titleKey,
    );
  }

  static const _maxResults = 100;
  static const _maxResultsPerSource = 20;
  static const _maxSwitchProbes = 4;

  final String title;
  final Map<String, dynamic>? seedData;
  final bool autoMatchMode;
  final int _episode;
  final ValueChanged<PlaybackRequest>? onMatchFound;
  final VoidCallback? onMatchFailed;
  final SourceAdapterService _repository = sourceRepository;

  late final int? _bgmId = toInt(seedData?['bgmId']);
  late final String _aliasKey;
  late final Map<String, dynamic> _seedMetadata = {
    for (final key in const [
      'bgmId',
      'score',
      'bgmDetailData',
      'bgmImageUrl',
      'logoUrl',
    ])
      key: ?seedData?[key],
  };

  List<String> manualAliases = const [];
  late final List<String> automaticAliases = () {
    final detail = seedData?['bgmDetailData'] as Map<String, dynamic>?;
    final seen = {_norm(title)};
    return [
      for (final name in [
        detail?['name_cn'] as String?,
        detail?['name'] as String?,
      ])
        if (name?.trim() case final alias?
            when alias.isNotEmpty && seen.add(_norm(alias)))
          alias,
    ];
  }();
  final Set<String> activeAutoAliases = {};

  final _visible = SplayTreeSet<SourceMatchScore>(
    SourceMatchEngine.compareScores,
  );
  var _playbackCandidates = <SourceMatchScore>[];
  final _sourceCounts = <String, int>{};
  final _errors = <String>[];
  List<({String key, String label})> sources = const [];
  final _progressing = <String>{};
  int _finished = 0;

  /// Bounded LRU of loaded catalogs; also shares in-flight loads.
  final _catalogs = RequestCache<String, PlaybackRequest>(limit: 32);
  final _probes = <String, SourceProbeState>{};
  int? targetEpisodeNumber;
  (int, int, int?)? _probeSelection;
  Object? _rankingKey;
  String? _groupFilter;
  List<SourceProbeState> _ranked = const [];
  List<DirectSourceGroup>? _groups;

  ProbeScheduler<SourceSearchResult>? _autoProbes;

  SourceOperation _operation = SourceOperation();
  Future<void>? _searchTask;
  int _runId = 0;
  bool _searching = false;
  bool _disposed = false;
  bool _matched = false;

  bool get isSearching => _searching;
  bool get isDisposed => _disposed;
  bool get hasMatched => _matched;
  Iterable<SourceSearchResult> get results =>
      _visible.map((score) => score.candidate);
  int resultCountFor(String source) => _sourceCounts[source] ?? 0;
  Set<String> get progressingSources => _progressing;
  int get finishedCount => _finished;
  List<String> get searchErrors => _errors;

  bool _alive(int runId) => !_disposed && runId == _runId;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// A probe changed state: the switch grouping must be rebuilt.
  void _changed() {
    _groups = null;
    _notify();
  }

  bool ownsProbe(SourceProbeState probe) =>
      identical(_probes[probe.item.key], probe);

  void markUserSelected() {
    if (autoMatchMode && _searching) cancelSearch();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _runId++;
    _stopBackgroundWork();
    _clearSession();
    super.dispose();
  }

  Future<void> toggleAutoAlias(String alias) async {
    if (_disposed || _searching) return;
    if (!activeAutoAliases.remove(alias)) activeAutoAliases.add(alias);
    await startSearch();
  }

  Future<bool> addManualAlias(String value) async {
    if (_disposed || _searching) return false;
    final seen = {
      _norm(title),
      for (final alias in manualAliases) _norm(alias),
    };
    final added = [
      for (final part in value.split(_reAliasSep))
        if (part.trim() case final alias
            when alias.isNotEmpty && seen.add(_norm(alias)))
          alias,
    ];
    if (added.isEmpty) return false;
    await _saveAliases([...manualAliases, ...added]);
    return true;
  }

  Future<void> removeManualAlias(String alias) async {
    if (_disposed || _searching) return;
    await _saveAliases([
      for (final item in manualAliases)
        if (item != alias) item,
    ]);
  }

  Future<void> _saveAliases(List<String> aliases) async {
    manualAliases = aliases;
    await Future.wait([
      MatchMemoryService.saveAliases(_aliasKey, aliases),
      startSearch(),
    ]);
  }

  /// A match cancels the other requests. Failure requires every producer and
  /// every probe it queued to finish.
  Future<void> startSearch() => _searchTask = _search();

  Future<void> _search() async {
    if (_disposed) return;
    _stopBackgroundWork();
    final runId = ++_runId;
    _matched = false;
    _clearSession();
    final operation = _operation;
    _searching = true;
    _notify();

    try {
      await operation.wait(_repository.init());
    } catch (_) {
      if (!_alive(runId)) return;
      _errors.add('搜索初始化失败');
      return _finishRun(runId);
    }
    if (!_alive(runId)) return;

    final sources = this.sources = [
      if (!autoMatchMode) (key: 'internal', label: '站内'),
      ...sourceCatalog.searchSources,
    ];
    _progressing.addAll(sources.map((source) => source.key));
    final matcher = SourceMatchEngine([
      title,
      ...manualAliases,
      ...automaticAliases,
    ], bgmEpisodeCount: (seedData?['bgmDetailData'] as Map?)?['eps'] as int?);
    final scheduler = _autoProbes = autoMatchMode
        ? ProbeScheduler<SourceSearchResult>(
            concurrency: 6,
            keyOf: (item) => item.key,
            run: (item) async {
              final probe = await ensureCandidatePlayable(
                item,
                episodeIndex: _episode,
                preferredLine: 1,
                raceMode: true,
              );
              if (!_alive(runId) || _matched || !probe.isInstantPlayable) {
                return;
              }
              _matched = true;
              _stopBackgroundWork();
              rememberMatch(item);
              onMatchFound?.call(probe.data!);
            },
          )
        : null;
    if (scheduler != null) {
      final item = MatchMemoryService.read(bgmId: _bgmId, title: title);
      if (item != null &&
          _progressing.contains(item.source) &&
          matcher.score(item).shouldProbeImmediately) {
        scheduler.add(item);
      }
    }
    final seen = <String>{};
    final keywords = [
      for (final word in [
        title,
        if (!autoMatchMode) ...manualAliases.take(3),
        if (!autoMatchMode) ...activeAutoAliases,
      ])
        if (word.isNotEmpty && seen.add(_norm(word))) word,
    ];
    if (keywords.isNotEmpty) {
      _notify();
      await runConcurrent(
        sources.length,
        autoMatchMode ? 10 : 8,
        (i) => _searchSource(operation, keywords, sources[i], matcher),
      );
    } else {
      _progressing.clear();
    }

    await scheduler?.drained;
    if (autoMatchMode && _alive(runId) && !_matched) {
      MatchMemoryService.remove(bgmId: _bgmId, title: title).ignore();
    }
    _finishRun(runId);
  }

  void _finishRun(int runId) {
    if (!_alive(runId)) return;
    _searching = false;
    _notify();
    if (autoMatchMode && !_matched && _alive(runId)) onMatchFailed?.call();
  }

  void cancelSearch() {
    if (_searching) _searchTask = null;
    _runId++;
    _stopBackgroundWork();
    if (_disposed) return;
    _searching = false;
    _notify();
  }

  /// Cancels searches and probes; unfinished probes return to pending so a
  /// manual pick can restart them.
  void _stopBackgroundWork() {
    _operation
      ..cancel()
      ..close();
    if (!_disposed) _operation = SourceOperation();
    _autoProbes?.close();
    _autoProbes = null;
    _progressing.clear();
    for (final probe in _probes.values) {
      if (probe.status != SourceProbeStatus.resolving) continue;
      probe.future = null;
      if (probe.data == null) _catalogs.remove(probe.item.key);
      probe.status = SourceProbeStatus.pending;
      _groups = null;
    }
  }

  /// Drops every result and probe of the previous search.
  void _clearSession() {
    _visible.clear();
    _playbackCandidates = [];
    _sourceCounts.clear();
    _errors.clear();
    _finished = 0;
    sources = const [];
    _catalogs.clear();
    _resetProbes();
    _probeSelection = null;
  }

  void _resetProbes() {
    for (final probe in _probes.values) {
      probe._operation?.cancel();
      if (probe.future != null && probe.data == null) {
        _catalogs.remove(probe.item.key);
      }
    }
    _probes.clear();
    _rankingKey = null;
    _ranked = const [];
    _groups = null;
  }

  Future<void> _searchSource(
    SourceOperation operation,
    List<String> keywords,
    ({String key, String label}) source,
    SourceMatchEngine matcher,
  ) async {
    if (operation.isCancelled) return;
    var failures = 0;
    final search = SourceOperation(parent: operation);
    Future<Iterable<SourceMatchScore>?> load(String keyword) async {
      try {
        final rows = await search.run(
          () => _repository.search(source.key, keyword, enhanceWithBgm: false),
        );
        final scores = matcher.rank(rows, displayLimit: _maxResultsPerSource);
        return scores.isEmpty ? null : scores;
      } catch (_) {
        failures++;
        return null;
      }
    }

    try {
      // The first two keywords race; the rest are tried only after both miss.
      var scores = keywords.length == 1
          ? await load(keywords.first)
          : await _firstHit(load(keywords[0]), load(keywords[1]));
      for (var i = 2; scores == null && i < keywords.length; i++) {
        if (search.isCancelled) break;
        scores = await load(keywords[i]);
      }
      if (operation.isCancelled) return;
      if (scores != null) {
        for (final score in scores.take(_maxResultsPerSource)) {
          if (_visible.length == _maxResults) {
            final last = _visible.last;
            if (SourceMatchEngine.compareScores(score, last) >= 0) break;
            _visible.remove(last);
            final key = last.candidate.source;
            _sourceCounts[key] = _sourceCounts[key]! - 1;
          }
          _visible.add(score);
          _sourceCounts[source.key] = resultCountFor(source.key) + 1;
          _rankingKey = null;
        }
        if (source.key != 'internal') {
          for (final score in scores.takeWhile(
            (s) => s.shouldProbeImmediately,
          )) {
            _playbackCandidates.add(score);
            _autoProbes?.add(score.candidate);
            if (operation.isCancelled) return;
          }
        }
      } else if (failures == keywords.length) {
        _errors.add('${source.label}搜索失败');
      }
      _progressing.remove(source.key);
      _finished++;
      _notify();
    } finally {
      // The first successful keyword owns the result; cancel its siblings.
      search
        ..cancel()
        ..close();
    }
  }

  /// Tries the current catalog first, then each matching catalog in score order.
  Stream<(PlaybackRequest, SourceSearchResult?)> remainingPlaybackRoutes(
    PlaybackRequest current,
    Set<(String, String)> tried, {
    bool stayOnSource = false,
  }) async* {
    final episode = current.episodeIndex ?? 0;
    Iterable<PlaybackRequest> routes(PlaybackRequest catalog) sync* {
      final selected = catalog.episodeIndex ?? 0;
      if (selected < 0 || selected >= catalog.episodes.length) return;
      final entry = catalog.episodes[selected];
      for (final line in entry.distinctLineIndexes(catalog.lineIndex ?? 1)) {
        if (tried.add((catalog.source, entry.lineAt(line)!))) {
          yield catalog.copyWith(episodeIndex: selected, lineIndex: line);
        }
      }
    }

    for (final route in routes(current)) {
      yield (route, null);
    }
    if (_disposed || stayOnSource) return;
    final task = _searchTask ?? startSearch();
    final runId = _runId;
    await task;
    if (!_alive(runId)) return;
    final currentId =
        current.metadata['seriesId'] ??
        current.metadata['seriesUrl'] ??
        current.metadata['id'];
    final ranked = _playbackCandidates..sort(SourceMatchEngine.compareScores);
    for (final score in ranked) {
      if (!_alive(runId)) return;
      if (score.candidate.source == current.source &&
          score.candidate.id == currentId?.toString()) {
        continue;
      }
      try {
        final probe = await ensureCandidatePlayable(
          score.candidate,
          episodeIndex: episode,
          preferredLine: 1,
          raceMode: true,
        );
        if (!_alive(runId)) return;
        if (!probe.isInstantPlayable) continue;
        for (final route in routes(probe.data!)) {
          if (!_alive(runId)) return;
          yield (route, score.candidate);
        }
      } catch (_) {}
    }
  }

  void rememberMatch(SourceSearchResult item) =>
      MatchMemoryService.writeSuccess(
        item,
        bgmId: _bgmId,
        title: title,
      ).ignore();

  /// Results grouped by media route. Match scores are sorted only when the
  /// candidates change; probe updates just re-bucket by status in O(n).
  List<DirectSourceGroup> getDirectSourceGroups({
    required int episodeIndex,
    required int preferredLine,
    String? currentSource,
    String? sourceFilter,
  }) {
    if (_disposed) return const [];
    final key = (
      episodeIndex,
      preferredLine,
      targetEpisodeNumber,
      currentSource,
    );
    if (_rankingKey != key) {
      _ranked =
          [
            for (final score in _visible)
              _probeFor(score.candidate, episodeIndex, preferredLine)
                ..score = score.scoreForCurrentSource(currentSource),
          ]..sort((a, b) {
            final byScore = b.score.compareTo(a.score);
            return byScore != 0 ? byScore : a.item.key.compareTo(b.item.key);
          });
      _rankingKey = key;
      _groups = null;
    }
    if (_groupFilter != sourceFilter) {
      _groupFilter = sourceFilter;
      _groups = null;
    }
    return _groups ??= () {
      final buckets = [
        for (final _ in SourceProbeStatus.values) <SourceProbeState>[],
      ];
      for (final probe in _ranked) {
        if (sourceFilter == null || probe.item.source == sourceFilter) {
          buckets[probe.status.index].add(probe);
        }
      }
      final grouped = <String, List<SourceProbeState>>{};
      for (final bucket in buckets) {
        for (final probe in bucket) {
          (grouped[probe.routeKey ?? 'candidate:${probe.item.key}'] ??= []).add(
            probe,
          );
        }
      }
      return [
        for (final entry in grouped.entries)
          DirectSourceGroup(key: entry.key, origins: entry.value),
      ];
    }();
  }

  /// Keeps up to [_maxSwitchProbes] switcher probes running.
  void startSwitchProbes({String? sourceFilter}) {
    var active = _probes.values
        .where((c) => c.status == SourceProbeStatus.resolving)
        .length;
    for (final candidate in _ranked) {
      if (active >= _maxSwitchProbes) return;
      if (candidate.status != SourceProbeStatus.pending ||
          (sourceFilter != null && candidate.item.source != sourceFilter)) {
        continue;
      }
      active++;
      ensureCandidatePlayable(
        candidate.item,
        episodeIndex: candidate.episodeIndex,
        preferredLine: candidate.preferredLine,
      ).ignore();
    }
  }

  Future<SourceProbeState> ensureCandidatePlayable(
    SourceSearchResult item, {
    required int episodeIndex,
    required int preferredLine,
    bool raceMode = false,
  }) {
    if (_disposed) throw StateError('Search controller is disposed');
    final probe = _probeFor(item, episodeIndex, preferredLine);
    if (probe.isReady) return Future.value(probe);
    final pending = probe.future;
    if (pending != null) return pending;
    final task = probe.future = _resolveProbe(probe, raceMode);
    _changed();
    return task;
  }

  /// Probes belong to one selection; changing it cancels the unfinished ones.
  SourceProbeState _probeFor(SourceSearchResult item, int episode, int line) {
    final selection = (episode, line, targetEpisodeNumber);
    if (_probeSelection != selection) {
      _resetProbes();
      _probeSelection = selection;
    }
    return _probes.putIfAbsent(
      item.key,
      () => SourceProbeState(item, episode, line),
    )..item = item;
  }

  Future<SourceProbeState> _resolveProbe(
    SourceProbeState probe,
    bool raceMode,
  ) async {
    final operation = probe._operation = SourceOperation(parent: _operation);
    probe.status = SourceProbeStatus.resolving;
    try {
      await operation.run(() => _resolveMedia(probe, raceMode));
    } catch (_) {
      if (operation.isCancelled) rethrow;
      probe
        ..status = SourceProbeStatus.failed
        ..data = null;
    } finally {
      operation
        ..cancel()
        ..close();
      if (identical(probe._operation, operation)) {
        probe
          .._operation = null
          ..future = null;
        if (ownsProbe(probe)) _changed();
      }
    }
    return probe;
  }

  Future<void> _resolveMedia(SourceProbeState probe, bool raceMode) async {
    final catalog = await _catalogFor(probe.item);
    SourceOperation.check();
    var ep = probe.episodeIndex;
    final number = targetEpisodeNumber;
    if (number != null) {
      final numbering = EpisodeNumbering.forEpisodes(catalog.episodes);
      if (numbering.isUsable) ep = numbering.indexOfNumber(number) ?? -1;
    }
    if (ep < 0 || ep >= catalog.episodes.length) {
      throw StateError('未找到目标剧集');
    }
    final episode = catalog.episodes[ep];
    final preferred = episode.playableLine(probe.preferredLine);
    if (preferred == null) throw StateError('目标剧集无可播放线路');
    final source = catalog.source;
    final data = probe.data = catalog.copyWith(
      episodeIndex: ep,
      lineIndex: preferred,
    );

    if (source == 'internal') {
      // The player resolves internal tokens itself.
      final token = episode.lineAt(preferred)!;
      final kind = MediaReadiness.classify(token);
      if (kind == MediaTokenKind.directMedia ||
          kind == MediaTokenKind.torrent) {
        data.storePrefetched(
          episodeIndex: ep,
          lineIndex: preferred,
          episodeId: token,
          media: (url: token, httpHeaders: const {}),
        );
        probe.status = SourceProbeStatus.direct;
        probe.routeKey = token;
      } else {
        probe.status = SourceProbeStatus.playable;
        probe.routeKey = '$source|$token';
      }
      return;
    }

    final lines = episode.distinctLineIndexes(preferred).iterator;
    final operation = SourceOperation.current!;
    Future<({int index, PlaybackMedia media})?> resolveNext() async {
      while (!operation.isCancelled && lines.moveNext()) {
        final index = lines.current;
        final token = episode.lineAt(index)!;
        try {
          final media = await _repository.resolveLineMedia(source, token);
          if (media.url.isNotEmpty) {
            return (index: index, media: media);
          }
        } catch (_) {
          // This worker can take another line while its sibling is still busy.
        }
      }
      return null;
    }

    final winner = raceMode
        ? await _firstHit(resolveNext(), resolveNext())
        : await resolveNext();
    SourceOperation.check();
    if (winner == null) throw StateError('无法解析播放地址');
    final token = episode.lineAt(winner.index)!;
    data
      ..lineIndex = winner.index
      ..storePrefetched(
        episodeIndex: ep,
        lineIndex: winner.index,
        episodeId: token,
        media: winner.media,
      );
    probe
      ..routeKey = _routeKey(source, token)
      ..status = SourceProbeStatus.direct;
  }

  String _routeKey(String source, String token) =>
      MediaReadiness.classify(token) == MediaTokenKind.needsResolve
      ? '$source|$token'
      : token;

  /// The candidate's catalog, loaded once per selection and shared by probes.
  Future<PlaybackRequest> _catalogFor(SourceSearchResult item) =>
      _catalogs.get(item.key, () async {
        return await _repository.buildPlaybackRequest(
              item,
              metadata: _seedMetadata,
            ) ??
            (throw StateError(
              'Source returned no playback catalog: ${item.source}',
            ));
      });
}

/// Both attempts are already running. A miss leaves the other eligible.
Future<T?> _firstHit<T>(Future<T?> first, Future<T?> second) async =>
    await Future.any([first, second]) ?? await first ?? await second;
