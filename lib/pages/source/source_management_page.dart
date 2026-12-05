import 'package:baka/models/custom_source_config.dart';
import 'package:baka/pages/source/ai_rule_authoring_page.dart';
import 'package:baka/services/source/rule_repository_service.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/theme.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:baka/widgets/source/source_widgets.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class SourceManagementPage extends StatefulWidget {
  const SourceManagementPage({super.key});

  @override
  State<SourceManagementPage> createState() => _SourceManagementPageState();
}

class _SourceManagementPageState extends State<SourceManagementPage> {
  final _catalog = sourceCatalog;
  final _repo = ruleRepository;
  final Set<String> _installing = <String>{};

  RuleHubCatalog get _hubCatalog => _repo.hubCatalog;

  bool _editing = false;
  bool _loadingSources = true;
  bool _loadingHub = true;
  bool get _batchInstalling => _batchTotal > 0;
  bool _batchUpdating = false;
  int _batchCompleted = 0;
  int _batchTotal = 0;
  String? _hubError;
  int _hubRequest = 0;

  @override
  void initState() {
    super.initState();
    _repo.addListener(_onSourcesChanged);
    _loadHub();
  }

  @override
  void dispose() {
    _repo.removeListener(_onSourcesChanged);
    super.dispose();
  }

  void _onSourcesChanged() {
    if (!_batchInstalling && _installing.isEmpty) setState(() {});
  }

  Future<void> _loadHub({bool forceRefresh = false}) async {
    final request = ++_hubRequest;
    if (!_loadingHub) {
      setState(() {
        _loadingHub = true;
        _hubError = null;
      });
    }

    try {
      if (_loadingSources) {
        await _repo.adapters.init();
        if (!mounted || request != _hubRequest) return;
        setState(() => _loadingSources = false);
      }
      final indices = await _repo.fetchAll(forceRefresh: forceRefresh);
      if (!mounted || request != _hubRequest) return;

      setState(() {
        _loadingHub = false;
        _hubError = indices.isEmpty ? '没有可用的规则库，请检查订阅地址或网络。' : null;
      });
    } catch (error) {
      if (!mounted || request != _hubRequest) return;
      setState(() {
        _loadingHub = false;
        _hubError = '加载失败：$error';
      });
    }
  }

