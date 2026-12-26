import 'dart:io';

import 'package:baka/app/app_scope.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/features/watch_party/watch_party_models.dart';
import 'package:baka/services/account/qr_login_server.dart';
import 'package:baka/utils/local_network_permission.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/io_client.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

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
  final _client = IOClient(
    HttpClient()
      ..connectionFactory = null
      ..findProxy = (_) => 'DIRECT',
  );
  bool _isSending = false;

  @override
  void dispose() {
    _client.close();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (!mounted || _isSending) return;
    final barcode = capture.barcodes.firstOrNull;
    final raw = barcode?.rawValue;
    final value = raw == null || raw.isEmpty ? barcode?.displayValue : raw;
    if (value == null || value.isEmpty) return;
    final inviteCode = WatchPartyInvite.codeFromValue(value);
    if (inviteCode != null) {
      setState(() => _isSending = true);
      await _controller.stop();
      await HapticFeedback.mediumImpact();
      if (!mounted) return;
      final links = AppScope.of(context).links;
      Navigator.of(context).pop();
      await links.joinInviteLink(inviteCode);
      return;
    }

    final uri = QrLoginServer.parseAddress(value);
    if (uri == null) {
      showSnackBar('不是有效的 TV 登录或一起看二维码');
      return;
    }

    setState(() => _isSending = true);

    final session = AppScope.of(context).account;
    if (session.token.isEmpty || !session.isLoggedIn) {
      if (mounted) {
        showSnackBar('请先在手机端登录');
        Navigator.of(context).pop();
      }
      return;
    }

    final revision = session.generation;
    try {
      await _controller.pause();
      if (!mounted) return;
      await runWithLocalNetworkRetry(
        () async {
          if (!mounted) return;
          if (revision != session.generation) throw StateError('账号已变更');
          await sendHttp(
            _client,
            'POST',
            uri,
            data: {
              ...session.credentials.toJson(),
              'user': session.user.value.toJson(),
            },
            timeout: const Duration(seconds: 10),
          );
        },
        shouldRetry: (error) =>
            mounted && error is! ApiException && error is! StateError,
      );
      if (!mounted) return;
      showSnackBar('登录信息已发送到 TV');
      Navigator.of(context).pop();
      return;
    } on ApiException catch (error) {
      if (mounted) showSnackBar(error.serverMessage ?? 'TV 未接受登录，请刷新二维码');
    } catch (error) {
      Log.w('QrLogin', '发送 TV 登录信息失败: $error');
      if (mounted) {
        showSnackBar(
          Platform.isIOS
              ? '连接 TV 失败，请确保在同一局域网并已开启本地网络权限'
              : '连接 TV 失败，请确保在同一局域网',
          isError: true,
        );
      }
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
