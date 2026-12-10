import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:pool/pool.dart';

import 'package:baka/core/app_storage.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/services/matching/match_memory_service.dart';
import 'package:baka/source/video_url_extractor.dart';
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

typedef _ProbeSelection = (int, int, int?);

/// One candidate resolved for one episode and preferred line.
class SourceProbeState {
  SourceProbeState._(this.item, this._selection);

  SourceSearchResult item;
  final _ProbeSelection _selection;
  int get episodeIndex => _selection.$1;
  int get preferredLine => _selection.$2;
  bool _automatic = false;
  SourceProbeStatus status = SourceProbeStatus.pending;
  PlaybackRequest? data;
  String? routeKey;
  int score = 0;
  Future<SourceProbeState>? future;

  int? get resolvedLineIndex => data?.lineIndex;

  /// 目录就绪即可选；[isInstantPlayable] 额外保证已预取可播媒体。
  bool get isReady => status.index <= SourceProbeStatus.playable.index;
  bool get isInstantPlayable => status == SourceProbeStatus.direct;

  Future<void> _resolveMedia(
    PlaybackRequest catalog,
    SourceAdapterService repository, {
    required int? number,
    required bool raceMode,
  }) async {
    var ep = episodeIndex;
    if (number != null) {
      final numbering = EpisodeNumbering.forEpisodes(catalog.episodes);
      if (numbering.isUsable) ep = numbering.indexOfNumber(number) ?? -1;
    }
    if (ep < 0 || ep >= catalog.episodes.length) {
      throw StateError('未找到目标剧集');
    }
    final episode = catalog.episodes[ep];
    final preferred = episode.playableLine(preferredLine);
    if (preferred == null) throw StateError('目标剧集无可播放线路');
    final source = catalog.source;
    final request = catalog.copyWith(episodeIndex: ep, lineIndex: preferred);

    data = request;
    final ({int index, PlaybackMedia media})? winner;
    if (source == 'internal') {
      final token = episode.lineAt(preferred)!;
      final kind = MediaTokenKind.classify(token);
      if (kind != MediaTokenKind.directMedia &&
          kind != MediaTokenKind.torrent) {
        // The player resolves internal tokens on demand.
        routeKey = '$source|$token';
        status = SourceProbeStatus.playable;
        return;
      }
      winner = (index: preferred, media: (url: token, httpHeaders: const {}));
    } else {
      winner = await _probeLines(
        repository,
        source,
        episode,
        preferred,
        raceMode: raceMode,
      );
      SourceOperation.check();
      if (winner == null) throw StateError('无法解析播放地址');
    }
    final token = episode.lineAt(winner.index)!;
    request
      ..lineIndex = winner.index
      ..storePrefetched(
        episodeIndex: ep,
        lineIndex: winner.index,
        episodeId: token,
        media: winner.media,
      );
    routeKey = _routeKey(source, token, winner.media.url);
    status = SourceProbeStatus.direct;
  }

  Future<({int index, PlaybackMedia media})?> _probeLines(
    SourceAdapterService repository,
    String source,
    PlaybackEpisode episode,
    int preferred, {
    required bool raceMode,
  }) {
    final lines = episode.distinctLineIndexes(preferred).iterator;
    final operation = SourceOperation.current!;
    Future<({int index, PlaybackMedia media})?> resolveNext() async {
      while (!operation.isCancelled && lines.moveNext()) {
        final index = lines.current;
        final token = episode.lineAt(index)!;
        try {
          final media = await repository.resolveLineMedia(source, token);
          if (media.url.isNotEmpty) {
            return (index: index, media: media);
          }
        } catch (_) {
          // This worker can take another line while its sibling is still busy.
        }
      }
      return null;
    }

    return raceMode ? _firstHit(resolveNext(), resolveNext()) : resolveNext();
  }

