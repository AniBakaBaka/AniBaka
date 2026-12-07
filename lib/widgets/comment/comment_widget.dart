import 'package:baka/api/bgm.dart';
import 'package:baka/api/post.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/reg_utils.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/common/image_actions.dart';
import 'package:baka/widgets/common/skeletonizer.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:get/get.dart' show Obx;
import 'package:url_launcher/url_launcher_string.dart';

const _bgmColor = Color(0xFFF09199);

const _emojis = [
  '(⊙﹏⊙)',
  '(＾o＾)ﾉ',
  '( ´∀`)',
  '(*´∀`)',
  '( ´ー`)',
  '(〃∀〃)',
  '( `д´)',
  '(`ヮ´ )',
  'Σ( ﾟдﾟ)',
  '( ☉д⊙)',
  '(￣∇￣)',
  '(￣皿￣)',
  '(￣艸￣)',
  '┃電柱┃',
];

final _postLinkRe = RegExp(r'^gv(\d+)$');
final _timeLinkRe = RegExp(r'^time(?:_ep://(\d+)/|://)(\d+)$');
final _contentLinkRe = RegExp(
  r'```[\s\S]*?```|`[^`\n]*`|!?\[[^\[\]\n]*\]\([^\s()]*\)|https?://[^\s<>]+'
  r'|gv(\d+)'
  r'|[Pp](\d+)\s*(\d{1,2}:\d{2}(?::\d{2})?)'
  r'|\b(\d{1,2}:\d{2}(?::\d{2})?)\b',
);

int _seconds(String time) {
  var seconds = 0;
  for (final part in time.split(':')) {
    seconds = seconds * 60 + int.parse(part);
  }
  return seconds;
}

String _linkify(String content) =>
    content.replaceAllMapped(_contentLinkRe, (match) {
      if (match[1] != null) return '[${match[0]}](${match[0]})';
      if (match[2] case final episode?) {
        return '[${match[0]}](time_ep://$episode/${_seconds(match[3]!)})';
      }
      if (match[4] case final time?) return '[$time](time://${_seconds(time)})';
      return match[0]!;
    });

typedef CommentSeekCallback = void Function(int? part, Duration position);

Future<bool> sendComment(
  int pid,
  String text, {
  int rid = 0,
  String runame = '',
}) async {
  if (!apiTransport.session.isLoggedIn) {
    showSnackBar(
      bangumiSession.isConnected
          ? 'Bangumi 登录不能回复 AniBaka 评论，请先登录 AniBaka'
          : '登录后才能评论~',
    );
    return false;
  }
  try {
    await addComment(pid, text, replyId: rid, replyTo: runame);
    showSnackBar('发射成功');
    return true;
  } catch (error) {
    showSnackBar(error.toString());
    return false;
  }
}

Color _muted(ThemeData theme, [double alpha = 0.7]) =>
    theme.colorScheme.onSurfaceVariant.withValues(alpha: alpha);

class _Avatar extends StatelessWidget {
  const _Avatar.network(this.source, this.size) : isAccount = false;
  const _Avatar.account(this.source, this.size) : isAccount = true;
  final String source;
  final bool isAccount;
  final double size;

  @override
  Widget build(BuildContext context) {
    final pixels = (size * MediaQuery.devicePixelRatioOf(context)).ceil();
    final url = isAccount
        ? getAvatar(avatar: source, size: pixels <= 40 ? 40 : 100)
        : source;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size / 2),
      child: SizedBox.square(
        dimension: size,
        child: ColoredBox(
          color: Theme.of(context).colorScheme.primaryContainer,
          child: url.isEmpty
              ? Icon(Icons.person_rounded, size: size * 0.6)
              : Image(
                  image: ResizeImage(
                    CachedNetworkImageProvider(url),
                    width: pixels,
                  ),
                  fit: BoxFit.cover,
                  filterQuality: FilterQuality.low,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
        ),
      ),
    );
  }
}

Widget _commentDivider(ThemeData theme, {double indent = 0}) => Divider(
  height: 1,
  thickness: 0,
  indent: indent,
  color: theme.colorScheme.onSurface.withValues(alpha: 0.08),
);

