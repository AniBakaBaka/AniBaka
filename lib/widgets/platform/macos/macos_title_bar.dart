import 'package:baka/widgets/platform/desktop_title_bar.dart';
import 'package:flutter/material.dart';
import 'package:bitsdojo_window/bitsdojo_window.dart';

class MacOSTitleBar extends StatelessWidget {
  final Color? backgroundColor;
  final String? title;

  const MacOSTitleBar({super.key, this.backgroundColor, this.title});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return DesktopTitleBarShell(
      height: 40,
      backgroundColor: backgroundColor,
      darkDefaultBg: const Color(0xFF2D2D2D),
      border: Border(
        bottom: BorderSide(
          color: isDark
              ? Colors.white.withValues(alpha: 0.1)
              : Colors.black.withValues(alpha: 0.1),
          width: 0.5,
        ),
      ),
      child: MoveWindow(
        child: Center(
          child: title != null
              ? Text(
                  title!,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: DesktopTitleBarShell.resolveForeground(
                      context,
                      null,
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ),
    );
  }
}
