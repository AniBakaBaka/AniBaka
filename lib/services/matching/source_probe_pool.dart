import 'package:collection/collection.dart';

import 'package:baka/core/app_storage.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/matching/source_match_engine.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:baka/utils/url_utils.dart';

/// Listing order, from a prefetched stream to an unavailable candidate.
enum SourceProbeStatus { direct, playable, resolving, pending, failed }

typedef ProbeTarget = ({int episodeIndex, int preferredLine, int? number});
typedef SourceSelection = ({SourceProbeState origin, int? line});

class SourceProbeState {
  SourceProbeState._(this._item, this.target);

  final ProbeTarget target;
  SourceSearchResult _item;
  bool _automatic = false;
  Future<SourceProbeState>? _future;
  SourceProbeStatus _status = SourceProbeStatus.pending;
  PlaybackRequest? _data;
  String? _routeKey;

  SourceSearchResult get item => _item;
  SourceProbeStatus get status => _status;
  PlaybackRequest? get data => _data;
  int? get episodeCount => data?.episodes.length ?? item.episodeCount;
  int? get resolvedLineIndex => data?.lineIndex;
  bool get isInstantPlayable => status == SourceProbeStatus.direct;
  bool get isReady => isInstantPlayable || status == SourceProbeStatus.playable;

  int _episodeIndex(PlaybackRequest catalog) {
    final number = target.number;
    return number != null && catalog.numbering.isUsable
        ? catalog.numbering.indexOfNumber(number) ?? -1
        : target.episodeIndex;
  }

  void _complete(PlaybackRequest request) {
    _data = request;
    _routeKey = _mediaKey(request);
    _status = request.prefetched != null
        ? SourceProbeStatus.direct
        : SourceProbeStatus.playable;
  }

  static String _mediaKey(PlaybackRequest request) {
    final url = request.prefetched?.media.url.trim() ?? '';
    if (isRemoteHttpUrl(url)) return url;
    final (:episodeIndex, :lineIndex) = request.selection;
    final token = request.episodeAt(episodeIndex)!.lineAt(lineIndex)!;
    return MediaTokenKind.classify(token) == MediaTokenKind.needsResolve
        ? '${request.source}|$token'
        : token;
  }
}

/// Candidates that resolved to the same media route.
class DirectSourceGroup {
  const DirectSourceGroup({required this.key, required this.origins});

  final String key;
  final List<SourceProbeState> origins;

  SourceProbeState get primary => origins.first;
  SourceProbeStatus get status => primary.status;
  bool get isInstantPlayable => primary.isInstantPlayable;
  bool get isShared => origins.any((o) => o.item.source != primary.item.source);
}

/// Owns catalog loads and media probes for one title. Manual switching and
/// automatic recovery can share a request without sharing their selections.
class SourceProbePool {
  SourceProbePool(this._repository, this._seedMetadata, this._notify);

  final SourceAdapterService _repository;
  final Map<String, dynamic> _seedMetadata;
  final void Function() _notify;
  static const _maxSwitchProbes = 4;

  /// Bounded LRU of loaded catalogs; also shares in-flight loads.
  final _catalogs = RequestCache<String, PlaybackRequest>(limit: 32);
  final _probes = <(String, ProbeTarget), SourceProbeState>{};
  final _resolving = <SourceProbeState, SourceOperation>{};
  ProbeTarget? _probeSelection;
  (String?, String?)? _rankingKey;
  int _nextSwitchProbe = 0;
  List<SourceProbeState> _ranked = const [];
  List<DirectSourceGroup>? _groups;

  bool get isProbing => _resolving.isNotEmpty;

  void invalidateRanking() => _rankingKey = null;

  /// A probe changed state: the switch grouping must be rebuilt.
  void _changed() {
    _groups = null;
    _notify();
  }

  bool owns(SourceProbeState probe) =>
      _probeSelection == probe.target &&
      identical(_probes[(probe.item.key, probe.target)], probe);

  void stop({required bool clearResults}) {
    _nextSwitchProbe = 0;
    for (final entry in _resolving.entries) {
      entry.value.cancel();
      final probe = entry.key;
      probe._automatic = false;
      probe._future = null;
      if (probe.status != SourceProbeStatus.resolving) continue;
      if (probe.data == null) _catalogs.remove(probe.item.key);
      probe._status = SourceProbeStatus.pending;
      _groups = null;
    }
    _resolving.clear();
    _probes.removeWhere((key, _) => key.$2 != _probeSelection);
    if (clearResults) {
      _catalogs.clear();
      _resetProbes();
    }
  }

