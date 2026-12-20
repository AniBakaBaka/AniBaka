import 'dart:async';
import 'package:baka/api/api_config.dart';
import 'package:baka/app/app_scope.dart';
import 'package:baka/widgets/settings/settings_widgets.dart';
import 'package:baka/core/account_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:baka/instance.dart';
import 'package:baka/pages/mine/mine_profile.dart';
import 'package:baka/services/account/qr_login_server.dart';
import 'package:baka/models/anime_history_group.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:baka/widgets/platform/tv/tv_log_export_dialog.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/utils/toast_utils.dart';

class TvMyPage extends StatelessWidget {
  const TvMyPage({super.key});

  @override
  Widget build(BuildContext context) {
    final runtime = AppScope.of(context);
    final account = runtime.account;
    final profile = runtime.profile;

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 4,
            child: Container(
              decoration: BoxDecoration(
                color: context.tvHighlightColor(0.04),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: context.tvHighlightColor(0.08),
                  width: 1,
                ),
              ),
              padding: const EdgeInsets.all(28),
              child: ValueListenableBuilder(
                valueListenable: account.user,
                builder: (context, _, _) => account.isLoggedIn
                    ? _buildProfileArea(context, profile)
                    : _QrLogin(account, key: ValueKey(account.generation)),
              ),
            ),
          ),

          const SizedBox(width: 24),

          Expanded(
            flex: 6,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '我的空间',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: context.tvTextColor,
                  ),
                ),
                const SizedBox(height: 20),
                Expanded(
                  child: ValueListenableBuilder(
                    valueListenable: account.user,
                    builder: (context, _, _) => account.isLoggedIn
                        ? ValueListenableBuilder<int>(
                            valueListenable: runtime.collections.revision,
                            builder: (_, revision, _) => _LibraryGrid(
                              revision,
                              key: ValueKey(account.generation),
                            ),
                          )
                        : _buildGuestInfoGrid(context),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Baka v${Instances.appVersion} · 二次元大屏先行UI',
                  style: TextStyle(
                    color: context.tvTextHintColor,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProfileArea(BuildContext context, MineProfile profile) {
    final account = profile.account;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 120,
          height: 120,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: Theme.of(context).colorScheme.primary,
              width: 3,
            ),
            boxShadow: [
              BoxShadow(
                color: Theme.of(
                  context,
                ).colorScheme.primary.withValues(alpha: 0.2),
                blurRadius: 20,
                spreadRadius: 2,
              ),
            ],
          ),
          child: ClipOval(
            child: profile.avatarUrl.isNotEmpty
                ? CachedNetworkImage(
                    imageUrl: profile.avatarUrl,
                    memCacheWidth: 240,
                    fit: BoxFit.cover,
                  )
                : Container(
                    color: context.tvHighlightColor(0.1),
                    child: Icon(
                      Icons.person_rounded,
                      size: 60,
                      color: context.tvTextSecondaryColor,
                    ),
                  ),
          ),
        ),
        const SizedBox(height: 20),
        Text(
          profile.displayName,
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w900,
            color: context.tvTextColor,
          ),
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 8),
        Text(
          profile.displaySubtitle,
          style: TextStyle(fontSize: 13, color: context.tvTextSecondaryColor),
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const Spacer(),
        TvFocusable(
          onPressed: () => _logout(context, account),
          borderRadius: BorderRadius.circular(16),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              color: Colors.redAccent.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: Colors.redAccent.withValues(alpha: 0.2),
              ),
            ),
            alignment: Alignment.center,
            child: const Text(
              '退出登录',
              style: TextStyle(
                color: Colors.redAccent,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _logout(BuildContext context, AccountSession account) async {
    final generation = account.generation;
    HapticFeedback.mediumImpact();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: context.tvPanelBgColor,
        title: Text(
          '确认退出登录？',
          style: TextStyle(
            color: context.tvTextColor,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          '退出后，播放历史将不再保存至 AniBaka 云端。',
          style: TextStyle(color: context.tvTextSecondaryColor),
        ),
        actions: [
          TvFocusable(
            onPressed: () => Navigator.of(context).pop(false),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text('取消', style: TextStyle(color: context.tvTextColor)),
            ),
          ),
          const SizedBox(width: 8),
          TvFocusable(
            onPressed: () => Navigator.of(context).pop(true),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.redAccent.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Text(
                '退出',
                style: TextStyle(color: Colors.redAccent),
              ),
            ),
          ),
        ],
      ),
    );

    if (confirm == true &&
        context.mounted &&
        generation == account.generation) {
      await account.logout();
      showSnackBar('已退出登录');
    }
  }

  Widget _buildGuestInfoGrid(BuildContext context) => _grid([
    _statsCard(
      context,
      icon: Icons.cloud_off_rounded,
      title: '游客模式',
      value: '未登录',
      subtitle: '历史与追番仅存本地',
      color: Colors.grey,
    ),
    ListenableBuilder(
      listenable: AppScope.of(context).rules,
      builder: (context, _) {
        final rules = AppScope.of(context).rules;
        return _statsCard(
          context,
          icon: Icons.extension_rounded,
          title: '源管理',
          value: rules.updateCount > 0 ? '有更新' : '管理',
          subtitle: rules.updateCount > 0
              ? '${rules.updateCount} 个源待更新'
              : '启用/添加番剧视频源',
          color: Colors.orangeAccent,
          onPressed: () => NavigationService.toSourceManagement(context),
        );
      },
    ),
    ValueListenableBuilder<String>(
      valueListenable: ApiConfig.server,
      builder: (context, host, _) => _statsCard(
        context,
        icon: Icons.alt_route_rounded,
        title: '应用线路',
        value: '切换',
        subtitle: '当前: $host',
        color: Colors.tealAccent,
        onPressed: switchApiHost,
      ),
    ),
    _statsCard(
      context,
      icon: Icons.bug_report_rounded,
      title: '异常诊断',
      value: '日志',
      subtitle: '导出应用运行日志',
      color: Colors.indigoAccent,
      onPressed: () => showTvLogExportDialog(context),
    ),
  ]);
}

