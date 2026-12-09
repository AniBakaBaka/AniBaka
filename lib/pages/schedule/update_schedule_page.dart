import 'dart:async';

import 'package:baka/app/navigation.dart';
import 'package:baka/app_state.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/models/anime_schedule.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/pages/schedule/schedule_service.dart';
import 'package:baka/utils/bgm_utils.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart' hide ContextExtensionss;
import 'package:url_launcher/url_launcher.dart';

class UpdateSchedulePage extends StatefulWidget {
  const UpdateSchedulePage({
    super.key,
    this.service = const ScheduleService(),
    this.now,
  });
  final ScheduleService service;
  final DateTime Function()? now;

  @override
  State<UpdateSchedulePage> createState() => _UpdateSchedulePageState();
}

class _UpdateSchedulePageState extends State<UpdateSchedulePage>
    with WidgetsBindingObserver {
  static const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  final _scrollController = ScrollController();
  final _episodeLabels = <int, Future<Map<String, String>>>{};
  bool _refreshLabels = false;
  DateTime get _currentDay =>
      scheduleToday(widget.now?.call() ?? DateTime.now());
  late DateTime _today = _currentDay;
  DateTime get _monday => _today.subtract(Duration(days: _today.weekday - 1));
  late int _selectedDay = _today.weekday - 1;
  ScheduleWeek? _week;
  ({bool force, Future<ScheduleWeek> week})? _pending;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadSchedule());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _currentDay != _today) {
      unawaited(_loadSchedule(force: true));
    }
  }

  Future<void> _loadSchedule({bool force = false}) async {
    final today = _currentDay;
    final monday = today.subtract(Duration(days: today.weekday - 1));
    final weekChanged = monday != _monday;
    final pending = _pending;
    final request = pending == null || weekChanged || (force && !pending.force)
        ? (force: force, week: widget.service.loadWeek(monday, force: force))
        : pending;
    setState(() {
      _pending = request;
      _error = null;
      if (weekChanged || _selectedDay == _today.weekday - 1) {
        _selectedDay = today.weekday - 1;
      }
      if (weekChanged) {
        _week = null;
        _episodeLabels.clear();
      }
      _today = today;
    });
    try {
      final result = await request.week;
      if (!mounted || request != _pending) return;
      setState(() {
        _week = result;
        _episodeLabels.clear();
        _refreshLabels = request.force;
        _pending = null;
      });
    } catch (_) {
      if (!mounted || request != _pending) return;
      setState(() {
        _pending = null;
        _error = _week == null ? '暂时无法获取更新时间表' : '暂时无法刷新，正在显示上次排期';
      });
    }
  }

  void _selectDay(int day) {
    if (_selectedDay == day) return;
    setState(() => _selectedDay = day);
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    if (Get.isRegistered<AppState>()) Get.find<AppState>().showBottomNav(true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: 48,
        title: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '常规放送 · UTC+8',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '更新时间表',
              style: theme.textTheme.titleSmall?.copyWith(fontSize: 12),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '排期与数据来源',
            onPressed: _showSource,
            icon: const Icon(Icons.info_outline, size: 20),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: Column(
              children: [
                _buildWeekSelector(theme),
                if (_notice case final notice?) _buildNotice(theme, notice),
                Expanded(
                  child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                          _selectDay((_selectedDay + 6) % 7),
                      const SingleActivator(
                        LogicalKeyboardKey.arrowRight,
                      ): () =>
                          _selectDay((_selectedDay + 1) % 7),
                    },
                    child: Focus(
                      autofocus: true,
                      child: RefreshIndicator(
                        onRefresh: () => _loadSchedule(force: true),
                        child: GestureDetector(
                          onHorizontalDragEnd: (details) {
                            final velocity = details.primaryVelocity ?? 0;
                            if (velocity.abs() > 300) {
                              _selectDay(
                                (_selectedDay + (velocity < 0 ? 1 : 6)) % 7,
                              );
                            }
                          },
                          child: ValueListenableBuilder<bool>(
                            valueListenable: contentFilter,
                            builder: _buildTimeline,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTimeline(BuildContext context, bool hideNsfw, Widget? _) {
    final theme = Theme.of(context);
    final day = _week?.days[_selectedDay] ?? const <ScheduleEntry>[];
    final entries = hideNsfw
        ? day.where((entry) => !ContentFilter.isNsfw(entry.post)).toList()
        : day;
    return CustomScrollView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(
        parent: BouncingScrollPhysics(),
      ),
      slivers: [
        if (entries.isEmpty)
          SliverFillRemaining(hasScrollBody: false, child: _empty(theme))
        else ...[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            sliver: SliverList.builder(
              itemCount: entries.length,
              addAutomaticKeepAlives: false,
              itemBuilder: (_, index) =>
                  _buildTimelineEntry(entries, index, theme),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                10,
                16,
                MediaQuery.paddingOf(context).bottom + 24,
              ),
              child: Text(
                _week!.timingUnavailable
                    ? '日历数据：Bangumi · 放送时间待确认'
                    : '排期数据：bangumi-data · 放送时间不代表片源已更新',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 11,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  String? get _notice {
    if (_error != null) return _error;
    final week = _week;
    if (week == null) return null;
    if (week.timingUnavailable) return '放送时间暂不可用，正在显示番剧日历';
    if (week.calendarUnavailable) return '番剧日历暂不可用，正在显示放送排期';
    return week.stale ? '排期数据较旧，请以官方公告为准' : null;
  }

  Widget _buildNotice(ThemeData theme, String notice) => Padding(
    padding: const EdgeInsets.only(left: 16, right: 6),
    child: Row(
      children: [
        Icon(
          Icons.info_outline,
          size: 15,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 6),
        Expanded(child: Text(notice, style: theme.textTheme.bodySmall)),
        TextButton(
          onPressed: _pending != null ? null : () => _loadSchedule(force: true),
          child: const Text('重试'),
        ),
      ],
    ),
  );

  Widget _buildWeekSelector(ThemeData theme) {
    final colors = theme.colorScheme;
    final monday = _monday;
    final sunday = monday.add(const Duration(days: 6));
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
    final range = Text(
      '${monday.month}.${monday.day} — ${sunday.month}.${sunday.day}',
      style: theme.textTheme.bodySmall?.copyWith(
        color: colors.onSurfaceVariant,
        fontSize: 10,
        height: 1.1,
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
      child: Column(
        children: [
          Stack(
            children: [
              Row(
                children: List.generate(7, (day) {
                  final date = monday.add(Duration(days: day));
                  final selected = day == _selectedDay;
                  final color = selected
                      ? colors.primary
                      : colors.onSurfaceVariant;
                  return Expanded(
                    child: Semantics(
                      selected: selected,
                      label: '${date.month}月${date.day}日 ${_weekdays[day]}',
                      child: InkWell(
                        key: ValueKey('schedule-day-$day'),
                        onTap: () => _selectDay(day),
                        borderRadius: BorderRadius.circular(6),
                        child: Column(
                          children: [
                            Text(
                              _weekdays[day],
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: color,
                                fontSize: 11,
                                height: 1.1,
                              ),
                            ),
                            Text(
                              '${date.day}',
                              style: theme.textTheme.titleLarge?.copyWith(
                                color: color,
                                fontSize: 20,
                                height: 1.2,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Container(
                              width: 28,
                              height: 2,
                              color: selected ? color : Colors.transparent,
                            ),
                            Text(
                              date == _today ? '今天' : ' ',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: color,
                                fontSize: 10,
                                height: 1.1,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              ),
              if (!largeText)
                Positioned(
                  right: _today.weekday <= 4 ? 8 : null,
                  left: _today.weekday > 4 ? 8 : null,
                  bottom: 0,
                  child: IgnorePointer(child: range),
                ),
            ],
          ),
          if (largeText)
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: range,
              ),
            ),
        ],
      ),
    );
  }

  Widget _empty(ThemeData theme) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_pending != null && _week == null) ...[
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            const Text('正在加载排期…'),
          ] else ...[
            Icon(
              _error != null && _week == null
                  ? Icons.cloud_off_outlined
                  : Icons.event_available_outlined,
              size: 48,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 12),
            Text(
              _error != null && _week == null ? _error! : '这一天暂无放送排期',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text('下拉刷新，或切换其他日期', style: theme.textTheme.bodySmall),
          ],
        ],
      ),
    ),
  );

  Widget _buildTimelineEntry(
    List<ScheduleEntry> entries,
    int index,
    ThemeData theme,
  ) {
    final color = theme.colorScheme.primary;
    final entry = entries[index];
    final time = entry.time;
    final firstInGroup = index == 0 || entries[index - 1].time != time;
    final lastInGroup =
        index + 1 == entries.length || entries[index + 1].time != time;
    var end = index + 1;
    if (firstInGroup && !lastInGroup && time != null) {
      // 放送按时间排序，直接找出这一组的右边界。
      var high = entries.length;
      while (end < high) {
        final mid = (end + high) ~/ 2;
        if (entries[mid].time == time) {
          end = mid + 1;
        } else {
          high = mid;
        }
      }
    }
    final groupSize = end - index;
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
    final narrow = MediaQuery.sizeOf(context).width < 360;
    final gutter = narrow || largeText ? 72.0 : 80.0;
    return Stack(
      key: ValueKey('schedule-timeline-${entry.key}'),
      children: [
        Positioned(
          left: gutter,
          top: 0,
          bottom: 0,
          width: 1,
          child: ColoredBox(color: color.withValues(alpha: .22)),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: gutter,
              child: !firstInGroup
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(top: 5, right: 10),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          time ?? '时间待定',
                          key: ValueKey('schedule-time-${time ?? 'unknown'}'),
                          style: theme.textTheme.headlineMedium?.copyWith(
                            color: color,
                            fontSize: time == null ? 18 : 28,
                            fontWeight: FontWeight.w800,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(left: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (groupSize > 1)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8, top: 2),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: .09),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          '同一时刻 · $groupSize部',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: color,
                          ),
                        ),
                      ),
                    _buildRow(entry, theme, narrow || largeText),
                    if (lastInGroup)
                      const SizedBox(height: 10)
                    else
                      Divider(
                        height: 12,
                        color: theme.colorScheme.outlineVariant.withValues(
                          alpha: .5,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
        if (firstInGroup)
          Positioned(
            left: gutter - 4,
            top: 15,
            child: SizedBox(
              width: 9,
              height: 9,
              child: DecoratedBox(
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
            ),
          ),
        if (lastInGroup)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Divider(
              height: 1,
              color: theme.colorScheme.outlineVariant.withValues(alpha: .45),
            ),
          ),
      ],
    );
  }

  void _showSource() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('排期与数据来源', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 14),
              const Text(
                '时间以 UTC+8 显示，来自公开的常规放送排期。停播或临时调整请以官方公告为准，时间已到不代表片源已更新。',
              ),
              const SizedBox(height: 12),
              const Text(
                '集数与标题按 Bangumi 章节的播出日期匹配；时间未知的番剧按日历日期匹配。过去日期无匹配时显示“未查到当日章节”，不会按周数推算集数。平台可能存在地区限制。',
              ),
              if (_week?.checkedAt != null) ...[
                const SizedBox(height: 12),
                Text(
                  '排期最近检查：${scheduleDate(scheduleToday(_week!.checkedAt!))}',
                ),
              ],
              const SizedBox(height: 12),
              TextButton(
                onPressed: () => _openLink(
                  Uri.parse('https://github.com/bangumi-data/bangumi-data'),
                ),
                child: const Text('bangumi-data · CC BY 4.0'),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  void _showPlatforms(ScheduleEntry entry) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  entry.post['title'] as String,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              for (final platform in entry.platforms)
                ListTile(
                  leading: const Icon(Icons.ondemand_video_outlined),
                  title: Text(platform.name),
                  subtitle: Text(
                    '${platform.time} · UTC+8${platform.regions.isEmpty ? '' : '\n地区：${platform.regions.join('、')}'}',
                  ),
                  trailing: platform.url == null
                      ? null
                      : const Icon(Icons.open_in_new, size: 18),
                  onTap: platform.url == null
                      ? null
                      : () => _openLink(platform.url!),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  Future<void> _openLink(Uri uri) async {
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!opened && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('暂时无法打开链接')));
    }
  }

  Widget _buildRow(ScheduleEntry entry, ThemeData theme, bool compact) {
    final colors = theme.colorScheme;
    final platforms = entry.platforms;
    final bgmId = entry.post['bgmId'] as int?;
    final title = entry.post['title'] as String;
    final coverUrl =
        entry.post['bgmThumbnailUrl'] as String? ??
        resolveCoverImage(entry.post) ??
        (bgmId == null ? null : BgmUtils.bgmCoverProxyUrl(bgmId));
    final heroTag = 'schedule/${entry.key}';
    final coverWidth = compact ? 60.0 : 80.0;
    void open() {
      if (bgmId == null) {
        NavigationService.toSearch(context, keyword: title);
      } else {
        NavigationService.toDetail(context, entry.post, heroTag: heroTag);
      }
    }

    return InkWell(
      key: ValueKey('schedule-entry-${entry.key}'),
      onTap: open,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Hero(
              tag: heroTag,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: ColoredBox(
                  color: colors.surfaceContainerHighest,
                  child: coverUrl == null
                      ? SizedBox(
                          width: coverWidth,
                          height: coverWidth * 1.5,
                          child: Icon(
                            Icons.image_outlined,
                            color: colors.outline,
                          ),
                        )
                      : buildNetworkImage(
                          coverUrl,
                          coverWidth,
                          coverWidth * 1.5,
                          fit: BoxFit.contain,
                          cacheWidth:
                              (coverWidth *
                                      MediaQuery.devicePixelRatioOf(context))
                                  .ceil(),
                        ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 4),
                  _episodeLabel(entry, theme),
                  if (entry.premiereOnly)
                    Text(
                      '仅首播时间',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  const SizedBox(height: 5),
                  InkWell(
                    onTap: platforms.isEmpty
                        ? null
                        : () => _showPlatforms(entry),
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            platforms.isEmpty
                                ? Icons.help_outline
                                : Icons.smart_display,
                            size: 14,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              platforms.isEmpty
                                  ? '平台时间未确认'
                                  : '${platforms.first.name}  ${platforms.first.time}${platforms.length > 1 ? ' · ${platforms.length}个平台' : ''}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontSize: 11,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _episodeLabel(ScheduleEntry entry, ThemeData theme) {
    Widget text(String label) => Tooltip(
      message: label,
      child: Text(
        label,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          fontSize: 12,
          height: 1.5,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
    final missing = _selectedDay < _today.weekday - 1 ? '未查到当日章节' : '本集信息待公布';
    final id = entry.post['bgmId'] as int?;
    if (id == null) return text(missing);
    Widget chapters() => FutureBuilder<Map<String, String>>(
      future: _episodeLabels.putIfAbsent(
        id,
        () => widget.service.loadEpisodeLabels(
          id,
          _monday,
          refresh: _refreshLabels,
        ),
      ),
      builder: (_, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return text('正在加载章节…');
        }
        if (snapshot.hasError) return text('章节加载失败，下拉重试');
        return text(snapshot.requireData[entry.episodeDate] ?? missing);
      },
    );
    final scrolling = _scrollController.position.isScrollingNotifier;
    if (!scrolling.value || _episodeLabels.containsKey(id)) return chapters();
    return ValueListenableBuilder<bool>(
      valueListenable: scrolling,
      builder: (_, moving, _) => moving && !_episodeLabels.containsKey(id)
          ? text('正在加载章节…')
          : chapters(),
    );
  }
}
