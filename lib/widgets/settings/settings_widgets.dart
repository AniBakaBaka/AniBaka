import 'package:baka/api/api_config.dart';
import 'package:baka/app/app_scope.dart';
import 'package:baka/app/update_presenter.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/instance.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/dialog/update_dialog.dart';
import 'package:flutter/material.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({required this.title, required this.children, super.key});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: CustomScrollView(
      slivers: [
        SliverAppBar.large(
          title: Text(title),
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        ),
        SliverSafeArea(
          top: false,
          sliver: SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            sliver: SliverList.list(children: children),
          ),
        ),
      ],
    ),
  );
}

class SettingsSection extends StatelessWidget {
  const SettingsSection({required this.children, this.title, super.key});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title case final title?)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              child: Text(
                title,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.white38 : Colors.black45,
                ),
              ),
            ),
          Material(
            color: isDark ? const Color(0xFF1C1C1E) : Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.05)
                    : Colors.black.withValues(alpha: 0.04),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: ListTileTheme(
              data: ListTileThemeData(
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                minLeadingWidth: 20,
                horizontalTitleGap: 12,
                minTileHeight: 48,
                minVerticalPadding: 12,
                iconColor: isDark ? Colors.white70 : Colors.black87,
                titleTextStyle: theme.textTheme.bodyLarge?.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: isDark ? Colors.white : Colors.black87,
                ),
                subtitleTextStyle: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12,
                  height: 1.5,
                  color: isDark ? Colors.white54 : Colors.black54,
                ),
              ),
              child: IconTheme.merge(
                data: const IconThemeData(size: 20),
                child: Column(
                  children: [
                    for (var index = 0; index < children.length; index++) ...[
                      if (index > 0)
                        Divider(
                          height: 1,
                          thickness: 0.5,
                          indent: 48,
                          color: isDark
                              ? Colors.white10
                              : Colors.black.withValues(alpha: 0.05),
                        ),
                      children[index],
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class SettingsTile extends StatelessWidget {
  const SettingsTile({
    required this.icon,
    required this.title,
    this.subtitle,
    this.value,
    this.onTap,
    this.trailingIcon,
    this.busy = false,
    this.enabled = true,
    this.color,
    super.key,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? value;
  final VoidCallback? onTap;
  final IconData? trailingIcon;
  final bool busy;
  final bool enabled;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final value = this.value;
    final isDark = theme.brightness == Brightness.dark;
    final trailingIcon =
        this.trailingIcon ??
        (onTap != null && value == null ? Icons.chevron_right_rounded : null);
    return LayoutBuilder(
      builder: (context, constraints) => ListTile(
        enabled: enabled,
        leading: Icon(icon),
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle!),
        iconColor: color,
        textColor: color,
        onTap: busy || !enabled ? null : onTap,
        trailing: busy
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : value == null && trailingIcon == null
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [
                  if (value != null)
                    _SettingsValue(
                      value,
                      maxWidth: (constraints.maxWidth * 0.4).clamp(0, 180),
                      enabled: enabled,
                    ),
                  if (trailingIcon != null)
                    Icon(
                      trailingIcon,
                      size: 18,
                      color:
                          color ?? (isDark ? Colors.white24 : Colors.black26),
                    ),
                ],
              ),
      ),
    );
  }
}

class SettingsSelectTile<T> extends StatefulWidget {
  const SettingsSelectTile({
    required this.icon,
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
    super.key,
  });

  final IconData icon;
  final String title;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T>? onChanged;

  @override
  State<SettingsSelectTile<T>> createState() => _SettingsSelectTileState<T>();
}

class _SettingsSelectTileState<T> extends State<SettingsSelectTile<T>> {
  Future<void> _pick() async {
    final tile = widget;
    final selected = await showModalBottomSheet<T>(
      context: context,
      showDragHandle: true,
      builder: (context) => RadioGroup<T>(
        groupValue: tile.value,
        onChanged: (next) => Navigator.pop(context, next),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                tile.title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            for (final MapEntry(:key, value: label) in tile.options.entries)
              RadioListTile<T>(value: key, title: Text(label)),
          ],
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
  Widget build(BuildContext context) {
    return SettingsTile(
      enabled: widget.onChanged != null,
      icon: widget.icon,
      title: widget.title,
      value: widget.options[widget.value] ?? '${widget.value}',
      onTap: widget.onChanged == null ? null : _pick,
    );
  }
}

class SettingsSliderTile extends StatefulWidget {
  const SettingsSliderTile({
    required this.title,
    required this.value,
    required this.formatLabel,
    required this.onChanged,
    this.icon,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.live = false,
    super.key,
  });

  final IconData? icon;
  final String title;
  final double value;
  final String Function(double value) formatLabel;
  final ValueChanged<double>? onChanged;
  final double min;
  final double max;
  final int? divisions;
  final bool live;

  @override
  State<SettingsSliderTile> createState() => _SettingsSliderTileState();
}

class _SettingsSliderTileState extends State<SettingsSliderTile> {
  double? _dragValue;

  @override
  void didUpdateWidget(SettingsSliderTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onChanged == null) _dragValue = null;
  }

  @override
  Widget build(BuildContext context) {
    final value = (_dragValue ?? widget.value).clamp(widget.min, widget.max);
    final label = widget.formatLabel(value);
    final colors = Theme.of(context).colorScheme;
    final tileTheme = ListTileTheme.of(context);
    return Padding(
      padding: widget.icon == null
          ? const EdgeInsets.symmetric(vertical: 4)
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, size: 20, color: tileTheme.iconColor),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Text(widget.title, style: tileTheme.titleTextStyle),
              ),
              const SizedBox(width: 12),
              _SettingsValue(
                label,
                maxWidth: 100,
                enabled: widget.onChanged != null,
              ),
            ],
          ),
          SliderTheme(
            data: SliderThemeData(
              // Flutter 3.44 still defaults to the old appearance without this opt-in.
              // ignore: deprecated_member_use
              year2023: false,
              trackHeight: 16,
              trackGap: 6,
              trackShape: const GappedSliderTrackShape(),
              thumbShape: const HandleThumbShape(),
              activeTrackColor: colors.primary,
              inactiveTrackColor: colors.surfaceContainerHighest,
              thumbColor: colors.primary,
              activeTickMarkColor: colors.onPrimary,
              inactiveTickMarkColor: colors.onSurfaceVariant,
              showValueIndicator: ShowValueIndicator.onDrag,
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
            child: Semantics(
              label: widget.title,
              child: Slider(
                value: value,
                min: widget.min,
                max: widget.max,
                divisions: widget.divisions,
                label: label,
                onChanged: widget.onChanged == null
                    ? null
                    : (v) {
                        setState(() => _dragValue = v);
                        if (widget.live) widget.onChanged?.call(v);
                      },
                onChangeEnd: (v) {
                  setState(() => _dragValue = null);
                  if (!widget.live && v != widget.value) {
                    widget.onChanged?.call(v);
                  }
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsValue extends StatelessWidget {
  const _SettingsValue(this.text, {this.maxWidth = 180, this.enabled = true});

  final String text;
  final double maxWidth;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      constraints: BoxConstraints(maxWidth: maxWidth),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: (isDark ? Colors.white : Colors.black).withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.labelMedium?.copyWith(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: enabled
              ? (isDark ? Colors.white70 : Colors.black54)
              : theme.disabledColor,
        ),
      ),
    );
  }
}

Future<void> switchApiHost() async {
  try {
    await ApiConfig.server.switchHost();
    showSnackBar('已切换至 ${ApiConfig.server.value}');
  } catch (error) {
    showSnackBar('无法保存线路：$error', isError: true);
  }
}

class ApiHostTile extends StatelessWidget {
  const ApiHostTile({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
    valueListenable: ApiConfig.server,
    builder: (context, host, _) => SettingsTile(
      icon: Icons.swap_calls_outlined,
      title: 'APP 线路',
      value: host,
      trailingIcon: Icons.swap_horiz_rounded,
      onTap: switchApiHost,
    ),
  );
}

/// 清理应用图片与临时缓存并统一弹出结果提示（移动端/桌面端/TV 共用）。
Future<bool> clearAppCacheWithNotice() async {
  final ok = await AppStorage.clearAllCache();
  showSnackBar(ok ? '缓存已清理' : '清理缓存失败', isError: !ok);
  return ok;
}

/// 在线检查版本更新并弹出更新公告或提示（移动端/桌面端/TV 共用）。
Future<void> checkAppUpdate(BuildContext context) async {
  final api = AppScope.of(context).api;
  try {
    final info = await VersionService.checkUpdateInfo(api);
    if (!context.mounted) return;
    if (info != null) {
      await showAnnouncementDialog(content: '', updateInfo: info);
    } else {
      showSnackBar('当前已是最新版本 (v${Instances.appVersion})');
    }
  } catch (error) {
    if (context.mounted) showSnackBar('检查更新失败：$error', isError: true);
  }
}

class AppUpdateTile extends StatefulWidget {
  const AppUpdateTile({super.key, this.title = '检查更新'});
  final String title;

  @override
  State<AppUpdateTile> createState() => _AppUpdateTileState();
}

class _AppUpdateTileState extends State<AppUpdateTile> {
  bool _checking = false;

  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      await checkAppUpdate(context);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    icon: Icons.system_update_alt_rounded,
    title: widget.title,
    value: 'v${Instances.appVersion}',
    busy: _checking,
    onTap: _check,
  );
}
