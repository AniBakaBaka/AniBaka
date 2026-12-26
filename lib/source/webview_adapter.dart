import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:synchronized/synchronized.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_windows/webview_windows.dart' as win;

import 'package:baka/instance.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/video_url_extractor.dart';

typedef _Js = Future<String> Function(String script);

/// Serialized background browser for rule rendering and media discovery.
abstract final class WebViewAdapter {
  /// Desktop User-Agent shared by Dio and opt-in WebView rendering.
  static const String desktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36';

  // Only wakeups cross the platform channel. Read results from the active page.
  static const _notifyScript = '''
window.__bakaNotify = window.__bakaNotify || (() => {
  const bridge = window.BakaPage || window.chrome?.webview;
  if (bridge) bridge.postMessage('baka-change');
});
''';

  static final String _snifferScript =
      '''
$_notifyScript
(() => {
  if (window.__bakaSniffer) return;
  const state = window.__bakaSniffer = {best: '', rank: Infinity, frame: ''};
  const bad = new RegExp(${jsonEncode(VideoUrlExtractor.nonMediaPath.pattern)}, 'i');
  const video = new RegExp(${jsonEncode(VideoUrlExtractor.videoFilePath.pattern)}, 'i');
  const playlist = new RegExp(${jsonEncode(VideoUrlExtractor.playlistQuery.pattern)}, 'i');
  const mime = new RegExp(${jsonEncode(VideoUrlExtractor.mimeQuery.pattern)}, 'i');
'''
      r'''
  function consider(raw, base, media = false) {
    if (!raw || typeof raw !== 'string' || state.rank === 0) return;
    let u;
    try { u = new URL(raw, base); } catch (_) { return; }
    if (!/^https?:$/.test(u.protocol)) return;
    const path = u.pathname.toLowerCase();
    const query = u.search.slice(1);
    const mediaType = mime.exec(query)?.[1].toLowerCase();
    let rank;
    if (mediaType === 'image' || /\/image\//i.test(path)) return;
    if (/\/index\/listres\//i.test(path)) rank = 0;
    else if (bad.test(path)) return;
    else if (path.endsWith('.m3u8') || playlist.test(query) ||
        (path.includes('/hls/') && path.indexOf('.', path.lastIndexOf('/') + 1) < 0)) rank = 0;
    else if (/\/video\/tos\//i.test(path) || mediaType === 'video' ||
        /sign\.byte(?:tos|img)|bytefcdn/i.test(u.hostname)) rank = 1;
    else if (media || video.test(path)) rank = !media && /\.ts$/i.test(path) ? 3 : 2;
    else if (/\.aliyuncs\.com|\.myqcloud\.com|cloudflarestorage|objstorage|bilivideo\.com/i.test(u.host)) rank = 4;
    else return;
    if (rank >= state.rank) return;
    state.rank = rank;
    state.best = u.href;
    if (window === top) window.__bakaNotify();
    else top.postMessage({__bakaMedia: state.best}, '*');
  }
  // MacCMS exposes the current episode before its player and remote scripts load.
  // Match playerAaaa's encoding contract; do not scan url_next or other episodes.
  function scanPlayerConfig(w) {
    try {
      var p = w.player_aaaa;
      if (!p || typeof p.url !== 'string') return;
      var u = p.url, mode = String(p.encrypt || 0);
      if (mode === '2') {
        var bytes = w.atob(u.replace(/-/g, '+').replace(/_/g, '/'));
        u = new TextDecoder('utf-8', { fatal: true }).decode(
          Uint8Array.from(bytes, function (c) { return c.charCodeAt(0); }));
      }
      if (mode === '1' || (mode === '2' && u.indexOf('%') !== -1)) {
        u = decodeURIComponent(u);
      } else if (mode !== '0' && mode !== '2') {
        return;
      }
      consider(u, w.document.baseURI);
    } catch (e) {}
  }
  const selector = 'video,video source,iframe,embed,object';
  function watch(w) {
    let doc;
    try { doc = w.document; } catch (_) { return; }
    if (!doc || doc.__bakaMediaObserved) return;
    doc.__bakaMediaObserved = true;
    function node(el) {
      if (el.localName === 'iframe') {
        const src = el.getAttribute('src');
        if (w === window && !state.frame && src && !bad.test(src) &&
            /player|play|parser|jiexi|url=/i.test(el.id + ' ' + el.className + ' ' + src) &&
            /^https?:/.test(el.src) && el.src !== location.href) {
          state.frame = el.src;
          window.__bakaNotify();
        }
        if (el.contentWindow) watch(el.contentWindow);
      } else {
        consider(el.currentSrc || el.src || el.data, doc.baseURI,
          el.localName === 'video' || el.parentElement?.localName === 'video');
      }
    }
    function added(el) {
      if (el.nodeType !== 1) return;
      if (el.matches(selector)) node(el);
      for (const child of el.querySelectorAll(selector)) node(child);
    }
    new w.MutationObserver(records => {
      for (const r of records) {
        if (r.type === 'attributes') { if (r.target.matches(selector)) node(r.target); }
        else for (const el of r.addedNodes) added(el);
      }
    }).observe(doc, {subtree: true, childList: true, attributes: true, attributeFilter: ['src','data']});
    doc.addEventListener('loadstart', e => { if (e.target.localName === 'video') node(e.target); }, true);
    doc.addEventListener('load', e => {
      if (e.target.localName === 'iframe') node(e.target);
      if (e.target.localName === 'script') scanPlayerConfig(w);
    }, true);
    doc.addEventListener('DOMContentLoaded', () => { scanPlayerConfig(w); window.__bakaNotify(); });
    if (w.PerformanceObserver) {
      new w.PerformanceObserver(list => {
        for (const entry of list.getEntries()) consider(entry.name, doc.baseURI);
      }).observe({type: 'resource', buffered: true});
    }
    scanPlayerConfig(w);
    for (const el of doc.querySelectorAll(selector)) node(el);
  }
  if (window === top) window.addEventListener('message', e => {
    if (typeof e.data?.__bakaMedia === 'string') consider(e.data.__bakaMedia, document.baseURI);
  });
  watch(window);
})();
''';

