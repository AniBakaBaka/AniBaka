import 'dart:io';

import 'package:baka/app/app_scope.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/app_state.dart';
import 'package:baka/instance.dart';
import 'package:baka/pages/library/library_page.dart';
import 'package:baka/pages/login/qr_scanner_page.dart';
import 'package:baka/pages/media_library/media_library_page.dart';
import 'package:baka/pages/mine/mine_profile.dart';
import 'package:baka/pages/setting/app_settings_page.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/common/scale_button.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:baka/widgets/settings/settings_widgets.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher_string.dart';

const _sponsorAddress = 'TB26auGFvm6DWkHm166a3zTtTDJuX7LZpH';
const _communityUrl = 'https://t.me/bakabakatv';

class MinePage extends StatelessWidget {
  final ValueChanged<int>? onOpenLibrary;
  final VoidCallback? onOpenDownloads;

  const MinePage({super.key, this.onOpenLibrary, this.onOpenDownloads});

  @override
  Widget build(BuildContext context) {
    final runtime = AppScope.of(context);
    final app = runtime.appState;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        child: CustomScrollView(
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            ValueListenableBuilder(
              valueListenable: runtime.account.user,
              builder: (context, _, _) => _buildHeader(context, isDark),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverList.list(
                children: [
                  const SizedBox(height: 16),
                  _buildDashboard(context, isDark),
                  const SizedBox(height: 12),
                  _buildFeatureCards(context, isDark),
                  const SizedBox(height: 16),
                  SettingsSection(
                    title: '设置与支持',
                    children: [
                      ValueListenableBuilder<int>(
                        valueListenable: app.themeModeListenable,
                        builder: (_, themeMode, _) => SettingsSelectTile<int>(
                          icon: Icons.brightness_6_outlined,
                          title: '主题模式',
                          value: themeMode,
                          options: AppState.themeModeLabels.asMap(),
                          onChanged: app.setThemeMode,
                        ),
                      ),
                      const ApiHostTile(),
                      SettingsTile(
                        icon: Icons.favorite_border,
                        title: '支持开发',
                        onTap: () => _showSponsorDialog(context),
                      ),
                      const AppUpdateTile(title: '版本更新'),
                    ],
                  ),
                  SettingsSection(
                    title: '法律声明',
                    children: [
                      SettingsTile(
                        icon: Icons.gavel_outlined,
                        title: '免责声明',
                        onTap: () => _showDisclaimerDialog(context),
                      ),
                    ],
                  ),
                  Center(
                    child: Text(
                      'Baka v${Instances.appVersion}',
                      style: TextStyle(
                        color: isDark ? Colors.white30 : Colors.black38,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(height: 32),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, bool isDark) {
    final profile = AppScope.of(context).profile;
    final user = profile.account.user.value;
    final isLogin = user.isLoggedIn;
    final avatarUrl = profile.avatarUrl;

    return SliverToBoxAdapter(
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 40, 16, 14),
          child: Row(
            children: [
              ScaleButton(
                onTap: () => NavigationService.toLogin(context),
                child: CircleAvatar(
                  radius: 30,
                  backgroundColor: isDark
                      ? Colors.white10
                      : Colors.black.withValues(alpha: 0.05),
                  backgroundImage: avatarUrl.isNotEmpty
                      ? ResizeImage.resizeIfNeeded(
                          (60 * MediaQuery.devicePixelRatioOf(context)).ceil(),
                          null,
                          CachedNetworkImageProvider(avatarUrl),
                        )
                      : null,
                  child: avatarUrl.isEmpty
                      ? Icon(
                          Icons.person_outline,
                          size: 30,
                          color: isDark ? Colors.white70 : Colors.black54,
                        )
                      : null,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      profile.displayName,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      profile.displaySubtitle,
                      style: TextStyle(
                        fontSize: 13,
                        color: isDark ? Colors.white54 : Colors.black54,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (isLogin) ...[
                      const SizedBox(height: 4),
                      GestureDetector(
                        onTap: () async {
                          await Clipboard.setData(
                            ClipboardData(text: user.id.toString()),
                          );
                          if (context.mounted) showSnackBar('UID 已复制');
                        },
                        child: Text(
                          'UID: ${user.id}',
                          style: TextStyle(
                            fontSize: 10,
                            fontFamily: 'monospace',
                            color: isDark ? Colors.white38 : Colors.black38,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (isLogin &&
                  (Platform.isAndroid || Platform.isIOS || Platform.isMacOS))
                IconButton(
                  tooltip: '扫码',
                  icon: const Icon(Icons.qr_code_scanner),
                  onPressed: () => NavigationService.push<void>(
                    context,
                    const QrScannerPage(),
                  ),
                ),
              IconButton(
                tooltip: '设置',
                icon: const Icon(Icons.settings_outlined),
                onPressed: () => NavigationService.push<void>(
                  context,
                  const AppSettingsPage(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDashboard(BuildContext context, bool isDark) {
    void openLibrary(int index) {
      final open = onOpenLibrary;
      if (open != null) {
        open(index);
      } else {
        NavigationService.push<void>(context, LibraryPage(initialIndex: index));
      }
    }

    Widget button(
      String title,
      IconData icon,
      Color color,
      VoidCallback onTap,
    ) => Expanded(
      child: ScaleButton(
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(height: 6),
            Text(
              title,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: isDark ? Colors.white70 : Colors.black87,
              ),
            ),
          ],
        ),
      ),
    );

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : Colors.black.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          button('历史', Icons.history, Colors.blueAccent, () => openLibrary(0)),
          button(
            '追番',
            Icons.favorite_border,
            Colors.pinkAccent,
            () => openLibrary(1),
          ),
          button(
            '下载',
            Icons.download_outlined,
            Colors.greenAccent,
            onOpenDownloads ?? () => NavigationService.toDownloads(context),
          ),
          button(
            '社区',
            Icons.groups_outlined,
            Colors.cyanAccent.shade400,
            () => _openCommunity(context),
          ),
        ],
      ),
    );
  }

  Future<void> _openCommunity(BuildContext context) async {
    try {
      if (await launchUrlString(
        _communityUrl,
        mode: LaunchMode.externalApplication,
      )) {
        return;
      }
    } on PlatformException {
      // The platform could not open an external application.
    }
    if (context.mounted) {
      showSnackBar('无法打开 Telegram 社区：$_communityUrl', isError: true);
    }
  }

  void _showSponsorDialog(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    showDialog(
      context: context,
      builder: (ctx) => AppDialog(
        title: '支持开发者',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.favorite, color: Colors.pinkAccent, size: 36),
            const SizedBox(height: 12),
            Text(
              '可通过 USDT（TRC20）转账赞助开发者。',
              style: TextStyle(
                fontSize: 13,
                color: colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: SelectableText(
                _sponsorAddress,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  color: colorScheme.onSurface,
                ),
              ),
            ),
          ],
        ),
        actions: AppDialogActions(
          cancelText: '稍后再说',
          confirmText: '复制地址',
          onConfirm: () async {
            await Clipboard.setData(const ClipboardData(text: _sponsorAddress));
            if (ctx.mounted) Navigator.pop(ctx);
            showSnackBar('USDT-TRC20 收款地址已复制');
          },
        ),
      ),
    );
  }

  Widget _buildFeatureCards(BuildContext context, bool isDark) {
    return Row(
      children: [
        Expanded(
          child: _FeatureCard(
            title: '媒体库',
            subtitle: '本地与影视资源',
            icon: Icons.video_library_outlined,
            color: Colors.indigoAccent,
            isDark: isDark,
            onTap: () =>
                NavigationService.push<void>(context, const MediaLibraryPage()),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: ListenableBuilder(
            listenable: AppScope.of(context).rules,
            builder: (context, _) {
              final updates = AppScope.of(context).rules.updateCount;
              return _FeatureCard(
                title: updates > 0 ? '源管理 · 有更新' : '源管理',
                subtitle: updates > 0 ? '$updates 个源待更新' : '扩展与自定义源',
                icon: updates > 0
                    ? Icons.system_update_alt_rounded
                    : Icons.extension_outlined,
                color: Colors.deepOrangeAccent,
                isDark: isDark,
                onTap: () => NavigationService.toSourceManagement(context),
              );
            },
          ),
        ),
      ],
    );
  }

  void _showDisclaimerDialog(BuildContext context) {
    showAppInfoDialog(
      context,
      title: '免责声明',
      content:
          '本软件仅供学习与交流使用，所有资源均来源于互联网。\n\n'
          '1. 本软件不提供任何视频内容的存储或上传服务。\n'
          '2. 视频版权均归原作者所有，如有侵权请联系我们删除。\n'
          '3. 请勿将本软件用于任何商业目的。',
      buttonText: '我知道啦',
    );
  }
}

class _FeatureCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final bool isDark;
  final VoidCallback onTap;

  const _FeatureCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.isDark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ScaleButton(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.05)
              : Colors.black.withValues(alpha: 0.03),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Icon(icon, color: color, size: 24),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 10,
                      color: isDark ? Colors.white54 : Colors.black54,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
