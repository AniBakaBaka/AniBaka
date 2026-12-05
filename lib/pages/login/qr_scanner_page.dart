import 'package:baka/app/watch_party_links.dart';
import 'package:baka/core/account_session.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart' hide ContextExtensionss;
import 'package:mobile_scanner/mobile_scanner.dart';

import 'package:baka/utils/toast_utils.dart';

/// AniBaka 通用扫码页。
///
/// TV 登录二维码会把当前登录信息发送到 TV；一起看邀请二维码会关闭
/// 扫码页并直接加入房间。
class QrScannerPage extends StatefulWidget {
  const QrScannerPage({super.key});

  @override
  State<QrScannerPage> createState() => _QrScannerPageState();
}

class _QrScannerPageState extends State<QrScannerPage> {
  final _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
  );
  final _client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  bool _isSending = false;

  @override
  void dispose() {
    _client.close(force: true);
    _controller.dispose();
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (!mounted || _isSending) return;
    final barcode = capture.barcodes.firstOrNull;
    final raw = barcode?.rawValue;
    final value = raw == null || raw.isEmpty ? barcode?.displayValue : raw;
    if (value == null || value.isEmpty) return;
    final inviteCode = WatchPartyLinks.inviteCodeFromValue(value);
    if (inviteCode != null) {
      setState(() => _isSending = true);
      await _controller.stop();
      await HapticFeedback.mediumImpact();
      if (!mounted) return;
      Navigator.of(context).pop();
      await Get.find<WatchPartyLinks>().joinInviteLink(inviteCode);
      return;
    }

    if (!value.contains('/auth?session=')) {
      showSnackBar('不是有效的 TV 登录或一起看二维码');
      return;
    }

    setState(() => _isSending = true);

    final session = Get.find<AccountSession>();
    if (session.token.isEmpty || !session.isLoggedIn) {
      if (mounted) {
        showSnackBar('请先在手机端登录');
        Navigator.of(context).pop();
      }
      return;
    }

    try {
      await _controller.pause();
      if (!mounted) return;
      final uri = Uri.parse(value);
      final request = await _client
          .postUrl(uri)
          .timeout(const Duration(seconds: 10));
      request.headers.contentType = ContentType.json;
      request.write(
        jsonEncode({
          ...session.credentials.toJson(),
          'user': session.user.value.toJson(),
        }),
      );
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      if (!mounted) return;
      if (response.statusCode == HttpStatus.ok) {
        showSnackBar('TV 端登录成功');
        Navigator.of(context).pop();
        return;
      }
      final body = await response
          .transform(utf8.decoder)
          .timeout(const Duration(seconds: 10))
          .join();
      if (mounted) showSnackBar('登录失败: $body');
    } catch (_) {
      if (mounted) showSnackBar('连接 TV 失败，请确保在同一局域网');
    }
    if (!mounted) return;
    setState(() => _isSending = false);
    await _controller.start();
  }

  @override
  Widget build(BuildContext context) {
    // mobile_scanner 没有 Windows/Linux 实现，直接渲染会抛出
    // MissingPluginException。
    final supported = Platform.isAndroid || Platform.isIOS || Platform.isMacOS;
    final scanner = !supported
        ? const Center(child: Text('当前平台不支持扫码，请在手机端使用此功能'))
        : MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            onDetectError: (error, stackTrace) {
              if (mounted && !_isSending) {
                showSnackBar('扫码异常: $error');
              }
            },
          );
    return Scaffold(
      appBar: AppBar(
        title: const Text('扫一扫'),
        iconTheme: IconThemeData(color: Theme.of(context).colorScheme.primary),
      ),
      body: Stack(
        children: [
          scanner,

          Center(
            child: Container(
              width: 250,
              height: 250,
              decoration: BoxDecoration(
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.5),
                  width: 2,
                ),
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),

          Positioned(
            bottom: 80,
            left: 0,
            right: 0,
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  _isSending ? '正在处理...' : '扫描 TV 登录或 AniBaka 一起看二维码',
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
              ),
            ),
          ),

          if (_isSending)
            Container(
              color: Colors.black54,
              child: const Center(child: CircularProgressIndicator()),
            ),
        ],
      ),
    );
  }
}
