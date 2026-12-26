import 'package:baka/models/anime_detail_view_data.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:baka/widgets/episode/episode_widgets.dart' show EpisodeStillBuilder, resolveEpisodeDisplayMeta;
import 'package:baka/widgets/source/source_search_style.dart';
import 'package:flutter/material.dart';

class SourceSearchHeader extends StatelessWidget {
  const SourceSearchHeader({
    required this.seed,
    required this.detail,
    required this.episode,
    required this.total,
    required this.style,
    this.cover,
    this.episodeTitle,
    super.key,
  });

  final Map<String, dynamic> seed;
  final AnimeDetailViewData? detail;
  final int episode;
  final int? total;
  final String? cover, episodeTitle;
  final SourceSearchStyle style;

  static final _ordinal = RegExp(
    r'^(?:第\s*|(?:episode|ep|e)\.?\s*)?(\d+)\s*(?:[集话話回]|(?=\s|$))\s*',
    caseSensitive: false,
  );

  Widget _episodeLine(BgmInfo bgm, Widget number) {
    final raw = trimmed(episodeTitle) ?? '';
    final prefix = _ordinal.firstMatch(raw);
    final name = prefix != null && int.tryParse(prefix[1]!) == episode
        ? trimmed(raw.substring(prefix.end))
        : trimmed(raw);
    Widget line(String? title) => Row(
      spacing: 7,
      children: [
        number,
        if (title != null)
          Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis)),
      ],
    );
    if (name != null) return line(name);
    return EpisodeStillBuilder(
      number: episode,
      bgmId: detail?.bgmId ?? bgm.subjectId,
      tmdbId: detail?.tmdbId ?? toInt(seed['tmdbId']),
      tvdbId: detail?.tvdbId ?? trimmed(seed['tvdbId']),
      builder: (_, still) => line(resolveEpisodeDisplayMeta(still: still).name),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = style;
    final wide = p.wide;
    final bgm = BgmInfo.fromData(seed);
    final data = seed['bgmDetailData'] as Map?;
    final bgmEntry = seed['source'] == 'bgm' ? seed : null;
    final image = cover ?? trimmed(detail?.coverUrl) ?? resolveCoverImage(seed, bgmInfo: bgm);
    final score = detail?.score ?? bgm.score;
    final rank =
        detail?.rank ??
        toInt((data?['rating'] as Map?)?['rank'] ?? bgmEntry?['rank']);
    final date = detail?.airDate ?? trimmed(data?['date'] ?? bgmEntry?['time']);
    final status = trimmed(detail?.status);
    final format = trimmed(data?['platform']) ?? trimmed(detail?.category);
    final number = Text(
      total == null ? '第 $episode 集' : '第 $episode / $total 集',
      style: TextStyle(
        color: p.colors.primary,
        fontSize: p.font,
        fontWeight: FontWeight.w700,
      ),
    );
    return Padding(
      padding: p.mobile
          ? EdgeInsets.fromLTRB(p.inset, 6, p.inset - 6, 6)
          : EdgeInsets.fromLTRB(p.inset, wide ? 20 : 10, p.inset - 6, 12),
      child: Row(
        spacing: wide ? 16 : 10,
        children: [
          if (image != null && (p.mobile || !p.compact))
            p.poster(image, wide ? 62 : p.mobile ? (p.compact ? 40 : 52) : 48),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: p.mobile ? 3 : 7,
              children: [
                Text(
                  detail?.title ?? trimmed(seed['title']) ?? '选择播放源',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: p.tv
                        ? 30
                        : wide
                        ? 24
                        : p.mobile ? 17 : 19,
                    fontWeight: FontWeight.w800,
                    height: 1.25,
                  ),
                ),
                if (!p.mobile || (score ?? 0) > 0 || (rank ?? 0) > 0 || date != null || format != null || status != null)
                  DefaultTextStyle.merge(
                  style: TextStyle(fontSize: p.mobile ? 12 : p.font, color: p.secondary),
                  child: Wrap(
                    spacing: p.mobile ? 8 : 12,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (!p.mobile) number,
                      if (score != null && score > 0)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 2,
                          children: [
                            Icon(
                              Icons.star_rounded,
                              size: p.mobile ? 15 : p.font + 5,
                              color: const Color(0xFFFFB22E),
                            ),
                            Text(
                              score.toStringAsFixed(1),
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: p.colors.onSurface,
                              ),
                            ),
                          ],
                        ),
                      if (!p.compact && rank != null && rank > 0)
                        Text('#$rank'),
                      if (wide && date != null) Text('${formatDate(date)} 首播'),
                      if (p.mobile) ...[
                        if (date != null) Text(formatDate(date)),
                        if (!p.compact && format != null) Text(format),
                        if (!p.compact && status != null) Text(status),
                      ],
                    ],
                  ),
                ),
                if (p.mobile)
                  DefaultTextStyle.merge(
                    style: TextStyle(fontSize: p.font, color: p.colors.onSurface),
                    child: _episodeLine(bgm, number),
                  ),
              ],
            ),
          ),
          IconButton.filledTonal(
            tooltip: '关闭',
            onPressed: Navigator.of(context).maybePop,
            visualDensity: p.mobile ? VisualDensity.compact : null,
            icon: Icon(Icons.close_rounded, size: p.mobile ? 19 : null),
          ),
        ],
      ),
    );
  }
}

