import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

bool isCompactPlayerPanel(BuildContext context) =>
    MediaQuery.sizeOf(context).shortestSide < 600;

bool isBottomPlayerPanel(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width < 600 && size.height > size.width;
}

EdgeInsets _playerPanelContentPadding(BuildContext context) =>
    isBottomPlayerPanel(context)
    ? const EdgeInsets.fromLTRB(12, 0, 12, 16)
    : isCompactPlayerPanel(context)
    ? const EdgeInsets.fromLTRB(8, 4, 8, 12)
    : const EdgeInsets.fromLTRB(16, 12, 16, 24);

ThemeData playerPanelTheme(
  ThemeData theme, {
  required bool bottom,
  required bool compact,
}) {
  final colors = ColorScheme.fromSeed(
    seedColor: theme.colorScheme.primary,
    brightness: Brightness.dark,
  );
  return theme.copyWith(
    iconTheme: const IconThemeData(color: Colors.white),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: colors.onSecondaryContainer),
    ),
    brightness: Brightness.dark,
    materialTapTargetSize: bottom
        ? MaterialTapTargetSize.padded
        : theme.materialTapTargetSize,
    visualDensity: compact ? VisualDensity.compact : theme.visualDensity,
    colorScheme: colors,
    textTheme: theme.textTheme.apply(
      bodyColor: Colors.white,
      displayColor: Colors.white,
    ),
    sliderTheme: SliderThemeData(
      trackHeight: compact ? 10 : 16,
      trackGap: compact ? 4 : 6,
      tickMarkShape: SliderTickMarkShape.noTickMark,
      trackShape: const GappedSliderTrackShape(),
      thumbShape: const HandleThumbShape(),
      thumbSize: WidgetStatePropertyAll(Size(4, compact ? 28 : 36)),
      activeTrackColor: colors.primary,
      inactiveTrackColor: colors.surfaceContainerHighest.withValues(alpha: 0.7),
      thumbColor: colors.primary,
      showValueIndicator: ShowValueIndicator.onDrag,
      padding: const EdgeInsets.symmetric(horizontal: 4),
    ),
    switchTheme: SwitchThemeData(
      thumbIcon: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? Icon(Icons.check_rounded, size: 16, color: colors.primary)
            : null,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: Size(44, compact ? 40 : 48),
        backgroundColor: colors.secondaryContainer.withValues(alpha: 0.66),
        foregroundColor: colors.onSecondaryContainer,
        shape: const StadiumBorder(),
      ),
    ),
  );
}

Future<void> showPlayerSettingsPanel(BuildContext context, Widget child) {
  if (context.findAncestorStateOfType<_PlayerSettingsPanelState>() != null) {
    return Navigator.of(context).push<void>(_panelRoute(child));
  }

  final theme = Theme.of(context);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 280),
    transitionBuilder: (context, animation, secondaryAnimation, child) {
      final remaining = 1 - Curves.easeOutCubic.transform(animation.value);
      return FadeTransition(
        opacity: animation,
        child: FractionalTranslation(
          translation: isBottomPlayerPanel(context)
              ? Offset(0, 0.25 * remaining)
              : Offset(0.15 * remaining, 0),
          child: child,
        ),
      );
    },
    pageBuilder: (context, animation, secondaryAnimation) {
      final media = MediaQuery.of(context);
      final screenWidth = media.size.width;
      final bottom = isBottomPlayerPanel(context);
      final compact = isCompactPlayerPanel(context) && !bottom;
      final width = bottom
          ? screenWidth
          : compact
          ? (screenWidth * (screenWidth < 600 ? 0.88 : 0.38))
                .clamp(280.0, 340.0)
                .clamp(0.0, screenWidth)
          : (screenWidth * 0.4).clamp(340.0, 440.0).clamp(0.0, screenWidth);
      final dialog = SafeArea(
        bottom: false,
        child: Dialog(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          insetPadding: EdgeInsets.zero,
          constraints: BoxConstraints.tightFor(
            width: width,
            height: bottom
                ? (media.size.height - media.padding.top - screenWidth * 9 / 16)
                      .clamp(0.0, media.size.height * 0.74)
                : null,
          ),
          alignment: bottom ? Alignment.bottomCenter : Alignment.centerRight,
          elevation: 0,
          child: _PlayerSettingsPanel(child: child),
        ),
      );
      // Finish the fade before the controls, including the right safe inset.
      final panelStart =
          ((screenWidth - media.padding.right - width) / screenWidth).clamp(
            0.0,
            1.0,
          );
      return Theme(
        data: playerPanelTheme(theme, bottom: bottom, compact: compact),
        child: compact
            ? Stack(
                children: [
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: const [
                              Color(0x00090E16),
                              Color(0x10090E16),
                              Color(0x38090E16),
                              Color(0x70090E16),
                              Color(0xAA090E16),
                              Color(0xCC090E16),
                              Color(0xDB090E16),
                            ],
                            stops: [
                              0,
                              panelStart * 0.2,
                              panelStart * 0.4,
                              panelStart * 0.65,
                              panelStart * 0.85,
                              panelStart,
                              1,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  dialog,
                ],
              )
            : dialog,
      );
    },
  );
}

