import 'package:baka/app/app_runtime.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';
import 'package:get/get.dart';
import 'package:flutter/material.dart';
import 'package:bitsdojo_window/bitsdojo_window.dart';

class WindowsTitleBar extends StatelessWidget {
  static const height = 32.0;

  final Color? backgroundColor;
  final Color? foregroundColor;

  const WindowsTitleBar({
    super.key,
    this.backgroundColor,
    this.foregroundColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bgColor =
        backgroundColor ??
        theme.appBarTheme.backgroundColor ??
        (isDark ? const Color(0xFF202020) : const Color(0xFFF5F5F5));
    final fgColor =
        foregroundColor ??
        theme.appBarTheme.foregroundColor ??
        (isDark ? Colors.white70 : Colors.black87);

    final maximized = appWindow.isMaximized;
    return Container(
      width: MediaQuery.sizeOf(context).width,
      height: height,
      color: bgColor,
      child: WindowTitleBarBox(
        child: Row(
          children: [
            Expanded(child: MoveWindow()),
            _WindowButton(
              tooltip: '最小化',
              icon: Icons.remove,
              onPressed: () => appWindow.minimize(),
              color: fgColor,
            ),
            _WindowButton(
              tooltip: maximized ? '还原' : '最大化',
              icon: maximized ? Icons.filter_none : Icons.crop_square,
              onPressed: () => appWindow.maximizeOrRestore(),
              color: fgColor,
            ),
            _WindowButton(
              tooltip: '关闭',
              icon: Icons.close,
              onPressed: () async {
                await Get.find<AppRuntime>().close();
                appWindow.close();
              },
              color: fgColor,
              isCloseButton: true,
            ),
          ],
        ),
      ),
    );
  }
}

class _WindowButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final Color color;
  final bool isCloseButton;

  const _WindowButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    required this.color,
    this.isCloseButton = false,
  });

  @override
  Widget build(BuildContext context) {
    return PlatformTooltip(
      message: tooltip,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          hoverColor: isCloseButton
              ? Colors.redAccent
              : (Theme.of(context).brightness == Brightness.dark
                    ? Colors.white10
                    : Colors.black12),
          onTap: onPressed,
          child: SizedBox(
            width: 46,
            height: WindowsTitleBar.height,
            child: Icon(icon, size: 15, color: color),
          ),
        ),
      ),
    );
  }
}