Widget _tag(String text, Color color) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
  decoration: BoxDecoration(
    color: color.withValues(alpha: 0.12),
    borderRadius: BorderRadius.circular(6),
  ),
  child: Text(
    text,
    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: color),
  ),
);

Widget _tile(
  ThemeData theme, {
  required Widget avatar,
  required String name,
  required String time,
  required List<Widget> body,
  Color? nameColor,
  List<Widget> badges = const [],
  Widget? trailing,
}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 10),
  child: Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      avatar,
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Row(
                    spacing: 6,
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: nameColor,
                          ),
                        ),
                      ),
                      ...badges,
                      Text(
                        time,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: _muted(theme, 0.5),
                        ),
                      ),
                    ],
                  ),
                ),
                ?trailing,
              ],
            ),
            const SizedBox(height: 4),
            ...body,
          ],
        ),
      ),
    ],
  ),
);

Widget _replyBox(ThemeData theme, List<Widget> lines) => Container(
  width: double.infinity,
  margin: const EdgeInsets.only(top: 8),
  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
  decoration: BoxDecoration(
    color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
    borderRadius: BorderRadius.circular(12),
  ),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 6,
    children: [
      for (var i = 0; i < lines.length; i++) ...[
        if (i > 0) _commentDivider(theme),
        lines[i],
      ],
    ],
  ),
);

Widget _replyLine(
  ThemeData theme,
  String name,
  String content, {
  required Widget avatar,
  String? target,
}) {
  final strong = TextStyle(
    fontWeight: FontWeight.w600,
    color: theme.colorScheme.onSurface,
  );
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 8,
    children: [
      avatar,
      Expanded(
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(text: name, style: strong),
              if (target != null) ...[
                const TextSpan(text: ' 回复 '),
                TextSpan(text: target, style: strong),
              ],
              TextSpan(text: '：$content'),
            ],
          ),
          style: theme.textTheme.bodySmall?.copyWith(
            height: 1.5,
            color: _muted(theme, 1),
          ),
        ),
      ),
    ],
  );
}

final _savingImages = <String>{};

Future<void> _saveImage(String url) async {
  if (!_savingImages.add(url)) return;
  HapticFeedback.mediumImpact();
  try {
    final path = await saveImage(url);
    if (path != null) showSnackBar('保存图片路径：$path');
  } catch (_) {
    showSnackBar('图片保存失败，请重试', isError: true);
  } finally {
    _savingImages.remove(url);
  }
}

class _CommentImage extends StatelessWidget {
  const _CommentImage(this.url, this.constraints);

  final String url;
  final BoxConstraints constraints;

  @override
  Widget build(BuildContext context) {
    final density = MediaQuery.devicePixelRatioOf(context);
    return GestureDetector(
      onTap: () => previewImage(context, url),
      onLongPress: () => _saveImage(url),
      child: Container(
        constraints: constraints,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: AppSkeletonizer.baseColor(Theme.of(context)),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Image(
          image: ResizeImage(
            CachedNetworkImageProvider(url),
            width: (constraints.maxWidth * density).ceil(),
            height: (constraints.maxHeight * density).ceil(),
            policy: ResizeImagePolicy.fit,
          ),
          fit: BoxFit.cover,
          frameBuilder: (_, child, frame, _) =>
              frame == null ? const SizedBox(width: 240, height: 160) : child,
          errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
        ),
      ),
    );
  }
}

Widget _hint(ThemeData theme, IconData icon, String text) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 40),
  child: Column(
    mainAxisSize: MainAxisSize.min,
    spacing: 8,
    children: [
      Icon(icon, size: 36, color: _muted(theme, 0.25)),
      Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(color: _muted(theme, 0.6)),
      ),
    ],
  ),
);

typedef CommentReplyCallback =
    Future<bool> Function(String text, int rid, String runame);

