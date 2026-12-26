import 'dart:math' as math;

import 'package:baka/models/bgm.dart';
import 'package:baka/widgets/anime_detail/anime_detail_overview.dart';
import 'package:baka/widgets/anime_detail/character_detail_sheet.dart';
import 'package:baka/widgets/platform/tv/tv_detail_section.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:flutter/material.dart';

Widget characterSection(
  Future<List<Map<String, dynamic>>> Function() load, {
  bool active = true,
  VoidCallback? onFocused,
}) => _PeopleSection<Map<String, dynamic>>(
  title: '角色',
  load: load,
  active: active,
  onFocused: onFocused,
  card: (entry) => CharacterCard(character: entry),
  details: (entry) => CharacterDetailContent(character: entry),
);

Widget staffSection(
  Future<List<BgmStaffMember>> Function() load, {
  bool active = true,
  VoidCallback? onFocused,
}) => _PeopleSection<BgmStaffMember>(
  title: '制作人员',
  load: load,
  active: active,
  onFocused: onFocused,
  card: (entry) => _StaffCard(entry),
  details: (entry) => SingleChildScrollView(
    primary: true,
    padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
    child: _StaffCard(entry, expanded: true),
  ),
);

class _PeopleSection<T> extends StatefulWidget {
  const _PeopleSection({
    required this.title,
    required this.load,
    required this.active,
    required this.onFocused,
    required this.card,
    required this.details,
  });
  final String title;
  final Future<List<T>> Function() load;
  final bool active;
  final VoidCallback? onFocused;
  final Widget Function(T) card, details;

  @override
  State<_PeopleSection<T>> createState() => _PeopleSectionState<T>();
}

class _PeopleSectionState<T> extends State<_PeopleSection<T>> {
  late Future<List<T>> _items = widget.load();

  @override
  Widget build(BuildContext context) => FutureBuilder<List<T>>(
    future: widget.active ? _items : null,
    builder: (context, snapshot) {
      final tv = widget.onFocused != null;
      final staff = T == BgmStaffMember;
      final scale = MediaQuery.textScalerOf(context);
      final people = snapshot.data ?? [];
      final title = widget.title;
      final width = staff ? 252.0 : 126.0;
      double height(double w) => staff
          ? math.max(84, scale.scale(56) + 24)
          : w * 4 / 3 + 24 + scale.scale(42);
      final rowHeight = height(width) + 32;
      void retry() => setState(() => _items = widget.load());
      Widget item(BuildContext context, int i) {
        final entry = people[i];
        final card = widget.card(entry);
        void show() => showDetailDialog(context, widget.details(entry));
        if (tv) {
          return TvFocusable(
            onPressed: show,
            child: SizedBox(width: width, child: card),
          );
        }
        return InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: show,
          child: card,
        );
      }

      final Widget body;
      if (snapshot.connectionState != ConnectionState.done) {
        body = SizedBox(
          height: rowHeight,
          child: widget.active
              ? const Center(child: CircularProgressIndicator())
              : null,
        );
      } else if (snapshot.hasError) {
        body = Center(
          child: tv
              ? TvFocusableChip(label: '$title加载失败，重试', onPressed: retry)
              : TextButton(onPressed: retry, child: Text('$title加载失败，重试')),
        );
      } else if (people.isEmpty) {
        body = Center(child: Text('暂无$title信息'));
      } else if (tv) {
        body = SizedBox(
          height: rowHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 12),
            itemCount: people.length,
            separatorBuilder: (_, _) => const SizedBox(width: 16),
            itemBuilder: item,
          ),
        );
      } else {
        body = LayoutBuilder(
          builder: (_, box) {
            final columns = math.max(
              1,
              ((box.maxWidth - 20) / (staff ? 248 : 116)).floor(),
            );
            final w = (box.maxWidth - 32 - (columns - 1) * 12) / columns;
            return GridView.builder(
              padding: const EdgeInsets.all(16),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisExtent: height(w),
                mainAxisSpacing: 16,
                crossAxisSpacing: 12,
              ),
              itemCount: people.length,
              itemBuilder: item,
            );
          },
        );
      }
      return tv
          ? TvDetailSection(
              title: title,
              subtitle: people.isEmpty ? null : '${people.length} 位',
              onFocused: widget.onFocused,
              child: body,
            )
          : body;
    },
  );
}

class _StaffCard extends StatelessWidget {
  const _StaffCard(this.entry, {this.expanded = false});
  final BgmStaffMember entry;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final type = switch (entry.type) {
      2 => '公司 / 制作社',
      3 => '组合 / 团体',
      _ => '个人',
    };
    return Material(
      color: expanded
          ? colors.surface
          : colors.onSurface.withValues(alpha: isDark ? .05 : .03),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: expanded
            ? BorderSide.none
            : BorderSide(
                color: colors.onSurface.withValues(alpha: isDark ? .08 : .06),
              ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          spacing: 12,
          crossAxisAlignment: expanded
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            BgmNetImage(
              url: entry.imageUrl,
              width: expanded ? 76 : 56,
              height: expanded ? 76 : 56,
              borderRadius: 10,
              proxyWidth: 160,
              fallbackIcon: entry.type == 2
                  ? Icons.business_rounded
                  : Icons.person_rounded,
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 5,
                children: [
                  Text(
                    entry.displayName,
                    maxLines: expanded ? null : 1,
                    overflow: expanded ? null : TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: expanded ? 22 : 15,
                      height: 1.2,
                    ),
                  ),
                  if (expanded && entry.originalName.isNotEmpty)
                    Text(entry.originalName),
                  if (expanded)
                    Text(
                      [type, if (entry.info.isNotEmpty) entry.info].join(' · '),
                    ),
                  if (entry.relations.isNotEmpty)
                    Text(
                      entry.relations.join(' / '),
                      maxLines: expanded ? null : 2,
                      overflow: expanded ? null : TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.primary,
                        fontSize: expanded ? 16 : 13,
                        height: 1.25,
                      ),
                    ),
                  if (expanded && entry.epsText.isNotEmpty)
                    Text('参与集数：${entry.epsText}'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
