import 'dart:collection';

import 'package:baka/playback/domain/playback_episode.dart';

class Series {
  final String name;
  final String seriesId;
  String? description;
  String? image;
  int? bgmId;
  double? score;

  Series(
    this.seriesId,
    this.name, {
    this.description,
    this.image,
    this.bgmId,
    this.score,
  });
}

/// One parsed episode of a playback line.
class Episode {
  Episode(this.episodeId, this.episode, [this.episodeName]);

  final String episodeId;
  final int episode;
  final String? episodeName;

  String get name => episodeName ?? '第${episode + 1}集';
}

/// One playback line as produced by the parsers.
class Source {
  Source(this.episodes, [this.sourceName]);

  final List<Episode> episodes;
  final String? sourceName;
}

/// Player-facing episode catalog shared by source search, matching and player
/// services. Source parsers produce line-oriented [Source] values; this class
/// transposes them once and keeps the typed result for the rest of the flow.
class PlaybackCatalog {
  const PlaybackCatalog({required this.episodes, required this.sourceNames});

  static const empty = PlaybackCatalog(episodes: [], sourceNames: []);

  final List<PlaybackEpisode> episodes;
  final List<String> sourceNames;

  bool get isEmpty => episodes.isEmpty;

  String? episodeToken([String? preferred]) {
    for (final episode in episodes) {
      for (final token in episode.lines) {
        if (token.isNotEmpty && (preferred == null || token == preferred)) {
          return token;
        }
      }
    }
    return null;
  }

  factory PlaybackCatalog.fromSources(List<Source> sources) {
    final byNumber = SplayTreeMap<int, PlaybackEpisode>();
    // Earlier lines own the title. Within a line the last duplicate wins.
    for (var line = sources.length - 1; line >= 0; line--) {
      for (final (position, episode) in sources[line].episodes.indexed) {
        if (episode.episodeId.isEmpty) continue;
        final number = episode.episode >= 0 ? episode.episode : position;
        final lines =
            byNumber[number]?.lines ?? List.filled(sources.length, '');
        lines[line] = episode.episodeId;
        byNumber[number] = PlaybackEpisode(title: episode.name, lines: lines);
      }
    }
    if (byNumber.isEmpty) return empty;
    return PlaybackCatalog(
      episodes: byNumber.values.toList(),
      sourceNames: [
        for (var i = 0; i < sources.length; i++)
          sources[i].sourceName ?? '线路${i + 1}',
      ],
    );
  }
}
