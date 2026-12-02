import 'package:baka/app/navigation.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/playback/continue_watching.dart';
import 'package:baka/services/playback/history_repository.dart';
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

  List<ContinueWatchingEntry> _entries() {
    final sorted = buildContinueWatching(
      historyRepository.getHistoryList().where(contentFilter.allows),
    );
    sorted.sort((a, b) {
      final aUpdated = _isUpdatedToday(a);
      final bUpdated = _isUpdatedToday(b);
      if (aUpdated != bUpdated) return aUpdated ? -1 : 1;
      return b.watchedAt.compareTo(a.watchedAt);
    });
    return sorted;
  }

  bool _isUpdatedToday(ContinueWatchingEntry entry) {
    final id = entry.bgmId;
    return id != null && todaySubjects.contains(id);
  }

  Widget _card(BuildContext context, ContinueWatchingEntry entry) {
    final record = entry.record;
    return MergeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(windowsPosterRadius),
        child: Stack(
          fit: StackFit.expand,
          children: [
            WindowsCard(
              data: {...record, 'subtitle': entry.episodeLabel},
              heroTag: ('continue', entry.key),
              image: buildCachedImage(record, posterWidth, cardHeight),
              tagText: _isUpdatedToday(entry) ? '今日更新' : '',
              scoreText: null,
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: LinearProgressIndicator(
                value: entry.progress,
                minHeight: 3,
              ),
            ),
            Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: () {
                  final request = PlaybackRequest.fromHistory(record).copyWith(
                    metadataUpdates: {'resumeNextEpisode': entry.isFinished},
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
