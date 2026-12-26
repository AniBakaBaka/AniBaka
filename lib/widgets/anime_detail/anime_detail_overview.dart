import 'package:baka/app/page_routes.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/anime_detail_view_data.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/anime_detail/score_distribution_chart.dart';
import 'package:baka/widgets/common/app_network_image.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher_string.dart';

extension GalleryAvailability on AnimeDetailViewData {
  bool get hasGallery => backdrops.isNotEmpty || posters.isNotEmpty;
}

/// 手机用底部面板，宽屏与电视用阅读窗口，遥控器上下键可以翻页。
Future<void> showDetailDialog(BuildContext context, Widget child) {
  final size = MediaQuery.sizeOf(context);
  if (!Instances.isTV && size.width < 600) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: BoxConstraints(maxHeight: size.height * .9),
      builder: (_) => SafeArea(top: false, child: child),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (dialog) {
      final tv = Instances.isTV;
      final scroll = PrimaryScrollController.of(dialog);
      KeyEventResult onKey(KeyEvent event) {
        if (event is KeyUpEvent || !scroll.hasClients) {
          return KeyEventResult.ignored;
        }
        final direction = switch (event.logicalKey) {
          LogicalKeyboardKey.arrowUp => -1,
          LogicalKeyboardKey.arrowDown => 1,
          _ => 0,
        };
        final position = scroll.position;
        final target =
            (position.pixels + direction * position.viewportDimension * .7)
                .clamp(0.0, position.maxScrollExtent);
        if (target == position.pixels) return KeyEventResult.ignored;
        if (MediaQuery.disableAnimationsOf(dialog)) {
          scroll.jumpTo(target);
        } else {
          scroll.animateTo(
            target,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          );
        }
        return KeyEventResult.handled;
      }

      return Dialog(
        insetPadding: EdgeInsets.all(tv ? 36 : 20),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: tv ? 880 : 680, maxHeight: 680),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: tv
                      ? TvFocusable(
                          autofocus: true,
                          customKeyHandler: onKey,
                          onPressed: () => Navigator.pop(dialog),
                          child: const Padding(
                            padding: EdgeInsets.all(8),
                            child: Icon(
                              Icons.close_rounded,
                              semanticLabel: '关闭',
                            ),
                          ),
                        )
                      : const CloseButton(),
                ),
              ),
              Flexible(child: child),
            ],
          ),
        ),
      );
    },
  );
}

class DetailOverview extends StatelessWidget {
  const DetailOverview(this.detail, {super.key});
  final AnimeDetailViewData detail;

  @override
  Widget build(BuildContext context) {
    final story = DetailStory(detail);
    final panel = DetailFacts(detail);
    final entering = ContainerPageTransitionsBuilder.isEntering(context);
    return LayoutBuilder(
      builder: (context, box) {
        final split = box.maxWidth >= 760;
        return SingleChildScrollView(
          primary: true,
          padding: EdgeInsets.fromLTRB(
            split ? 24 : 16,
            20,
            split ? 24 : 16,
            32,
          ),
          child: split && panel.hasData
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 36,
                  children: [
                    Expanded(flex: 3, child: story),
                    Expanded(flex: 2, child: panel),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 20,
                  children: [story, if (!entering && panel.hasData) panel],
                ),
        );
      },
    );
  }
}

class DetailFacts extends StatelessWidget {
  const DetailFacts(
    this.detail, {
    this.compact = false,
    this.embedded = false,
    super.key,
  });
  final AnimeDetailViewData detail;
  final bool compact;
  final bool embedded;

  bool get hasStats =>
      detail.collectCount + detail.doingCount + detail.wishCount > 0;
  bool get hasData =>
      hasStats ||
      detail.hasScoreDistribution ||
      detail.infobox.isNotEmpty ||
      detail.updateTime != null;