class SourceSearchTools extends StatelessWidget {
  const SourceSearchTools(this.controller, this.style, {super.key});

  final VideoSourceSearchController controller;
  final SourceSearchStyle style;

  @override
  Widget build(BuildContext context) {
    final p = style;
    final groups = controller.switchRoutes;
    final ready = groups.where((group) => group.isInstantPlayable).length;
    final total = controller.sources.length;
    final errors = controller.searchErrors;
    final busy = controller.isSearching || controller.selecting != null;
    final aliases =
        controller.activeAutoAliases.length + controller.manualAliases.length;
    final summary = [
      if (controller.isSearching)
        total == 0 ? '搜索中' : '搜索 ${controller.finishedCount}/$total'
      else if (controller.isProbing)
        '检测中'
      else
        '${groups.length} 条线路',
      if (ready > 0) '$ready 可即播',
    ].join('  ·  ');
    final tools = Row(
      children: [
        Expanded(
          child: Text(
            summary,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: p.font,
              color: p.secondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (errors.isNotEmpty)
          IconButton(
            tooltip: '${errors.length} 个来源搜索失败',
            color: p.colors.error,
            onPressed: () => showAppInfoDialog(
              context,
              title: '搜索失败',
              content: errors.join('\n'),
            ),
            icon: const Icon(Icons.error_outline_rounded),
          ),
        if (p.compact)
          IconButton(
            tooltip: '搜索别名',
            onPressed: busy ? null : () => _editAliases(context, controller),
            icon: const Icon(Icons.manage_search_rounded),
          )
        else
          TextButton.icon(
            onPressed: busy ? null : () => _editAliases(context, controller),
            icon: const Icon(Icons.manage_search_rounded),
            label: Text(
              aliases == 0 ? '搜索别名' : '别名 $aliases',
              style: TextStyle(fontSize: p.font),
            ),
          ),
      ],
    );
    if (!p.mobile) return tools;
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(visualDensity: VisualDensity.compact),
      child: tools,
    );
  }
}

/// 别名再长也不挤占线路列表。选用、移除和添加都只触发一次搜索。
Future<void> _editAliases(
  BuildContext context,
  VideoSourceSearchController controller,
) async {
  var input = '';
  final value = await showDialog<String>(
    context: context,
    builder: (context) {
      void submit() => Navigator.pop(context, input.trim());
      return AppDialog(
        title: '搜索别名',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            for (final alias in controller.automaticAliases)
              CheckboxListTile(
                value: controller.activeAutoAliases.contains(alias),
                title: Text(alias),
                onChanged: (_) {
                  Navigator.pop(context);
                  controller.toggleAutoAlias(alias);
                },
              ),
            for (final alias in controller.manualAliases)
              ListTile(
                title: Text(alias),
                trailing: IconButton(
                  tooltip: '移除别名',
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () {
                    Navigator.pop(context);
                    controller.removeManualAlias(alias);
                  },
                ),
              ),
            TextField(
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '添加别名',
                hintText: '译名或简称，多个用逗号分隔',
                border: OutlineInputBorder(),
              ),
              onChanged: (value) => input = value,
              onSubmitted: (_) => submit(),
            ),
          ],
        ),
        actions: AppDialogActions(
          cancelText: '取消',
          confirmText: '添加',
          onConfirm: submit,
        ),
      );
    },
  );
  if (!context.mounted || value == null || value.isEmpty) return;
  if (!await controller.addManualAlias(value) && context.mounted) {
    await showAppInfoDialog(context, title: '别名已存在', content: '请使用其他译名或简称。');
  }
}
