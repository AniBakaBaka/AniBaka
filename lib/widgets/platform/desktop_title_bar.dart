import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:flutter/material.dart';

/// 桌面端（Windows / macOS）共用的标题栏容器与主题配色解析。
class DesktopTitleBarShell extends StatelessWidget {
  final double height;
  final Color? backgroundColor;
  final Color darkDefaultBg;
  final BoxBorder? border;
  final Widget child;

  const DesktopTitleBarShell({
    required this.height,
    required this.child,
    this.backgroundColor,
    this.darkDefaultBg = const Color(0xFF202020),
    this.border,
    super.key,
  });

  static Color resolveForeground(BuildContext context, Color? explicit) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return explicit ??
        theme.appBarTheme.foregroundColor ??
        (isDark ? Colors.white70 : Colors.black87);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bgColor =
        backgroundColor ??
        theme.appBarTheme.backgroundColor ??
        (isDark ? darkDefaultBg : const Color(0xFFF5F5F5));

    return Container(
      width: MediaQuery.sizeOf(context).width,
      height: height,
      decoration: BoxDecoration(color: bgColor, border: border),
      child: WindowTitleBarBox(child: child),
    );
  }
}
