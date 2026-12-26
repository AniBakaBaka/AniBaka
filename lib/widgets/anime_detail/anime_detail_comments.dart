import 'package:baka/api/bgm.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/utils/bgm_utils.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/common/app_network_image.dart';
import 'package:baka/widgets/common/refresh.dart';
import 'package:flutter/material.dart';

enum _PageState { more, loading, done, failed }

/// Each subject has its own list, including when returning to an earlier
/// subject while its first request is still pending.
class SubjectCommentsBuilder extends StatefulWidget {
  SubjectCommentsBuilder({required this.subjectId, required this.builder})
    : super(key: ValueKey(subjectId));

  final int subjectId;
  final Widget Function(BuildContext, SubjectCommentsState) builder;

  @override
  State<SubjectCommentsBuilder> createState() => SubjectCommentsState();
}

class SubjectCommentsState extends State<SubjectCommentsBuilder> {
  final items = <Map<String, dynamic>>[];
  int _total = 0;
  int get total => _total;
  bool get loading => _pageState == _PageState.loading;
  bool get failed => _pageState == _PageState.failed;
  bool get done => _pageState == _PageState.done;
  bool get canLoadMore => _pageState == _PageState.more;
  var _pageState = _PageState.more;

  @override
  void initState() {
    super.initState();
    loadNext();
  }

  Future<void> loadNext() async {
    if (loading || done) return;
    setState(() => _pageState = _PageState.loading);

    try {
      final page = await getBgmSubjectComments(
        widget.subjectId,
        offset: items.length,
      );
      if (!mounted) return;
      setState(() {
        items.addAll(page.comments);
        _total = page.total;
        _pageState = page.comments.isEmpty || items.length >= page.total
            ? _PageState.done
            : _PageState.more;
      });
    } catch (e) {
      if (!mounted) return;
      Log.w('Comment', '获取番剧评论失败: $e');
      setState(() => _pageState = _PageState.failed);
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, this);
}

class AnimeCommentsTab extends StatelessWidget {
  const AnimeCommentsTab({required this.subjectId, super.key});
  final int subjectId;

  @override
  Widget build(BuildContext context) {
    return SubjectCommentsBuilder(subjectId: subjectId, builder: _buildList);
  }

  Widget _buildList(BuildContext context, SubjectCommentsState page) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (approachesListEnd(notification) && page.canLoadMore) {
          page.loadNext();
        }
        return false;
      },
      child: CustomScrollView(
        key: PageStorageKey(subjectId),
        slivers: [
          if (page.loading && page.items.isEmpty)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator()),
              ),
            )
          else if (page.items.isEmpty && page.done)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(4, 24, 4, 0),
              sliver: SliverToBoxAdapter(
                child: Center(
                  child: Text(
                    '暂无评论',
                    style: TextStyle(
                      color: isDark ? Colors.white60 : Colors.black54,
                    ),
                  ),
                ),
              ),
            )
          else ...[
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              sliver: SliverList.builder(
                itemCount: page.items.length + (page.done ? 0 : 1),
                itemBuilder: (context, index) {
                  if (index >= page.items.length) {
                    return page.loading
                        ? const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: Center(
                              child: SizedBox(
                                width: 24,
                                height: 24,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                ),
                              ),
                            ),
                          )
                        : Center(
                            child: TextButton(
                              onPressed: page.loadNext,
                              child: Text(page.failed ? '加载失败，点击重试' : '加载更多'),
                            ),
                          );
                  }
                  return SubjectCommentCard(
                    comment: page.items[index],
                    isDark: isDark,
                    margin: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                  );
                },
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 16)),
          ],
        ],
      ),
    );
  }
}

/// 移动端评论列表与 TV 详情评价栏共用的短评卡片。
class SubjectCommentCard extends StatelessWidget {
  final Map<String, dynamic> comment;
  final bool isDark;
  final EdgeInsetsGeometry margin;
  final int? maxLines;
  final bool expandContent;

  const SubjectCommentCard({
    required this.comment,
    required this.isDark,
    this.margin = const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    this.maxLines,
    this.expandContent = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final user = comment['user'] as Map<String, dynamic>;
    final nickname = user['nickname'] as String;
    final avatarUrl =
        (user['avatar'] as Map<String, dynamic>)['medium'] as String;
    final content = (comment['comment'] as String).trim();
    final rate = comment['rate'] as int;
    final updatedAt = comment['updatedAt'] as int;
    final timeStr = updatedAt > 0
        ? DateTime.fromMillisecondsSinceEpoch(updatedAt * 1000).toRelativeTime()
        : '';
    final fgColor = isDark ? Colors.white : Colors.black;

    final body = content.isEmpty && !expandContent
        ? null
        : Text(
            content.isNotEmpty ? content : '仅给出了评分',
            maxLines: maxLines,
            overflow: maxLines == null ? null : TextOverflow.ellipsis,
            style: TextStyle(
              color: content.isNotEmpty
                  ? (isDark ? Colors.white70 : Colors.black87)
                  : (isDark ? Colors.white38 : Colors.black38),
              fontSize: 13,
              height: 1.5,
            ),
          );

    return Container(
      margin: margin,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : Colors.black.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.04),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: expandContent ? MainAxisSize.max : MainAxisSize.min,
        children: [
          Row(
            children: [
              UserAvatar(
                url: BgmUtils.bgmImageProxyUrl(avatarUrl, width: 96),
                size: 32,
                memCacheWidth: 96,
                backgroundColor: fgColor.withValues(alpha: 0.05),
                iconColor: fgColor.withValues(alpha: 0.24),
                fallbackIcon: Icons.person_rounded,
                iconSize: 18,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      nickname,
                      style: TextStyle(
                        color: isDark ? Colors.white : Colors.black87,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (timeStr.isNotEmpty)
                      Text(
                        timeStr,
                        style: TextStyle(
                          color: isDark ? Colors.white54 : Colors.black45,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
              ),
              if (rate > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: Colors.amber.withValues(alpha: 0.3),
                      width: 0.8,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.star_rounded,
                        color: Colors.amber,
                        size: 12,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        '$rate',
                        style: const TextStyle(
                          color: Colors.amber,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          if (body != null) ...[
            const SizedBox(height: 12),
            if (expandContent) Expanded(child: body) else body,
          ],
        ],
      ),
    );
  }
}
