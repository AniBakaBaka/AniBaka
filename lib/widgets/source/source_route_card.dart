import 'package:baka/services/matching/source_probe_pool.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/utils/url_utils.dart';
import 'package:baka/widgets/common/app_network_image.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';
import 'package:baka/widgets/source/source_search_style.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';

class SourceRouteCard extends StatelessWidget {
  const SourceRouteCard({
    required this.group,
    required this.currentRoute,
    required this.selecting,
    required this.totalEpisodes,
    required this.style,
    required this.onSelect,
    this.fallbackCover,
    super.key,
  });

  final DirectSourceGroup group;
  final ({String? source, String? id, int line}) currentRoute;
  final SourceSelection? selecting;
  final int? totalEpisodes;
  final String? fallbackCover;
  final SourceSearchStyle style;
  final void Function(SourceProbeState origin, {int? lineIndex}) onSelect;

  @override
  Widget build(BuildContext context) {
    final p = style;
    final current = group.origins.firstWhereOrNull(
      (o) =>
          o.item.source == currentRoute.source && o.item.id == currentRoute.id,
    );
    final origin = current ?? group.primary;
    final data = origin.data;
    final lines =
        data?.lineIndexesAt(data.selection.episodeIndex) ?? const <int>[];
    final playing =
        current != null &&
        (current.resolvedLineIndex ?? current.target.preferredLine) ==
            currentRoute.line;
    final picking = group.origins.contains(selecting?.origin);
    final active = current != null || picking;
    final sources = {origin.item.source: origin};
    for (final member in group.origins) {
      sources.putIfAbsent(member.item.source, () => member);
    }
    final primary = p.colors.primary;
    final summary = p.button(
      card: true,
      selected: active,
      onPressed: selecting == null ? () => onSelect(origin) : null,
      child: _summary(
        origin,
        sources.length,
        current != null,
        playing,
        picking,
      ),
    );
    final groups = [
        if (sources.length > 1)
          _options('来源', [
            for (final member in sources.values)
              _option(member, member == current),
          ]),
        if (lines.length > 1)
          _options('线路', [
            for (final line in lines)
              _option(
                origin,
                current != null && line == currentRoute.line,
                line: line,
              ),
          ]),
    ];
    final options = p.mobile
        ? Wrap(spacing: 12, children: groups)
        : Column(
            spacing: 8,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: groups,
          );
    return Material(
      color: active
          ? Color.alphaBlend(primary.withValues(alpha: .07), p.colors.surface)
          : p.panel,
      animationDuration: p.motion,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: active ? primary.withValues(alpha: .56) : p.border,
        ),
      ),
      child: groups.isEmpty
          ? summary
          : p.splitCard && lines.length <= 4 && sources.length <= 3
          ? Row(
              children: [
                Expanded(flex: 6, child: summary),
                Expanded(
                  flex: 5,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 12, 12, 12),
                    child: options,
                  ),
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                summary,
                if (!p.mobile) Divider(
                  height: 1,
                  indent: p.cardInset,
                  endIndent: p.cardInset,
                  color: p.border,
                ),
                Padding(
                  padding: p.mobile
                      ? EdgeInsets.fromLTRB(p.cardInset, 0, p.cardInset, 4)
                      : const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  child: options,
                ),
              ],
            ),
    );
  }

  Widget _summary(
    SourceProbeState origin,
    int sourceCount,
    bool current,
    bool playing,
    bool picking,
  ) {
    final p = style;
    final item = origin.item;
    final cover = trimmed(item.cover);
    final metadata = _metadata(origin);
    final (label, icon, tone) = picking
        ? ('切换中', Icons.swap_horiz_rounded, p.colors.primary)
        : switch (group.status) {
            SourceProbeStatus.direct => ('可即播', Icons.bolt_rounded, p.ready),
            SourceProbeStatus.playable => (
              '待取链',
              Icons.playlist_play_rounded,
              p.secondary,
            ),
            SourceProbeStatus.resolving => (
              '检测中',
              Icons.radar_rounded,
              p.secondary,
            ),
            SourceProbeStatus.pending => (
              '待检测',
              Icons.schedule_rounded,
              p.secondary,
            ),
            SourceProbeStatus.failed => (
              '重试',
              Icons.refresh_rounded,
              p.colors.error,
            ),
          };
    return Row(
      spacing: p.cardInset,
      children: [
        if (p.mobile && !p.compact)
          _episodePoster(origin, cover)
        else if (cover != null && !p.compact)
          p.poster(cover, p.tv ? 72 : 54),
        Expanded(
          child: Column(
            spacing: p.mobile ? 2 : 5,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                spacing: p.mobile ? 4 : 6,
                children: [
                  if (!p.compact && sourceCount == 1)
                    p.icon(item.source, item.displayName)
                  else if (!p.compact)
                    Icon(
                      Icons.link_rounded,
                      size: p.font + 4,
                      color: p.secondary,
                    ),
                  Expanded(
                    child: Text(
                      sourceCount == 1
                          ? item.displayName
                          : '$sourceCount 源共用直链',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: p.mobile ? 12 : p.font, color: p.secondary),
                    ),
                  ),
                  if (!p.compact) Icon(icon, color: tone, size: p.font + 4),
                  Text(
                    label,
                    style: TextStyle(fontSize: p.mobile ? 12 : p.font, color: tone),
                  ),
                ],
              ),
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: current ? p.colors.primary : p.colors.onSurface,
                  fontSize: p.font + 2,
                  height: 1.3,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (current || metadata != null)
                Row(
                  spacing: 8,
                  children: [
                    if (current)
                      Text(
                        playing ? '正在播放' : '当前片源',
                        style: TextStyle(
                          color: p.colors.primary,
                          fontSize: p.font - 1,
                        ),
                      ),
                    if (metadata != null) Expanded(child: metadata),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _episodePoster(SourceProbeState origin, String? cover) {
    final p = style;
    final data = origin.data;
    final episode = data?.numbering.numberAt(data.selection.episodeIndex) ??
        origin.target.number ?? origin.target.episodeIndex + 1;
    final number = episode.toString().padLeft(2, '0');
    final fallback = ColoredBox(
      color: p.colors.secondaryContainer,
      child: Center(
        child: Text(
          number,
          style: TextStyle(
            fontSize: 19,
            fontWeight: FontWeight.w800,
            color: p.colors.onSecondaryContainer,
          ),
        ),
      ),
    );
    Widget image(String? url, Widget error) => url == null
        ? error
        : AppNetworkImage(
            imageUrl: url,
            memCacheWidth: 132,
            placeholder: fallback,
            errorWidget: error,
          );
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 44,
        height: 64,
        child: Stack(
          fit: StackFit.expand,
          children: [
            image(cover, image(cover == fallbackCover ? null : fallbackCover, fallback)),
            Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                color: Colors.black54,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('第$episode集', style: const TextStyle(fontSize: 10, color: Colors.white)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget? _metadata(SourceProbeState origin) {
    final count = origin.episodeCount;
    final total = totalEpisodes;
    final date = trimmed(origin.item.postData?['time']);
    final url = trimmed(origin.data?.prefetched?.media.url);
    final label = [
      if (group.status == SourceProbeStatus.failed) '当前集暂不可用',
      if (count != null && count > 0)
        origin.data == null
            ? '约 $count 集'
            : total == null
            ? '共 $count 集'
            : count >= total
            ? '全 $count 集'
            : '更新至 $count/$total',
      if (url != null) ?_linkLabel(url),
      if (date != null) formatDate(date),
    ].join('  ·  ');
    if (label.isEmpty && style.mobile) return null;
    final text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: style.secondary,
        fontSize: style.font - 1,
        fontWeight: FontWeight.w400,
      ),
    );
    return url == null ? text : PlatformTooltip(message: url, child: text);
  }

  Widget _options(String label, List<Widget> children) => Row(
    mainAxisSize: style.mobile ? MainAxisSize.min : MainAxisSize.max,
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: style.mobile ? 5 : 10,
    children: [
      Padding(
        padding: EdgeInsets.only(top: style.tv ? 13 : 10),
        child: Text(
          label,
          style: TextStyle(color: style.secondary, fontSize: style.mobile ? 12 : style.font),
        ),
      ),
      Flexible(
        fit: style.mobile ? FlexFit.loose : FlexFit.tight,
        child: Wrap(spacing: style.mobile ? 4 : 6, runSpacing: style.mobile ? 0 : 6, children: children),
      ),
    ],
  );

  Widget _option(SourceProbeState origin, bool current, {int? line}) {
    final p = style;
    final selected = current || selecting == (origin: origin, line: line);
    final ready =
        line != null &&
        line == origin.resolvedLineIndex &&
        origin.isInstantPlayable;
    final name = origin.item.displayName;
    final count = origin.episodeCount;
    final label = line == null
        ? name
        : origin.data?.lineNameAt(line) ?? '线路 $line';
    return p.button(
      key: ValueKey((origin.item.key, line)),
      selected: selected,
      tooltip: line == null && count != null ? '$name · 共 $count 集' : label,
      onPressed: selecting == null
          ? () => onSelect(origin, lineIndex: line)
          : null,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: p.mobile ? 3 : 5,
        children: [
          if (line == null)
            p.icon(origin.item.source, name)
          else if (current || ready)
            Icon(
              current ? Icons.graphic_eq_rounded : Icons.bolt_rounded,
              size: p.font + 3,
              color: current ? p.colors.primary : p.ready,
            ),
          Flexible(
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }
}

String? _linkLabel(String url) {
  if (isTorrentLink(url)) return 'BT';
  final uri = tryParseHttpUri(url);
  if (uri == null) return null;
  final host = isLoopbackHost(uri.host)
      ? '代理直链'
      : uri.host.replaceFirst(RegExp(r'^www\.'), '');
  final path = uri.path.toLowerCase();
  final format = VideoUrlExtractor.isHlsUrl(url)
      ? 'HLS'
      : const [
          'mp4',
          'mkv',
          'flv',
          'ts',
        ].firstWhereOrNull((ext) => path.endsWith('.$ext'))?.toUpperCase();
  return [?format, host].join(' · ');
}