/// AniBaka 评论的惰性 Sliver，直接嵌入 [CustomScrollView]，避免 shrinkWrap 全量构建。
/// [comments] 为 null 表示加载中；数据由调用方持有。
class CommentList extends StatefulWidget {
  const CommentList({
    required this.comments,
    required this.onReply,
    this.onOpenPost,
    this.onSeek,
    super.key,
  });

  final List<Map>? comments;
  final CommentReplyCallback onReply;
  final ValueChanged<int>? onOpenPost;
  final CommentSeekCallback? onSeek;

  @override
  State<CommentList> createState() => _CommentListState();
}

class _CommentListState extends State<CommentList> {
  // Each comment occupies one row plus its replies. Pagination only appends.
  final _rowEnds = <int>[];

  @override
  void didUpdateWidget(CommentList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.comments, widget.comments)) _rowEnds.clear();
  }

  int _commentAt(int row) {
    var low = 0;
    var high = _rowEnds.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (_rowEnds[mid] <= row) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  static final _styles = Expando<MarkdownStyleSheet>();

  // The comments API prepends the same global notice to every channel.
  static bool _isPinned(Map comment) =>
      comment['id'] == -1 && comment['pid'] == 0;

  static String _pinnedId(Map comment) =>
      'pinned_comment_${host}_${comment['id']}';

  static MarkdownStyleSheet _markdownStyle(ThemeData theme) {
    final scheme = theme.colorScheme;
    return MarkdownStyleSheet(
      p: theme.textTheme.bodyMedium?.copyWith(fontSize: 15, height: 1.6),
      a: TextStyle(color: scheme.primary, fontWeight: FontWeight.w500),
      code: TextStyle(
        fontFamily: 'Source Code Pro',
        fontSize: 13,
        backgroundColor: scheme.onSurface.withValues(alpha: 0.06),
      ),
      blockquote: TextStyle(color: _muted(theme)),
      blockquotePadding: const EdgeInsets.only(left: 12),
      blockquoteDecoration: BoxDecoration(
        border: Border(
          left: BorderSide(
            width: 3,
            color: scheme.primary.withValues(alpha: 0.4),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: contentVisibility,
    builder: (context, _) {
      final theme = Theme.of(context);
      final comments = widget.comments;
      if (comments == null) {
        return SliverToBoxAdapter(
          child: _hint(theme, Icons.forum_outlined, '正在加载评论'),
        );
      }
      final pinned = comments.isNotEmpty && _isPinned(comments.first)
          ? comments.first
          : null;
      final start =
          pinned != null &&
              contentVisibility.isDismissed(
                _pinnedId(pinned),
                pinned['content'] as String? ?? '',
              )
          ? 1
          : 0;
      if (comments.length == start) {
        return SliverToBoxAdapter(
          child: start > 0
              ? null
              : _hint(theme, Icons.mode_comment_outlined, '留下第一条评论吧'),
        );
      }
      var rows = _rowEnds.lastOrNull ?? 0;
      for (var i = _rowEnds.length; i < comments.length; i++) {
        rows += 1 + ((comments[i]['replies'] as List?)?.length ?? 0);
        _rowEnds.add(rows);
      }
      final skip = start == 0 ? 0 : _rowEnds.first;
      final style = _styles[theme] ??= _markdownStyle(theme);
      return Obx(() {
        final user = apiTransport.session.user.value;
        return SliverList.builder(
          itemCount: rows - skip,
          addAutomaticKeepAlives: false,
          itemBuilder: (_, index) {
            final row = index + skip;
            final group = _commentAt(row);
            final comment = comments[group];
            final firstRow = group == 0 ? 0 : _rowEnds[group - 1];
            if (row != firstRow) {
              final replies = comment['replies'] as List;
              final reply = replies[_rowEnds[group] - row - 1] as Map;
              final name = reply['uname'] as String? ?? '';
              return Padding(
                key: ValueKey((comment['id'], reply['id'])),
                padding: const EdgeInsets.only(left: 48),
                child: ColoredBox(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: GestureDetector(
                      onTap: user.isLoggedIn
                          ? () => _replyTo(
                              context,
                              widget.onReply,
                              comment['id'] as int,
                              name,
                            )
                          : null,
                      onDoubleTap:
                          user.isLoggedIn &&
                              (user.level > 1 || user.id == reply['uid'])
                          ? () => _deleteComment(reply['id'])
                          : null,
                      child: _replyLine(
                        theme,
                        name,
                        reply['content'] as String? ?? '',
                        avatar: _Avatar.account(reply['uqq'] ?? '', 24),
                        target: switch (reply['runame']) {
                          final String target
                              when target.isNotEmpty &&
                                  target != (comment['uname'] ?? '匿名') =>
                            target,
                          _ => null,
                        },
                      ),
                    ),
                  ),
                ),
              );
            }
            final card = _CommentCard(
              comment: comment,
              markdownStyle: style,
              onOpenPost: widget.onOpenPost,
              onSeek: widget.onSeek,
              onReply: widget.onReply,
              onDismiss: _isPinned(comment)
                  ? () => contentVisibility.dismiss(
                      _pinnedId(comment),
                      comment['content'] as String? ?? '',
                    )
                  : null,
            );
            return Column(
              key: ValueKey(comment['id']),
              children: [
                if (index > 0) _commentDivider(theme, indent: 48),
                card,
              ],
            );
          },
        );
      });
    },
  );
}

void _deleteComment(Object? id) {
  HapticFeedback.mediumImpact();
  launchUrlString(
    '$host/comment/delete/$id?token=${apiTransport.session.token}',
  );
}

Future<void> _replyTo(
  BuildContext context,
  CommentReplyCallback send,
  int commentId,
  String name,
) => CommentInputWidget.show(context, (text) => send(text, commentId, name));

class _CommentCard extends StatefulWidget {
  const _CommentCard({
    required this.comment,
    required this.markdownStyle,
    required this.onReply,
    this.onOpenPost,
    this.onSeek,
    this.onDismiss,
  });

  final Map comment;
  final MarkdownStyleSheet markdownStyle;
  final CommentReplyCallback onReply;
  final ValueChanged<int>? onOpenPost;
  final CommentSeekCallback? onSeek;
  final VoidCallback? onDismiss;

  @override
  State<_CommentCard> createState() => _CommentCardState();
}

class _CommentCardState extends State<_CommentCard> {
  String? _content;
  MarkdownStyleSheet? _style;
  late Widget _body;
  bool _liking = false;

  void _onTapLink(String _, String? url, String _) {
    if (url == null) return;
    if (url.startsWith('time://') || url.startsWith('time_ep://')) {
      final match = _timeLinkRe.firstMatch(url);
      final seconds = match == null ? null : int.tryParse(match[2]!);
      final part = match?[1];
      final number = part == null ? null : int.tryParse(part);
      if (seconds == null || (part != null && number == null)) {
        showSnackBar('无效的时间跳转值');
        return;
      }
      widget.onSeek?.call(number, Duration(seconds: seconds));
      return;
    }
    final post = _postLinkRe.firstMatch(url);
    final open = widget.onOpenPost;
    if (post != null && open != null) {
      final id = int.tryParse(post[1]!);
      if (id != null) open(id);
      return;
    }
    launchUrlString(
      post == null ? url : 'https://www.anibaka.com/play/$url',
      mode: LaunchMode.externalApplication,
    );
  }

  Future<void> _like(String userName) async {
    if (_liking) return;
    _liking = true;
    try {
      widget.comment['uv'] = await updateCommentUv(
        widget.comment['id'],
        userName,
      );
      if (mounted) setState(() {});
    } catch (_) {
      showSnackBar('操作失败');
    } finally {
      _liking = false;
    }
  }

  Widget _action(
    ThemeData theme,
    IconData icon,
    VoidCallback onTap, [
    Color? color,
  ]) => IconButton(
    onPressed: () {
      HapticFeedback.selectionClick();
      onTap();
    },
    visualDensity: VisualDensity.compact,
    iconSize: 17,
    color: color ?? _muted(theme, 0.5),
    icon: Icon(icon),
  );

  @override
  Widget build(BuildContext context) {
    final comment = widget.comment;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final content = comment['content'] as String? ?? '';
    if (content != _content || _style != widget.markdownStyle) {
      _content = content;
      _style = widget.markdownStyle;
      // Keep selection while avoiding one EditableText/Scrollable per paragraph.
      _body = SelectionArea(
        child: MarkdownBody(
          data: _linkify(content),
          onTapLink: _onTapLink,
          styleSheet: widget.markdownStyle,
          imageBuilder: (uri, _, _) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: _CommentImage(
              uri.toString(),
              const BoxConstraints(maxWidth: 240, maxHeight: 300),
            ),
          ),
        ),
      );
    }
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final isVip = (comment['uviptime'] as num? ?? 0) > now;
    final isUp = (comment['ulevel'] as num? ?? 0) > 1;
    final accent = isUp
        ? scheme.secondary
        : isVip
        ? scheme.primary
        : null;
    final user = apiTransport.session.user.value;
    final likes = comment['uv'] as String? ?? '';
    final liked = user.isLoggedIn && likes.contains(user.name);
    final name = comment['uname'] as String? ?? '匿名';

    return _tile(
      theme,
      avatar: _Avatar.account(comment['uqq'] ?? '', 36),
      name: name,
      nameColor: accent,
      time: DateTime.parse(comment['time'] as String).toRelativeTime(),
      badges: [
        if (accent != null)
          SvgPicture.asset(
            isVip ? 'assets/dahuiyuan.svg' : 'assets/upzhu.svg',
            width: 14,
            height: 14,
            colorFilter: ColorFilter.mode(accent, BlendMode.srcIn),
          ),
        if (widget.onDismiss != null) _tag('置顶', scheme.primary),
      ],
      trailing: widget.onDismiss == null
          ? null
          : IconButton(
              tooltip: '关闭置顶评论，内容更新后再次显示',
              onPressed: widget.onDismiss,
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              color: _muted(theme, 0.5),
              icon: const Icon(Icons.close_rounded),
            ),
      body: [
        _body,
        if (user.isLoggedIn)
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (user.level > 1 || user.id == comment['uid'])
                _action(
                  theme,
                  Icons.delete_outline_rounded,
                  () => _deleteComment(comment['id']),
                ),
              _action(
                theme,
                liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                () => _like(user.name),
                liked ? scheme.primary : null,
              ),
              _action(
                theme,
                Icons.chat_bubble_outline_rounded,
                () => _replyTo(
                  context,
                  widget.onReply,
                  comment['id'] as int,
                  name,
                ),
              ),
            ],
          ),
        if (likes.isNotEmpty)
          _replyBox(theme, [
            Text.rich(
              TextSpan(
                children: [
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Icon(
                      Icons.favorite_rounded,
                      size: 13,
                      color: scheme.primary,
                    ),
                  ),
                  TextSpan(text: ' $likes'),
                ],
              ),
              style: theme.textTheme.bodySmall?.copyWith(color: _muted(theme)),
            ),
          ]),
      ],
    );
  }
}

