import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:baka/services/source/rule_repository_service.dart';
import 'package:baka/theme.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:baka/utils/toast_utils.dart';

class SourceIcon extends StatelessWidget {
  final String name;
  final String? iconUrl;
  final String? baseUrl;
  final bool enabled;
  final double size;
  final double radius;

  const SourceIcon({
    required this.name,
    this.iconUrl,
    this.baseUrl,
    this.enabled = true,
    this.size = 44,
    this.radius = 12,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final url = sourceWebsiteIconUrl(iconUrl: iconUrl, baseUrl: baseUrl);
    if (url != null && url.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: CachedNetworkImage(
          imageUrl: url,
          memCacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).ceil(),
          memCacheHeight: (size * MediaQuery.devicePixelRatioOf(context))
              .ceil(),
          fadeInDuration: Duration.zero,
          width: size,
          height: size,
          fit: BoxFit.cover,
          placeholder: (context, _) => _buildFallback(context),
          errorWidget: (_, _, _) => _buildFallback(context),
        ),
      );
    }
    return _buildFallback(context);
  }

  Widget _buildFallback(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final initial = name.isNotEmpty ? name.characters.first.toUpperCase() : '?';

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: enabled
            ? (isDark
                  ? Colors.white.withValues(alpha: 0.1)
                  : Colors.black.withValues(alpha: 0.05))
            : (isDark
                  ? Colors.white.withValues(alpha: 0.05)
                  : Colors.black.withValues(alpha: 0.02)),
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Center(
        child: Text(
          initial,
          style: TextStyle(
            color: enabled
                ? (isDark ? Colors.white : Colors.black)
                : (isDark ? Colors.white54 : Colors.black45),
            fontSize: size * 0.45,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

String? sourceWebsiteIconUrl({String? iconUrl, String? baseUrl}) {
  final explicit = Uri.tryParse(iconUrl?.trim() ?? '');
  if (explicit != null &&
      (explicit.scheme == 'http' || explicit.scheme == 'https') &&
      explicit.host.isNotEmpty) {
    return explicit.toString();
  }

  final site = Uri.tryParse(baseUrl?.trim() ?? '');
  if (site == null ||
      (site.scheme != 'http' && site.scheme != 'https') ||
      site.host.isEmpty) {
    return null;
  }
  return site.resolve('/favicon.ico').toString();
}

class SourceGridCard extends StatelessWidget {
  final Widget icon;
  final String title;
  final String subtitle;
  final String badge;
  final String? versionLabel;
  final String buttonLabel;
  final bool installed;
  final bool enabled;
  final bool hasUpdate;
  final bool busy;
  final VoidCallback? onTap;
  final VoidCallback? onButtonPressed;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final String editLabel;
  final String deleteLabel;
  final bool deleteDestructive;

  const SourceGridCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.badge,
    required this.buttonLabel,
    required this.installed,
    required this.enabled,
    this.versionLabel,
    this.hasUpdate = false,
    this.busy = false,
    this.onTap,
    this.onButtonPressed,
    this.onEdit,
    this.onDelete,
    this.editLabel = '编辑',
    this.deleteLabel = '删除',
    this.deleteDestructive = true,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final active = installed && enabled;
    final emphasized = active || hasUpdate;
    final primary = context.primaryColor;
    final hint = context.theme.hintColor;
    final buttonAction = busy ? null : (onButtonPressed ?? onTap);

    return Material(
      color: active ? primary.withValues(alpha: 0.05) : context.cardColor,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: emphasized
              ? primary.withValues(alpha: 0.3)
              : context.theme.dividerColor.withValues(alpha: 0.1),
          width: emphasized ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        onTap: busy ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  icon,
                  const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: Alignment.topRight,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: emphasized
                              ? primary.withValues(alpha: 0.1)
                              : context.theme.dividerColor.withValues(
                                  alpha: 0.1,
                                ),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          badge,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: emphasized ? primary : hint,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            letterSpacing: -0.3,
                            color: active || !installed
                                ? context.theme.textTheme.bodyLarge?.color
                                : hint,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: hint),
                        ),
                      ],
                    ),
                  ),
                  if (onEdit != null || onDelete != null)
                    SizedBox.square(
                      dimension: 28,
                      child: PopupMenuButton<String>(
                        padding: EdgeInsets.zero,
                        icon: Icon(
                          Icons.more_vert_rounded,
                          size: 18,
                          color: hint,
                        ),
                        color: context.cardColor,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        onSelected: (value) {
                          if (value == 'edit') onEdit?.call();
                          if (value == 'delete') onDelete?.call();
                        },
                        itemBuilder: (_) => [
                          if (onEdit != null)
                            PopupMenuItem(
                              value: 'edit',
                              child: Text(editLabel),
                            ),
                          if (onEdit != null && onDelete != null)
                            const PopupMenuDivider(),
                          if (onDelete != null)
                            PopupMenuItem(
                              value: 'delete',
                              child: Text(
                                deleteLabel,
                                style: TextStyle(
                                  color: deleteDestructive
                                      ? context.colorScheme.error
                                      : null,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
              if (versionLabel != null) ...[
                const SizedBox(height: 4),
                Text(
                  versionLabel!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: primary,
                  ),
                ),
              ],
              const Spacer(),
              SizedBox(
                width: double.infinity,
                height: 32,
                child: FilledButton(
                  onPressed: buttonAction,
                  style: FilledButton.styleFrom(
                    elevation: 0,
                    padding: EdgeInsets.zero,
                    backgroundColor: emphasized
                        ? primary
                        : context.theme.dividerColor.withValues(alpha: 0.1),
                    foregroundColor: emphasized
                        ? context.colorScheme.onPrimary
                        : hint,
                    disabledBackgroundColor: context.theme.dividerColor
                        .withValues(alpha: 0.08),
                    disabledForegroundColor: hint,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: busy
                      ? const SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(
                          buttonLabel,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SourceSubscriptionSheet extends StatelessWidget {
  final RuleRepositoryService repo;

  const SourceSubscriptionSheet({required this.repo, super.key});

  Future<void> _add(BuildContext context) async {
    final url = await showAppInputDialog(
      context,
      title: '添加订阅',
      hintText: 'index.json 地址（https://...）',
      confirmText: '添加',
    );
    if (url == null || url.trim().isEmpty) return;

    final added = await repo.addSubscription(url);
    if (!context.mounted) return;
    showSnackBar(added ? '已添加订阅' : '地址无效或已存在', isError: !added);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: repo,
      builder: (context, _) => _buildContent(context, repo.subscriptions),
    );
  }

  Widget _buildContent(BuildContext context, List<String> subscriptions) {
    return Material(
      color: context.cardColor,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 12),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: context.theme.hintColor,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
                child: Row(
                  children: [
                    const Text(
                      '订阅管理',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: () => _add(context),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('添加'),
                    ),
                  ],
                ),
              ),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.5,
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  itemCount: subscriptions.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final url = subscriptions[index];
                    final isDefault =
                        url == RuleRepositoryService.defaultSubscription;
                    return ListTile(
                      tileColor: context.theme.dividerColor.withValues(
                        alpha: 0.1,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      title: Text(
                        url,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          fontFamily: 'monospace',
                        ),
                      ),
                      trailing: isDefault
                          ? Text(
                              '默认',
                              style: TextStyle(
                                fontSize: 12,
                                color: context.theme.hintColor,
                              ),
                            )
                          : IconButton(
                              onPressed: () => repo.removeSubscription(url),
                              icon: Icon(
                                Icons.delete_outline_rounded,
                                color: context.colorScheme.error,
                              ),
                            ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