  /// 强制静音后台 WebView 中的媒体元素，防止漏出声音。
  static const String _muteScript = r'''
(function () {
  if (window.__bakaMuted) return;
  window.__bakaMuted = true;
  function silence(m) { m.muted = true; m.volume = 0; }
  try {
    var play = HTMLMediaElement.prototype.play;
    HTMLMediaElement.prototype.play = function () {
      silence(this);
      return play.apply(this, arguments);
    };
  } catch (e) {}
  // Media events do not bubble, but capture listeners see every element.
  ['loadstart', 'play', 'volumechange'].forEach(function (type) {
    document.addEventListener(type, function (e) {
      if (e.target instanceof HTMLMediaElement) silence(e.target);
    }, true);
  });
})();
''';

  static final String _sniffScripts = '$_muteScript\n$_snifferScript';

  /// 导航尚未提交时旧文档仍可执行 JS；复位与 Cookie 播种页都会打上此标记，
  /// 读取结果时跳过这些文档。
  static const String _staleScript = 'window.__bakaWebviewStale=true';
  static const String _notTarget =
      'window.__bakaWebviewStale||location.href==="about:blank"';

  static const _watchHtml =
      '''
$_notifyScript
const observer = window.__bakaHtmlObserver ??= new MutationObserver((_, observer) => {
  observer.disconnect();
  window.__bakaNotify();
});
observer.observe(document, {
  childList: true, subtree: true, attributes: true, characterData: true
});
''';

  static win.WebviewController? _desktopController;
  static bool _desktopUsesNativeUserAgent = true;
  static WebViewController? _mobileController;
  static Completer<void>? _changed;