  static String _routeKey(String source, String token, String mediaUrl) {
    final normalized = mediaUrl.trim();
    final uri = Uri.tryParse(normalized);
    if (uri != null &&
        (uri.isScheme('http') || uri.isScheme('https')) &&
        uri.host.isNotEmpty &&
        !_isLoopbackHost(uri.host)) {
      return normalized;
    }
    return MediaTokenKind.classify(token) == MediaTokenKind.needsResolve
        ? '$source|$token'
        : token;
  }

  static bool _isLoopbackHost(String host) =>
      host == '127.0.0.1' || host == 'localhost' || host == '::1';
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
    required this._repository,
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
  final SourceAdapterService _repository;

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
  final _playbackCandidates = <List<SourceMatchScore>>[];
  final _sourceCounts = <String, int>{};
  final _errors = <String>[];
  List<({String key, String label})> sources = const [];
  final _progressing = <String>{};
  int _finished = 0;

  /// Bounded LRU of loaded catalogs; also shares in-flight loads.
  final _catalogs = RequestCache<String, PlaybackRequest>(limit: 32);
  final _probes = <(String, _ProbeSelection), SourceProbeState>{};
  final _resolving = <SourceProbeState, SourceOperation>{};
  int? targetEpisodeNumber;
  _ProbeSelection? _probeSelection;
  (String?, String?)? _rankingKey;
  int _nextSwitchProbe = 0;
  List<SourceProbeState> _ranked = const [];
  List<DirectSourceGroup>? _groups;

  void Function(SourceSearchResult)? _queueAutoProbe;

  ({SourceProbeState origin, int? lineIndex, Completer<bool> committed})?
      _manualSelection;
  SourceProbeState? get selecting => _manualSelection?.origin;
  int? get selectingLineIndex => _manualSelection?.lineIndex;
  SourceOperation _operation = SourceOperation();
  Future<void>? _searchTask;
  int _runId = 0;
  bool _searching = false;
  bool _disposed = false;
  bool _matched = false;

  bool get isSearching => _searching;
  bool get isProbing => _resolving.isNotEmpty;
  bool get isDisposed => _disposed;
  bool get hasMatched => _matched;
  Iterable<SourceSearchResult> get results =>
      _visible.map((score) => score.candidate);
  int resultCountFor(String source) => _sourceCounts[source] ?? 0;
  Set<String> get progressingSources => _progressing;
  int get finishedCount => _finished;
  List<String> get searchErrors => _errors;

  /// Returns rule-backed icon/site metadata for source tags and card headers.
  ({String iconUrl, String baseUrl})? sourceVisualFor(String sourceKey) {
    if (sourceKey == 'internal') return null;
    final config = _repository.catalog.sourceForKey(sourceKey);
    if (config == null) return null;
    return (iconUrl: config.iconUrl, baseUrl: config.baseUrl);
  }

  bool _alive(int runId) => !_disposed && runId == _runId;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// A probe changed state: the switch grouping must be rebuilt.
  void _changed() {
    _groups = null;
    _notify();
  }

  bool _ownsProbe(SourceProbeState probe) =>
      _probeSelection == probe._selection &&
      identical(_probes[(probe.item.key, probe._selection)], probe);

  /// A manual tap owns the playback decision until it succeeds, fails or the
  /// sheet closes. The shared media requests have their own lifetime.
  Future<void> selectManually(
    SourceProbeState origin, {
    required Future<Object?> closed,
    required bool Function(PlaybackRequest?) accept,
    int? lineIndex,
  }) async {
    if (_disposed || _manualSelection != null || !_ownsProbe(origin)) return;
    final decision = Completer<bool>();
    _manualSelection = (
      origin: origin,
      lineIndex: lineIndex,
      committed: decision,
    );
    _queueAutoProbe = null;
    var committed = false;
    try {
      _notify();
      final Future<PlaybackRequest?> resolution =
          lineIndex == null || lineIndex == origin.resolvedLineIndex
          ? ensureCandidatePlayable(
              origin.item,
              episodeIndex: origin.episodeIndex,
              preferredLine: origin.preferredLine,
            ).then((probe) => _ownsProbe(probe) ? probe.data : null)
          : _resolveSpecificLine(origin, lineIndex);
      final picked = resolution.then((request) {
        if (_manualSelection?.committed != decision || !accept(request)) {
          return false;
        }
        rememberMatch(origin.item);
        return true;
      });
      committed = await Future.any([
        picked,
        closed.then((value) => value is PlaybackRequest),
      ]);
    } on RequestCancelledException {
      // Stop or a changed episode releases the playback decision.
    } finally {
      decision.complete(committed);
      _manualSelection = null;
      _notify();
    }
  }

