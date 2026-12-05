import 'dart:collection';
import 'dart:convert';

import 'package:baka/models/ai_rule_authoring.dart';
import 'package:baka/models/custom_source_config.dart';
import 'package:baka/pages/setting/ai_rule_settings_page.dart';
import 'package:baka/services/source/ai_rule_settings.dart';
import 'package:baka/services/source/ai_rule_authoring_service.dart';
import 'package:baka/services/source/source_codec.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/engine/rule_validator.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/source_adapter.dart';
import 'package:baka/source/source_registry.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:flutter/material.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';
import 'package:flutter/services.dart';

enum _TestStage { search, episodes, playback }

class AiRuleAuthoringPage extends StatefulWidget {
  const AiRuleAuthoringPage({super.key, this.seed, this.source});

  final RuleAuthoringSeed? seed;
  final CustomSourceConfig? source;

  @override
  State<AiRuleAuthoringPage> createState() => _AiRuleAuthoringPageState();
}

class _AiRuleAuthoringPageState extends State<AiRuleAuthoringPage> {
  static const _quickKeywords = ['孤独摇滚', '葬送的芙莉莲', '迷宫饭', '鬼灭之刃'];
  static const _emptyPipeline = <String, dynamic>{
    'search': <dynamic>[],
    'detail': <dynamic>[],
    'play': <dynamic>[],
  };

  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _nameController;
  late final TextEditingController _siteController;
  late final TextEditingController _keywordController;
  late final TextEditingController _instructionsController;
  late final TextEditingController _descriptionController;
  late final TextEditingController _pipelineController;
  late final String _sourceId;

  AiProviderConfig? _provider;
  AiRuleAuthoringService? _service;
  RuleValidationReport? _report;
  int _rounds = 0;
  final _activity = _AuthoringActivity();
  String? _error;

  bool _loading = true;
  bool get _running => _service != null;
  bool _saving = false;
  final _enabled = ValueNotifier(true);
  bool _showAdvanced = false;
  int _maxRounds = 35;

  _TestStage? _runningTest;
  String? _testSeriesUrl;
  String? _testEpisodeUrl;
  final _testResults = <_TestStage, ({bool passed, String log})>{};
  SourceAdapter? _testAdapter;
  (String, String, String)? _testInput;
  (String, String, String) get _input =>
      (_pipelineController.text, _siteController.text, _keywordController.text);

  bool get _busy => _running || _runningTest != null || _saving;

  bool get _isBuiltinSource {
    final key = widget.source?.id ?? widget.seed?.sourceKey;
    return key != null && AdapterRegistry.isBuiltinSource(key);
  }

  bool get _isRepairing =>
      widget.seed?.mode == RuleAuthoringMode.repair ||
      widget.seed?.failureMessage != null;

  bool get _isEditingExisting =>
      widget.source != null || widget.seed?.currentConfig != null;

  @override
  void initState() {
    super.initState();
    final source = widget.source ?? widget.seed?.currentConfig;
    final seed = widget.seed;

    _sourceId = source?.id ?? DateTime.now().millisecondsSinceEpoch.toString();
    _maxRounds = seed?.maxRounds ?? 35;
    _enabled.value = source?.enabled ?? true;

    _nameController = TextEditingController(text: source?.name ?? '');
    _siteController = TextEditingController(
      text: seed?.siteUrl ?? source?.baseUrl ?? '',
    );
    _keywordController = TextEditingController(
      text: seed?.keyword.trim().isNotEmpty == true ? seed!.keyword : '孤独摇滚',
    );
    _instructionsController = TextEditingController(
      text: seed?.instructions ?? '',
    );
    _descriptionController = TextEditingController(
      text: source?.description ?? '',
    );
    _pipelineController = TextEditingController(
      text: _encodePipeline(source?.pipelineJson() ?? _emptyPipeline),
    );

    if (seed?.instructions.isNotEmpty == true) _showAdvanced = true;
    for (final controller in [
      _pipelineController,
      _siteController,
      _keywordController,
    ]) {
      controller.addListener(_invalidateTests);
    }
    _loadProvider();
  }