  static void _pageChanged() {
    _changed?.complete();
    _changed = null;
  }

  static final _tasks = WebViewTaskQueue();

  /// 加载播放器页面并嗅探视频直链，未嗅到返回空串。
  static Future<String> sniff(
    String url, {
    required String? userAgent,
    required Duration timeout,
    String? cookieHeader,
    bool followEmbeddedPlayer = false,
    String? stopWhenVisible,
  }) async =>
      await _run(
        url,
        userAgent: userAgent,
        timeout: timeout,
        sniff: true,
        cookieHeader: cookieHeader,
        read: (js) => _readMedia(js, followEmbeddedPlayer, stopWhenVisible),
      ) ??
      '';

  /// 加载页面并返回 (HTML, JS 可见 cookie)；截止前未就绪返回空。
  static Future<(String html, String cookies)> render(
    String url, {
    String? userAgent = desktopUserAgent,
    String? readySelector,
    bool Function(String html)? isReady,
    Duration timeout = const Duration(seconds: 30),
    Duration settleDelay = Duration.zero,
  }) async =>
      await _run(
        url,
        userAgent: userAgent,
        timeout: timeout,
        read: (js) => _readPage(
          js,
          Uri.parse(url).origin,
          readySelector,
          isReady,
          settleDelay,
        ),
      ) ??
      ('', '');

  /// Each request-cookie pair uses the SDK's cookie syntax and validation.
  static Iterable<Cookie> parseCookies(String header) sync* {
    for (final pair in header.split(';')) {
      try {
        // The delimiter preserves an empty value such as "session=".
        yield Cookie.fromSetCookieValue('$pair;');
      } on Exception {
        // A malformed pair does not invalidate the rest of the header.
        continue;
      }
    }
  }

  /// Loads one page under exclusive ownership until the result or deadline.
  static Future<T?> _run<T>(
    String url, {
    required String? userAgent,
    required Duration timeout,
    required Future<T> Function(_Js js) read,
    bool sniff = false,
    String? cookieHeader,
  }) {
    Future<void> Function()? reset;
    void Function()? discard;
    return _tasks.run(
      timeout: timeout,
      cleanup: () => reset?.call() ?? Future.value(),
      discard: () => discard?.call(),
      action: () async {
        final _Js js;
        if (Platform.isWindows) {
          final controller = await _desktop(nativeUserAgent: userAgent == null);
          SourceOperation.check();
          discard = () {
            if (identical(_desktopController, controller)) {
              _desktopController = null;
            }
            unawaited(controller.dispose());
          };
          Future<String?>? sniffer;
          reset = () async {
            await controller.executeScript(_staleScript);
            if (await sniffer case final id?) {
              await controller.removeScriptToExecuteOnDocumentCreated(id);
            }
            await controller.stop();
            await controller.loadUrl('about:blank');
          };
          js = _evaluator(controller.executeScript);
          if (userAgent != null) await controller.setUserAgent(userAgent);
          // Each raw controller call is preceded by a check: work resuming
          // after the deadline must not navigate the reset browser.
          SourceOperation.check();
          if (cookieHeader != null && cookieHeader.isNotEmpty) {
            await _seedDesktop(controller, js, Uri.parse(url), cookieHeader);
            SourceOperation.check();
          }
          if (sniff) {
            await (sniffer = controller.addScriptToExecuteOnDocumentCreated(
              _snifferScript,
            ));
            SourceOperation.check();
          }
          await controller.loadUrl(url);
        } else {
          final controller = _mobileController ??= await _createMobile();
          SourceOperation.check();
          discard = () {
            if (identical(_mobileController, controller)) {
              _mobileController = null;
            }
          };
          reset = () async {
            await controller.runJavaScript(_staleScript);
            await controller.loadRequest(Uri.parse('about:blank'));
          };
          js = _evaluator(controller.runJavaScriptReturningResult);
          await controller.setUserAgent(
            Instances.isTV && userAgent != null ? desktopUserAgent : userAgent,
          );
          if (cookieHeader != null && cookieHeader.isNotEmpty) {
            final manager = WebViewCookieManager();
            final host = Uri.parse(url).host;
            for (final cookie in parseCookies(cookieHeader)) {
              SourceOperation.check();
              await manager.setCookie(
                WebViewCookie(
                  name: cookie.name,
                  value: cookie.value,
                  domain: host,
                ),
              );
            }
          }
          SourceOperation.check();
          await controller.loadRequest(Uri.parse(url));
        }
        SourceOperation.check();
        return read(js);
      },
    );
  }

