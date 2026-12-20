import 'package:flutter/material.dart';

const _actionShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(12)),
);
const _actionStyle = ButtonStyle(
  padding: WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 12)),
  shape: WidgetStatePropertyAll(_actionShape),
);
final _boldPattern = RegExp(r'\*\*(.*?)\*\*');

class AppDialog extends StatelessWidget {
  final String title;
  final Widget? content;
  final Widget? actions;

  const AppDialog({required this.title, super.key, this.content, this.actions});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      backgroundColor: theme.colorScheme.surface,
      surfaceTintColor: theme.colorScheme.surfaceTint,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(24)),
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: (size.width * 0.9).clamp(280, 500),
          maxHeight: size.height * 0.8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                title,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
            if (content != null)
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                  child: SingleChildScrollView(child: content),
                ),
              ),
            if (actions != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                child: actions,
              ),
          ],
        ),
      ),
    );
  }
}

/// 一个确认按钮，可选取消按钮；取消和关闭均不返回结果。
class AppDialogActions extends StatelessWidget {
  final String confirmText;
  final VoidCallback? onConfirm;
  final String? cancelText;
  final bool isDestructive;

  const AppDialogActions({
    required this.confirmText,
    required this.onConfirm,
    this.cancelText,
    this.isDestructive = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        if (cancelText != null) ...[
          Expanded(
            child: FilledButton.tonal(
              onPressed: () => Navigator.pop(context),
              style: _actionStyle,
              child: Text(cancelText!),
            ),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: cancelText == null && !isDestructive
              ? FilledButton.tonal(
                  onPressed: onConfirm,
                  style: _actionStyle,
                  child: Text(confirmText),
                )
              : FilledButton(
                  onPressed: onConfirm,
                  style: isDestructive
                      ? _actionStyle.copyWith(
                          backgroundColor: WidgetStatePropertyAll(colors.error),
                          foregroundColor: WidgetStatePropertyAll(
                            colors.onError,
                          ),
                        )
                      : _actionStyle,
                  child: Text(confirmText),
                ),
        ),
      ],
    );
  }
}

/// 确认返回输入内容，取消或关闭返回 null。
Future<String?> showAppInputDialog(
  BuildContext context, {
  required String title,
  String? hintText,
  String confirmText = '确定',
  bool obscureText = false,
  int maxLines = 1,
}) {
  var input = '';
  return showDialog<String>(
    context: context,
    builder: (context) {
      final theme = Theme.of(context);
      return AppDialog(
        title: title,
        content: TextField(
          autofocus: true,
          obscureText: obscureText,
          maxLines: maxLines,
          autocorrect: !obscureText,
          enableSuggestions: !obscureText,
          decoration: InputDecoration(
            hintText: hintText,
            filled: true,
            fillColor:
                theme.inputDecorationTheme.fillColor ??
                theme.colorScheme.surfaceContainerHighest,
            border: const OutlineInputBorder(
              borderRadius: BorderRadius.all(Radius.circular(12)),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: const BorderRadius.all(Radius.circular(12)),
              borderSide: BorderSide(
                color: theme.colorScheme.primary,
                width: 2,
              ),
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 12,
            ),
          ),
          onChanged: (value) => input = value,
          onSubmitted: maxLines == 1
              ? (value) => Navigator.pop(context, value)
              : null,
        ),
        actions: AppDialogActions(
          cancelText: '取消',
          confirmText: confirmText,
          onConfirm: () => Navigator.pop(context, input),
        ),
      );
    },
  );
}

/// 确认返回 true，取消或关闭返回 false。
Future<bool> showAppConfirmDialog(
  BuildContext context, {
  required String title,
  required String content,
  String confirmText = '确定',
  String cancelText = '取消',
  bool isDestructive = false,
  bool barrierDismissible = false,
}) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: barrierDismissible,
      builder: (context) => AppDialog(
        title: title,
        content: _formattedContent(context, content),
        actions: AppDialogActions(
          cancelText: cancelText,
          confirmText: confirmText,
          onConfirm: () => Navigator.pop(context, true),
          isDestructive: isDestructive,
        ),
      ),
    ) ==
    true;

Future<void> showAppInfoDialog(
  BuildContext context, {
  required String title,
  required String content,
  String buttonText = '我知道了',
  bool barrierDismissible = true,
  bool selectable = false,
}) => showDialog<void>(
  context: context,
  barrierDismissible: barrierDismissible,
  builder: (context) => AppDialog(
    title: title,
    content: selectable
        ? _formattedSelectableContent(context, content)
        : _formattedContent(context, content),
    actions: AppDialogActions(
      confirmText: buttonText,
      onConfirm: () => Navigator.pop(context),
    ),
  ),
);

Future<bool> showLogoutConfirmDialog(
  BuildContext context, {
  String title = '退出登录',
  String content = '确定退出 AniBaka 账号？',
  String confirmText = '退出',
  bool barrierDismissible = true,
}) => showAppConfirmDialog(
  context,
  title: title,
  content: content,
  confirmText: confirmText,
  isDestructive: true,
  barrierDismissible: barrierDismissible,
);

Future<void> showDisclaimerDialog(BuildContext context) => showAppInfoDialog(
  context,
  title: '免责声明',
  content:
      '本软件仅供学习与交流使用，所有资源均来源于互联网。\n\n'
      '1. 本软件不提供任何视频内容的存储或上传服务。\n'
      '2. 视频版权均归原作者所有，如有侵权请联系我们删除。\n'
      '3. 请勿将本软件用于任何商业目的。',
  buttonText: '我知道啦',
);

Widget _formattedSelectableContent(BuildContext context, String content) {
  final theme = Theme.of(context);
  return SelectableText(
    content,
    style: theme.textTheme.bodyMedium?.copyWith(
      height: 1.6,
      color: theme.colorScheme.onSurfaceVariant,
    ),
  );
}

Widget _formattedContent(BuildContext context, String content) {
  final theme = Theme.of(context);
  final style = theme.textTheme.bodyMedium!.copyWith(
    height: 1.6,
    color: theme.colorScheme.onSurfaceVariant,
  );
  final boldStyle = TextStyle(
    fontWeight: FontWeight.bold,
    color: theme.colorScheme.onSurface,
  );
  final spans = <InlineSpan>[];
  var lastEnd = 0;
  for (final match in _boldPattern.allMatches(content)) {
    if (match.start > lastEnd) {
      spans.add(TextSpan(text: content.substring(lastEnd, match.start)));
    }
    spans.add(TextSpan(text: match.group(1), style: boldStyle));
    lastEnd = match.end;
  }
  if (spans.isEmpty) return Text(content, style: style);
  if (lastEnd < content.length) {
    spans.add(TextSpan(text: content.substring(lastEnd)));
  }
  return Text.rich(TextSpan(children: spans), style: style);
}
