import 'dart:async';
import 'dart:collection';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:pool/pool.dart';

import 'package:baka/models/bgm.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/matching/match_memory_service.dart';
import 'package:baka/services/matching/source_match_engine.dart';
import 'package:baka/services/matching/source_probe_pool.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/utils/json_values.dart';

final _reAliasSep = RegExp(r'\s+[/／]\s+|[、,，;；\n]');
final _reWhitespace = RegExp(r'\s+');

String _norm(String value) => value.toLowerCase().replaceAll(_reWhitespace, '');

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

  final String title;
  final Map<String, dynamic>? seedData;
  final bool autoMatchMode;
  final int _episode;
  final ValueChanged<PlaybackRequest>? onMatchFound;
  final VoidCallback? onMatchFailed;
  final SourceAdapterService _repository;

  late final int? _bgmId = seedData == null
      ? null
      : BgmInfo.fromData(seedData!).subjectId;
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
    final detail = seedData?['bgmDetailData'] as Map?;
    final seen = {_norm(title)};
    return [
      for (final name in [detail?['name_cn'], detail?['name']])
        if (trimmed(name) case final alias? when seen.add(_norm(alias))) alias,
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

  late final _probes = SourceProbePool(_repository, _seedMetadata, _notify);
  int? targetEpisodeNumber;

  ProbeTarget _target(int index, int line) =>
      (episodeIndex: index, preferredLine: line, number: targetEpisodeNumber);

  void Function(SourceSearchResult)? _queueAutoProbe;

  ({SourceSelection choice, Completer<bool> committed})? _manualSelection;
  SourceSelection? get selecting => _manualSelection?.choice;

  SourceOperation _operation = SourceOperation();
  Future<void>? _searchTask;
  bool _searching = false;
  bool _disposed = false;

  bool get isSearching => _searching;
  bool get isProbing => _probes.isProbing;
  Iterable<SourceSearchResult> get results =>
      _visible.map((score) => score.candidate);
  int resultCountFor(String source) => _sourceCounts[source] ?? 0;
  Set<String> get progressingSources => _progressing;
  int get finishedCount => _finished;
  List<String> get searchErrors => _errors;

  /// Returns rule-backed icon/site metadata for source tags and card headers.
  ({String iconUrl, String baseUrl})? sourceVisualFor(String sourceKey) {
    final config = _repository.catalog.sourceForKey(sourceKey);
    if (config == null) return null;
    return (iconUrl: config.iconUrl, baseUrl: config.baseUrl);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// A manual tap owns the playback decision until it succeeds, fails or the
  /// sheet closes. The shared media requests have their own lifetime.
  Future<void> selectManually(
    SourceProbeState origin, {
    required Future<Object?> closed,
    required bool Function(PlaybackRequest?) accept,
    int? lineIndex,
  }) async {
    if (_manualSelection != null || !_probes.owns(origin)) return;
    final decision = Completer<bool>();
    _manualSelection = (
      choice: (origin: origin, line: lineIndex),
      committed: decision,
    );
    var committed = false;
    try {
      _notify();
      final Future<PlaybackRequest?> resolution =
          lineIndex == null || lineIndex == origin.resolvedLineIndex
          ? _probes
                .resolve(origin.item, origin.target)
                .then((probe) => probe.data)
          : _operation.runChild(() => _probes.resolveLine(origin, lineIndex));
      final picked = resolution.then((request) {
        if (_manualSelection?.committed != decision ||
            !_probes.owns(origin) ||
            !accept(request)) {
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
    _stopBackgroundWork(clearResults: true);
    super.dispose();
  }

  Future<void> toggleAutoAlias(String alias) async {
    if (!activeAutoAliases.remove(alias)) activeAutoAliases.add(alias);
    await startSearch();
  }

  Future<bool> addManualAlias(String value) async {
    final seen = {
      _norm(title),
      for (final alias in manualAliases) _norm(alias),
    };
    final added = [
      for (final part in value.split(_reAliasSep))
        if (trimmed(part) case final alias? when seen.add(_norm(alias))) alias,
    ];
    if (added.isEmpty) return false;
    await _saveAliases([...manualAliases, ...added]);
    return true;
  }

  Future<void> removeManualAlias(String alias) async {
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
    _stopBackgroundWork(clearResults: true);
    final operation = _operation;
    _searching = true;
    _notify();

    try {
      await operation.wait(_repository.init());
    } on RequestCancelledException {
      return;
    } catch (_) {
      if (operation.isCancelled) return;
      _errors.add('搜索初始化失败');
      _finishRun(operation, noMatch: autoMatchMode);
      return;
    }
    if (operation.isCancelled) return;

    final sources = this.sources = [..._repository.catalog.searchSources];
    _progressing.addAll(sources.map((source) => source.key));
    final detail = seedData?['bgmDetailData'] as Map?;
    final matcher = SourceMatchEngine([
      title,
      ...manualAliases,
      ...automaticAliases,
    ], bgmEpisodeCount: toInt(detail?['eps'] ?? detail?['total_episodes']));
    final probes = autoMatchMode ? Pool(6) : null;
    if (probes != null) {
      final seen = <String>{};
      bool active() => !operation.isCancelled && _queueAutoProbe != null;
      _queueAutoProbe = (item) {
        if (!seen.add(item.key)) return;
        probes.withResource(() async {
          if (!active()) return;
          final probe = await _probes.resolve(
            item,
            _target(_episode, 1),
            automatic: true,
          );
          if (!active() || !probe.isInstantPlayable) return;
          _searching = false;
          _stopBackgroundWork();
          rememberMatch(item);
          _notify();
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
    if (operation.isCancelled) return;
    final noMatch = _queueAutoProbe != null;
    _queueAutoProbe = null;
    if (noMatch) {
      MatchMemoryService.remove(bgmId: _bgmId, title: title).ignore();
    }
    _finishRun(operation, noMatch: noMatch);
  }

  void _finishRun(SourceOperation operation, {required bool noMatch}) {
    _searching = false;
    _notify();
    if (noMatch && !operation.isCancelled) onMatchFailed?.call();
  }

  /// Cancels searches and probes; unfinished probes return to pending so a
  /// manual pick can restart them.
  void _stopBackgroundWork({bool clearResults = false}) {
    _operation.cancel();
    if (!_disposed) _operation = SourceOperation();
    _queueAutoProbe = null;
    _progressing.clear();
    _probes.stop(clearResults: clearResults);
    if (!clearResults) return;
    _visible.clear();
    _playbackCandidates.clear();
    _sourceCounts.clear();
    _errors.clear();
    _finished = 0;
    sources = const [];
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
    Future<List<SourceMatchScore>?> load(String keyword) async {
      try {
        final rows = await search.run(
          () => _repository.search(source.key, keyword, enhanceWithBgm: false),
        );
        final scores = matcher.rank(rows);
        return scores.isEmpty ? null : scores;
      } on RequestCancelledException {
        return null;
      } catch (_) {
        failures++;
        return null;
      }
    }

    try {
      // The first two keywords race; the rest are tried only after both miss.
      var scores = keywords.length == 1
          ? await load(keywords.first)
          : await firstHit(load(keywords[0]), load(keywords[1]));
      for (var i = 2; scores == null && i < keywords.length; i++) {
        if (search.isCancelled) break;
        scores = await load(keywords[i]);
      }
      if (operation.isCancelled) return;
      if (scores != null) {
        _probes.invalidateRanking();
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
        }
        final candidates = scores
            .takeWhile((s) => s.shouldProbeImmediately)
            .toList(growable: false);
        if (candidates.isNotEmpty) _playbackCandidates.add(candidates);
        for (final score in candidates) {
          _queueAutoProbe?.call(score.candidate);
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
    final (:episodeIndex, :lineIndex) = current.selection;
    Iterable<PlaybackRequest> routes(PlaybackRequest catalog) sync* {
      final selected = catalog.selection;
      final entry = catalog.episodeAt(selected.episodeIndex);
      if (entry == null) return;
      for (final line in entry.distinctLineIndexes(selected.lineIndex)) {
        if (tried.add((catalog.source, entry.lineAt(line)!))) {
          yield catalog.copyWith(
            episodeIndex: selected.episodeIndex,
            lineIndex: line,
          );
        }
      }
    }

    for (final route in routes(current)) {
      yield (route, null);
    }
    if (_operation.isCancelled || stayOnSource || isCurrent?.call() == false) {
      return;
    }
    final task = _searchTask ?? startSearch();
    final operation = _operation;
    bool active() => !operation.isCancelled && isCurrent?.call() != false;
    await task;
    if (!active()) return;
    final currentId = PlaybackRequest.seriesIdOf(current.metadata);
    // Each source is already ranked. Merge only as far as recovery needs.
    final heads = HeapPriorityQueue<Iterator<SourceMatchScore>>(
      (a, b) => SourceMatchEngine.compareScores(a.current, b.current),
    );
    for (final candidates in _playbackCandidates) {
      final it = candidates.iterator;
      if (it.moveNext()) heads.add(it);
    }
    while (heads.isNotEmpty && active()) {
      final it = heads.removeFirst();
      final item = it.current.candidate;
      if (it.moveNext()) heads.add(it);
      if (item.source == current.source && item.id == currentId) {
        continue;
      }
      final SourceProbeState probe;
      try {
        probe = await _probes.resolve(
          item,
          _target(episodeIndex, lineIndex),
          automatic: true,
        );
      } on RequestCancelledException {
        if (!active()) return;
        continue;
      }
      if (!active()) return;
      if (!probe.isInstantPlayable) continue;
      for (final route in routes(probe.data!)) {
        if (!active()) return;
        yield (route, item);
      }
    }
  }

  void rememberMatch(SourceSearchResult item) =>
      MatchMemoryService.writeSuccess(
        item,
        bgmId: _bgmId,
        title: title,
      ).ignore();

  void updateSwitchRoutes({
    int episodeIndex = 0,
    int preferredLine = 1,
    String? currentSource,
    String? sourceFilter,
  }) {
    if (_disposed) return;
    _probes.updateSwitchRoutes(
      _visible,
      _target(episodeIndex, preferredLine),
      currentSource: currentSource,
      sourceFilter: sourceFilter,
      probePending: _manualSelection == null,
    );
  }

  List<DirectSourceGroup> get switchRoutes => _probes.switchRoutes;
}
