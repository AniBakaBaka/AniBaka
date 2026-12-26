import 'package:baka/widgets/anime_detail/anime_detail_controller.dart';
import 'package:baka/widgets/anime_detail/anime_detail_header.dart';
import 'package:baka/widgets/anime_detail/anime_detail_overview.dart';
import 'package:baka/widgets/platform/tv/tv_anime_detail_sections.dart';
import 'package:baka/widgets/platform/tv/tv_detail_section.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// TV 保持连续的纵向分区，方向键横移时只滚动当前一排。
class TvAnimeDetail extends StatefulWidget {
  const TvAnimeDetail({
    required this.controller,
    required this.actions,
    required this.episodes,
    required this.related,
    super.key,
  });

  final AnimeDetailController controller;
  final Widget actions, episodes, related;

  @override
  State<TvAnimeDetail> createState() => _TvAnimeDetailState();
}

class _TvAnimeDetailState extends State<TvAnimeDetail> {
  final _scroll = ScrollController();
  final _heroKey = GlobalKey();
  late final _policy = ReadingOrderTraversalPolicy(
    requestFocusCallback: _requestFocus,
  );
  bool _active = false;

  void _activate() {
    if (!_active) setState(() => _active = true);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _requestFocus(
    FocusNode node, {
    ScrollPositionAlignmentPolicy? alignmentPolicy,
    double? alignment,
    Duration? duration,
    Curve? curve,
  }) {
    node.requestFocus();
    final ctx = node.context;
    if (ctx == null) return;
    final target = ctx.findRenderObject();
    if (target == null) return;
    final motion = MediaQuery.disableAnimationsOf(ctx)
        ? Duration.zero
        : const Duration(milliseconds: 210);
    final row = Scrollable.maybeOf(ctx, axis: Axis.horizontal);
    row?.position.ensureVisible(
      target,
      alignment: .5,
      duration: motion,
      curve: Curves.easeOutCubic,
    );
    RenderObject? group;
    ctx.visitAncestorElements((element) {
      if (element.widget is TvDetailSection || element.widget.key == _heroKey) {
        group = element.renderObject;
        return false;
      }
      return true;
    });
    final viewport = _scroll.position;
    final box = group;
    final fits =
        box is RenderBox && box.size.height <= viewport.viewportDimension;
    viewport.ensureVisible(
      fits ? box : target,
      alignment: fits ? 0 : .5,
      duration: motion,
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final detail = controller.detail;
    final base = Theme.of(context).scaffoldBackgroundColor;
    return Scaffold(
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): Navigator.of(
            context,
          ).maybePop,
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            DetailBackdrop(url: detail.backgroundUrl, wide: true),
            AnimatedBuilder(
              animation: _scroll,
              builder: (_, _) => ColoredBox(
                color: base.withValues(
                  alpha: _scroll.hasClients
                      ? (_scroll.offset / 400).clamp(0, .88)
                      : 0,
                ),
              ),
            ),
            SafeArea(
              child: LayoutBuilder(
                builder: (context, box) {
                  final compact = box.maxHeight < 580;
                  final hero = Container(
                    key: _heroKey,
                    constraints: BoxConstraints(
                      minHeight: (box.maxHeight - 252).clamp(
                        0,
                        box.maxHeight * .78,
                      ),
                    ),
                    padding: const EdgeInsets.fromLTRB(40, 24, 40, 12),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: compact ? 12 : 16,
                      children: [
                        TvFocusable(
                          onPressed: Navigator.of(context).maybePop,
                          borderRadius: BorderRadius.circular(28),
                          child: const Padding(
                            padding: EdgeInsets.all(10),
                            child: Icon(
                              Icons.arrow_back_rounded,
                              semanticLabel: '返回',
                            ),
                          ),
                        ),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: box.maxWidth * .67,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 18,
                            children: [
                              DetailHeading(detail, wide: true),
                              if (!compact)
                                Text(
                                  detail.summary,
                                  maxLines: box.maxHeight < 780 ? 2 : 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 18,
                                    height: 1.5,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        widget.actions,
                      ],
                    ),
                  );
                  return FocusTraversalGroup(
                    policy: _policy,
                    child: Focus(
                      canRequestFocus: false,
                      onKeyEvent: (_, event) {
                        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                          _activate();
                        }
                        return KeyEventResult.ignored;
                      },
                      child: NotificationListener<ScrollUpdateNotification>(
                        onNotification: (event) {
                          if (event.depth == 0 && event.metrics.pixels > 0) {
                            _activate();
                          }
                          return false;
                        },
                        child: SingleChildScrollView(
                          controller: _scroll,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              hero,
                              widget.episodes,
                              TvPeopleSections(
                                active: _active,
                                loadCharacters: controller.loadCharacters,
                                loadStaff: controller.loadStaff,
                                onFocused: _activate,
                              ),
                              TvDetailCommentsSection(
                                active: _active,
                                subjectId: controller.subjectId,
                                onFocused: _activate,
                              ),
                              if (detail.hasGallery)
                                TvDetailSection(
                                  title: '图集',
                                  child: DetailGallery(detail),
                                ),
                              TvDetailSection(
                                title: '关联条目',
                                child: _active
                                    ? widget.related
                                    : const SizedBox(height: 260),
                              ),
                              const SizedBox(height: 40),
                            ],
                          ),
                        ),
                      ),
                    ),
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