class CommentInputWidget extends StatefulWidget {
  const CommentInputWidget({
    required this.onSendComment,
    this.isInline = true,
    super.key,
  });

  final bool isInline;
  final Future<bool> Function(String) onSendComment;

  static Future<void> show(
    BuildContext context,
    Future<bool> Function(String) send,
  ) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: CommentInputWidget(isInline: false, onSendComment: send),
      ),
    ),
  );

  @override
  State<CommentInputWidget> createState() => _CommentInputWidgetState();
}

class _CommentInputWidgetState extends State<CommentInputWidget> {
  final _controller = TextEditingController();
  bool _showEmoji = false;
  bool _sending = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _insertEmoji(String emoji) {
    final value = _controller.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    _controller.value = TextEditingValue(
      text: value.text.replaceRange(selection.start, selection.end, emoji),
      selection: TextSelection.collapsed(
        offset: selection.start + emoji.length,
      ),
    );
  }

  Future<void> _send() async {
    if (_sending) return;
    final draft = _controller.text;
    final text = draft.trim();
    if (text.isEmpty) return;
    setState(() => _sending = true);
    HapticFeedback.lightImpact();
    try {
      final sent = await widget.onSendComment(text);
      if (!sent || !mounted || _controller.text != draft) return;
      if (widget.isInline) {
        _controller.clear();
        FocusScope.of(context).unfocus();
        _showEmoji = false;
      } else if (ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: widget.isInline
          ? BoxDecoration(
              color: theme.scaffoldBackgroundColor,
              border: Border(
                top: BorderSide(
                  color: theme.dividerColor.withValues(alpha: 0.08),
                ),
              ),
            )
          : null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            spacing: 8,
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  autofocus: !widget.isInline,
                  minLines: 1,
                  maxLines: 5,
                  textInputAction: TextInputAction.newline,
                  decoration: InputDecoration(
                    hintText: '发个友好的文字见证当下',
                    isDense: true,
                    filled: true,
                    fillColor: scheme.onSurface.withValues(alpha: 0.05),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide.none,
                    ),
                    prefixIcon: IconButton(
                      tooltip: '颜文字',
                      onPressed: () => setState(() => _showEmoji = !_showEmoji),
                      color: _showEmoji ? scheme.primary : null,
                      icon: const Icon(Icons.emoji_emotions_outlined),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: ValueListenableBuilder(
                  valueListenable: _controller,
                  builder: (_, value, _) => IconButton.filled(
                    tooltip: '发送',
                    onPressed: _sending || value.text.trim().isEmpty
                        ? null
                        : _send,
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
                ),
              ),
            ],
          ),
          if (_showEmoji)
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.only(top: 8),
                children: [
                  for (final emoji in _emojis)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ActionChip(
                        label: Text(emoji),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onPressed: () => _insertEmoji(emoji),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

Widget _bgmTile(ThemeData theme, BgmEpisodeComment comment) => _tile(
  theme,
  avatar: _Avatar.network(comment.avatarUrl, 36),
  name: comment.name,
  time: DateTime.fromMillisecondsSinceEpoch(
    comment.createdAt * 1000,
  ).toRelativeTime(),
  body: [
    if (comment.content.isNotEmpty)
      Text(
        comment.content,
        style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
      ),
    if (comment.images.isNotEmpty)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final url in comment.images)
              _CommentImage(
                url,
                const BoxConstraints.tightFor(width: 120, height: 120),
              ),
          ],
        ),
      ),
    if (comment.replies.isNotEmpty)
      _replyBox(theme, [
        for (final reply in comment.replies)
          _replyLine(
            theme,
            reply.name,
            reply.content,
            avatar: _Avatar.network(reply.avatarUrl, 24),
          ),
      ]),
  ],
);

/// 聚合 Baka 与 Bangumi 两个来源的评论。
class EpisodeComments extends StatefulWidget {
  EpisodeComments({required this.postId, required this.episode, this.onSeek})
    : super(key: ValueKey(postId));

