import 'package:flutter/material.dart';

import 'package:baka/services/source/ai_rule_authoring_service.dart';
import 'package:baka/services/source/ai_rule_settings.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/settings/settings_widgets.dart';

class AiRuleSettingsPage extends StatefulWidget {
  const AiRuleSettingsPage({super.key});

  @override
  State<AiRuleSettingsPage> createState() => _AiRuleSettingsPageState();
}

class _AiRuleSettingsPageState extends State<AiRuleSettingsPage> {
  static const _presets = [
    (
      name: 'DeepSeek',
      url: 'https://api.deepseek.com/v1',
      model: 'deepseek-chat',
    ),
    (
      name: 'SiliconFlow',
      url: 'https://api.siliconflow.cn/v1',
      model: 'deepseek-ai/DeepSeek-V3',
    ),
    (name: 'OpenAI', url: 'https://api.openai.com/v1', model: 'gpt-4o-mini'),
    (name: 'Ollama', url: 'http://localhost:11434/v1', model: 'qwen2.5:7b'),
  ];

  final _form = GlobalKey<FormState>();
  final _baseUrl = TextEditingController();
  final _model = TextEditingController();
  final _apiKey = TextEditingController();
  late final _loaded = _load();
  bool _obscureKey = true;
  bool _busy = false;
  AiRuleAuthoringService? _testService;

  Future<void> _load() async {
    final config = await AiRuleSettingsService.load();
    if (!mounted) return;
    _baseUrl.text = config.baseUrl;
    _model.text = config.model;
    _apiKey.text = config.apiKey;
  }

  @override
  void dispose() {
    _testService?.dispose();
    _baseUrl.dispose();
    _model.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  Future<void> _submit({bool test = false}) async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      if (test) {
        _testService = AiRuleAuthoringService(
          baseUrl: _baseUrl.text,
          model: _model.text,
          apiKey: _apiKey.text,
        );
        await _testService!.testConnection();
        if (mounted) showSnackBar('连接成功');
      } else {
        await AiRuleSettingsService.save(
          baseUrl: _baseUrl.text,
          model: _model.text,
          apiKey: _apiKey.text,
        );
        if (!mounted) return;
        showSnackBar('已保存');
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) showSnackBar('${test ? '连接' : '保存'}失败：$e', isError: true);
    } finally {
      _testService?.dispose();
      _testService = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _loaded,
    builder: (context, snapshot) {
      if (snapshot.hasError ||
          snapshot.connectionState != ConnectionState.done) {
        return SettingsPage(
          title: 'AI 规则编写',
          children: [
            if (snapshot.hasError)
              Text('读取配置失败：${snapshot.error}')
            else
              const LinearProgressIndicator(),
          ],
        );
      }
      return Form(
        key: _form,
        child: SettingsPage(
          title: 'AI 规则编写',
          children: [
            SettingsSection(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    spacing: 16,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final preset in _presets)
                            ActionChip(
                              label: Text(preset.name),
                              onPressed: _busy
                                  ? null
                                  : () {
                                      _baseUrl.text = preset.url;
                                      _model.text = preset.model;
                                    },
                            ),
                        ],
                      ),
                      TextFormField(
                        readOnly: _busy,
                        controller: _baseUrl,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          labelText: 'Base URL',
                          hintText: 'https://api.openai.com/v1',
                          border: OutlineInputBorder(),
                        ),
                        validator: (value) {
                          final uri = Uri.tryParse(value!.trim());
                          return uri != null &&
                                  (uri.scheme == 'http' ||
                                      uri.scheme == 'https') &&
                                  uri.host.isNotEmpty
                              ? null
                              : '请输入有效的 HTTP(S) 地址';
                        },
                      ),
                      TextFormField(
                        readOnly: _busy,
                        controller: _model,
                        decoration: const InputDecoration(
                          labelText: '模型',
                          hintText: 'deepseek-chat',
                          border: OutlineInputBorder(),
                        ),
                        validator: (value) =>
                            value!.trim().isEmpty ? '请输入模型名称' : null,
                      ),
                      TextFormField(
                        readOnly: _busy,
                        controller: _apiKey,
                        obscureText: _obscureKey,
                        decoration: InputDecoration(
                          labelText: 'API Key',
                          hintText: 'sk-...',
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            onPressed: () =>
                                setState(() => _obscureKey = !_obscureKey),
                            icon: Icon(
                              _obscureKey
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Row(
              spacing: 12,
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _busy ? null : () => _submit(test: true),
                    child: Text(_testService != null ? '测试中…' : '测试连接'),
                  ),
                ),
                Expanded(
                  child: FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: const Text('保存'),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}
