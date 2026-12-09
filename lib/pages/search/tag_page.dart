import 'package:baka/api/bgm.dart';
import 'package:baka/api/post.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:baka/widgets/common/refresh.dart';
import 'package:flutter/material.dart';

class TagPage extends StatefulWidget {
  const TagPage(this.tag, this.uid, {super.key});

  final String tag;
  final int uid;

  @override
  State<TagPage> createState() => _TagPageState();
}

class _TagPageState extends State<TagPage> {
  final _items = FilteredPages<Map<String, dynamic>>(ContentFilter.isNsfw);
  int? _nextPage = 1;

  Future<bool> _load({bool refresh = false}) async {
    const pageSize = 15;
    final page = refresh ? 1 : _nextPage;
    if (page == null || (widget.tag.isEmpty && widget.uid == 0)) return false;
    try {
      final byTag = widget.tag.isNotEmpty;
      final raw = byTag
          ? await searchBgm(
              tags: [widget.tag],
              limit: pageSize,
              offset: (page - 1) * pageSize,
            )
          : await getPost('', '', page, pageSize, uid: widget.uid);
      if (!mounted) return false;
      _items.addPage(
        byTag
            ? [
                for (final subject in raw.map(BgmInfo.fromJson))
                  if (subject.displayTitle.isNotEmpty) subject.toSearchCard(),
              ]
            : raw,
        reset: page == 1,
      );
      _nextPage = raw.length == pageSize ? page + 1 : null;
      return _nextPage != null;
    } catch (error) {
      Log.w('Search', '加载条目失败: $error');
      return _nextPage != null;
    }
  }

  @override
  void dispose() {
    _items.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.tag.isEmpty ? '用户上传' : widget.tag)),
      body: RefreshWrapper(
        onRefresh: () => _load(refresh: true),
        onLoadMore: _load,
        child: ValueListenableBuilder(
          valueListenable: _items,
          builder: (context, items, _) => GridView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(10),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 0.58,
            ),
            addAutomaticKeepAlives: false,
            itemCount: items.length,
            itemBuilder: (context, index) {
              final item = items[index];
              return PostCard(
                item,
                onTap: widget.tag.isEmpty
                    ? null
                    : () => NavigationService.toPlayback(
                        context,
                        PlaybackRequest.fromMap(item),
                        autoMatch: false,
                      ),
              );
            },
          ),
        ),
      ),
    );
  }
}