  final int postId;
  final CommentSeekCallback? onSeek;
  final ({int? bgmEpisodeId, String title}) episode;

  @override
  State<EpisodeComments> createState() => _EpisodeCommentsState();
}

class _EpisodeCommentsState extends State<EpisodeComments>
    with AutomaticKeepAliveClientMixin<EpisodeComments> {
  late Future<List<Map>> _comments = getComments(widget.postId, 100);
  Future<List<BgmEpisodeComment>>? _bgm;

  @override
  bool get wantKeepAlive => true;

  @override
  void didUpdateWidget(EpisodeComments oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.episode.bgmEpisodeId != oldWidget.episode.bgmEpisodeId) {
      _bgm = null;
    }
  }

  Future<bool> _reply(String text, int rid, String runame) async {
    if (!mounted) return false;
    final sent = await sendComment(
      widget.postId,
      text,
      rid: rid,
      runame: runame,
    );
    if (sent && mounted) {
      setState(() => _comments = getComments(widget.postId, 100));
    }
    return sent;
  }

  Future<bool> _send(String text) async {
    if (apiTransport.session.isLoggedIn || !bangumiSession.isConnected) {
      return _reply(text, 0, '');
    }

    final episodeId = widget.episode.bgmEpisodeId;
    if (episodeId == null) {
      showSnackBar('当前条目无法定位到 Bangumi 剧集', isError: true);
      return false;
    }
    final confirmed = await showAppConfirmDialog(
      context,
      title: '前往 Bangumi 发表评论',
      content: '复制这条评论并打开对应的 Bangumi 剧集页？你可以在该页面粘贴并发布。',
      confirmText: '复制并打开',
      cancelText: '取消',
    );
    if (!confirmed || !mounted || widget.episode.bgmEpisodeId != episodeId) {
      return false;
    }

    try {
      await Clipboard.setData(ClipboardData(text: text));
      final opened = await launchUrlString(
        'https://bgm.tv/ep/$episodeId',
        mode: LaunchMode.externalApplication,
      );
      showSnackBar(
        opened ? '评论内容已复制，请在 Bangumi 页面粘贴并发布' : '无法打开浏览器',
        isError: !opened,
      );
      return opened;
    } catch (error) {
      showSnackBar(error.toString(), isError: true);
      return false;
    }
  }