  Future<void> _openEditor([CustomSourceConfig? source]) async {
    HapticFeedback.lightImpact();
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => AiRuleAuthoringPage(source: source)),
    );
  }

  Future<void> _resetBuiltinOverride(String key, String name) async {
    final confirmed = await showAppConfirmDialog(
      context,
      barrierDismissible: true,
      title: '恢复官方规则',
      content: '将移除“$name”的本地覆盖并恢复 App 内置规则。',
      confirmText: '恢复',
    );
    if (!confirmed) return;
    final restored = await _catalog.resetBuiltinSource(key);
    if (mounted) {
      showSnackBar(restored ? '已恢复官方规则' : '当前没有本地覆盖', isError: !restored);
    }
  }

  Future<void> _deleteSource(CustomSourceConfig source) async {
    HapticFeedback.heavyImpact();
    final confirmed = await showAppConfirmDialog(
      context,
      barrierDismissible: true,
      title: '删除图源',
      content: '确定要删除“${source.name}”吗？\n此操作不可恢复。',
      confirmText: '删除',
      isDestructive: true,
    );
    if (!confirmed || !mounted) return;

    final deleted = await _catalog.deleteCustomSource(source.id);
    if (!mounted) return;
    showSnackBar(deleted ? '已删除“${source.name}”' : '删除失败', isError: !deleted);
  }

  Future<void> _deleteAllCustomSources() async {
    final confirmed = await showAppConfirmDialog(
      context,
      barrierDismissible: true,
      title: '删除全部自定义源',
      content: '这将清空所有已安装的自定义源，此操作不可恢复。',
      confirmText: '全部删除',
      isDestructive: true,
    );
    if (!confirmed || !mounted) return;

    await _catalog.clearCustomSources();
    if (!mounted) return;
    setState(() => _editing = false);
    showSnackBar('已清空全部自定义源');
  }

  Future<void> _enableAllSources() async {
    HapticFeedback.mediumImpact();
    await _catalog.enableAllBuiltins();
    await _catalog.setAllCustomSourcesEnabled(true);
    if (mounted) setState(() {});
  }

  Future<RuleInstallResult> _installRule(
    RuleHubEntry rule, {
    bool batch = false,
  }) async {
    final key = rule.operationKey;
    if (!batch) {
      if (_batchInstalling || _installing.contains(key)) {
        return RuleInstallResult.failed;
      }
      HapticFeedback.mediumImpact();
    }
    setState(() => _installing.add(key));
    final result = await _repo.install(rule.item, indexUrl: rule.indexUrl);
    if (!mounted) return result;
    setState(() {
      _installing.remove(key);
      if (batch) _batchCompleted++;
    });
    if (!batch) {
      showSnackBar(switch (result) {
        RuleInstallResult.added => '已安装“${rule.item.name}”',
        RuleInstallResult.updated => '已更新“${rule.item.name}”',
        RuleInstallResult.failed => '安装失败，配置可能无效',
      }, isError: result == RuleInstallResult.failed);
    }
    return result;
  }

  Future<void> _installBatch({required bool updating}) async {
    final rules = updating ? _hubCatalog.updates : _hubCatalog.installable;
    if (_batchInstalling || _installing.isNotEmpty || rules.isEmpty) return;

    HapticFeedback.mediumImpact();
    setState(() {
      _batchUpdating = updating;
      _batchCompleted = 0;
      _batchTotal = rules.length;
    });

    var failed = 0;
    var next = 0;
    Future<void> installNext() async {
      while (mounted && next < rules.length) {
        final result = await _installRule(rules[next++], batch: true);
        if (result == RuleInstallResult.failed) failed++;
      }
    }

    // Keep slow downloads from holding up the entire batch without flooding
    // the subscription server. The repository serializes catalog writes.
    await Future.wait([
      for (var i = 0; i < 4 && i < rules.length; i++) installNext(),
    ]);
    if (!mounted) return;

    final success = rules.length - failed;
    setState(() => _batchTotal = 0);
    showSnackBar(
      failed == 0
          ? '${updating ? '更新' : '安装'}完成，共 $success 个源'
          : '${updating ? '更新' : '安装'}完成：成功 $success 个，失败 $failed 个，可重试',
      isError: failed > 0,
    );
  }

  Future<void> _importSource() async {
    HapticFeedback.mediumImpact();
    final text = await showAppInputDialog(
      context,
      title: '导入配置',
      hintText: '粘贴 baka:// 链接或 JSON 源码',
      confirmText: '导入',
      maxLines: 6,
    );
    if (text == null || text.trim().isEmpty) return;
    final count = await _catalog.importCustomSource(text);
    if (mounted) {
      showSnackBar(count > 0 ? '导入成功' : '配置格式无效', isError: count == 0);
    }
  }

  Future<void> _manageSubscriptions() async {
    HapticFeedback.lightImpact();
    final before = _repo.subscriptions;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => SourceSubscriptionSheet(repo: _repo),
    );
    if (mounted && !listEquals(before, _repo.subscriptions)) {
      await _loadHub(forceRefresh: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final customSources = _catalog.customSources;
    final busy = _batchInstalling || _installing.isNotEmpty;
    final canInstallAll = !busy && _hubCatalog.installable.isNotEmpty;

    return Scaffold(
      body: RefreshIndicator(
        onRefresh: () => _loadHub(forceRefresh: true),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          slivers: [
            SliverAppBar.large(
              surfaceTintColor: Colors.transparent,
              stretch: true,
              title: const Text(
                '图源管理',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  letterSpacing: -0.5,
                ),
              ),
              actions: [
                IconButton(
                  icon: Icon(
                    _editing ? Icons.done_rounded : Icons.sort_rounded,
                    color: context.primaryColor,
                  ),
                  onPressed: busy
                      ? null
                      : () {
                          HapticFeedback.lightImpact();
                          setState(() => _editing = !_editing);
                        },
                  tooltip: _editing ? '完成排序' : '编辑排序',
                ),
                if (!_editing) ...[
                  IconButton(
                    icon: Icon(
                      Icons.add_circle_rounded,
                      color: context.primaryColor,
                    ),
                    onPressed: busy ? null : _openEditor,
                    tooltip: '新建图源',
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.rss_feed_rounded,
                      color: context.primaryColor,
                    ),
                    onPressed: busy ? null : _manageSubscriptions,
                    tooltip: '订阅管理',
                  ),
                  PopupMenuButton<String>(
                    enabled: !busy,
                    icon: Icon(
                      Icons.more_vert_rounded,
                      color: context.theme.hintColor,
                    ),
                    color: context.cardColor,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    onSelected: (value) {
                      switch (value) {
                        case 'import':
                          _importSource();
                          break;
                        case 'refresh':
                          _loadHub(forceRefresh: true);
                          break;
                        case 'enable':
                          _enableAllSources();
                          break;
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'import',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.download_rounded, size: 18),
                          title: Text('导入配置'),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'refresh',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.refresh_rounded, size: 18),
                          title: Text('检查源更新'),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'enable',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.check_circle_outline_rounded,
                            size: 18,
                          ),
                          title: Text('全部启用'),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(width: 4),
              ],
            ),
            if (_editing) ...[
              if (_catalog.builtinSources.isNotEmpty)
                _reorderSection(builtin: true),
              if (customSources.isNotEmpty) _reorderSection(builtin: false),
            ] else ...[
              SliverToBoxAdapter(child: _buildUpdateSummary()),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: canInstallAll
                              ? () => _installBatch(updating: false)
                              : null,
                          icon: _batchInstalling
                              ? const SizedBox.square(
                                  dimension: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.download_rounded, size: 18),
                          label: const Text('一键安装'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: busy || customSources.isEmpty
                              ? null
                              : _deleteAllCustomSources,
                          icon: const Icon(
                            Icons.delete_sweep_rounded,
                            size: 18,
                          ),
                          label: const Text('一键删除'),
                          style: FilledButton.styleFrom(
                            foregroundColor: context.colorScheme.error,
                            backgroundColor: context.colorScheme.error
                                .withValues(alpha: 0.1),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_hubError != null && !_loadingHub)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Material(
                      color: context.colorScheme.errorContainer.withValues(
                        alpha: 0.45,
                      ),
                      borderRadius: BorderRadius.circular(12),
                      child: ListTile(
                        dense: true,
                        leading: Icon(
                          Icons.cloud_off_rounded,
                          color: context.colorScheme.error,
                        ),
                        title: Text(
                          _hubError!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: TextButton(
                          onPressed: () => _loadHub(forceRefresh: true),
                          child: const Text('重试'),
                        ),
                      ),
                    ),
                  ),
                ),
              if (!_loadingSources || _loadingHub) _buildSourceGrid(),
            ],
            const SliverPadding(padding: EdgeInsets.only(bottom: 100)),
          ],
        ),
      ),
    );
  }

  Widget _buildUpdateSummary() {
    final updates = _hubCatalog.updates;
    final busy = _batchInstalling || _installing.isNotEmpty;
    final title = _batchInstalling
        ? '正在${_batchUpdating ? '更新' : '安装'}源 · $_batchCompleted / $_batchTotal'
        : updates.isNotEmpty
        ? '${updates.length} 个源有更新'
        : _loadingHub
        ? '正在检查源更新…'
        : _hubError != null || _repo.usingCachedIndices
        ? '暂时无法确认最新版本'
        : '已安装的源均为最新版本';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Material(
        color: context.colorScheme.primaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (updates.isNotEmpty ||
                      (_batchInstalling && _batchUpdating))
                    FilledButton.icon(
                      onPressed: busy
                          ? null
                          : () => _installBatch(updating: true),
                      icon: const Icon(
                        Icons.system_update_alt_rounded,
                        size: 18,
                      ),
                      label: const Text('全部更新'),
                    )
                  else
                    TextButton.icon(
                      onPressed: busy || _loadingHub
                          ? null
                          : () => _loadHub(forceRefresh: true),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('检查更新'),
                    ),
                ],
              ),
              if (updates.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  updates.take(6).map((rule) => rule.item.name).join('、') +
                      (updates.length > 6 ? '…' : ''),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: context.theme.hintColor,
                  ),
                ),
              ],
              if (_repo.usingCachedIndices) ...[
                const SizedBox(height: 8),
                const Text(
                  '部分规则库连接失败，当前显示上次检查结果。可下拉重试。',
                  style: TextStyle(fontSize: 12),
                ),
              ],
              if (_loadingHub || _batchInstalling) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: _batchInstalling
                      ? _batchCompleted / _batchTotal
                      : null,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _reorderSection({required bool builtin}) => SliverMainAxisGroup(
    slivers: [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
          child: Text(
            builtin ? '拖动排序内置源' : '拖动排序自定义源',
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverReorderableList(
          itemCount: builtin
              ? _catalog.builtinSources.length
              : _catalog.customSources.length,
          onReorderItem: (from, to) {
            HapticFeedback.lightImpact();
            if (builtin) {
              _catalog.reorderBuiltinSource(from, to);
              setState(() {});
            } else {
              _catalog.reorderCustomSource(from, to);
            }
          },
          itemBuilder: (_, index) =>
              _installedSource(index, builtin: builtin, reorder: true),
        ),
      ),
    ],
  );

  Widget _installedSource(
    int index, {
    required bool builtin,
    bool reorder = false,
  }) {
    final descriptor = builtin ? _catalog.builtinSources[index] : null;
    final source = descriptor == null
        ? _catalog.customSources[index]
        : _catalog.builtinSourceById(descriptor.key);
    final id = descriptor?.key ?? source!.id;
    final name = source?.name ?? descriptor!.displayName;
    final rule = _hubCatalog.installedBySourceId[id];
    final enabled = builtin ? _catalog.isBuiltinEnabled(id) : source!.enabled;
    final baseUrl = source?.baseUrl;
    final host = baseUrl == null
        ? '第三方源'
        : Uri.tryParse(baseUrl)?.host ?? baseUrl;
    final icon = SourceIcon(
      name: name,
      iconUrl: source != null && source.iconUrl.isNotEmpty
          ? source.iconUrl
          : rule?.item.iconUrl,
      baseUrl: baseUrl,
      enabled: enabled,
      size: reorder ? 26 : 38,
      radius: reorder ? 6 : 10,
    );
    if (reorder) {
      return ReorderableDelayedDragStartListener(
        key: ValueKey(id),
        index: index,
        child: Material(
          color: context.cardColor,
          child: ListTile(
            leading: icon,
            title: Text(
              descriptor?.displayName ?? name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              builtin ? '第三方源' : host,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.drag_handle_rounded),
          ),
        ),
      );
    }

    final hasUpdate = rule?.status == InstallStatus.updateAvailable;
    final busy = rule != null && _installing.contains(rule.operationKey);
    final blocked = _batchInstalling || busy;
    final version = _catalog.installedVersionFor(id);
    final overridden = builtin && _catalog.builtinOverrideById(id) != null;
    return SourceGridCard(
      key: ValueKey('${builtin ? 'builtin' : 'custom'}-$id'),
      icon: icon,
      title: name,
      subtitle: host,
      badge: !builtin
          ? '自定义'
          : !overridden
          ? '内置'
          : version > 0
          ? '规则库'
          : '本地',
      versionLabel: hasUpdate
          ? '${version > 0 ? 'v$version' : '本地版本'} → v${rule!.item.version}'
          : version > 0
          ? '当前 v$version'
          : null,
      installed: true,
      enabled: enabled,
      hasUpdate: hasUpdate,
      busy: busy,
      buttonLabel: hasUpdate
          ? '更新'
          : enabled
          ? '已启用'
          : '已停用',
      onTap: blocked
          ? null
          : () async {
              HapticFeedback.lightImpact();
              if (builtin) {
                await _catalog.toggleBuiltinSource(id);
                if (mounted) setState(() {});
              } else {
                await _catalog.updateCustomSource(
                  source!.copyWith(enabled: !enabled),
                );
              }
            },
      onButtonPressed: !blocked && hasUpdate && rule != null
          ? () => _installRule(rule)
          : null,
      onEdit: blocked
          ? null
          : () => _openEditor(
              source ?? CustomSourceConfig(id: id, name: name, baseUrl: ''),
            ),
      onDelete: blocked
          ? null
          : !builtin
          ? () => _deleteSource(source!)
          : overridden
          ? () => _resetBuiltinOverride(id, name)
          : null,
      deleteLabel: builtin ? '恢复官方规则' : '删除',
      deleteDestructive: !builtin,
    );
  }

  Widget _buildSourceGrid() {
    final gridDelegate = SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 180,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      mainAxisExtent: 180 + MediaQuery.textScalerOf(context).scale(32),
    );
    if (_loadingSources) {
      return const SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: Text('正在加载图源…')),
        ),
      );
    }

    final customStart = _catalog.builtinSources.length;
    final remoteStart = customStart + _catalog.customSources.length;
    final available = _hubCatalog.available;
    final itemCount = remoteStart + available.length;
    if (itemCount == 0) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: Text(
            '没有任何图源',
            style: TextStyle(color: context.theme.hintColor),
          ),
        ),
      );
    }

    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      sliver: SliverGrid(
        gridDelegate: gridDelegate,
        delegate: SliverChildBuilderDelegate(
          (context, index) {
            if (index < customStart) {
              return _installedSource(index, builtin: true);
            }
            if (index < remoteStart) {
              return _installedSource(index - customStart, builtin: false);
            }

            final rule = available[index - remoteStart];
            final item = rule.item;
            final busy = _installing.contains(rule.operationKey);
            final canInstall =
                item.hasResolvableConfig && !_batchInstalling && !busy;
            final baseUrl = item.baseUrl;
            return SourceGridCard(
              key: ValueKey('remote-${rule.operationKey}'),
              icon: SourceIcon(
                name: item.name,
                iconUrl: item.iconUrl,
                baseUrl: item.baseUrl,
                enabled: false,
                size: 38,
                radius: 10,
              ),
              title: item.name,
              subtitle: baseUrl == null || baseUrl.isEmpty
                  ? '未知'
                  : (Uri.tryParse(baseUrl)?.host ?? baseUrl),
              badge: 'v${item.version}',
              installed: false,
              enabled: false,
              busy: busy,
              buttonLabel: item.hasResolvableConfig ? '获取' : '不可用',
              onTap: canInstall ? () => _installRule(rule) : null,
            );
          },
          childCount: itemCount,
          addAutomaticKeepAlives: false,
        ),
      ),
    );
  }
}