  @override
  Widget build(BuildContext context) {
    if (!hasData) return const SizedBox.shrink();
    final tv = Instances.isTV;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final format = MaterialLocalizations.of(context).formatDecimal;
    final stats = [
      (detail.collectCount, '收藏'),
      (detail.doingCount, '在看'),
      (detail.wishCount, '想看'),
    ];
    final style = TextStyle(
      fontSize: tv ? 18 : (compact ? 13 : 15),
      height: compact ? 1.55 : 1.7,
      color: colors.onSurface,
    );
    Widget heading(String title) => Text(
      title,
      style: TextStyle(
        fontWeight: FontWeight.w800,
        fontSize: tv ? 22 : (compact ? 15 : 18),
      ),
    );
    final facts = <Widget>[
      if (detail.hasScoreDistribution || hasStats) ...[
        heading('评分与收藏'),
        if (detail.hasScoreDistribution)
          ScoreDistributionChart(
            counts: detail.scoreDistribution,
            barHeight: compact ? 44 : 52,
          ),
        if (hasStats)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final (count, label) in stats)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      format(count),
                      style:
                          (compact
                                  ? theme.textTheme.titleSmall
                                  : theme.textTheme.titleMedium)
                              ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: compact ? 11.5 : null,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
            ],
          ),
      ],
      if (detail.infobox.isNotEmpty || detail.updateTime != null) ...[
        heading('基本信息'),
        if (detail.updateTime case final time?)
          _fact('更新时间', formatDate(time), style),
        for (final item in detail.infobox)
          _fact(item['key'].toString(), _format(item['value']), style),
      ],
    ];
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: compact ? 12 : 14,
      children: facts,
    );
    if (embedded) {
      return Padding(padding: const EdgeInsets.all(14), child: content);
    }
    return Container(
      padding: EdgeInsets.all(compact ? 14 : 16),
      decoration: BoxDecoration(
        color: compact
            ? colors.surface.withValues(alpha: isDark ? .72 : .82)
            : colors.surface,
        borderRadius: BorderRadius.circular(compact ? 16 : 18),
        border: compact
            ? Border.all(
                color: colors.onSurface.withValues(alpha: isDark ? .08 : .07),
              )
            : null,
      ),
      child: content,
    );
  }

  Widget _fact(String key, String value, TextStyle style) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 12,
    children: [
      Expanded(
        flex: 1,
        child: Text(
          key,
          style: style.copyWith(color: style.color?.withValues(alpha: .67)),
        ),
      ),
      Expanded(flex: 2, child: Text(value, style: style)),
    ],
  );

  String _format(dynamic value) => value is List
      ? value.map((v) => v is Map ? v['v'] : v).whereType<String>().join('、')
      : value?.toString() ?? '';
}