  Future<PlaybackRequest?> _resolveSpecificLine(
    SourceProbeState origin,
    int lineIndex,
  ) async {
    final operation = SourceOperation(parent: _operation);
    try {
      return await operation.run(() async {
        final catalog = origin.data ?? await _catalogFor(origin.item);
        SourceOperation.check();
        var ep = origin.data?.episodeIndex ?? origin.episodeIndex;
        if (origin.data == null && origin._selection.$3 != null) {
          final numbering = EpisodeNumbering.forEpisodes(catalog.episodes);
          if (numbering.isUsable) {
            ep = numbering.indexOfNumber(origin._selection.$3!) ?? -1;
          }
        }
        final episode = catalog.episodeAt(ep);
        final token = episode?.lineAt(lineIndex);
        if (episode == null || token == null) return null;
        final request = catalog.copyWith(episodeIndex: ep, lineIndex: lineIndex);
        if (catalog.source == 'internal') {
          final kind = MediaTokenKind.classify(token);
          if (kind == MediaTokenKind.directMedia ||
              kind == MediaTokenKind.torrent) {
            request.storePrefetched(
              episodeIndex: ep,
              lineIndex: lineIndex,
              episodeId: token,
              media: (url: token, httpHeaders: const {}),
            );
          }
          return request;
        }
        final media = await _repository.resolveLineMedia(catalog.source, token);
        SourceOperation.check();
        if (media.url.isEmpty) return null;
        request.storePrefetched(
          episodeIndex: ep,
          lineIndex: lineIndex,
          episodeId: token,
          media: media,
        );
        return request;
      });
    } on RequestCancelledException {
      rethrow;
    } catch (_) {
      return null;
    } finally {
      operation.cancel();
    }
  }

  Future<bool> get maySwitchAutomatically async {
    while (_manualSelection != null) {
      if (await _manualSelection!.committed.future) return false;
    }
    return !_disposed;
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
      return _finishRun(runId, noMatch: autoMatchMode);
    }
    if (!_alive(runId)) return;