  void _resetProbes([ProbeTarget? selection]) {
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
        probe._future = null;
        if (probe.data == null) _catalogs.remove(key.$1);
      }
      return true;
    });
    _rankingKey = null;
    _ranked = const [];
    _groups = null;
  }

  /// Re-rank when the selection or results change. Probe completions continue
  /// at the next candidate in the same ranking.
  void updateSwitchRoutes(
    Iterable<SourceMatchScore> scores,
    ProbeTarget selection, {
    required String? currentSource,
    required String? sourceFilter,
    required bool probePending,
  }) {
    _resetProbes(selection);
    final key = (currentSource, sourceFilter);
    if (_rankingKey != key) {
      final filtered = [
        for (final score in scores)
          if (sourceFilter == null || sourceFilter == score.candidate.source)
            score,
      ];
      if (currentSource != null) {
        filtered.sort(
          (a, b) => SourceMatchEngine.compareScores(
            a,
            b,
            currentSource: currentSource,
          ),
        );
      }
      _ranked = [
        for (final score in filtered) _probeFor(score.candidate, selection),
      ];
      _rankingKey = key;
      _nextSwitchProbe = 0;
      _groups = null;
    }
    if (!probePending) return;
    // Called while the sheet consumes a change. Only asynchronous completions
    // should notify it again.
    while (_resolving.length < _maxSwitchProbes &&
        _nextSwitchProbe < _ranked.length) {
      final candidate = _ranked[_nextSwitchProbe++];
      if (candidate.status != SourceProbeStatus.pending) continue;
      (candidate._future = _resolveProbe(candidate, false)).ignore();
      _groups = null;
    }
  }

  List<DirectSourceGroup> get switchRoutes {
    return _groups ??= () {
      final byStatus = _ranked.groupListsBy((probe) => probe.status);
      final grouped =
          [
            for (final status in SourceProbeStatus.values) ...?byStatus[status],
          ].groupListsBy(
            (probe) => probe._routeKey ?? 'candidate:${probe.item.key}',
          );
      return [
        for (final entry in grouped.entries)
          DirectSourceGroup(key: entry.key, origins: entry.value),
      ];
    }();
  }

  Future<SourceProbeState> resolve(
    SourceSearchResult item,
    ProbeTarget selection, {
    bool automatic = false,
  }) {
    if (!automatic || _probeSelection == null) _resetProbes(selection);
    final probe = _probeFor(item, selection);
    if (probe.isReady ||
        (automatic && probe.status == SourceProbeStatus.failed)) {
      return Future.value(probe);
    }
    if (automatic) probe._automatic = true;
    final pending = probe._future;
    if (pending != null) return pending;
    final task = probe._future = _resolveProbe(probe, automatic);
    _changed();
    return task;
  }

  SourceProbeState _probeFor(SourceSearchResult item, ProbeTarget selection) =>
      _probes.putIfAbsent((
        item.key,
        selection,
      ), () => SourceProbeState._(item, selection)).._item = item;

  Future<SourceProbeState> _resolveProbe(
    SourceProbeState probe,
    bool raceMode,
  ) async {
    final operation = _resolving[probe] = SourceOperation();
    probe._status = SourceProbeStatus.resolving;
    try {
      await operation.run(() async {
        final catalog = await _catalogFor(probe.item);
        SourceOperation.check();
        await _resolveMedia(probe, catalog, raceMode: raceMode);
      });
    } on RequestCancelledException {
      rethrow;
    } catch (_) {
      if (operation.isCancelled) rethrow;
      probe
        .._status = SourceProbeStatus.failed
        .._data = null;
    } finally {
      operation.cancel();
      if (identical(_resolving[probe], operation)) {
        _resolving.remove(probe);
        if (probe.target != _probeSelection) {
          _probes.remove((probe.item.key, probe.target));
        }
        probe._automatic = false;
        probe._future = null;
        _changed();
      }
    }
    return probe;
  }

  /// Different episode and line selections share the same catalog.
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

  Future<PlaybackRequest?> resolveLine(
    SourceProbeState origin,
    int line,
  ) async {
    try {
      final catalog = origin.data ?? await _catalogFor(origin.item);
      SourceOperation.check();
      return await _loadLine(catalog, origin._episodeIndex(catalog), line);
    } on RequestCancelledException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// Manual selection and background probes must attach the same token,
  /// headers and episode to the request handed to playback.
  Future<PlaybackRequest?> _loadLine(
    PlaybackRequest catalog,
    int episodeIndex,
    int lineIndex,
  ) async {
    final token = catalog.episodeAt(episodeIndex)?.lineAt(lineIndex);
    if (token == null) return null;
    final request = catalog.copyWith(
      episodeIndex: episodeIndex,
      lineIndex: lineIndex,
    );
    final media = await _repository.resolveLineMedia(catalog.source, token);
    SourceOperation.check();
    if (media.url.isEmpty) return null;
    return request..storePrefetched(
      episodeIndex: episodeIndex,
      lineIndex: lineIndex,
      episodeId: token,
      media: media,
    );
  }

  Future<void> _resolveMedia(
    SourceProbeState probe,
    PlaybackRequest catalog, {
    required bool raceMode,
  }) async {
    final index = probe._episodeIndex(catalog);
    final episode = catalog.episodeAt(index);
    if (episode == null) throw StateError('未找到目标剧集');
    final preferred = episode.playableLine(probe.target.preferredLine);
    if (preferred == null) throw StateError('目标剧集无可播放线路');
    probe._data = catalog.copyWith(episodeIndex: index, lineIndex: preferred);
    final lines = episode.distinctLineIndexes(preferred).iterator;
    final operation = SourceOperation.current!;

    Future<PlaybackRequest?> next() async {
      while (!operation.isCancelled && lines.moveNext()) {
        try {
          final request = await _loadLine(catalog, index, lines.current);
          if (request != null) return request;
        } on RequestCancelledException {
          return null;
        } catch (_) {
          // Another line may still be playable.
        }
      }
      return null;
    }

    final request = raceMode ? await firstHit(next(), next()) : await next();
    SourceOperation.check();
    if (request == null) throw StateError('无法解析播放地址');
    probe._complete(request);
  }
}