class DetailStory extends StatelessWidget {
  const DetailStory(
    this.detail, {
    this.preview = false,
    this.leading,
    super.key,
  });
  final AnimeDetailViewData detail;
  final bool preview;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final tv = Instances.isTV;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final tags = detail.tags;
    final links = _links();
    final abbreviated =
        preview &&
        (detail.summary.length > 110 ||
            detail.summary.split('\n').length > 3 ||
            tags.length > 8);
    final style = TextStyle(
      fontSize: tv ? 18 : (preview ? 14 : 15),
      height: preview ? 1.65 : 1.7,
      color: colors.onSurface.withValues(alpha: preview ? .88 : 1),
    );
    Widget heading(String title) => Text(
      title,
      style: TextStyle(fontWeight: FontWeight.w800, fontSize: tv ? 22 : 18),
    );
    Widget previewChip({
      required IconData icon,
      required String label,
      required VoidCallback onTap,
      bool accent = false,
    }) {
      final fg = accent
          ? colors.primary
          : colors.onSurface.withValues(alpha: .86);
      final bg = accent
          ? colors.primary.withValues(alpha: isDark ? .16 : .10)
          : colors.surface.withValues(alpha: isDark ? .48 : .68);
      final border = accent
          ? colors.primary.withValues(alpha: .32)
          : colors.onSurface.withValues(alpha: isDark ? .10 : .08);
      final shape = RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: border),
      );
      return Material(
        color: bg,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                Icon(icon, size: 13.5, color: fg),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final summaryWidget = abbreviated
        ? Text(
            detail.summary,
            style: style,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
          )
        : tv || ContainerPageTransitionsBuilder.isEntering(context)
        ? Text(detail.summary, style: style)
        : SelectableText(detail.summary, style: style);
    final tagsWidget = tags.isEmpty
        ? null
        : Wrap(
            spacing: preview ? 6 : 8,
            runSpacing: preview ? 6 : 8,
            children: [
              for (final tag in abbreviated ? tags.take(8) : tags)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: preview
                        ? colors.surface.withValues(alpha: isDark ? .48 : .68)
                        : colors.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(preview ? 7 : 8),
                    border: preview
                        ? Border.all(
                            color: colors.onSurface.withValues(
                              alpha: isDark ? .10 : .08,
                            ),
                          )
                        : null,
                  ),
                  child: Padding(
                    padding: preview
                        ? const EdgeInsets.symmetric(horizontal: 9, vertical: 4)
                        : const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                    child: Text(
                      tag,
                      style: TextStyle(fontSize: tv ? 16 : (preview ? 12 : 13)),
                    ),
                  ),
                ),
            ],
          );
    final linksWidget = (links.isEmpty && !abbreviated)
        ? null
        : Wrap(
            spacing: preview ? 8 : 10,
            runSpacing: 8,
            children: [
              if (abbreviated)
                previewChip(
                  icon: Icons.notes_rounded,
                  label: '完整简介',
                  accent: true,
                  onTap: () => showDetailDialog(
                    context,
                    SingleChildScrollView(
                      primary: true,
                      padding: const EdgeInsets.all(24),
                      child: DetailStory(detail),
                    ),
                  ),
                ),
              for (final (label, url) in links)
                if (tv)
                  TvFocusableChip(
                    label: label,
                    icon: Icons.open_in_new_rounded,
                    onPressed: () => _open(url),
                  )
                else if (preview)
                  previewChip(
                    icon: Icons.open_in_new_rounded,
                    label: label,
                    onTap: () => _open(url),
                  )
                else
                  OutlinedButton.icon(
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    onPressed: () => _open(url),
                    label: Text(label),
                  ),
            ],
          );

    if (preview && leading != null) {
      final hasFooter = tagsWidget != null || linksWidget != null;
      return Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 14,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [leading!, summaryWidget],
          ),
          if (hasFooter)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [?tagsWidget, ?linksWidget],
            ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: preview ? 10 : 12,
      children: [
        if (!preview) heading('剧情简介'),
        summaryWidget,
        ?tagsWidget,
        ?linksWidget,
      ],
    );
  }

  List<(String, String)> _links() {
    final imdb = detail.imdbId;
    return [
      if ((detail.bgmId ?? 0) > 0)
        ('Bangumi', 'https://bgm.tv/subject/${detail.bgmId}'),
      if (imdb != null)
        (
          'IMDb',
          'https://www.imdb.com/title/${imdb.startsWith('tt') ? imdb : 'tt$imdb'}/',
        ),
      if ((detail.tmdbId ?? 0) > 0)
        ('TMDB', 'https://www.themoviedb.org/tv/${detail.tmdbId}'),
      if (detail.tvdbId != null)
        ('TVDB', 'https://thetvdb.com/dereferer/series/${detail.tvdbId}'),
    ];
  }

  Future<void> _open(String url) async {
    try {
      if (await launchUrlString(url, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {
      // 部分电视没有可处理链接的浏览器。
    }
    showSnackBar('无法打开外部链接', isError: true);
  }
}

class DetailGallery extends StatelessWidget {
  const DetailGallery(this.detail, {super.key});
  final AnimeDetailViewData detail;

  @override
  Widget build(BuildContext context) {
    final tv = Instances.isTV;
    final groups = [
      if (detail.backdrops.isNotEmpty) ('剧照', detail.backdrops, 16 / 9),
      if (detail.posters.isNotEmpty) ('海报', detail.posters, 2 / 3),
    ];
    Widget tile(String url) {
      final image = AppNetworkImage(
        imageUrl: url,
        borderRadius: BorderRadius.circular(12),
        memCacheWidth: 720,
      );
      void preview() => showDialog<void>(
        context: context,
        barrierColor: Colors.black87,
        builder: (context) => Stack(
          fit: StackFit.expand,
          children: [
            InteractiveViewer(
              child: AppNetworkImage(
                imageUrl: url,
                fit: BoxFit.contain,
                memCacheWidth: 1920,
              ),
            ),
            SafeArea(
              child: Align(
                alignment: Alignment.topRight,
                child: IconButton.filledTonal(
                  autofocus: true,
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ),
            ),
          ],
        ),
      );
      return tv
          ? TvFocusable(onPressed: preview, child: image)
          : InkWell(
              onTap: preview,
              borderRadius: BorderRadius.circular(12),
              child: image,
            );
    }

    if (tv) {
      final items = [
        for (final (_, urls, ratio) in groups)
          for (final url in urls) (url, ratio),
      ];
      return SizedBox(
        height: 210,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 10),
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 16),
          itemBuilder: (_, i) =>
              AspectRatio(aspectRatio: items[i].$2, child: tile(items[i].$1)),
        ),
      );
    }
    return CustomScrollView(
      slivers: [
        for (final (title, urls, ratio) in groups) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: ratio > 1 ? 460 : 200,
                childAspectRatio: ratio,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              itemCount: urls.length,
              itemBuilder: (_, i) => tile(urls[i]),
            ),
          ),
        ],
      ],
    );
  }
}
