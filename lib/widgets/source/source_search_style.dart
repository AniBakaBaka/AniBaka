import 'package:baka/instance.dart';
import 'package:baka/widgets/common/app_network_image.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';
import 'package:baka/widgets/source/source_widgets.dart' show SourceIcon;
import 'package:flutter/material.dart';

/// 选源的筛选项、线路和卡片共用同一套焦点与选中状态。
class SourceSearchStyle {
  static const wideBreakpoint = 700.0;

  SourceSearchStyle(BuildContext context, BoxConstraints box, this._visualFor)
    : colors = Theme.of(context).colorScheme,
      label = Theme.of(context).textTheme.labelLarge!,
      motion = MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 150) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    mobile = !tv && box.maxWidth < wideBreakpoint;
    wide =
        box.maxWidth >= wideBreakpoint && box.maxHeight >= 380 && scale <= 1.5;
    final width = (box.maxWidth - (wide ? sidebar : 0) - 2 * inset) / scale;
    splitCard = width >= (tv ? 610 : 570);
    compact = width < 285;
  }

  final ({String iconUrl, String baseUrl})? Function(String key) _visualFor;
  final ColorScheme colors;
  final TextStyle label;
  final Duration motion;
  final tv = Instances.isTV;
  late final bool mobile, wide, splitCard, compact;

  double get sidebar => tv ? 248 : 210;
  double get inset => tv
      ? 24
      : mobile
      ? 12
      : 16;
  double get cardInset => mobile ? 8 : 12;
  double get font => tv ? 17 : 13;
  Color get secondary => colors.onSurface.withValues(alpha: .72);
  Color get border => colors.onSurface.withValues(alpha: .09);
  Color get panel => colors.surface.withValues(alpha: .88);
  Color get ready => colors.brightness == Brightness.dark
      ? const Color(0xFF78DDB3)
      : const Color(0xFF087553);

  Widget icon(String? key, String name) {
    final size = tv ? 24.0 : mobile ? 16.0 : 18.0;
    if (key == null) return Icon(Icons.layers_rounded, size: size);
    final visual = _visualFor(key);
    return SourceIcon(
      name: name,
      iconUrl: visual?.iconUrl,
      baseUrl: visual?.baseUrl,
      size: size,
      radius: 5,
    );
  }

  Widget poster(String url, double width) => SizedBox(
    width: width,
    height: width * 1.45,
    child: AppNetworkImage(
      imageUrl: url,
      memCacheWidth: (width * 3).ceil(),
      borderRadius: BorderRadius.circular(10),
    ),
  );

  Widget button({
    required Widget child,
    required VoidCallback? onPressed,
    bool selected = false,
    bool autofocus = false,
    bool card = false,
    String? tooltip,
    Key? key,
  }) {
    final color = selected ? colors.primary : colors.onSurface;
    final chip = mobile && !card;
    final button = TextButton(
      autofocus: autofocus,
      onPressed: onPressed,
      style:
          TextButton.styleFrom(
            foregroundColor: color,
            backgroundColor: card
                ? Colors.transparent
                : selected
                ? Color.alphaBlend(
                    colors.primary.withValues(alpha: .14),
                    colors.surface,
                  )
                : panel,
            minimumSize: Size(
              chip ? 40 : 0,
              tv
                  ? 52
                  : wide || chip
                  ? 40
                  : 44,
            ),
            padding: EdgeInsets.symmetric(
              horizontal: card
                  ? cardInset
                  : mobile
                  ? 7
                  : 10,
              vertical: card ? cardInset : 6,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(card ? 16 : chip ? 9 : 12),
            ),
            textStyle: label.copyWith(
              fontSize: chip ? 12 : font,
              fontWeight: FontWeight.w600,
            ),
            // 选项视觉高度为 32，保留 40 的点击区域。
            visualDensity: chip ? const VisualDensity(vertical: -2) : VisualDensity.standard,
            tapTargetSize: chip ? MaterialTapTargetSize.padded : MaterialTapTargetSize.shrinkWrap,
            animationDuration: motion,
          ).copyWith(
            side: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.focused)) {
                return BorderSide(color: colors.primary, width: tv ? 3 : 2);
              }
              if (card) return BorderSide.none;
              return BorderSide(
                color: selected
                    ? colors.primary.withValues(alpha: .48)
                    : border,
              );
            }),
          ),
      child: child,
    );
    return Semantics(
      key: key,
      selected: selected,
      child: tooltip == null
          ? button
          : PlatformTooltip(message: tooltip, child: button),
    );
  }
}