PageRoute<T> _panelRoute<T>(Widget child) => PageRouteBuilder<T>(
  // Keep the previous page alive but offstage, so its translucent surface and
  // controls cannot show through the current page, even during a transition.
  pageBuilder: (_, _, _) => child,
  transitionDuration: Duration.zero,
  reverseTransitionDuration: Duration.zero,
);

class _PlayerSettingsPanel extends StatefulWidget {
  const _PlayerSettingsPanel({required this.child});

  final Widget child;

  @override
  State<_PlayerSettingsPanel> createState() => _PlayerSettingsPanelState();
}

class _PlayerSettingsPanelState extends State<_PlayerSettingsPanel>
    with SingleTickerProviderStateMixin {
  late NavigatorState _navigator;
  late final _dragOffset = AnimationController(vsync: this, upperBound: 240);

  @override
  void dispose() {
    _dragOffset.dispose();
    super.dispose();
  }

  void close() {
    if (ModalRoute.isCurrentOf(context) == true) Navigator.of(context).pop();
  }

  void startDrag(DragStartDetails details) => _dragOffset.stop();

  void updateDrag(DragUpdateDetails details) {
    _dragOffset.value = (_dragOffset.value + details.delta.dy).clamp(0, 240);
  }

  void endDrag(DragEndDetails details) {
    if (_dragOffset.value > 80 || details.velocity.pixelsPerSecond.dy > 700) {
      close();
    } else {
      cancelDrag();
    }
  }

  void cancelDrag() {
    _dragOffset.animateTo(
      0,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.escape): () {
        if (_navigator.canPop()) {
          _navigator.pop();
        } else {
          close();
        }
      },
    },
    child: NavigatorPopHandler<void>(
      onPopWithResult: (_) => _navigator.pop(),
      child: AnimatedBuilder(
        animation: _dragOffset,
        builder: (context, child) => Transform.translate(
          offset: Offset(
            0,
            isBottomPlayerPanel(context) ? _dragOffset.value : 0,
          ),
          child: child,
        ),
        child: Navigator(
          onGenerateInitialRoutes: (navigator, _) {
            _navigator = navigator;
            return [_panelRoute(widget.child)];
          },
        ),
      ),
    ),
  );
}

void closePlayerSettingsPanel(BuildContext context) {
  final panel = context.findAncestorStateOfType<_PlayerSettingsPanelState>();
  if (panel != null) {
    panel.close();
  } else if (Navigator.of(context).canPop()) {
    Navigator.of(context).pop();
  }
}

class PanelContainer extends StatelessWidget {
  final String title;
  final Widget child;
  final List<Widget> actions;
  const PanelContainer({
    required this.title,
    required this.child,
    this.actions = const [],
    super.key,
  });