  Future<void> _loadProvider() async {
    try {
      final provider = await AiRuleSettingsService.instance.load();
      if (mounted) setState(() => _provider = provider);
    } catch (error) {
      if (mounted) setState(() => _error = '模型配置读取失败：$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _service?.dispose();
    _testAdapter?.dispose();
    _activity.dispose();
    _enabled.dispose();
    _nameController.dispose();
    _siteController.dispose();
    _keywordController.dispose();
    _instructionsController.dispose();
    _descriptionController.dispose();
    _pipelineController.dispose();
    super.dispose();
  }

  static String _encodePipeline(Map<String, dynamic> pipeline) =>
      const JsonEncoder.withIndent('  ').convert(pipeline);

  Map<String, dynamic>? _parsePipeline() {
    try {
      final decoded = jsonDecode(_pipelineController.text);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  String? _validateSite(String? value) {
    final uri = Uri.tryParse(value?.trim() ?? '');
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return '请输入有效的 HTTP(S) 站点主页';
    }
    return null;
  }

  CustomSourceConfig? _validateCurrentRule() {
    FocusManager.instance.primaryFocus?.unfocus();
    final pipeline = _parsePipeline();
    if (pipeline == null || pipeline.isEmpty) {
      showSnackBar('请先生成或填入规则 JSON', isError: true);
      return null;
    }
    try {
      final original = widget.source ?? widget.seed?.currentConfig;
      final name = _nameController.text.trim();
      final config = CustomSourceConfig(
        id: _sourceId,
        name: name.isNotEmpty ? name : '未命名图源',
        baseUrl: _siteController.text.trim(),
        iconUrl: original?.iconUrl,
        description: _descriptionController.text.trim(),
        pipeline: pipeline,
        enabled: _enabled.value,
        createdAt: original?.createdAt,
      );
      final validation = RuleValidator.validate(config.rule);
      if (!validation.isValid) {
        showSnackBar('规则校验未通过：${validation.errors.join('；')}', isError: true);
        return null;
      }
      return config;
    } catch (error) {
      showSnackBar('规则格式无效：$error', isError: true);
      return null;
    }
  }

  Future<void> _openSettings() async {
    HapticFeedback.lightImpact();
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const AiRuleSettingsPage()),
    );
    if (mounted) await _loadProvider();
  }

  Future<void> _start() async {
    if (_busy || !(_formKey.currentState?.validate() ?? false)) return;
    final provider = _provider;
    if (provider == null || !provider.isConfigured) {
      await _openSettings();
      return;
    }

    HapticFeedback.mediumImpact();
    final original = widget.seed;
    final seed = RuleAuthoringSeed(
      mode: original?.mode ?? RuleAuthoringMode.create,
      siteUrl: _siteController.text.trim(),
      keyword: _keywordController.text.trim(),
      instructions: _instructionsController.text.trim(),
      sourceKey: original?.sourceKey ?? widget.source?.id,
      currentConfig: widget.source ?? original?.currentConfig,
      seriesId: original?.seriesId,
      episodeId: original?.episodeId,
      failureMessage: original?.failureMessage,
      maxRounds: _maxRounds,
    );

    final service = AiRuleAuthoringService();
    setState(() {
      _service = service;
      _report = null;
      _error = null;
      _activity.clear();
    });

    try {
      final result = await service.run(
        provider: provider,
        seed: seed,
        onProgress: (progress) {
          if (mounted) _activity.add(progress);
        },
      );
      if (mounted) {
        setState(() {
          _report = result.validation;
          _rounds = result.rounds;
          if (_nameController.text.trim().isEmpty) {
            _nameController.text = result.config.name;
          }
          if (result.config.baseUrl.isNotEmpty) {
            _siteController.text = result.config.baseUrl;
          }
          if (result.config.hasPipeline) {
            _pipelineController.text = _encodePipeline(
              result.config.pipelineJson()!,
            );
          }
        });
        HapticFeedback.heavyImpact();
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
        HapticFeedback.heavyImpact();
      }
    } finally {
      service.dispose();
      if (mounted) setState(() => _service = null);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    HapticFeedback.mediumImpact();

    final config = _validateCurrentRule();
    if (config == null) return;

    setState(() => _saving = true);
    try {
      final sourceKey = widget.seed?.sourceKey ?? widget.source?.id;
      final catalog = sourceCatalog;

      bool saved;
      if (sourceKey != null && AdapterRegistry.isBuiltinSource(sourceKey)) {
        saved = await catalog.updateBuiltinSource(sourceKey, config);
      } else if (sourceKey != null &&
          (widget.source != null ||
              AdapterRegistry.isCustomSource(sourceKey))) {
        saved = await catalog.updateCustomSource(config);
      } else {
        saved = await catalog.addCustomSource(config);
      }

      if (!mounted) return;
      if (!saved) {
        showSnackBar('规则保存失败：来源已变更或 ID 冲突', isError: true);
        return;
      }
      showSnackBar(
        _isRepairing
            ? '规则已保存'
            : (_isBuiltinSource
                  ? '内置源本地规则已保存'
                  : (_enabled.value ? '图源已保存并启用' : '图源已保存，当前已停用')),
      );
      Navigator.pop(context, true);
    } catch (error) {
      if (mounted) showSnackBar('保存失败：$error', isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _formatPipeline() {
    final pipeline = _parsePipeline();
    if (pipeline == null) {
      showSnackBar('规则 JSON 格式无效', isError: true);
      return;
    }
    _pipelineController.value = TextEditingValue(
      text: _encodePipeline(pipeline),
      selection: const TextSelection.collapsed(offset: 0),
    );
    showSnackBar('规则已格式化');
  }

  Future<void> _pastePipeline() async {
    if (_busy) return;
    final clipboard = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted || _busy) return;
    final text = clipboard?.text?.trim();
    if (text == null || text.isEmpty) {
      showSnackBar('剪贴板中没有文本', isError: true);
      return;
    }

    try {
      final decoded = SourceCodec.decode(text);
      if (decoded is! Map) throw const FormatException();
      final json = Map<String, dynamic>.from(decoded);
      final pipeline = CustomSourceConfig.fromJson({
        ...json,
        'format': kSourceRuleFormatV2,
      }).pipelineJson();
      if (pipeline == null || pipeline.isEmpty) throw const FormatException();

      _pipelineController.text = _encodePipeline(pipeline);
      if (json['name'] != null && _nameController.text.trim().isEmpty) {
        _nameController.text = json['name'].toString();
      }
      if (json['baseUrl'] != null && _siteController.text.trim().isEmpty) {
        _siteController.text = json['baseUrl'].toString();
      }
      showSnackBar('已成功导入规则');
    } catch (_) {
      showSnackBar('剪贴板内容不是合法的规则或分享链接', isError: true);
    }
  }

  void _copyRule({bool share = false}) {
    final validated = _validateCurrentRule();
    if (validated == null) return;
    final json = validated.toJson();
    Clipboard.setData(
      ClipboardData(
        text: share ? SourceCodec.encode(json) : _encodePipeline(json),
      ),
    );
    showSnackBar(share ? 'baka:// 分享链接已复制' : '配置 JSON 已复制');
  }

  void _invalidateTests() {
    if (_testAdapter == null || _input == _testInput) return;
    _testInput = null;
    _testAdapter?.dispose();
    _testAdapter = null;
    setState(() {
      _runningTest = null;
      _testSeriesUrl = null;
      _testEpisodeUrl = null;
      _testResults.clear();
    });
  }

  Future<void> _runTest(_TestStage stage) async {
    if (_busy) return;
    if (stage == _TestStage.episodes && _testSeriesUrl == null ||
        stage == _TestStage.playback && _testEpisodeUrl == null) {
      return;
    }
    if (_testAdapter == null) {
      final config = _validateCurrentRule();
      if (config == null) return;
      _testInput = _input;
      _testAdapter = SourceAdapter(config.rule);
    }
    final adapter = _testAdapter!;
    setState(() {
      _runningTest = stage;
      _testResults.removeWhere((key, _) => key.index >= stage.index);
      if (stage == _TestStage.search) _testSeriesUrl = null;
      if (stage != _TestStage.playback) _testEpisodeUrl = null;
    });
    try {
      final String log;
      final bool passed;
      switch (stage) {
        case _TestStage.search:
          final keyword = _keywordController.text.trim();
          if (keyword.isEmpty) throw const FormatException('请输入测试关键词');
          final results = await adapter.search(keyword, enhanceWithBgm: false);
          if (!mounted || !identical(adapter, _testAdapter)) return;
          passed = results.isNotEmpty;
          _testSeriesUrl = passed ? results.first.seriesId : null;
          final preview = results
              .take(3)
              .map((e) => '• ${e.name} (${e.seriesId})')
              .join('\n');
          log = passed ? '成功命中 ${results.length} 部番剧：\n$preview' : '未找到搜索结果';
        case _TestStage.episodes:
          final catalog = await adapter.getPlaybackCatalog(_testSeriesUrl!);
          if (!mounted || !identical(adapter, _testAdapter)) return;
          passed = !catalog.isEmpty && catalog.episodes.first.lines.isNotEmpty;
          final firstEpisode = passed ? catalog.episodes.first : null;
          _testEpisodeUrl = firstEpisode?.lineAt(
            firstEpisode.availableLineIndexes.firstOrNull ?? 1,
          );
          log = passed
              ? '解析成功：${catalog.sourceNames.length} 条线路，共 ${catalog.episodes.length} 集\n线路：${catalog.sourceNames.join('、')}'
              : '未提取到播放线路';
        case _TestStage.playback:
          final url = (await adapter.resolvePlaybackMedia(
            _testEpisodeUrl!,
            forceRefresh: true,
          )).url;
          if (!mounted || !identical(adapter, _testAdapter)) return;
          passed = url.isNotEmpty;
          log = passed ? '播放直链解析成功：\n$url' : '未提取到播放直链';
      }
      setState(() => _testResults[stage] = (passed: passed, log: log));
    } catch (error) {
      if (mounted && identical(adapter, _testAdapter)) {
        setState(() => _testResults[stage] = (passed: false, log: '失败：$error'));
      }
    } finally {
      if (mounted && identical(adapter, _testAdapter)) {
        setState(() => _runningTest = null);
      }
    }
  }

  Widget _buildSetup(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return _Section(
      title: '图源配置',
      subtitle: '填写站点，开始创建你的规则',
      icon: Icons.language_rounded,
      children: [
        OutlinedButton.icon(
          onPressed: _busy ? null : _openSettings,
          icon: const Icon(Icons.tune_rounded),
          label: Text(
            _provider?.isConfigured == true ? _provider!.model : '选择 AI 模型',
          ),
        ),
        if (widget.seed?.failureMessage case final String failure)
          Text('异常诊断：$failure', style: TextStyle(color: colors.error)),
        TextFormField(
          controller: _siteController,
          validator: _validateSite,
          readOnly: _busy,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: '站点主页',
            hintText: 'https://example.com',
            prefixIcon: Icon(Icons.public_rounded, size: 18),
          ),
        ),
        TextFormField(
          controller: _keywordController,
          readOnly: _busy,
          validator: (value) =>
              value == null || value.trim().isEmpty ? '请输入测试关键词' : null,
          decoration: const InputDecoration(
            labelText: '测试关键词',
            prefixIcon: Icon(Icons.search_rounded, size: 19),
          ),
        ),
        ValueListenableBuilder(
          valueListenable: _keywordController,
          builder: (context, value, _) => Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final keyword in _quickKeywords)
                ChoiceChip(
                  label: Text(keyword),
                  selected: value.text == keyword,
                  onSelected: _busy
                      ? null
                      : (_) => _keywordController.text = keyword,
                ),
            ],
          ),
        ),
        Row(
          children: [
            const Expanded(
              child: Text(
                '探索轮数',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            PlatformTooltip(
              message: '达到轮数后停止；不限制时可手动中止',
              child: Icon(
                Icons.info_outline_rounded,
                size: 16,
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final rounds in {35, 50, 60, 0, _maxRounds})
              ChoiceChip(
                label: Text(rounds == 0 ? '不限制' : '$rounds 轮'),
                selected: _maxRounds == rounds,
                onSelected: _busy
                    ? null
                    : (_) => setState(() => _maxRounds = rounds),
              ),
          ],
        ),
        Divider(height: 8, color: colors.outlineVariant),
        Row(
          children: [
            Expanded(
              child: TextFormField(
                controller: _nameController,
                readOnly: _busy,
                decoration: const InputDecoration(
                  labelText: '图源名称',
                  hintText: 'AI 自动提取',
                ),
              ),
            ),
            const SizedBox(width: 12),
            ValueListenableBuilder(
              valueListenable: _enabled,
              builder: (context, enabled, _) => PlatformTooltip(
                message: enabled ? '图源已启用' : '图源已停用',
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '启用',
                      style: TextStyle(
                        fontSize: 11,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    Switch(
                      value: enabled,
                      onChanged: _busy
                          ? null
                          : (value) => _enabled.value = value,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        TextFormField(
          controller: _descriptionController,
          readOnly: _busy,
          decoration: const InputDecoration(labelText: '备注说明（可选）'),
        ),
        if (_showAdvanced)
          TextFormField(
            controller: _instructionsController,
            readOnly: _busy,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(labelText: '补充线索 / 自定义 Prompt'),
          )
        else
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _showAdvanced = true),
              icon: const Icon(Icons.add_rounded, size: 17),
              label: const Text('补充线索 / 自定义 Prompt'),
            ),
          ),
      ],
    );
  }

  Widget _buildProgress(BuildContext context) {
    return ListenableBuilder(
      listenable: _activity,
      builder: (context, _) {
        final colors = Theme.of(context).colorScheme;
        final progress = _activity.progress;
        final report = _report;
        final stage = switch (progress?.stage) {
          'probe' => '站点探测',
          'validation' || 'static' => '规则验证',
          'success' => '验证完成',
          _ => '规则推导',
        };
        return _Section(
          title: '生成进度',
          icon: Icons.route_rounded,
          children: [
            if (_running) ...[
              const LinearProgressIndicator(),
              Text(
                '$stage · 第 ${progress?.round ?? 0} / ${_maxRounds == 0 ? '不限' : _maxRounds} 轮',
              ),
            ] else if (progress == null && _error == null && report == null)
              const Text('填写站点与关键词，或导入已有规则开始编辑。'),
            if (progress != null)
              Text(progress.message, style: const TextStyle(height: 1.6)),
            if (_activity.summary case final String summary)
              Text(summary, style: TextStyle(color: colors.onSurfaceVariant)),
            if (_error case final String error)
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.errorContainer.withValues(alpha: .35),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  error,
                  style: TextStyle(color: colors.error, height: 1.6),
                ),
              ),
            if (report != null) ...[
              Text(
                report.success ? '规则验证通过（$_rounds 轮）' : '规则未通过验证',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text(report.message),
              Text(
                '搜索 ${report.seriesCount} 部 · ${report.lineCount} 条线路 · ${report.episodeCount} 集 · ${report.mediaKind ?? '未识别媒体'}',
              ),
            ],
            if (_activity.logs.isNotEmpty)
              Container(
                height: 120,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.surfaceContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: ListView.builder(
                  reverse: true,
                  itemCount: _activity.logs.length,
                  itemBuilder: (context, index) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(
                      _activity.logs.elementAt(
                        _activity.logs.length - 1 - index,
                      ),
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        height: 1.5,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildEditor(BuildContext context) {
    return _Section(
      title: '规则 JSON',
      subtitle: '支持手动编辑，也可由 AI 生成',
      icon: Icons.data_object_rounded,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text('pipeline.json', style: TextStyle(fontSize: 12)),
            ),
            for (final (tooltip, icon, action)
                in <(String, IconData, VoidCallback?)>[
                  (
                    '格式化',
                    Icons.format_align_left_rounded,
                    _busy ? null : _formatPipeline,
                  ),
                  (
                    '剪贴板粘贴',
                    Icons.content_paste_rounded,
                    _busy ? null : _pastePipeline,
                  ),
                  ('复制 JSON', Icons.copy_rounded, _copyRule),
                  (
                    '分享链接',
                    Icons.ios_share_rounded,
                    () => _copyRule(share: true),
                  ),
                ])
              IconButton(
                onPressed: action,
                tooltip: tooltip,
                icon: Icon(icon, size: 17),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 40),
              ),
          ],
        ),
        TextFormField(
          controller: _pipelineController,
          readOnly: _busy,
          minLines: 10,
          maxLines: 16,
          keyboardType: TextInputType.multiline,
          autocorrect: false,
          enableSuggestions: false,
          cursorColor: const Color(0xFF7DB9F3),
          style: const TextStyle(
            fontFamily: 'monospace',
            fontSize: 12,
            height: 1.8,
            color: Color(0xFFBED8F4),
          ),
          decoration: const InputDecoration(
            filled: true,
            fillColor: Color(0xFF131A25),
            contentPadding: EdgeInsets.all(16),
            border: OutlineInputBorder(borderSide: BorderSide.none),
            enabledBorder: OutlineInputBorder(borderSide: BorderSide.none),
            focusedBorder: OutlineInputBorder(
              borderSide: BorderSide(color: Color(0xFF668BB7)),
            ),
          ),
        ),
        const Text('生成或编辑后，可用单步测试检查规则。', style: TextStyle(fontSize: 11)),
      ],
    );
  }

  Widget _buildTests(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const labels = ['检索番剧', '剧集与线路', '播放直链'];
    final passed = _testResults.values.where((result) => result.passed).length;
    return _Section(
      title: '单步测试',
      subtitle: '按顺序检查规则的每个环节',
      icon: Icons.science_outlined,
      trailing: Text('$passed / 3'),
      children: [
        for (final stage in _TestStage.values) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _runningTest == stage
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    switch (_testResults[stage]?.passed) {
                      true => Icons.check_circle_rounded,
                      false => Icons.error_outline_rounded,
                      null => Icons.radio_button_unchecked_rounded,
                    },
                    color: switch (_testResults[stage]?.passed) {
                      true => const Color(0xFF26977A),
                      false => colors.error,
                      null => colors.onSurfaceVariant,
                    },
                  ),
            title: Text(labels[stage.index]),
            subtitle: Text(
              switch (stage) {
                _TestStage.search => _testSeriesUrl ?? '从搜索结果提取番剧 ID',
                _TestStage.episodes =>
                  _testSeriesUrl == null ? '请先完成检索' : '解析线路与分集列表',
                _TestStage.playback =>
                  _testEpisodeUrl == null ? '请先解析剧集' : '解析首集媒体地址',
              },
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: TextButton(
              onPressed:
                  _busy ||
                      (stage == _TestStage.episodes &&
                          _testSeriesUrl == null) ||
                      (stage == _TestStage.playback && _testEpisodeUrl == null)
                  ? null
                  : () => _runTest(stage),
              child: Text(_testResults.containsKey(stage) ? '重测' : '测试'),
            ),
          ),
          if (_testResults[stage] case final result?)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 160),
              child: SingleChildScrollView(
                child: SelectableText(
                  result.log,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
        Text(
          '测试仅用于检查当前规则，保存后才会生效。',
          style: TextStyle(
            fontSize: 11,
            height: 1.6,
            color: colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        title: Text(
          _isRepairing
              ? 'AI 修复图源'
              : _isBuiltinSource
              ? '编辑内置源'
              : _isEditingExisting
              ? '编辑图源'
              : 'AI 规则工坊',
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            onPressed: _busy ? null : _pastePipeline,
            tooltip: '粘贴导入规则',
            icon: const Icon(Icons.content_paste_rounded, size: 20),
          ),
          IconButton(
            onPressed: _busy ? null : _openSettings,
            tooltip: '模型参数设置',
            icon: const Icon(Icons.tune_rounded, size: 20),
          ),
          const SizedBox(width: 12),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border(top: BorderSide(color: colors.outlineVariant)),
        ),
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: Row(
                spacing: 12,
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _running
                          ? _service!.dispose
                          : _busy
                          ? null
                          : _start,
                      icon: Icon(
                        _running
                            ? Icons.stop_rounded
                            : Icons.auto_awesome_rounded,
                      ),
                      label: Text(
                        _running
                            ? '中止任务'
                            : _isRepairing
                            ? '开始修复'
                            : '开始生成',
                      ),
                    ),
                  ),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _save,
                      icon: const Icon(Icons.check_rounded),
                      label: Text(_saving ? '保存中…' : '保存图源'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      body: Form(
        key: _formKey,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 880;
            final setup = _buildSetup(context);
            final editor = _buildEditor(context);
            final tests = _buildTests(context);
            final workspace = ListView(
              padding: EdgeInsets.all(wide ? 24 : 16),
              children: [
                if (!wide) setup,
                _buildProgress(context),
                if (constraints.maxWidth >= 1200)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 6, child: editor),
                      const SizedBox(width: 16),
                      Expanded(flex: 5, child: tests),
                    ],
                  )
                else ...[
                  editor,
                  tests,
                ],
              ],
            );
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1560),
                child: wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: 360,
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(24, 24, 0, 8),
                              child: setup,
                            ),
                          ),
                          Expanded(child: workspace),
                        ],
                      )
                    : workspace,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 高频进度通知仅刷新进度区域；环形队列保留最近 50 条，淘汰时不搬移数组。
class _AuthoringActivity extends ChangeNotifier {
  final logs = ListQueue<String>(50);
  RuleAuthoringProgress? progress;
  String? summary;

  void clear() {
    logs.clear();
    progress = null;
    summary = null;
    notifyListeners();
  }

  void add(RuleAuthoringProgress value) {
    if (value.stage == 'summary') {
      if (summary == value.message) return;
      summary = value.message;
    } else {
      final message = value.message.trim();
      if (progress?.round == value.round &&
          progress?.stage == value.stage &&
          progress?.message.trim() == message) {
        return;
      }
      progress = value;
      if (message.isNotEmpty) {
        if (logs.length == 50) logs.removeFirst();
        logs.addLast('R${value.round} [${value.stage.toUpperCase()}] $message');
      }
    }
    notifyListeners();
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.children,
    required this.icon,
    this.subtitle,
    this.trailing,
  });
  final String title;
  final String? subtitle;
  final IconData icon;
  final Widget? trailing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Row(
              spacing: 8,
              children: [
                Icon(icon, size: 20, color: theme.colorScheme.primary),
                Expanded(
                  child: Text(title, style: theme.textTheme.titleMedium),
                ),
                ?trailing,
              ],
            ),
            if (subtitle != null)
              Text(subtitle!, style: theme.textTheme.bodySmall),
            ...children,
          ],
        ),
      ),
    );
  }
}
