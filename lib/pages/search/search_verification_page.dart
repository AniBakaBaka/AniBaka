import 'dart:io';

import 'package:baka/pages/search/search_controller.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_windows/webview_windows.dart' as win;

Future<void> verifySearch(
  BuildContext context,
  AnimeSearchController search,
) async {
  final page = search.verificationPage;
  if (page == null) return;
  final done = await Navigator.of(context).push<bool>(
    MaterialPageRoute(builder: (_) => _SearchVerificationPage(page)),
  );
  if (done == true &&
      context.mounted &&
      identical(search.verificationPage, page)) {
    await search.submit();
  }
}

class _SearchVerificationPage extends StatefulWidget {
  const _SearchVerificationPage(this.url);
  final Uri url;

  @override
  State<_SearchVerificationPage> createState() =>
      _SearchVerificationPageState();
}

class _SearchVerificationPageState extends State<_SearchVerificationPage> {
  win.WebviewController? _desktop;
  late final Future<Widget> _browser = _open();

  Future<Widget> _open() async {
    if (Platform.isWindows) {
      final controller = win.WebviewController();
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return const SizedBox.shrink();
      }
      _desktop = controller;
      await controller.loadUrl(widget.url.toString());
      return win.Webview(controller);
    }
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.loadRequest(widget.url);
    return WebViewWidget(controller: controller);
  }

  @override
  void dispose() {
    _desktop?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.url.host),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('完成并重试'),
        ),
      ],
    ),
    body: FutureBuilder<Widget>(
      future: _browser,
      builder: (_, snapshot) {
        if (snapshot.hasError) return const Center(child: Text('无法打开验证页'));
        return snapshot.data ??
            const Center(child: CircularProgressIndicator());
      },
    ),
  );
}