  PanelContainer.list({
    required this.title,
    required List<Widget> children,
    this.actions = const [],
    super.key,
  }) : child = Builder(
         builder: (context) => ListView(
           padding: _playerPanelContentPadding(context),
           children: children,
         ),
       );

  @override
  Widget build(BuildContext context) {
    final panel = context.findAncestorStateOfType<_PlayerSettingsPanelState>();
    final canGoBack = panel != null && (ModalRoute.canPopOf(context) ?? false);
    final bottom = isBottomPlayerPanel(context);
    final compact = isCompactPlayerPanel(context);
    final theme = Theme.of(context);
    final header = Row(
      children: [
        if (canGoBack) ...[
          IconButton(
            tooltip: '返回上一级',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Text(
            title,
            style: bottom
                ? theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  )
                : TextStyle(
                    fontSize: compact ? 18 : 22,
                    fontWeight: FontWeight.w700,
                  ),
          ),
        ),
        ...actions,
        IconButton.filledTonal(
          tooltip: '关闭设置',
          style: bottom
              ? null
              : IconButton.styleFrom(
                  backgroundColor: theme.colorScheme.secondaryContainer
                      .withValues(alpha: 0.66),
                ),
          onPressed: panel?.close ?? () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close_rounded),
        ),
      ],
    );
    if (bottom) {
      final colors = theme.colorScheme;
      return Material(
        color: colors.surfaceContainerLow,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: panel?.startDrag,
                onVerticalDragUpdate: panel?.updateDrag,
                onVerticalDragEnd: panel?.endDrag,
                onVerticalDragCancel: panel?.cancelDrag,
                child: Column(
                  children: [
                    SizedBox(
                      height: 24,
                      width: double.infinity,
                      child: Center(
                        child: Container(
                          width: 32,
                          height: 4,
                          decoration: BoxDecoration(
                            color: colors.onSurfaceVariant,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
                      child: header,
                    ),
                  ],
                ),
              ),
              Expanded(child: child),
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        // Compact panels use the route-wide scrim behind the navigator.
        // Desktop panels keep their fade in the empty leading space.
        final leading = compact
            ? 12.0
            : (constraints.maxWidth < 400 ? 20.0 : 64.0);
        return DecoratedBox(
          decoration: BoxDecoration(
            color: compact && panel == null ? const Color(0xCC090E16) : null,
            gradient: compact
                ? null
                : LinearGradient(
                    colors: const [
                      Color(0x00090E16),
                      Color(0x8F090E16),
                      Color(0xA1090E16),
                      Color(0xB8090E16),
                    ],
                    stops: [0, (leading + 8) / constraints.maxWidth, 0.5, 1],
                  ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: SafeArea(
              child: Padding(
                padding: EdgeInsets.only(left: leading, right: compact ? 4 : 8),
                child: DefaultTextStyle.merge(
                  style: const TextStyle(
                    color: Colors.white,
                    shadows: [Shadow(color: Color(0x99000000), blurRadius: 3)],
                  ),
                  child: Column(
                    children: [
                      Padding(
                        padding: compact
                            ? const EdgeInsets.fromLTRB(8, 2, 4, 2)
                            : const EdgeInsets.fromLTRB(16, 12, 8, 8),
                        child: header,
                      ),
                      Expanded(child: child),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class PanelResetButton extends StatelessWidget {
  final VoidCallback onPressed;
  const PanelResetButton({required this.onPressed, super.key});

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.restart_alt_rounded, size: 20),
      label: const Text('恢复默认设置'),
    ),
  );
}

class PanelSectionTitle extends StatelessWidget {
  final String title;
  const PanelSectionTitle(this.title, {super.key});

  @override
  Widget build(BuildContext context) {
    final bottom = isBottomPlayerPanel(context);
    final compact = isCompactPlayerPanel(context);
    return Padding(
      padding: bottom
          ? const EdgeInsets.fromLTRB(8, 0, 8, 6)
          : EdgeInsets.only(bottom: compact ? 4 : 8),
      child: Text(
        title,
        style: TextStyle(
          color: bottom ? Theme.of(context).colorScheme.primary : Colors.white,
          fontSize: bottom
              ? 15
              : compact
              ? 14
              : 16,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class PanelSettingsGroup extends StatelessWidget {
  final List<Widget> children;
  final double borderRadius;
  final bool separated;
  const PanelSettingsGroup({
    required this.children,
    this.borderRadius = 24,
    this.separated = false,
    super.key,
  });

  static PanelSettingsGroup options<T>(
    BuildContext context, {
    required Map<T, String> options,
    required T selected,
    required ValueChanged<T> onSelected,
    String? Function(T)? subtitle,
  }) {
    final compact = isCompactPlayerPanel(context);
    return PanelSettingsGroup(
      separated: true,
      children: options.entries.map((entry) {
        final checked = selected == entry.key;
        final description = subtitle?.call(entry.key);
        return Semantics(
          selected: checked,
          inMutuallyExclusiveGroup: true,
          child: ListTile(
            selected: checked,
            dense: compact,
            minTileHeight: 44,
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(20)),
            ),
            title: Text(entry.value),
            subtitle: description == null ? null : Text(description),
            trailing: Icon(
              checked ? Icons.check_circle_rounded : Icons.circle_outlined,
            ),
            onTap: () => onSelected(entry.key),
          ),
        );
      }).toList(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottom = isBottomPlayerPanel(context);
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: !bottom && separated
          ? (isCompactPlayerPanel(context) ? 4 : 8)
          : 0,
      children: bottom && separated
          ? [
              for (final (index, child) in children.indexed) ...[
                if (index > 0)
                  Divider(
                    height: 12,
                    color: Theme.of(
                      context,
                    ).colorScheme.outlineVariant.withValues(alpha: 0.4),
                  ),
                child,
              ],
            ]
          : children,
    );
    if (!bottom) return content;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(borderRadius),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: content,
      ),
    );
  }
}

class PanelSwitchTile extends StatelessWidget {
  final String title;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? subtitle;
  const PanelSwitchTile({
    required this.title,
    required this.value,
    this.onChanged,
    this.subtitle,
    super.key,
  });

  @override
  Widget build(BuildContext context) => SwitchListTile(
    value: value,
    onChanged: onChanged,
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle!),
    dense: isCompactPlayerPanel(context),
    minTileHeight: 44,
    contentPadding: EdgeInsets.zero,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
  );
}

class PanelNavigationTile extends StatelessWidget {
  const PanelNavigationTile({
    required this.title,
    required this.onTap,
    this.value,
    super.key,
  });

  final String title;
  final String? value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(title),
    subtitle: value == null ? null : Text(value!),
    trailing: const Icon(Icons.chevron_right_rounded),
    enabled: onTap != null,
    onTap: onTap,
    dense: isCompactPlayerPanel(context),
    minTileHeight: 44,
    contentPadding: EdgeInsets.zero,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
  );
}

class PanelSelectTile<T> extends StatefulWidget {
  const PanelSelectTile({
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
    super.key,
  });

  final String title;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T>? onChanged;

  @override
  State<PanelSelectTile<T>> createState() => _PanelSelectTileState<T>();
}

class _PanelSelectTileState<T> extends State<PanelSelectTile<T>> {
  Future<void> _pick() async {
    final tile = widget;
    final selected = await Navigator.of(context).push<T>(
      _panelRoute<T>(
        Builder(
          builder: (context) => PanelContainer.list(
            title: tile.title,
            children: [
              PanelSettingsGroup.options(
                context,
                options: tile.options,
                selected: tile.value,
                onSelected: Navigator.of(context).pop<T>,
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted &&
        selected != null &&
        selected != widget.value &&
        widget.options.containsKey(selected)) {
      widget.onChanged?.call(selected);
    }
  }

  @override
  Widget build(BuildContext context) => PanelNavigationTile(
    title: widget.title,
    value: widget.options[widget.value] ?? '${widget.value}',
    onTap: widget.onChanged == null ? null : _pick,
  );
}
