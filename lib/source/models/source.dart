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
    final prefix = <_EpisodeSlot>[];
    Map<int, _EpisodeSlot>? sparse;
    for (var line = 0; line < sources.length; line++) {
      final episodes = sources[line].episodes;
      for (var i = 0; i < episodes.length; i++) {
        final episode = episodes[i];
        if (episode.episodeId.isEmpty) continue;
        final index = episode.episode >= 0 ? episode.episode : i;
        final _EpisodeSlot slot;
        if (index < prefix.length) {
          slot = prefix[index];
        } else if (index == prefix.length && sparse == null) {
          slot = _EpisodeSlot(line, sources.length);
          prefix.add(slot);
        } else {
          // Freeze the contiguous prefix at the first gap. Large episode
          // numbers then cost one occupied slot each.
          slot = (sparse ??= {}).putIfAbsent(
            index,
            () => _EpisodeSlot(line, sources.length),
          );
        }
        slot.lines[line] = episode.episodeId;
        // The line that introduced an episode owns its title.
        if (slot.owner == line) slot.title = episode.name;
      }
    }
    if (prefix.isEmpty && sparse == null) return empty;
    final indexes = sparse?.keys.toList()?..sort();
    return PlaybackCatalog(
      episodes: [
        for (final slot in prefix) slot.toEpisode(),
        if (indexes != null)
          for (final index in indexes) sparse![index]!.toEpisode(),
      ],
      sourceNames: [
        for (var i = 0; i < sources.length; i++)
          sources[i].sourceName ?? '线路${i + 1}',
      ],
    );
  }
}

class _EpisodeSlot {
  _EpisodeSlot(this.owner, int lineCount) : lines = List.filled(lineCount, '');

  final int owner;
  final List<String> lines;
  String title = '';

  PlaybackEpisode toEpisode() => PlaybackEpisode(title: title, lines: lines);
}
