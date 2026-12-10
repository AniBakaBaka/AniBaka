import 'dart:collection';

import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/utils/json_values.dart';

typedef EpisodeSelection = ({int episodeIndex, int lineIndex});

typedef PlaybackMedia = ({String url, Map<String, String> httpHeaders});

/// Shared handoff between matching, navigation and a playback session.
/// Each consumer owns its selection; immutable catalogs are shared. Legacy
/// fields are decoded only at the old page boundary, never written back.
class PlaybackRequest {
  PlaybackRequest({
    required this.source,
    this.episodes = const [],
    this.sourceNames,
    this.episodeIndex,
    this.lineIndex,
    this.prefetched,
    this.httpHeaders,
    Map<String, dynamic> metadata = const {},
  }) : metadata = Map.unmodifiable(metadata);

  PlaybackRequest.fromMap(
    Map data, {
    String? source,
    Map<String, dynamic>? metadataUpdates,
  }) : source = source ?? data['source'] as String? ?? '',
       episodes = PlaybackEpisodeCatalog.episodesOf(data),
       episodeIndex = data['currPlayIndex'] as int?,
       lineIndex = data['currUrl'] as int?,
       sourceNames = (data['sourceNames'] as List?)?.cast<String>(),
       prefetched = data['_prefetchedPlayback'] as PrefetchedMedia?,
       httpHeaders = (data['httpHeaders'] as Map?)?.cast<String, String>(),
       metadata = UnmodifiableMapView({
         for (final key in data.keys.cast<String>())
           if (!_typedKeys.contains(key)) key: data[key],
         ...?metadataUpdates,
       });

  /// Older cloud history stored a Bangumi ID in `id` without a source marker.
  /// It must be matched to a source instead of being queried as a site post.
  factory PlaybackRequest.fromHistory(
    Map data, {
    int? bgmId,
    bool resumeNextEpisode = false,
  }) {
    return PlaybackRequest.fromMap(
        data,
        source: historySource(data),
        metadataUpdates: {
          'bgmId': ?bgmId,
          if (resumeNextEpisode) 'resumeNextEpisode': true,
        },
      )
      ..episodeIndex = toInt(data['index'])
      ..lineIndex = toInt(data['url']);
  }

  static String historySource(Map data) {
    final source = (data['source'] as String? ?? '').trim();
    final bgmId = toInt(data['bgmId']) ?? 0;
    return source.isEmpty && bgmId > 0 && toInt(data['id']) == bgmId
        ? 'bgm'
        : source;
  }

  static const _typedKeys = {
    'source',
    'videos',
    'videoList',
    'sourceNames',
    'currPlayIndex',
    'currUrl',
    '_prefetchedPlayback',
    'httpHeaders',
  };

  final Map<String, dynamic> metadata;
  final List<PlaybackEpisode> episodes;
  final List<String>? sourceNames;
  int? episodeIndex;
  int? lineIndex;
  PrefetchedMedia? prefetched;
  final String source;
  final Map<String, String>? httpHeaders;
  EpisodeNumbering get numbering => EpisodeNumbering.forEpisodes(episodes);
  PlaybackEpisode? episodeAt(int index) =>
      index >= 0 && index < episodes.length ? episodes[index] : null;

  EpisodeSelection get selection =>
      (episodeIndex: episodeIndex ?? 0, lineIndex: lineIndex ?? 1);

  /// Keep the requested indexes until a catalog arrives. In a known catalog,
  /// use the preferred playable line or the first available one.
  EpisodeSelection selectionFor(int episode, [int? line]) {
    final preferred = line ?? selection.lineIndex;
    if (episodes.isEmpty) {
      return (
        episodeIndex: episode < 0 ? 0 : episode,
        lineIndex: preferred < 1 ? 1 : preferred,
      );
    }
    final index = episode.clamp(0, episodes.length - 1);
    return (
      episodeIndex: index,
      lineIndex: episodes[index].playableLine(preferred) ?? 1,
    );
  }

  void select(int episode, [int? line]) {
    final next = selectionFor(episode, line);
    episodeIndex = next.episodeIndex;
    lineIndex = next.lineIndex;
    if (cachedMediaAt(next.episodeIndex, next.lineIndex) == null) {
      prefetched = null;
    }
  }

  List<int> lineIndexesAt(int index) =>
      episodeAt(index)?.availableLineIndexes.toList(growable: false) ??
      const [];

  Object? get contentId => metadata['seriesId'] ?? metadata['id'];
  static String? seriesIdOf(Map data) =>
      trimmed(data['seriesId']) ??
      trimmed(data['seriesUrl']) ??
      trimmed(data['id']);

  bool selectsSameLine(PlaybackRequest other) {
    final id = seriesIdOf(metadata);
    return id != null &&
        source == other.source &&
        id == seriesIdOf(other.metadata) &&
        selection == other.selection;
  }

  String get title => metadata['title'] as String? ?? '';
  String? lineNameAt(int line) {
    final names = sourceNames;
    return names != null && line > 0 && line <= names.length
        ? trimmed(names[line - 1])
        : null;
  }

  String get downloadTaskPrefix =>
      source.isEmpty ? '${metadata['id']}_' : '${source}_${metadata['id']}_';

  PlaybackMedia? cachedMediaAt(int episode, int line) {
    final cached = prefetched;
    if (cached == null ||
        cached.source != source ||
        cached.episodeIndex != episode ||
        cached.lineIndex != line ||
        cached.episodeId != (episodeAt(episode)?.lineAt(line) ?? '') ||
        cached.media.url.isEmpty) {
      return null;
    }
    final age = DateTime.now().millisecondsSinceEpoch - cached.resolvedAt;
    return age >= 0 && age <= const Duration(minutes: 10).inMilliseconds
        ? cached.media
        : null;
  }

  /// Metadata updates merge once; a selection-only copy shares its metadata.
  PlaybackRequest copyWith({
    List<PlaybackEpisode>? episodes,
    List<String>? sourceNames,
    int? episodeIndex,
    int? lineIndex,
    Map<String, dynamic>? metadataUpdates,
  }) => PlaybackRequest._(
    source,
    episodes ?? this.episodes,
    sourceNames ?? this.sourceNames,
    episodeIndex ?? this.episodeIndex,
    lineIndex ?? this.lineIndex,
    prefetched,
    httpHeaders,
    metadataUpdates == null || metadataUpdates.isEmpty
        ? metadata
        : UnmodifiableMapView({...metadata, ...metadataUpdates}),
  );

  PlaybackRequest._(
    this.source,
    this.episodes,
    this.sourceNames,
    this.episodeIndex,
    this.lineIndex,
    this.prefetched,
    this.httpHeaders,
    this.metadata,
  );

  void storePrefetched({
    required int episodeIndex,
    required int lineIndex,
    required String episodeId,
    required PlaybackMedia media,
  }) {
    prefetched = (
      source: source,
      episodeIndex: episodeIndex,
      lineIndex: lineIndex,
      episodeId: episodeId,
      media: media,
      resolvedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }
}

typedef PrefetchedMedia = ({
  String source,
  String episodeId,
  int episodeIndex,
  int lineIndex,
  int resolvedAt,
  PlaybackMedia media,
});
