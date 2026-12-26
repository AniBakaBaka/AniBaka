import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class TvFocusable extends StatefulWidget {
  final Widget child;
  final VoidCallback onPressed;
  final bool autofocus;
  final FocusNode? focusNode;
  final BorderRadius borderRadius;
  final double focusScale;
  final double focusBorderWidth;
  final bool enableGlow;
  final KeyEventResult Function(KeyEvent event)? customKeyHandler;
  final ValueChanged<bool>? onFocusChange;

  const TvFocusable({
    required this.child,
    required this.onPressed,
    this.autofocus = false,
    this.focusNode,
    this.borderRadius = const BorderRadius.all(Radius.circular(12)),
    this.focusScale = 1.05,
    this.focusBorderWidth = 3.0,
    this.enableGlow = true,
    this.customKeyHandler,
    this.onFocusChange,
    super.key,
  });

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable> {
  static const Duration _focusAnimDuration = Duration(milliseconds: 150);

  bool _isFocused = false;

  void _onFocusChanged(bool hasFocus) {
    if (_isFocused == hasFocus) return;
    setState(() => _isFocused = hasFocus);
    widget.onFocusChange?.call(hasFocus);
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
    final custom = widget.customKeyHandler;
    if (custom != null) {
      final result = custom(event);
      if (result != KeyEventResult.ignored) return result;
    }
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.select ||
            event.logicalKey == LogicalKeyboardKey.enter)) {
      widget.onPressed();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final focusColor = Theme.of(context).colorScheme.primary;
    final scale = _isFocused ? widget.focusScale : 1.0;

    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onFocusChange: _onFocusChanged,
      onKeyEvent: _onKeyEvent,
      child: GestureDetector(
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : _focusAnimDuration,
          curve: Curves.easeOutCubic,
          transform: widget.focusScale != 1
              ? Matrix4.diagonal3Values(scale, scale, 1)
              : null,
          transformAlignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: widget.borderRadius,
            border: Border.all(
              color: _isFocused ? focusColor : Colors.transparent,
              width: widget.focusBorderWidth,
            ),
            boxShadow: widget.enableGlow && _isFocused
                ? [
                    BoxShadow(
                      color: focusColor.withValues(alpha: 0.4),
                      blurRadius: 20,
                      spreadRadius: 2,
                    ),
                  ]
                : null,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

class TvFocusableChip extends StatelessWidget {
  final String label;
  final bool isSelected;
  final VoidCallback onPressed;
  final IconData? icon;
  final double fontSize;

  const TvFocusableChip({
    required this.label,
    required this.onPressed,
    this.isSelected = false,
    this.icon,
    this.fontSize = 18,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primaryColor = theme.colorScheme.primary;

    return TvFocusable(
      onPressed: onPressed,
      borderRadius: BorderRadius.circular(24),
      focusScale: 1.08,
      enableGlow: false,
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected
              ? primaryColor
              : theme.cardColor.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(
                icon,
                size: fontSize + 2,
                color: isSelected
                    ? context.tvTextColor
                    : context.tvTextSecondaryColor,
              ),
              const SizedBox(width: 8),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                color: isSelected
                    ? context.tvTextColor
                    : context.tvTextSecondaryColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