  static Future<win.WebviewController> _desktop({
    required bool nativeUserAgent,
  }) async {
    if (_desktopController case final existing?) {
      if (!nativeUserAgent || _desktopUsesNativeUserAgent) {
        _desktopUsesNativeUserAgent = nativeUserAgent;
        return existing;
      }
      // WebView2 retains an overridden UA even when given an empty string.
      _desktopController = null;
      await existing.dispose();
      SourceOperation.check();
    }
    final controller = win.WebviewController();
    try {
      await controller.initialize();
      controller.loadingState.listen((_) => _pageChanged());
      controller.webMessage.listen((message) {
        if (message == 'baka-change') _pageChanged();
      });
      // Every document is muted from creation; the sniffer is added per task.
      await controller.addScriptToExecuteOnDocumentCreated(_muteScript);
      SourceOperation.check();
    } catch (_) {
      unawaited(controller.dispose());
      rethrow;
    }
    _desktopUsesNativeUserAgent = nativeUserAgent;
    return _desktopController = controller;
  }

  static Future<WebViewController> _createMobile() async {
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.addJavaScriptChannel(
      'BakaPage',
      onMessageReceived: (message) {
        if (message.message == 'baka-change' &&
            identical(_mobileController, controller)) {
          _pageChanged();
        }
      },
    );
    void navigationChanged(String _) {
      if (identical(_mobileController, controller)) _pageChanged();
    }

    await controller.setNavigationDelegate(
      NavigationDelegate(
        onPageStarted: navigationChanged,
        onPageFinished: navigationChanged,
      ),
    );
    SourceOperation.check();
    return controller;
  }

  /// Windows and iOS return the script's value; Android returns the JSON
  /// encoding of strings.
  static _Js _evaluator(Future<Object?> Function(String) evaluate) =>
      (script) async {
        // A timed-out read may resume after the next task starts.
        SourceOperation.check();
        try {
          final value = await evaluate(script);
          return Platform.isAndroid && value is String
              ? jsonDecode(value) as String? ?? ''
              : value as String? ?? '';
        } catch (_) {
          return ''; // A navigation can replace the document during a read.
        }
      };

  /// Cookies are written from a document on the target host, so the target's
  /// own request carries them. Redirects may land on another host.
  static Future<void> _seedDesktop(
    win.WebviewController controller,
    _Js js,
    Uri target,
    String cookieHeader,
  ) async {
    final cookies = [
      for (final cookie in parseCookies(cookieHeader))
        (cookie..path = '/').toString(),
    ];
    if (cookies.isEmpty) return;
    final seed =
        '(function(){if($_notTarget)return "";'
        'if(location.origin===${jsonEncode(target.origin)})'
        '${jsonEncode(cookies)}.forEach(function(c){document.cookie=c});'
        '$_staleScript;return "1";})()';
    final events = StreamIterator(controller.loadingState);
    try {
      var next = events.moveNext(); // Subscribe before navigating.
      await controller.loadUrl('${target.origin}/');
      while (await SourceOperation.current!.wait(next)) {
        if (events.current == win.LoadingState.navigationCompleted &&
            await js(seed) == '1') {
          return;
        }
        next = events.moveNext();
      }
    } finally {
      await events.cancel();
    }
  }

