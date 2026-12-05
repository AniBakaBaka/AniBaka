import 'package:baka/app/navigation.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/models/anime_history_group.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/playback/history_repository.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/widgets/platform/windows/windows_post_card.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:baka/widgets/platform/windows/windows_home_widgets.dart';
import 'package:flutter/material.dart';

class WindowsContinueWatching extends StatelessWidget {
  const WindowsContinueWatching({
    required this.gutter,
    this.todaySubjects = const {},
    super.key,
  });

  final double gutter;

  final Set<int> todaySubjects;

  static const double posterWidth = 148;
  static const double cardHeight = posterWidth * 1.5;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([historyRepository.revision, contentFilter]),
      builder: (context, _) {
        final entries = _entries();
        if (entries.isEmpty) {
          return const SliverToBoxAdapter(child: SizedBox.shrink());
        }
        return SliverPadding(
          padding: const EdgeInsets.only(top: 40),
          sliver: SliverToBoxAdapter(
            child: WindowsShelf(
              title: '继续观看',
              subtitle: '${entries.length} 部待续',
              gutter: gutter,
              height: cardHeight,
              itemCount: entries.length,
              itemBuilder: (context, index) {
                final entry = entries[index];
                return SizedBox(
                  width: posterWidth,
                  child: _card(context, entry),
                );
              },
            ),
          ),
        );
      },
    );
  }

  List<AnimeHistoryGroup> _entries() {
    final recent = groupAnimeHistory(
      contentFilter.visibleItems(historyRepository.getHistoryList()),
      include: (record) =>
          (toInt(record['index']) ?? -1) >= 0 &&
          (toInt(record['position']) ?? 0) >= 10000 &&
          (toInt(record['duration']) ?? 0) > 0,
    ).take(12);
    return [
      for (final group in recent)
        if (todaySubjects.contains(group.bgmId)) group,
      for (final group in recent)
        if (!todaySubjects.contains(group.bgmId)) group,
    ];
  }

  Widget _card(BuildContext context, AnimeHistoryGroup group) {
    final record = group.latest;
    final finished = record['isFinished'] == true;
    final number = toInt(record['episodeNumber'])?.toString().padLeft(2, '0');
    final subtitle = finished
        ? (number == null ? '上集已看完' : '第$number集已看完')
        : (number == null ? '继续观看' : '继续观看 $number');
    return MergeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(windowsPosterRadius),
        child: Stack(
          fit: StackFit.expand,
          children: [
            WindowsCard(
              title: record['title']?.toString() ?? '',
              subtitle: subtitle,
              heroTag: ('continue', group.bgmId ?? record),
              image: buildCachedImage(record, posterWidth, cardHeight),
              tagText: todaySubjects.contains(group.bgmId) ? '今日更新' : '',
              scoreText: null,
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: LinearProgressIndicator(
                value: (toInt(record['position'])! / toInt(record['duration'])!)
                    .clamp(0.0, 1.0),
                minHeight: 3,
              ),
            ),
            Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: () {
                  final request = PlaybackRequest.fromHistory(
                    record,
                    bgmId: group.bgmId,
                    resumeNextEpisode: finished,
                  );
                  NavigationService.toPlayback(
                    context,
                    request,
                    autoMatch: false,
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
