import 'package:baka/storage/storage_config.dart';
import 'package:baka/storage/storage_provider.dart';
import 'package:baka/storage/webdav_storage_provider.dart';
import 'package:flutter/material.dart';

/// WebDAV 连接配置页面（新增/编辑）
class StorageConfigPage extends StatefulWidget {
  final StorageConfig? existingConfig;

  const StorageConfigPage({super.key, this.existingConfig});

  @override
  State<StorageConfigPage> createState() => _StorageConfigPageState();
}

class _StorageConfigPageState extends State<StorageConfigPage> {
  final _formKey = GlobalKey<FormState>();
  late String _name = widget.existingConfig?.name ?? '';
  late String _url = widget.existingConfig?.path ?? '';
  late String _username = widget.existingConfig?.username ?? '';
  late String _password = widget.existingConfig?.password ?? '';
  late String _root = widget.existingConfig?.rootPath ?? '/';
  bool _obscurePassword = true;
  WebDavStorageProvider? _probe;
  String? _testMessage;

  StorageConfig get _config => StorageConfig(
    name: _name.trim(),
    type: StorageProviderType.webdav,
    path: _url.trim(),
    username: _username.trim(),
    password: _password,
    rootPath: _root.trim().isEmpty ? '/' : _root.trim(),
  );

  void _clearTest() {
    _probe?.dispose();
    _probe = null;
    _testMessage = null;
  }

  @override
  void dispose() {
    _clearTest();
    super.dispose();
  }

  Future<void> _testConnection() async {
    if (_probe != null || !_formKey.currentState!.validate()) return;
    final provider = WebDavStorageProvider(_config);
    setState(() {
      _probe = provider;
      _testMessage = null;
    });
    String message;
    try {
      await provider.testConnection();
      message = '连接成功';
    } catch (error) {
      message = '连接失败：$error';
    }
    if (_probe != provider) return;
    setState(() {
      _clearTest();
      _testMessage = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.existingConfig == null ? '添加 WebDAV' : '编辑 WebDAV'),
        actions: [
          TextButton(
            onPressed: () {
              if (_formKey.currentState!.validate()) {
                Navigator.pop(context, _config);
              }
            },
            child: const Text('保存'),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Form(
          key: _formKey,
          onChanged: () {
            if (_probe != null || _testMessage != null) setState(_clearTest);
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildField(
                initialValue: _name,
                onChanged: (value) => _name = value,
                label: '显示名称',
                hint: '例如：NAS 动漫',
                validator: (v) =>
                    v == null || v.trim().isEmpty ? '请输入名称' : null,
              ),
              const SizedBox(height: 16),
              _buildField(
                initialValue: _url,
                onChanged: (value) => _url = value,
                label: '服务器地址',
                hint: 'https://your-server.com/dav',
                keyboardType: TextInputType.url,
                validator: (v) {
                  if (v == null || v.trim().isEmpty) return '请输入服务器地址';
                  final uri = Uri.tryParse(v.trim());
                  if (uri == null ||
                      uri.host.isEmpty ||
                      (uri.scheme != 'https' && uri.scheme != 'http')) {
                    return '请输入有效的 HTTP 或 HTTPS 地址';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              _buildField(
                initialValue: _username,
                onChanged: (value) => _username = value,
                label: '用户名',
                hint: '可选',
              ),
              const SizedBox(height: 16),
              _buildField(
                initialValue: _password,
                onChanged: (value) => _password = value,
                label: '密码',
                hint: '可选',
                obscureText: _obscurePassword,
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_off_rounded
                        : Icons.visibility_rounded,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
              const SizedBox(height: 16),
              _buildField(
                initialValue: _root,
                onChanged: (value) => _root = value,
                label: '根目录路径',
                hint: '/',
              ),
              const SizedBox(height: 24),
              OutlinedButton.icon(
                onPressed: _probe == null ? _testConnection : null,
                icon: const Icon(Icons.wifi_tethering_rounded),
                label: Text(_probe == null ? '测试连接' : '测试中...'),
              ),
              if (_testMessage case final message?)
                Text(message, textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildField({
    required String initialValue,
    required ValueChanged<String> onChanged,
    required String label,
    String? hint,
    String? Function(String?)? validator,
    TextInputType? keyboardType,
    bool obscureText = false,
    Widget? suffixIcon,
  }) {
    return TextFormField(
      initialValue: initialValue,
      onChanged: onChanged,
      validator: validator,
      keyboardType: keyboardType,
      obscureText: obscureText,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        suffixIcon: suffixIcon,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}