class _QrLogin extends StatefulWidget {
  const _QrLogin(this.account, {super.key});
  final AccountSession account;

  @override
  State<_QrLogin> createState() => _QrLoginState();
}

class _QrLoginState extends State<_QrLogin> {
  var _server = QrLoginServer();
  late Stream<Uri> _address = _login(_server);

  Stream<Uri> _login(QrLoginServer server) async* {
    final account = widget.account;
    final generation = account.generation;
    try {
      final uri = await server.address;
      if (uri == null) return;
      yield uri;
      final result = await server.loginResult.timeout(
        const Duration(minutes: 5),
      );
      if (result == null ||
          !mounted ||
          server != _server ||
          generation != account.generation) {
        return;
      }
      await account.login(result.credentials, result.user);
      showSnackBar('登录成功');
    } finally {
      await server.stop();
    }
  }

  void _refresh() {
    _server.stop();
    setState(() {
      _server = QrLoginServer();
      _address = _login(_server);
    });
  }

  @override
  void dispose() {
    _server.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<Uri>(
    key: ObjectKey(_server),
    stream: _address,
    builder: (context, snapshot) {
      if (!snapshot.hasData && !snapshot.hasError) {
        return const Center(child: CircularProgressIndicator());
      }
      final error = snapshot.error;
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (error == null) ...[
            Text(
              '手机扫码登录',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: context.tvTextColor,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '使用同一Wi-Fi下的手机扫码',
              style: TextStyle(
                fontSize: 12,
                color: context.tvTextSecondaryColor,
              ),
            ),
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: QrImageView(
                data: snapshot.requireData.toString(),
                size: 160,
                gapless: false,
              ),
            ),
          ] else ...[
            const Icon(
              Icons.error_outline_rounded,
              color: Colors.redAccent,
              size: 48,
            ),
            const SizedBox(height: 16),
            Text(
              error is TimeoutException ? '二维码已过期，请点击刷新' : '登录失败: $error',
              style: TextStyle(color: context.tvTextSecondaryColor),
              textAlign: TextAlign.center,
            ),
          ],
          const SizedBox(height: 16),
          TvFocusableChip(
            label: error == null ? '刷新二维码' : '重试',
            fontSize: 14,
            onPressed: _refresh,
          ),
        ],
      );
    },
  );
}

class _LibraryGrid extends StatefulWidget {
  const _LibraryGrid(this.revision, {super.key});
  final int revision;

  @override
  State<_LibraryGrid> createState() => _LibraryGridState();
}

class _LibraryGridState extends State<_LibraryGrid> {
  late final _runtime = AppScope.of(context);
  late Future<Map<CollectionStatus?, int>> _stats = _runtime.collections
      .getStats();
  late final _history = ListenableBuilder(
    listenable: _runtime.history.revision,
    builder: (context, _) => _statsCard(
      context,
      icon: Icons.history_toggle_off_rounded,
      title: '播放历史',
      value: '${countAnimeHistory(_runtime.history.getHistoryList())}',
      subtitle: '部已观看番剧',
      color: Colors.blueAccent,
    ),
  );

  @override
  void didUpdateWidget(_LibraryGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revision != oldWidget.revision) {
      _stats = _runtime.collections.getStats();
    }
  }

  @override
  Widget build(BuildContext context) =>
      FutureBuilder<Map<CollectionStatus?, int>>(
        future: _stats,
        builder: (context, snapshot) => _grid([
          _statsCard(
            context,
            icon: Icons.play_circle_fill_rounded,
            title: '正在看',
            value: snapshot.data?[CollectionStatus.doing]?.toString() ?? '—',
            subtitle: snapshot.hasError ? '统计暂不可用' : '追番同步中',
            color: Colors.pinkAccent,
          ),
          _statsCard(
            context,
            icon: Icons.star_rounded,
            title: '已收藏',
            value: snapshot.data?[null]?.toString() ?? '—',
            subtitle: '想看/看过/在看',
            color: Colors.amber,
          ),
          _history,
          _statsCard(
            context,
            icon: Icons.library_books_rounded,
            title: '日志管理',
            value: '导出',
            subtitle: '导出运行日志',
            color: Colors.indigoAccent,
            onPressed: () => showTvLogExportDialog(context),
          ),
        ]),
      );
}

Widget _grid(List<Widget> children) => GridView(
  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: 2,
    crossAxisSpacing: 16,
    mainAxisSpacing: 16,
    childAspectRatio: 1.3,
  ),
  children: children,
);

Widget _statsCard(
  BuildContext context, {
  required IconData icon,
  required String title,
  required String value,
  required String subtitle,
  required Color color,
  VoidCallback? onPressed,
}) {
  final cardContent = Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: context.tvHighlightColor(0.04),
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: context.tvHighlightColor(0.08), width: 1),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, color: color, size: 24),
            const SizedBox(width: 8),
            Text(
              title,
              style: TextStyle(
                color: context.tvTextSecondaryColor,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const Spacer(),
        Text(
          value,
          style: TextStyle(
            color: context.tvTextColor,
            fontSize: 28,
            fontWeight: FontWeight.w900,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style: TextStyle(color: context.tvTextHintColor, fontSize: 11),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    ),
  );

  if (onPressed != null) {
    return TvFocusable(
      onPressed: onPressed,
      borderRadius: BorderRadius.circular(16),
      child: cardContent,
    );
  }

  return cardContent;
}
