import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:flutter/material.dart';

/// 统一的 TV 详情分区外壳：带主题色竖条标题、计数副标和焦点激活回调。
class TvDetailSection extends StatelessWidget {
  const TvDetailSection({
    required this.title,
    required this.child,
    this.subtitle,
    this.trailing,
    this.onFocused,
    super.key,
  });

  final String title;
  final Widget child;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onFocused;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (focused) onFocused?.call();
      },
      child: Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 40),
              child: Row(
                children: [
                  Container(
                    width: 4,
                    height: 18,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    title,
                    style: TextStyle(
                      color: context.tvTextColor,
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(width: 10),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        color: context.tvTextSecondaryColor,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                  if (trailing != null) ...[const Spacer(), trailing!],
                ],
              ),
            ),
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    );
  }
}