    final sources = this.sources = [
      if (!autoMatchMode) (key: 'internal', label: '站内'),
      ..._repository.catalog.searchSources,
    ];
    _progressing.addAll(sources.map((source) => source.key));
    final matcher = SourceMatchEngine([
      title,
      ...manualAliases,
      ...automaticAliases,
    ], bgmEpisodeCount: (seedData?['bgmDetailData'] as Map?)?['eps'] as int?);
    final probes = autoMatchMode ? Pool(6) : null;
    if (probes != null) {
      final seen = <String>{};
      bool active() => !operation.isCancelled && _queueAutoProbe != null;
      _queueAutoProbe = (item) {
        if (!seen.add(item.key)) return;
        probes.withResource(() async {
          if (!active()) return;
          final probe = await ensureCandidatePlayable(
            item,
            episodeIndex: _episode,
            preferredLine: 1,
            automatic: true,
          );
          if (!active() || !probe.isInstantPlayable) return;
          _matched = true;
          _stopBackgroundWork();
          rememberMatch(item);
          onMatchFound?.call(probe.data!);
        }).ignore();
      };
      final item = MatchMemoryService.read(bgmId: _bgmId, title: title);
      if (item != null &&
          _progressing.contains(item.source) &&
          matcher.score(item).shouldProbeImmediately) {
        _queueAutoProbe!(item);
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

    await probes?.close();
    if (!_alive(runId)) return;
    final noMatch = _queueAutoProbe != null;
    _queueAutoProbe = null;
    if (noMatch) {
      MatchMemoryService.remove(bgmId: _bgmId, title: title).ignore();
    }
    _finishRun(runId, noMatch: noMatch);
  }

  void _finishRun(int runId, {required bool noMatch}) {
    if (!_alive(runId)) return;
    _searching = false;
    _notify();
    if (noMatch && _alive(runId)) onMatchFailed?.call();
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
    _nextSwitchProbe = 0;
    _operation.cancel();
    if (!_disposed) _operation = SourceOperation();
    _queueAutoProbe = null;
    _progressing.clear();
    for (final probe in _resolving.keys) {
      probe._automatic = false;
      probe.future = null;
      if (probe.status != SourceProbeStatus.resolving) continue;
      if (probe.data == null) _catalogs.remove(probe.item.key);
      probe.status = SourceProbeStatus.pending;
      _groups = null;
    }
    _resolving.clear();
    _probes.removeWhere((key, _) => key.$2 != _probeSelection);
  }

  /// Drops every result and probe of the previous search.
  void _clearSession() {
    _visible.clear();
    _playbackCandidates.clear();
    _sourceCounts.clear();
    _errors.clear();
    _finished = 0;
    sources = const [];
    _catalogs.clear();
    _resetProbes();
  }

  void _resetProbes([_ProbeSelection? selection]) {
    if (selection != null && selection == _probeSelection) return;
    _probeSelection = selection;
    // A fallback may still be using a probe or its shared catalog load.
    final inUse = {
      for (final p in _resolving.keys)
        if (p._automatic) p.item.key,
    };
    _probes.removeWhere((key, probe) {
      if (selection != null &&
          (key.$2 == selection ||
              (_resolving.containsKey(probe) && inUse.contains(key.$1)))) {
        return false;
      }
      final operation = _resolving.remove(probe);
      if (operation != null) {
        operation.cancel();
        probe.future = null;
        if (probe.data == null) _catalogs.remove(key.$1);
      }
      return true;
    });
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
          final candidates = scores
              .takeWhile((s) => s.shouldProbeImmediately)
              .toList(growable: false);
          if (candidates.isNotEmpty) _playbackCandidates.add(candidates);
          for (final score in candidates) {
            _queueAutoProbe?.call(score.candidate);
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
      search.cancel();
    }
  }

  /// Tries the current catalog first, then each matching catalog in score order.
  Stream<(PlaybackRequest, SourceSearchResult?)> remainingPlaybackRoutes(
    PlaybackRequest current,
    Set<(String, String)> tried, {
    bool stayOnSource = false,
    bool Function()? isCurrent,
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
    if (_disposed || stayOnSource || isCurrent?.call() == false) return;
    final task = _searchTask ?? startSearch();
    final runId = _runId;
    bool active() => _alive(runId) && isCurrent?.call() != false;
    await task;
    if (!active()) return;
    final currentId = PlaybackRequest.seriesIdOf(current.metadata);
    // Each source is already ranked. Merge only as far as recovery needs.
    final heads = SplayTreeSet<Iterator<SourceMatchScore>>(
      (a, b) => SourceMatchEngine.compareScores(a.current, b.current),
    );
    for (final candidates in _playbackCandidates) {
      final it = candidates.iterator;
      if (it.moveNext()) heads.add(it);
    }
    while (heads.isNotEmpty && active()) {
      final it = heads.first;
      heads.remove(it);
      final item = it.current.candidate;
      if (it.moveNext()) heads.add(it);
      if (item.source == current.source && item.id == currentId) {
        continue;
      }
      try {
        final probe = await ensureCandidatePlayable(
          item,
          episodeIndex: episode,
          preferredLine: current.lineIndex ?? 1,
          automatic: true,
        );
        if (!active()) return;
        if (!probe.isInstantPlayable) continue;
        for (final route in routes(probe.data!)) {
          if (!active()) return;
          yield (route, item);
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

  /// Re-rank when the selection or results change. Probe completions continue
  /// at the next candidate in the same ranking.
  void updateSwitchRoutes({
    int episodeIndex = 0,
    int preferredLine = 1,
    String? currentSource,
    String? sourceFilter,
    bool probePending = true,
  }) {
    if (_disposed) return;
    final selection = (episodeIndex, preferredLine, targetEpisodeNumber);
    _resetProbes(selection);
    final key = (currentSource, sourceFilter);
    if (_rankingKey != key) {
      _ranked =
          [
            for (final score in _visible)
              if (sourceFilter == null ||
                  sourceFilter == score.candidate.source)
                _probeFor(score.candidate, selection)
                  ..score = score.scoreForCurrentSource(currentSource),
          ]..sort((a, b) {
            final byScore = b.score.compareTo(a.score);
            return byScore != 0 ? byScore : a.item.key.compareTo(b.item.key);
          });
      _rankingKey = key;
      _nextSwitchProbe = 0;
      _groups = null;
    }
    if (!probePending) return;
    var started = false;
    while (_resolving.length < _maxSwitchProbes &&
        _nextSwitchProbe < _ranked.length) {
      final candidate = _ranked[_nextSwitchProbe++];
      if (candidate.status != SourceProbeStatus.pending) continue;
      (candidate.future = _resolveProbe(candidate, false)).ignore();
      started = true;
    }
    if (started) _changed();
  }

  List<DirectSourceGroup> get switchRoutes {
    return _groups ??= () {
      final buckets = [
        for (final _ in SourceProbeStatus.values) <SourceProbeState>[],
      ];
      for (final probe in _ranked) {
        buckets[probe.status.index].add(probe);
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

  Future<SourceProbeState> ensureCandidatePlayable(
    SourceSearchResult item, {
    required int episodeIndex,
    required int preferredLine,
    bool automatic = false,
  }) {
    if (_disposed) throw StateError('Search controller is disposed');
    final selection = (episodeIndex, preferredLine, targetEpisodeNumber);
    if (!automatic || _probeSelection == null) _resetProbes(selection);
    final probe = _probeFor(item, selection);
    if (probe.isReady ||
        (automatic && probe.status == SourceProbeStatus.failed)) {
      return Future.value(probe);
    }
    if (automatic) probe._automatic = true;
    final pending = probe.future;
    if (pending != null) return pending;
    final task = probe.future = _resolveProbe(probe, automatic);
    _changed();
    return task;
  }

  SourceProbeState _probeFor(
    SourceSearchResult item,
    _ProbeSelection selection,
  ) => _probes.putIfAbsent((
    item.key,
    selection,
  ), () => SourceProbeState._(item, selection))..item = item;

  Future<SourceProbeState> _resolveProbe(
    SourceProbeState probe,
    bool raceMode,
  ) async {
    final operation = _resolving[probe] = SourceOperation(parent: _operation);
    probe.status = SourceProbeStatus.resolving;
    try {
      await operation.run(() async {
        final catalog = await _catalogFor(probe.item);
        SourceOperation.check();
        await probe._resolveMedia(
          catalog,
          _repository,
          number: probe._selection.$3,
          raceMode: raceMode,
        );
      });
    } catch (_) {
      if (operation.isCancelled) rethrow;
      probe
        ..status = SourceProbeStatus.failed
        ..data = null;
    } finally {
      operation.cancel();
      if (identical(_resolving[probe], operation)) {
        _resolving.remove(probe);
        if (probe._selection != _probeSelection) {
          _probes.remove((probe.item.key, probe._selection));
        }
        probe._automatic = false;
        probe.future = null;
        _changed();
      }
    }
    return probe;
  }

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