  Widget _section(ThemeData theme, String label, Color color, [String? note]) =>
      SliverPadding(
        padding: const EdgeInsets.only(top: 16, bottom: 2),
        sliver: SliverToBoxAdapter(
          child: Row(
            spacing: 8,
            children: [
              _tag(label, color),
              if (note != null)
                Text(
                  note,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: _muted(theme, 0.5),
                  ),
                ),
              Expanded(
                child: Divider(
                  height: 1,
                  color: theme.dividerColor.withValues(alpha: 0.08),
                ),
              ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);

    final episodeName = widget.episode.title;
    return Column(
      children: [
        Expanded(
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                sliver: SliverMainAxisGroup(
                  slivers: [
                    SliverToBoxAdapter(
                      child: Text(
                        episodeName.isEmpty ? 'Baka 评论' : 'Baka · $episodeName',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    _section(theme, 'Baka', theme.colorScheme.primary),
                    FutureBuilder<List<Map>>(
                      future: _comments,
                      builder: (_, snapshot) => snapshot.hasError
                          ? SliverToBoxAdapter(
                              child: TextButton(
                                onPressed: () => setState(
                                  () => _comments = getComments(
                                    widget.postId,
                                    100,
                                  ),
                                ),
                                child: const Text('加载评论失败，点击重试'),
                              ),
                            )
                          : CommentList(
                              comments: snapshot.data,
                              onReply: _reply,
                              onSeek: widget.onSeek,
                            ),
                    ),
                    if (widget.episode.bgmEpisodeId case final id?) ...[
                      _section(theme, 'Bangumi', _bgmColor, '仅查看'),
                      FutureBuilder<List<BgmEpisodeComment>>(
                        key: ValueKey(('bgm', id)),
                        future: _bgm ??= getBgmEpisodeCommentPreview(id),
                        builder: (_, snapshot) {
                          if (snapshot.hasError) {
                            return SliverToBoxAdapter(
                              child: TextButton(
                                onPressed: () => setState(
                                  () => _bgm = getBgmEpisodeCommentPreview(id),
                                ),
                                child: const Text('加载剧评失败，点击重试'),
                              ),
                            );
                          }
                          final comments = snapshot.data;
                          if (comments == null || comments.isEmpty) {
                            return SliverToBoxAdapter(
                              child: _hint(
                                theme,
                                Icons.forum_outlined,
                                comments == null ? '正在加载剧评' : '暂无剧评',
                              ),
                            );
                          }
                          return SliverList.separated(
                            itemCount: comments.length,
                            addAutomaticKeepAlives: false,
                            separatorBuilder: (_, _) =>
                                _commentDivider(theme, indent: 48),
                            itemBuilder: (_, index) =>
                                _bgmTile(theme, comments[index]),
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        CommentInputWidget(onSendComment: _send),
      ],
    );
  }
}