  static Future<String> _readMedia(
    _Js js,
    bool follow,
    String? stopWhenVisible,
  ) async {
    final selector = stopWhenVisible?.trim() ?? '';
    final checkStop = selector.isEmpty
        ? ''
        : '''
  $_watchHtml
  try {
    for (const el of document.querySelectorAll(${jsonEncode(selector)})) {
      if (el.getClientRects().length && getComputedStyle(el).visibility === 'visible') {
        return '__baka_stopped__';
      }
    }
  } catch (_) {} // Ignore invalid selectors and continue media discovery.
''';
    while (true) {
      final changed = (_changed ??= Completer<void>()).future;
      final url = await js('''
(() => {
  if ($_notTarget) return '';
  if (!window.__bakaSniffer) { $_sniffScripts }
  $checkStop
  const s = window.__bakaSniffer;
  if (s.best) return s.best;
  if ($follow && s.frame && document.readyState !== 'loading') {
    location.assign(s.frame);
    return '__baka_followed__';
  }
  return '';
})()
''');
      if (url == '__baka_stopped__') return '';
      if (url == '__baka_followed__') {
        follow = false;
      } else if (url.isNotEmpty) {
        return url;
      }
      await SourceOperation.current!.wait(changed);
    }
  }

  static Future<(String, String)> _readPage(
    _Js js,
    String origin,
    String? readySelector,
    bool Function(String html)? isReady,
    Duration settleDelay,
  ) async {
    final selector = readySelector?.trim() ?? '';
    final watch = selector.isNotEmpty || isReady != null;
    final ready = selector.isNotEmpty
        ? 'document.querySelector(${jsonEncode(selector)})'
        : watch
        ? 'document.documentElement'
        : "document.readyState==='complete'";
    final cookies =
        'location.origin === ${jsonEncode(origin)} ? document.cookie : ""';
    final read =
        '''
(() => {
  if ($_notTarget) return '';
  ${watch ? _watchHtml : ''}
  return ($ready) ? document.documentElement.outerHTML : '';
})()
''';
    while (true) {
      final changed = (_changed ??= Completer<void>()).future;
      final html = await js(read);
      if (html.isNotEmpty && (isReady?.call(html) ?? true)) {
        if (settleDelay == Duration.zero) return (html, await js(cookies));
        await SourceOperation.delay(settleDelay);
        settleDelay = Duration.zero;
        continue;
      }
      await SourceOperation.current!.wait(changed);
    }
  }
}

/// Serial ownership of the shared browser. The deadline includes queue time.
/// Finished and cancelled tasks reset the browser within [run]'s
/// `cleanupTimeout`; a failed task or a stuck reset discards it.
/// Returns null when the deadline or the caller cancels the task.
@visibleForTesting
class WebViewTaskQueue {
  final _lock = Lock();

  Future<T?> run<T>({
    required Duration timeout,
    required Future<T> Function() action,
    required Future<void> Function() cleanup,
    required void Function() discard,
    Duration cleanupTimeout = const Duration(seconds: 2),
  }) async {
    final deadline = SourceOperation(
      parent: SourceOperation.current,
      timeout: timeout,
    );
    final result = _lock.synchronized<T?>(() async {
      if (deadline.isCancelled) return null;
      final execution = SourceOperation(parent: deadline);
      var failed = false;
      try {
        return await execution.run(action);
      } on RequestCancelledException {
        return null;
      } catch (_) {
        failed = true;
        rethrow;
      } finally {
        execution.cancel(); // Late platform completions cannot start more work.
        if (failed) {
          discard();
        } else {
          final reset = SourceOperation(timeout: cleanupTimeout);
          try {
            await reset.run(cleanup);
          } catch (_) {
            discard();
          } finally {
            reset.cancel();
          }
        }
      }
    });
    try {
      return await deadline.wait(result);
    } on RequestCancelledException {
      return null;
    } finally {
      deadline.close();
    }
  }
}
